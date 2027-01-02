import AppKit
import CryptoKit
import ImageIO
import SQLite3
import XCTest
@testable import MojiDeck

extension LibraryStore {
    func testSnapshot(query: String = "", recent: Bool = false, scope: MediaScope = .all) throws -> LibrarySnapshot {
        let ids = try mediaIndex(query: query, recent: recent, scope: scope).map(\.id)
        let items = try mediaDetails(ids: ids)
        return LibrarySnapshot(entries: ids.compactMap { items[$0] }, usage: [:])
    }
}

struct MediaFixture {
    let folder: URL
    let store: LibraryStore
    var database: URL { folder.appendingPathComponent("test.sqlite") }

    init(_ test: XCTestCase) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        test.addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        folder = directory
        store = LibraryStore(url: directory.appendingPathComponent("test.sqlite"))
    }

    func image(_ name: String, kind: MediaKind, width: Int = 320, height: Int = 180,
               frames: Int = 1, variant: Int = 0) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, kind.type.identifier as CFString,
                                                               frames, nil))
        let canvas = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for index in 0..<frames {
            let color = CGFloat((variant + index) % 255) / 255
            canvas.setFillColor(red: index == 0 ? color : 1, green: 0.45, blue: 0.85, alpha: 1)
            canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
            canvas.setFillColor(red: 1, green: 0.9, blue: 0.4, alpha: 1)
            canvas.fillEllipse(in: CGRect(x: 10 + (index % 2) * 90, y: 20, width: 108, height: 108))
            let image = try XCTUnwrap(canvas.makeImage())
            let opts = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.12]] as CFDictionary
            CGImageDestinationAddImage(dest, image, kind == .gif ? opts : nil)
        }
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    func imported(_ kind: MediaKind) async throws -> MediaFile {
        let input = try image("demo." + kind.rawValue, kind: kind, frames: kind == .gif ? 2 : 1)
        _ = try await store.importFile(input)
        let page = try await store.testSnapshot()
        return try XCTUnwrap(page.entries.first?.media)
    }
}

