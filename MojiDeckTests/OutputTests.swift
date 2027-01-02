import AppKit
import ImageIO
import XCTest
@testable import MojiDeck

@MainActor
final class OutputTests: XCTestCase {
    func testForceGIFPublishesAnimatedGIFDataAndStableFileURL() async throws {
        let f = try MediaFixture(self)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let service = PasteService(board: board)
        let type = NSPasteboard.PasteboardType(MediaKind.gif.type.identifier)
        let clipboard = f.folder.appendingPathComponent("clipboard", isDirectory: true)
        for kind in MediaKind.allCases {
            let file = try await f.imported(kind)
            let original = try Data(contentsOf: file.url)
            for mode in SendMode.allCases {
                for delivery in [GIFDelivery.fileOnly, .fileAndData] {
                    let payload = try await MediaPayload.prepare(file, mode: mode, forceGIF: true,
                        delivery: delivery, clipboardDirectory: clipboard)
                    XCTAssertTrue(payload.forcedGIF)
                    XCTAssertEqual(payload.outputKind, .gif)
                    XCTAssertEqual(service.send(payload, target: nil, restore: false), .copied)
                    XCTAssertEqual(board.pasteboardItems?.count, 1)
                    let item = try XCTUnwrap(board.pasteboardItems?.first)
                    let urlString = try XCTUnwrap(item.string(forType: .fileURL))
                    let url = try XCTUnwrap(URL(string: urlString))
                    XCTAssertTrue(url.isFileURL)
                    XCTAssertEqual(url.pathExtension, "gif")
                    XCTAssertTrue(url.path.hasPrefix(clipboard.path))
                    let fileData = try Data(contentsOf: url)
                    let fileSource = try XCTUnwrap(CGImageSourceCreateWithData(fileData as CFData, nil))
                    XCTAssertEqual(CGImageSourceGetType(fileSource) as String?, type.rawValue)
                    XCTAssertEqual(CGImageSourceGetCount(fileSource), 2)
                    XCTAssertNotNil(CGImageSourceCreateImageAtIndex(fileSource, 1, nil))
                    if delivery == .fileOnly {
                        XCTAssertEqual(item.types, [.fileURL])
                        XCTAssertNil(item.data(forType: type))
                    } else {
                        XCTAssertTrue(item.types.contains(.fileURL))
                        XCTAssertTrue(item.types.contains(type))
                        let data = try XCTUnwrap(item.data(forType: type))
                        XCTAssertEqual(data, fileData)
                        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
                        XCTAssertEqual(CGImageSourceGetType(source) as String?, type.rawValue)
                        XCTAssertEqual(CGImageSourceGetCount(source), 2)
                        XCTAssertNotNil(CGImageSourceCreateImageAtIndex(source, 1, nil))
                        if kind == .gif { XCTAssertEqual(data, original) }
                    }
                    XCTAssertFalse(item.types.contains(.png))
                    XCTAssertFalse(item.types.contains(.tiff))
                }
            }
            XCTAssertEqual(try Data(contentsOf: file.url), original)
        }
    }

    func testGIFDeliveryProfilesForSpecificApps() {
        for bundleID in ["com.tencent.xinWeChat", "com.tencent.WeWorkMac",
                         "com.apple.MobileSMS", "com.tinyspeck.slackmacgap",
                         "com.tencent.qq", "com.hnc.Discord",
                         "5ZSL2CJU2T.com.dingtalk.mac", nil] {
            XCTAssertEqual(GIFCompatibility.delivery(for: bundleID), .fileOnly, bundleID ?? "nil")
        }
        for bundleID in ["ru.keepcoder.Telegram", "org.telegram.desktop"] {
            XCTAssertEqual(GIFCompatibility.delivery(for: bundleID), .fileAndData, bundleID)
        }
    }

