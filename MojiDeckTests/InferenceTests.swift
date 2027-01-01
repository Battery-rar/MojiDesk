import Accelerate
import AppKit
import CoreML
import XCTest
@testable import MojiDeck

@MainActor
final class InferenceTests: XCTestCase {
    private func render(_ label: String, in f: MediaFixture, emoji: Bool = false) async throws -> MediaFile {
        let surface = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 512, pixelsHigh: 512,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: surface))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 512, height: 512).fill()
        let font = emoji ? NSFont(name: "Apple Color Emoji", size: 380) : NSFont.systemFont(ofSize: 58, weight: .bold)
        let style: [NSAttributedString.Key: Any] = [.font: try XCTUnwrap(font), .foregroundColor: NSColor.black]
        let size = label.size(withAttributes: style)
        label.draw(at: NSPoint(x: (512 - size.width) / 2, y: (512 - size.height) / 2), withAttributes: style)
        NSGraphicsContext.restoreGraphicsState()
        let png = try XCTUnwrap(surface.representation(using: .png, properties: [:]))
        let url = f.folder.appendingPathComponent(UUID().uuidString + ".png")
        try png.write(to: url)
        _ = try await f.store.importFile(url)
        let result = try await f.store.mediaIndex()
        let details = try await f.store.mediaDetails(ids: [result[0].id])
        return try XCTUnwrap(details[result[0].id]?.media)
    }

    func testVisionOnActualPixels() async throws {
        let f = try MediaFixture(self)
        let file = try await render("周末快乐", in: f)
        let ocr = try await LocalAnalysis().recognize(file)
        XCTAssertTrue(ocr.replacingOccurrences(of: " ", with: "").contains("周末快乐"), ocr)
    }

    func testTwoEncodersOnUnnamedImages() async throws {
        let f = try MediaFixture(self)
        let tokenizer = try WordPiece()
        XCTAssertEqual(Array(try tokenizer.tokenize("开心庆祝").prefix(6)), [101, 2458, 2552, 2412, 4867, 102])
        let drawings = ["🐱", "🎂", "🚗", "🎉"]
        var vectors: [[Float]] = []
        for glyph in drawings {
            let file = try await render(glyph, in: f, emoji: true)
            let vector = try await ChineseCLIP.image.embed(file: file)
            XCTAssertEqual(vDSP.sumOfSquares(vector), 1, accuracy: 0.001)
            vectors.append(vector)
        }
        for (index, query) in ["小猫", "生日蛋糕", "红色小汽车", "开心庆祝", "猫猫无语", "月亮", "地图"].enumerated() {
            let text = try await ChineseCLIP.text.embed(text: query)
            let scores = vectors.map { vDSP.dot($0, text) }
            print("CLIP \(query) \(scores)")
            if index < 5 { XCTAssertEqual(scores[index % 4], scores.max()) }
        }
    }

    func testOfflineGalleryAndPickerFromImportedPixels() async throws {
        let f = try MediaFixture(self)
        var files: [MediaFile] = []
        for (i, label) in ["🐱", "🎂", "🚗", "🎉", "周末快乐"].enumerated() {
            let file = try await render(label, in: f, emoji: i != 4)
            files.append(file)
            let attachment = XCTAttachment(data: try Data(contentsOf: file.url), uniformTypeIdentifier: "public.png")
            attachment.name = "OfflineSample-\(i + 1)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        let gif = try f.image("sample.gif", kind: .gif, frames: 7)
        _ = try await f.store.importFile(gif)
        _ = try await f.imported(.jpeg)
        let worker = IndexController(store: f.store)
        worker.wake()
        await worker.waitUntilIdle()
        XCTAssertNil(worker.error)
        XCTAssertEqual(worker.progress.complete, 7, worker.progress.example ?? "")
        let fresh = LibraryStore(url: f.database)
        let text = try await fresh.mediaIndex(query: "周末快乐")
        XCTAssertEqual(text.first?.id, files[4].id)
        for (i, query) in ["猫猫无语", "生日蛋糕", "红色小汽车", "开心庆祝"].enumerated() {
            let ranked = try await fresh.semanticResults(query: query, scope: .all)
            XCTAssertEqual(ranked?.first?.id, files[i].id, query)
        }
        let gallery = GalleryModel(store: fresh, imports: ImportSession())
        gallery.query = "猫猫无语"
        gallery.reload(debounce: true)
        gallery.query = "开心庆祝"
        gallery.reload()
        let picker = PickerModel(library: try await fresh.load(), store: fresh)
        picker.query = "猫猫无语"
        picker.query = "红色小汽车"
        for _ in 0..<500 where gallery.loading || picker.fetching {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(gallery.loading || picker.fetching)
        XCTAssertEqual(gallery.items.first?.id, files[3].id)
        XCTAssertEqual(picker.results.first?.id, files[2].id)
        gallery.close()
        picker.suspend()
    }

    private func footprint() throws -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let capacity = Int(count)
        let code = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        XCTAssertEqual(code, KERN_SUCCESS)
        return info.phys_footprint / (1024 * 1024)
    }

    func testBoundedBatchAndLivePause() async throws {
        let fixture = try MediaFixture(self)
        for i in 0..<32 {
            let url = try fixture.image("\(i).png", kind: .png, width: 640, height: 480, variant: i)
            _ = try await fixture.store.importFile(url)
        }
        let worker = IndexController(store: fixture.store)
        let baseline = try footprint()
        var peak = baseline
        worker.wake()
        for _ in 0..<3000 {
            if !worker.running { try await Task.sleep(for: .milliseconds(10)); continue }
            let now = try await fixture.store.indexProgress()
            if now.complete >= 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        await worker.setPaused(true)
        await worker.waitUntilIdle()
        XCTAssertTrue(worker.progress.paused)
        XCTAssertGreaterThan(worker.progress.complete, 0)
        XCTAssertGreaterThan(worker.progress.pending, 0)
        await worker.setPaused(false)
        for _ in 0..<3000 {
            if worker.idle { break }
            peak = max(peak, try footprint())
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(worker.idle)
        XCTAssertEqual(worker.progress.complete, 32)
        try await Task.sleep(for: .milliseconds(200))
        print("Index footprint MiB: before \(baseline), resume peak \(peak), after \(try footprint())")
    }

    func testComputePlan() async throws {
        guard #available(macOS 14.4, *) else { throw XCTSkip("Requires macOS 14.4") }
        for name in ["DeckImage", "DeckText"] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: name, withExtension: "mlmodelc"))
            let config = ChineseCLIP.configuration()
            let plan = try await MLComputePlan.load(contentsOf: url, configuration: config)
            guard case .program(let program) = plan.modelStructure else { return XCTFail("Expected ML Program") }
            var counts: [String: Int] = [:]
            for op in program.functions.values.flatMap({ $0.block.operations }) {
                guard let device = plan.deviceUsage(for: op)?.preferred else { continue }
                switch device {
                case .cpu: counts["CPU", default: 0] += 1
                case .gpu: counts["GPU", default: 0] += 1
                case .neuralEngine: counts["ANE", default: 0] += 1
                @unknown default: break
                }
            }
            print("Compute plan \(name) \(counts)")
            XCTAssertFalse(counts.isEmpty)
        }
    }
}
