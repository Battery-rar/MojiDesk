import AppKit
import CryptoKit
import UniformTypeIdentifiers
import XCTest
@testable import MojiDeck

@MainActor
final class ImportAndNoticeTests: XCTestCase {
    private func finish(_ imports: ImportSession) async throws {
        for _ in 0..<400 where imports.running { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(imports.running)
    }

    func testFinderFilesAndClipboardImagesUseSelectedRole() async throws {
        let f = try MediaFixture(self)
        let role = try await f.store.saveGroup(title: "测试角色", icon: "leaf")
        let gallery = GalleryModel(store: f.store, imports: ImportSession())
        gallery.open(.group(role))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); gallery.close() }
        let jpeg = try f.image("one.jpg", kind: .jpeg)
        let png = try f.image("two.png", kind: .png)
        let gif = try f.image("three.gif", kind: .gif, frames: 3)
        let files = [jpeg, png].map { $0 as NSURL }
        XCTAssertTrue(board.writeObjects(files))
        let generation = board.changeCount
        XCTAssertTrue(gallery.pasteImages(from: board))
        XCTAssertFalse(gallery.pasteImages(from: board))
        try await finish(gallery.imports)
        XCTAssertEqual(gallery.imports.report?.added, 2)
        XCTAssertEqual(board.changeCount, generation)