    func testGIFDeliveryAvoidsDynamicTIFFConversionForFileOnlyProfile() async throws {
        let f = try MediaFixture(self)
        let file = try await f.imported(.png)
        let clipboard = f.folder.appendingPathComponent("clipboard", isDirectory: true)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let service = PasteService(board: board)
        let fileOnly = try await MediaPayload.prepare(file, mode: .automatic, forceGIF: true,
            delivery: .fileOnly, clipboardDirectory: clipboard)
        XCTAssertEqual(service.send(fileOnly, target: nil, restore: false), .copied)
        XCTAssertEqual(board.availableType(from: [.tiff, .fileURL]), .fileURL)
        XCTAssertNil(board.data(forType: .tiff))
        let both = try await MediaPayload.prepare(file, mode: .automatic, forceGIF: true,
            delivery: .fileAndData, clipboardDirectory: clipboard)
        XCTAssertEqual(service.send(both, target: nil, restore: false), .copied)
        XCTAssertEqual(board.availableType(from: [.tiff, .fileURL]), .tiff)
        XCTAssertNotNil(board.data(forType: .tiff))
    }

    func testGIFExceptionsInvertDefaultForListedAppsOnly() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let chat = "test.app.chat"
        XCTAssertFalse(GIFPolicy.enabled(for: chat, defaults: defaults))
        defaults.set(try JSONEncoder().encode([chat: "Chat"]), forKey: GIFPolicy.appsKey)
        for force in [true, false] {
            defaults.set(force, forKey: GIFPolicy.defaultKey)
            XCTAssertEqual(GIFPolicy.enabled(for: chat, defaults: defaults), !force)
            XCTAssertEqual(GIFPolicy.enabled(for: "test.app.other", defaults: defaults), force)
            XCTAssertEqual(GIFPolicy.enabled(for: nil, defaults: defaults), force)
        }
    }

    func testCaretPlacementOnSecondaryDisplaysAndFallback() async {
        let screens = [CGRect(x: 0, y: 0, width: 1440, height: 900),
                       CGRect(x: -1440, y: 240, width: 1440, height: 900)]
        let caret = CGRect(x: -700, y: 700, width: 0, height: 20)
        XCTAssertEqual(CaretPosition.appKitRect(CGRect(x: -700, y: 180, width: 0, height: 20), screens: screens), caret)
        XCTAssertNil(CaretPosition.appKitRect(nil, screens: screens))
        XCTAssertNil(CaretPosition.appKitRect(.zero, screens: screens))
        XCTAssertNil(CaretPosition.appKitRect(caret, screens: screens))
        let invalid = await CaretPosition.lookup(pid: nil)
        XCTAssertNil(invalid)
        let size = CGSize(width: 440, height: 582)
        for y in [260, 700, 1100] {
            let rect = CGRect(x: -700, y: y, width: 1, height: 20)
            let origin = PickerPanel.origin(at: rect.origin, size: size, visible: screens[1], caret: rect)
            let frame = CGRect(origin: origin, size: size)
            XCTAssertTrue(screens[1].contains(frame))
            XCTAssertFalse(frame.intersects(rect))
        }
    }

    func testPickerPlacementPrioritizesCaretThenMouseWithEdgeFlipAndClamp() {
        let visible = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let size = CGSize(width: 440, height: 300)
        let caret = CGRect(x: 500, y: 400, width: 1, height: 20)
        let below = PickerPanel.origin(at: CGPoint(x: caret.midX, y: caret.midY),
                                       size: size, visible: visible, caret: caret)
        XCTAssertEqual(below.y, caret.minY - PickerPanel.caretGap - size.height, accuracy: 0.001)
        XCTAssertEqual(below.x, caret.midX - size.width / 2, accuracy: 0.001)

        // Near the bottom, the panel flips above the caret instead of leaving the screen.
        let lowCaret = CGRect(x: 500, y: 100, width: 1, height: 20)
        let above = PickerPanel.origin(at: CGPoint(x: lowCaret.midX, y: lowCaret.midY),
                                       size: size, visible: visible, caret: lowCaret)
        XCTAssertEqual(above.y, lowCaret.maxY + PickerPanel.caretGap, accuracy: 0.001)

        // Mouse fallback opens 10pt below-right of the pointer.
        let mouse = CGPoint(x: 100, y: 500)
        let nearMouse = PickerPanel.origin(at: mouse, size: size, visible: visible)
        XCTAssertEqual(nearMouse.x, mouse.x + PickerPanel.mouseOffset, accuracy: 0.001)
        XCTAssertEqual(nearMouse.y, mouse.y - PickerPanel.mouseOffset - size.height, accuracy: 0.001)

        // Mouse fallback flips above the pointer when the bottom would overflow.
        let lowMouse = CGPoint(x: 100, y: 100)
        let flipped = PickerPanel.origin(at: lowMouse, size: size, visible: visible)
        XCTAssertEqual(flipped.y, lowMouse.y + PickerPanel.mouseOffset, accuracy: 0.001)

        // Right edge keeps the 12pt margin by shifting left.
        let rightMouse = CGPoint(x: 990, y: 500)
        let clamped = PickerPanel.origin(at: rightMouse, size: size, visible: visible)
        XCTAssertEqual(clamped.x + size.width, visible.maxX - PickerPanel.screenMargin, accuracy: 0.001)

        // Invalid/zero/out-of-bounds AX rects are rejected before AppKit conversion.
        let primary = CGRect(x: 0, y: 0, width: 1000, height: 800)
        XCTAssertNil(CaretPosition.appKitRect(CGRect(x: 0, y: 0, width: 1, height: 20), screens: [primary]))
        XCTAssertNil(CaretPosition.appKitRect(CGRect(x: 5000, y: 20, width: 1, height: 20), screens: [primary]))
        XCTAssertNil(CaretPosition.appKitRect(CGRect(x: 500, y: 20, width: 1, height: 0), screens: [primary]))
    }

    func testPermanentDeletionCleansManagedCopyAndAllowsReimport() async throws {
        let f = try MediaFixture(self)
        let cache = ThumbnailCache(directory: f.folder.appendingPathComponent("cache"))
        let file = try await f.imported(.png)
        let input = f.folder.appendingPathComponent("demo.png")
        let original = try Data(contentsOf: input)
        let db = f.store
        let group = try await db.saveGroup(title: "Cat", icon: "cat")
        try await db.edit([file.id], .add(group))
        try await db.setCover(group: group, item: file.id)
        try await db.record(file.id, at: Date())
        try await db.edit([file.id], .tags(["cat"], remove: false))
        _ = try await cache.image(for: file)
        let cached = try await cache.diskBytes()
        XCTAssertGreaterThan(cached, 0)
        try await db.edit([file.id], .trash(true))
        try await db.permanentlyDelete([file.id], cache: cache)
        let after = try await cache.diskBytes()
        XCTAssertEqual(after, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.url.path))
        XCTAssertEqual(try Data(contentsOf: input), original)
        let index = try await db.libraryIndex()
        XCTAssertNil(index.groups.first?.cover)
        let trash = try await db.testSnapshot(scope: .trash)
        XCTAssertTrue(trash.entries.isEmpty)
        let result = try await db.importFile(input)
        XCTAssertEqual(result, .added)
    }

    func testPermanentDeletionRejectsLiveOrReplacedFiles() async throws {
        let f = try MediaFixture(self)
        let trash = try await f.imported(.png)
        let live = try await f.imported(.gif)
        try await f.store.edit([trash.id], .trash(true))
        do {
            try await f.store.permanentlyDelete([trash.id, live.id])
            XCTFail("Should reject mixed selection")
        } catch LibraryIssue.missing {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: live.url.path))
        var changed = try Data(contentsOf: trash.url)
        changed[0] ^= 1
        try changed.write(to: trash.url)
        do {
            try await f.store.permanentlyDelete([trash.id])
            XCTFail("Should reject replaced file")
        } catch LibraryIssue.changed {}
        XCTAssertEqual(try Data(contentsOf: trash.url), changed)
        let page = try await f.store.testSnapshot(scope: .trash)
        XCTAssertEqual(page.entries.map(\.id), [trash.id])
    }

    func testInterruptedDeletionRecoversFromCommittedDatabaseState() async throws {
        let f = try MediaFixture(self)
        let file = try await f.imported(.png)
        try await f.store.edit([file.id], .trash(true))
        let directory = file.url.deletingLastPathComponent().appendingPathComponent(".PendingDeletion")
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        try fm.moveItem(at: file.url, to: directory.appendingPathComponent(file.url.lastPathComponent))
        let orphan = directory.appendingPathComponent(UUID().uuidString + ".png")
        try Data([1]).write(to: orphan)
        let reopened = LibraryStore(url: f.database)
        _ = try await reopened.load()
        XCTAssertTrue(fm.fileExists(atPath: file.url.path))
        XCTAssertFalse(fm.fileExists(atPath: orphan.path))
    }
}