final class MediaTests: XCTestCase {
    func testAnimatedImportMemory() throws {
        let fixture = try MediaFixture(self)
        let gif = try fixture.image("motion.gif", kind: .gif, width: 512, height: 256, frames: 48)
        let staging = fixture.folder.appendingPathComponent("staging")
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTMemoryMetric()], options: options) {
            do {
                let prepared = try StagedMedia.prepare(gif, in: staging)
                XCTAssertEqual(prepared.frames, 48)
                try FileManager.default.removeItem(at: prepared.file)
            } catch { XCTFail(error.localizedDescription) }
        }
    }

    func testMigrationFromV1RetainsUsageAndStaysIdempotent() async throws {
        let f = try MediaFixture(self)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(f.database.path, &handle), SQLITE_OK)
        let sql = """
            CREATE TABLE groups(id TEXT PRIMARY KEY, title TEXT, icon TEXT, position INTEGER, builtin INTEGER);
            CREATE TABLE items(id TEXT PRIMARY KEY, kind TEXT, content TEXT, aliases TEXT, favorite INTEGER, pinned INTEGER);
            CREATE TABLE memberships(group_id TEXT, item_id TEXT, position INTEGER, PRIMARY KEY(group_id,item_id));
            CREATE TABLE usage(item_id TEXT PRIMARY KEY, use_count INTEGER, last_used REAL);
            INSERT INTO groups VALUES ('faces','笑脸','face.smiling',1,1);
            INSERT INTO items VALUES ('builtin:😀','emoji','😀','开心',1,0);
            INSERT INTO memberships VALUES ('faces','builtin:😀',0);
            INSERT INTO usage VALUES ('builtin:😀',13,23);
            PRAGMA user_version = 1;
            """
        XCTAssertEqual(sqlite3_exec(handle, sql, nil, nil, nil), SQLITE_OK)
        sqlite3_close(handle)
        let snapshot = try await f.store.load()
        XCTAssertEqual(snapshot.usage["builtin:😀"]?.count, 13)
        let migrated = try Database(url: f.database)
        var columns: [String] = []
        try migrated.run("PRAGMA table_info(items)") {
            columns.append(String(cString: sqlite3_column_text($0, 1)))
        }
        XCTAssertFalse(columns.contains("favorite"))
        var migratedPinned = 0
        try migrated.run("SELECT pinned FROM items WHERE id='builtin:😀'") {
            migratedPinned = Int(sqlite3_column_int($0, 0))
        }
        XCTAssertEqual(migratedPinned, 1)
        let image = try await f.imported(.png)
        let reopened = LibraryStore(url: f.database)
        let page = try await reopened.testSnapshot()
        XCTAssertEqual(page.entries.first?.media, image)
        let saved = try await reopened.load()
        XCTAssertEqual(saved.usage, snapshot.usage)
    }

    func testManagedOriginalDedupAndRepair() async throws {
        let f = try MediaFixture(self)
        let url = try f.image("猫猫.GIF", kind: .jpeg)
        let copy = f.folder.appendingPathComponent("other.jpg")
        try FileManager.default.copyItem(at: url, to: copy)
        let added = try await f.store.importFile(url)
        let duplicate = try await LibraryStore(url: f.database).importFile(copy)
        XCTAssertEqual(added, .added)
        XCTAssertEqual(duplicate, .duplicate)
        try FileManager.default.removeItem(at: url)
        let page = try await f.store.testSnapshot(query: "猫猫 jpeg")
        XCTAssertEqual(page.entries.count, 1)
        let file = try XCTUnwrap(page.entries.first?.media)
        XCTAssertEqual(file.kind, .jpeg)
        XCTAssertEqual(file.hash, SHA256.hash(data: try Data(contentsOf: copy)).map { String(format: "%02x", $0) }.joined())
        XCTAssertEqual(try Data(contentsOf: file.url), try Data(contentsOf: copy))
        try FileManager.default.removeItem(at: file.url)
        let repaired = try await f.store.importFile(copy)
        XCTAssertEqual(repaired, .repaired)
        try file.checkFile()
        try await f.store.record(file.id, at: Date())
        let recent = try await f.store.testSnapshot(recent: true)
        XCTAssertEqual(recent.entries.first?.id, file.id)
    }

    func testMemoryDiskCacheRebuildAndBudget() async throws {
        let f = try MediaFixture(self)
        let file = try await f.imported(.png)
        let folder = f.folder.appendingPathComponent("cache")
        let cache = ThumbnailCache(directory: folder)
        let first = try await cache.image(for: file)
        XCTAssertEqual(first.width, 160)
        XCTAssertEqual(first.height, 90)
        let hit = try await cache.image(for: file)
        XCTAssertTrue(hit === first)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let cached = try XCTUnwrap(files.first)
        let stamp = Date(timeIntervalSince1970: 100)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: cached.path)
        await cache.clearMemory()
        let disk = try await cache.image(for: file)
        XCTAssertEqual(disk.width, first.width)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: cached.path)[.modificationDate] as? Date, stamp)
        try Data([0, 1, 2]).write(to: cached)
        await cache.clearMemory()
        _ = try await cache.image(for: file)
        XCTAssertGreaterThan(try Data(contentsOf: cached).count, 3)
        let tight = ThumbnailCache(directory: f.folder.appendingPathComponent("tiny"), diskBudget: 1)
        _ = try await tight.image(for: file)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: f.folder.appendingPathComponent("tiny").path).isEmpty)
    }

    func testGIFFramesLoopAndRespectTiming() async throws {
        let f = try MediaFixture(self)
        let file = try await f.imported(.gif)
        XCTAssertTrue(file.animated)
        let decoder = GIFDecoder(file: file)
        let first = try await decoder.next()
        let next = try await decoder.next()
        let wrapped = try await decoder.next()
        XCTAssertEqual(first.delay, .milliseconds(120))
        XCTAssertNotEqual(try MediaReader.png(first.image), try MediaReader.png(next.image))
        XCTAssertEqual(try MediaReader.png(first.image), try MediaReader.png(wrapped.image))
    }

    func testInterruptedCopiesAreCleanedConservatively() async throws {
        let f = try MediaFixture(self)
        let directory = f.folder.appendingPathComponent("Media")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stale = directory.appendingPathComponent(UUID().uuidString + ".partial")
        let live = directory.appendingPathComponent(UUID().uuidString + ".partial")
        let other = directory.appendingPathComponent("other.partial")
        for file in [stale, live, other] {
            try Data([1]).write(to: file)
            if file != live {
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)],
                                                      ofItemAtPath: file.path)
            }
        }
        _ = try await f.imported(.png)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: live.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
    }

    func testLimitsTruncationAndCleanup() async throws {
        let f = try MediaFixture(self)
        let large = f.folder.appendingPathComponent("large.png")
        try Data([0]).write(to: large)
        let file = try FileHandle(forWritingTo: large)
        try file.truncate(atOffset: UInt64(MediaReader.byteLimit + 1))
        try file.close()
        let wide = try f.image("wide.png", kind: .png, width: 16_385, height: 2)
        let gif = try f.image("long.gif", kind: .gif, width: 8, height: 8, frames: 401)
        let broken = try f.image("bad.jpg", kind: .jpeg)
        let bytes = try Data(contentsOf: broken)
        try bytes.prefix(bytes.count / 2).write(to: broken)
        for input in [large, wide, gif, broken, f.folder] {
            do {
                _ = try await f.store.importFile(input)
                XCTFail("Unexpected import \(input.lastPathComponent)")
            } catch { XCTAssertTrue(error is MediaError) }
        }
        let empty = try await f.store.testSnapshot()
        XCTAssertTrue(empty.entries.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: f.folder.appendingPathComponent("Media").path).isEmpty)
    }

    func testContinuousIndexAndSearch() async throws {
        let f = try MediaFixture(self)
        for i in 0...120 {
            let url = try f.image("sample-\(i).png", kind: .png, width: 16, height: 12, variant: i)
            _ = try await f.store.importFile(url)
        }
        let all = try await f.store.mediaIndex()
        let filtered = try await f.store.testSnapshot(query: "SAMPLE-31")
        XCTAssertEqual(all.count, 121)
        XCTAssertEqual(Set(all.map(\.id)).count, 121)
        XCTAssertEqual(filtered.entries.first?.name, "sample-31.png")
    }
}

