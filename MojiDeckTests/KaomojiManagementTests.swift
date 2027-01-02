import AppKit
import XCTest
@testable import MojiDeck

@MainActor
final class KaomojiManagementTests: XCTestCase {
    private func waitForUpdate(_ model: GalleryModel) async throws {
        for _ in 0..<150 where model.kaomojiBusy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.kaomojiBusy)
        XCTAssertNil(model.error)
    }

    func testSelectionAcrossSectionsAndContextCopyOrder() async throws {
        let f = try MediaFixture(self)
        _ = try await f.store.importKaomoji("(*ˊᵕˋ*)ﾉ\n(๑•᎑•๑)")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let model = GalleryModel(store: f.store, imports: ImportSession(), kaomojiPasteboard: board)
        model.page = .kaomoji
        model.selected = ["image-selection"]
        await model.loadKaomoji()
        let items = model.kaomoji
        XCTAssertEqual(items.count, 26)
        model.selectKaomoji(items[3].id, flags: [])
        model.selectKaomoji(items[1].id, flags: [.command])
        XCTAssertEqual(model.kaomojiSelection, [items[1].id, items[3].id])
        XCTAssertEqual(model.kaomojiTargets(for: items[0].id), [items[0].id])
        model.copyKaomoji(model.kaomojiTargets(for: items[3].id))
        XCTAssertEqual(board.string(forType: .string), items[1].text + "\n" + items[3].text)
        XCTAssertEqual(model.kaomojiFeedback, "已复制 2 条")
        model.selectKaomoji(items[1].id, flags: [.command])
        XCTAssertEqual(model.kaomojiSelection, [items[3].id])
        model.selectKaomoji(items[4].id, flags: [])
        model.selectKaomoji(items[1].id, flags: [.shift])
        XCTAssertEqual(model.kaomojiSelection, Set(items[1...4].map(\.id)))
        model.selectAllKaomoji()
        XCTAssertEqual(model.kaomojiSelection.count, 26)
        model.clearKaomojiSelection()
        XCTAssertTrue(model.kaomojiSelection.isEmpty)
        XCTAssertNil(model.kaomojiAnchor)
        XCTAssertEqual(model.selected, ["image-selection"])
    }

    func testMixedDeletionPersistenceAndRestoringOnlyMissingDefaults() async throws {
        let f = try MediaFixture(self)
        let file = try await f.imported(.png)
        let custom = try await f.store.importKaomoji("(*ˊᵕˋ*)ﾉ\n(๑•᎑•๑)")
        let builtin = try XCTUnwrap(Catalog.entries.first { $0.deck == .kaomoji })
        let emoji = try XCTUnwrap(Catalog.entries.first { $0.deck != .kaomoji })
        try await f.store.record(builtin.id, at: Date())
        try await f.store.record(custom.added[0].id, at: Date())
        let picker = PickerModel(library: try await f.store.load())
        let model = GalleryModel(store: f.store, imports: ImportSession())
        model.page = .kaomoji
        model.onKaomojiChange = { picker.updateKaomoji($0) }
        await model.loadKaomoji()
        picker.choose(.recent)
        model.selectKaomoji(builtin.id, flags: [])
        model.selectKaomoji(custom.added[0].id, flags: .command)
        model.deleteKaomoji(model.kaomojiSelection)
        try await waitForUpdate(model)
        XCTAssertTrue(picker.results.isEmpty)
        XCTAssertTrue(model.kaomojiSelection.isEmpty)
        XCTAssertNil(model.kaomojiAnchor)
        XCTAssertTrue(model.hasMissingDefaultKaomoji)
        XCTAssertEqual(model.index.kaomojiCount, 24)
        picker.choose(.kaomoji)
        XCTAssertEqual(picker.results.count, 24)
        picker.query = builtin.text
        XCTAssertTrue(picker.results.isEmpty)
        let reopened = LibraryStore(url: f.database)
        let saved = try await reopened.load()
        XCTAssertFalse(saved.entries.contains(builtin))
        XCTAssertFalse(saved.entries.contains(custom.added[0]))
        XCTAssertTrue(saved.entries.contains(custom.added[1]))
        XCTAssertNil(saved.usage[builtin.id])
        let summary = try await reopened.libraryIndex()
        XCTAssertEqual(summary.kaomojiCount, 24)
        try await reopened.deleteKaomoji([emoji.id, file.id])
        let unchanged = try await reopened.load()
        let images = try await reopened.testSnapshot()
        XCTAssertTrue(unchanged.entries.contains(emoji))
        XCTAssertEqual(images.entries.first?.media?.id, file.id)
        model.restoreDefaultKaomoji()
        try await waitForUpdate(model)
        XCTAssertFalse(model.hasMissingDefaultKaomoji)
        XCTAssertEqual(model.kaomoji.count, 25)
        XCTAssertEqual(model.kaomoji.filter(\.isCustomKaomoji), [custom.added[1]])
        XCTAssertEqual(model.kaomoji.filter { !$0.isCustomKaomoji }, Catalog.entries.filter { $0.deck == .kaomoji })
        XCTAssertEqual(picker.results.first?.item?.id, builtin.id)
        let repeated = try await reopened.restoreDefaultKaomoji()
        XCTAssertEqual(repeated, 0)
        picker.choose(.customKaomoji)
        model.deleteKaomoji([custom.added[1].id])
        try await waitForUpdate(model)
        XCTAssertEqual(picker.tab, .kaomoji)
        XCTAssertFalse(picker.children(of: .kaomoji).contains(.customKaomoji))
        XCTAssertEqual(picker.results.count, 24)
    }

    func testEmptyLibraryAndReimportUseCanonicalBuiltinMetadata() async throws {
        let f = try MediaFixture(self)
        let defaults = Catalog.entries.filter { $0.deck == .kaomoji }
        try await f.store.deleteKaomoji(Set(defaults.map(\.id)))
        let empty = try await f.store.load()
        XCTAssertFalse(empty.entries.contains { $0.deck == .kaomoji })
        let added = try await f.store.importKaomoji(defaults[3].text)
        XCTAssertEqual(added.added, [defaults[3]])
        let count = try await f.store.restoreDefaultKaomoji()
        XCTAssertEqual(count, 23)
        let restored = try await f.store.load()
        XCTAssertEqual(restored.entries, Catalog.entries)
    }
}
