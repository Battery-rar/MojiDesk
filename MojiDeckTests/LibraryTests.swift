import XCTest
@testable import MojiDeck

final class LibraryTests: XCTestCase {
    func testSeedAndReopenDatabase() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "library.sqlite")
        let first = LibraryStore(url: url)
        let original = try await first.load()
        XCTAssertEqual(original.entries, Catalog.entries)
        XCTAssertEqual(Set(original.entries.map(\.id)).count, 152)
        XCTAssertEqual(original.entries.filter { $0.deck == .kaomoji }.count, 24)
        let id = try XCTUnwrap(original.entries.last?.id)
        try await first.record(id, at: Date(timeIntervalSince1970: 500))
        try await first.record(id, at: Date(timeIntervalSince1970: 100))
        let reopened = try await LibraryStore(url: url).load()
        XCTAssertEqual(original.entries, reopened.entries)
        XCTAssertEqual(reopened.usage[id], Usage(count: 2, lastUsed: Date(timeIntervalSince1970: 500)))
    }

    func testForeignKeyRejectsMissingItem() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LibraryStore(url: folder.appending(path: "library.sqlite"))
        do {
            try await store.record("absent", at: Date())
            XCTFail("An orphan usage record must not be inserted")
        } catch {
            let state = try await store.load()
            XCTAssertTrue(state.usage.isEmpty)
        }
    }
}

@MainActor
final class PickerTests: XCTestCase {
    private func picker() -> PickerModel {
        PickerModel(library: LibrarySnapshot(entries: Catalog.entries, usage: [:]))
    }

    func testSearchAcrossDecksAndEmptyResults() {
        let model = picker()
        model.query = "猫猫无语"
        XCTAssertEqual(model.selection?.text, "😼")
        model.query = "CAT 喜欢"
        XCTAssertEqual(model.selection?.text, "😻")
        model.query = "shrug"
        XCTAssertEqual(model.selection?.text, "¯\\_(ツ)_/¯")
        XCTAssertEqual(model.columns, 3)
        model.query = "absent"
        model.move(.down)
        XCTAssertNil(model.selection)
        model.cycle(backward: false)
        XCTAssertEqual(model.tab, .kaomoji)
        XCTAssertEqual(model.query, "")
    }

    func testNavigationAndWraparound() {
        let model = picker()
        model.move(.left)
        model.move(.up)
        XCTAssertEqual(model.index, 0)
        model.move(.down)
        XCTAssertEqual(model.index, 8)
        model.move(.right)
        XCTAssertEqual(model.index, 9)
        model.cycle(backward: true)
        XCTAssertNil(model.selection)
        model.cycle(backward: true)
        XCTAssertEqual(model.tab, .images(.pinned))
        model.cycle(backward: true)
        XCTAssertEqual(model.tab, .images(.ungrouped))
        model.choose(.kaomoji)
        model.move(.down)
        XCTAssertEqual(model.index, 3)
        model.cycle(backward: false)
        XCTAssertEqual(model.tab, .images(.all))
    }

    func testInlineCategoriesAndKeyboard() {
        let model = picker()
        XCTAssertEqual(model.tabs.first, .images(.pinned))
        for root in [PickerTab.emoji, .kaomoji] {
            model.activate(root)
            XCTAssertEqual(model.expanded, root)
            let all = model.results.map(\.id)
            var seen: [String] = []
            for child in root.children {
                model.cycle(backward: false)
                XCTAssertEqual(model.tab, child)
                XCTAssertFalse(model.results.isEmpty)
                XCTAssertEqual(model.index, 0)
                seen += model.results.map(\.id)
            }
            XCTAssertEqual(all, seen)
            model.activate(root)
            XCTAssertNil(model.expanded)
            XCTAssertEqual(model.results.map(\.id), all)
        }
        model.activate(.emoji)
        model.activate(.emojiDeck(.hands))
        XCTAssertEqual(model.selection?.text, "👍")
        model.query = "shrug"
        XCTAssertEqual(model.selection?.deck, .kaomoji)
        model.query = ""
        XCTAssertEqual(model.selection?.text, "👍")
        model.cycle(backward: true)
        XCTAssertEqual(model.tab, .emojiDeck(.faces))
        model.activate(.images(.pinned))
        XCTAssertNil(model.expanded)
    }

    func testRecentAndSearchFrequency() throws {
        let model = picker()
        model.query = "开心庆祝"
        let first = try XCTUnwrap(model.selection)
        let second = try XCTUnwrap(model.results.last?.item)
        XCTAssertNotEqual(first, second)
        model.record(second, at: Date(timeIntervalSince1970: 1))
        model.record(second, at: Date(timeIntervalSince1970: 2))
        model.record(first, at: Date(timeIntervalSince1970: 3))
        model.choose(.recent)
        XCTAssertEqual(model.results.compactMap(\.item), [first, second])
        model.query = "开心庆祝"
        XCTAssertEqual(model.selection, second)
    }
}