@MainActor
final class MediaInteractionTests: XCTestCase {
    func testMixedImportSkipsFailuresAndDuplicates() async throws {
        let f = try MediaFixture(self)
        let png = try f.image("a.png", kind: .png)
        let bad = f.folder.appendingPathComponent("bad.gif")
        try Data("bad".utf8).write(to: bad)
        let jpeg = try f.image("b.jpg", kind: .jpeg)
        let gif = try f.image("c.gif", kind: .gif, frames: 2)
        let session = ImportSession()
        await withCheckedContinuation { continuation in
            let started = session.start([bad, png, png, jpeg, gif], store: f.store) { continuation.resume() }
            XCTAssertTrue(started)
        }
        XCTAssertEqual(session.report?.added, 3)
        XCTAssertEqual(session.report?.duplicates, 1)
        XCTAssertEqual(session.report?.failures.count, 1)
        XCTAssertEqual(session.processed, 5)
        XCTAssertFalse(session.running)
        let page = try await f.store.testSnapshot()
        XCTAssertEqual(Set(page.entries.compactMap { $0.media?.kind }), [.gif, .png, .jpeg])
    }

    func testCancelBeforeFirstFileAndRetry() async throws {
        let f = try MediaFixture(self)
        let input = try f.image("photo.png", kind: .png)
        let session = ImportSession()
        await withCheckedContinuation { done in
            session.start([input], store: f.store) { done.resume() }
            XCTAssertFalse(session.start([input], store: f.store) {})
            session.cancel()
        }
        XCTAssertTrue(session.report?.cancelled == true)
        XCTAssertEqual(session.processed, 0)
        await withCheckedContinuation { done in
            session.start([input], store: f.store) { done.resume() }
        }
        XCTAssertEqual(session.report?.added, 1)
    }

    func testHoverAndPanelDismissStopPlayback() async throws {
        let f = try MediaFixture(self)
        let file = try await f.imported(.gif)
        let model = PickerModel(library: try await f.store.load(), store: f.store)
        model.choose(.images(.all))
        let panel = PickerPanel(model: model, persistent: true,
                                submit: { _, _ in }, openSettings: {})
        defer { panel.dismiss() }
        // Playback needs a mounted grid but should never capture the user's live keyboard input.
        panel.orderFrontRegardless()
        for _ in 0..<200 where model.selection == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.selection?.media, file)
        XCTAssertEqual(model.columns, 6)
        model.playback.play(file)
        try await Task.sleep(for: .milliseconds(280))
        XCTAssertNotNil(model.playback.frame)
        model.playback.stop(ifPlaying: "other")
        XCTAssertEqual(model.playback.activeID, file.id)
        panel.dismiss()
        XCTAssertNil(model.playback.frame)
        XCTAssertNil(model.playback.activeID)
    }

    func testPasteboardRepresentationsAndOverrides() async throws {
        let f = try MediaFixture(self)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let paste = PasteService(board: board)
        for kind in MediaKind.allCases {
            let file = try await f.imported(kind)
            let payload = try await MediaPayload.prepare(file, mode: .automatic)
            XCTAssertEqual(paste.send(payload, target: nil, restore: true), .copied)
            XCTAssertEqual(board.pasteboardItems?.count, 1)
            XCTAssertEqual(board.data(forType: .init(kind.type.identifier)), try Data(contentsOf: file.url))
            XCTAssertEqual(board.string(forType: .fileURL), file.url.absoluteString)
            XCTAssertNotNil(board.data(forType: .png))
            let still = try await MediaPayload.prepare(file, mode: .still)
            XCTAssertEqual(paste.send(still, target: nil, restore: false), .copied)
            XCTAssertEqual(board.pasteboardItems?.first?.types, [.png])
            let reference = try await MediaPayload.prepare(file, mode: .file)
            XCTAssertEqual(paste.send(reference, target: nil, restore: false), .copied)
            XCTAssertEqual(board.pasteboardItems?.first?.types, [.fileURL])
            try FileManager.default.removeItem(at: file.url)
            do {
                _ = try await MediaPayload.prepare(file, mode: .automatic)
                XCTFail("Must reject missing originals")
            } catch { XCTAssertNotNil(board.string(forType: .fileURL)) }
        }
    }
}