        board.clearContents()
        let item = NSPasteboardItem()
        item.setData(try Data(contentsOf: gif), forType: .init(UTType.gif.identifier))
        item.setData(try Data(contentsOf: png), forType: .png)
        XCTAssertTrue(board.writeObjects([item]))
        XCTAssertTrue(gallery.pasteImages(from: board))
        try await finish(gallery.imports)
        XCTAssertEqual(gallery.imports.report?.added, 1)
        XCTAssertEqual(gallery.imports.report?.duplicates, 0)
        let results = try await f.store.testSnapshot(scope: .group(role))
        XCTAssertEqual(results.entries.count, 3)
        XCTAssertTrue(results.entries.contains { $0.media?.frames == 3 })
        board.clearContents()
        board.setData(try Data(contentsOf: png), forType: .png)
        XCTAssertTrue(gallery.pasteImages(from: board))
        try await finish(gallery.imports)
        XCTAssertEqual(gallery.imports.report?.duplicates, 1)
        let progress = try await f.store.indexProgress()
        XCTAssertEqual(progress.total, 4)
    }

    func testPanelClipboardRespectsCurrentRoleAndSearch() async throws {
        let f = try MediaFixture(self)
        let role = try await f.store.saveGroup(title: "测试角色", icon: "leaf")
        let model = PickerModel(library: try await f.store.load(), store: f.store)
        model.updateGroups(try await f.store.libraryIndex().groups)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); model.suspend() }
        let url = try f.image("demo.png", kind: .png)
        board.setData(try Data(contentsOf: url), forType: .png)
        let panel = PickerPanel(model: model, persistent: true, importImages: { sources, destination in
            XCTAssertEqual(destination, role)
            return model.imports.start(sources: sources, store: f.store, groupID: destination) {}
        }, submit: { _, _ in }, openSettings: {})
        model.choose(.images(.trash))
        XCTAssertFalse(panel.pasteImages(from: board))
        model.choose(.images(.duplicates))
        XCTAssertFalse(panel.pasteImages(from: board))
        model.choose(.images(.group(role)))
        model.query = "搜索中"
        XCTAssertFalse(panel.pasteImages(from: board))
        model.query = ""
        XCTAssertTrue(panel.pasteImages(from: board))
        try await finish(model.imports)
        let snapshot = try await f.store.testSnapshot(scope: .group(role))
        XCTAssertEqual(snapshot.entries.count, 1)
    }

    func testTIFFScreenshotAndUnsupportedData() async throws {
        let f = try MediaFixture(self)
        let gallery = GalleryModel(store: f.store, imports: ImportSession())
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); gallery.close() }
        board.setString("Just text", forType: .string)
        XCTAssertFalse(gallery.pasteImages(from: board))
        XCTAssertNotNil(gallery.error)
        gallery.error = nil
        board.clearContents()
        board.setData(Data("broken".utf8), forType: .png)
        XCTAssertTrue(gallery.pasteImages(from: board))
        try await finish(gallery.imports)
        XCTAssertEqual(gallery.imports.report?.failures.count, 1)
        let png = try f.image("image.png", kind: .png)
        board.clearContents()
        board.setData(try XCTUnwrap(NSImage(contentsOf: png)?.tiffRepresentation), forType: .tiff)
        XCTAssertTrue(gallery.pasteImages(from: board))
        try await finish(gallery.imports)
        let snapshot = try await f.store.testSnapshot()
        XCTAssertEqual(snapshot.entries.first?.media?.kind, .png)
    }

    func testReadOnlyImportScopes() async throws {
        let f = try MediaFixture(self)
        let gallery = GalleryModel(store: f.store, imports: ImportSession())
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); gallery.close() }
        let file = try f.image("image.png", kind: .png)
        board.setData(try Data(contentsOf: file), forType: .png)
        for scope in [MediaScope.duplicates, .trash] {
            gallery.open(scope)
            XCTAssertFalse(gallery.canImport)
            XCTAssertFalse(gallery.allowsDrop)
            XCTAssertFalse(gallery.importURLs([file]))
            XCTAssertFalse(gallery.pasteImages(from: board))
            XCTAssertFalse(gallery.drop("mojideck.items:invalid", onGroup: "target", copy: false))
            XCTAssertNil(gallery.error)
        }
        gallery.open(.all)
        gallery.page = .about
        XCTAssertFalse(gallery.pasteImages(from: board))
        gallery.page = .settings
        XCTAssertFalse(gallery.importURLs([file]))
        gallery.page = .gallery
        XCTAssertTrue(gallery.canImport)
        let snapshot = try await f.store.testSnapshot()
        XCTAssertTrue(snapshot.entries.isEmpty)
    }

    func testKaomojiLinesRemainSearchableAfterRestart() async throws {
        let f = try MediaFixture(self)
        let result = try await f.store.importKaomoji("  (o´ω｀o) \r\n\n  ( ˘ ³˘)♥  \n(o´ω｀o)\n(≧▽≦)")
        XCTAssertEqual(result.added.count, 2)
        XCTAssertEqual(result.duplicates, 2)
        let again = try await f.store.importKaomoji("( ˘ ³˘)♥")
        XCTAssertEqual(again.duplicates, 1)
        let restarted = LibraryStore(url: f.database)
        let picker = PickerModel(library: try await restarted.load(), store: restarted)
        picker.activate(.kaomoji)
        XCTAssertEqual(picker.results.count, 26)
        picker.choose(.customKaomoji)
        XCTAssertEqual(picker.results.compactMap { $0.item?.text }, result.added.map(\.text))
        let first = try XCTUnwrap(picker.selection)
        try await restarted.record(first.id, at: Date())
        picker.query = "自定义"
        XCTAssertEqual(picker.results.count, 2)
        let loaded = try await restarted.load()
        XCTAssertEqual(loaded.usage[first.id]?.count, 1)
        picker.suspend()
    }

    func testInvalidDraftStaysEditableWithoutPartialInsert() async throws {
        let f = try MediaFixture(self)
        let gallery = GalleryModel(store: f.store, imports: ImportSession())
        gallery.page = .kaomoji
        let text = "(=ﾟωﾟ)ﾉ\n" + String(repeating: "a", count: 129)
        gallery.draft = text
        await gallery.saveDraft()
        XCTAssertEqual(gallery.draft, text)
        XCTAssertNotNil(gallery.draftMessage)
        let loaded = try await f.store.load()
        XCTAssertEqual(loaded.entries, Catalog.entries)
        XCTAssertThrowsError(try KaomojiImport.parse(" \r\n  "))
        XCTAssertThrowsError(try KaomojiImport.parse("a\u{0}b"))
    }

    func testCompleteOfflineNotices() throws {
        let bundle = Bundle.main
        XCTAssertTrue(Notice.version().contains(try XCTUnwrap(bundle.infoDictionary?["CFBundleVersion"] as? String)))
        for notice in Notice.allCases { XCTAssertGreaterThan(try notice.read().count, 300) }
        XCTAssertTrue(try Notice.project.read().contains("Battery-rar"))
        XCTAssertTrue(try Notice.upstream.read().contains("OFA-Sys Team"))
        XCTAssertTrue(try Notice.apache.read().contains("END OF TERMS AND CONDITIONS"))
        let model = try Notice.model.read()
        XCTAssertTrue(model.contains("待核实"))
        let vocab = try XCTUnwrap(bundle.url(forResource: "ChineseCLIPVocab", withExtension: "txt"))
        let hash = try SHA256.hash(data: Data(contentsOf: vocab)).map { String(format: "%02x", $0) }.joined()
        XCTAssertTrue(model.contains(hash))
        let models = bundle.urls(forResourcesWithExtension: "mlmodelc", subdirectory: nil) ?? []
        XCTAssertEqual(Set(models.map(\.lastPathComponent)), ["DeckImage.mlmodelc","DeckText.mlmodelc"])
        for url in models { XCTAssertTrue(model.contains(url.lastPathComponent)) }
        let document = "🎉MojiDeck · mojideck"
        XCTAssertEqual(AboutView.matches(in: document, query: "MOJIDECK").map(\.location), [2, 13])
        XCTAssertTrue(AboutView.matches(in: document, query: "").isEmpty)
    }
}
