import XCTest
@testable import MojiDeck

@MainActor
final class TagRefactorTests: XCTestCase {
    func testTagStoreCRUDFilteringAndCounts() async throws {
        let f = try MediaFixture(self)
        let a = try await f.imported(.png)
        let b = try await f.imported(.gif)
        try await f.store.edit([a.id, b.id], .tags(["开心", "旅行"], remove: false))
        try await f.store.edit([a.id], .tags(["开心"], remove: true))
        var index = try await f.store.libraryIndex()
        XCTAssertEqual(index.tags.first { $0.name == "开心" }?.count, 1)
        XCTAssertEqual(index.tags.first { $0.name == "旅行" }?.count, 2)
        XCTAssertEqual(index.counts[.tag("开心")], 1)
        XCTAssertEqual(index.counts[.tag("旅行")], 2)
        let travel1 = try await f.store.testSnapshot(scope: .tag("旅行"))
        XCTAssertEqual(travel1.entries.count, 2)
        let happy = try await f.store.testSnapshot(scope: .tag("开心"))
        XCTAssertEqual(happy.entries.map(\.id), [b.id])

        try await f.store.setTagColor("旅行", color: .purple)
        index = try await f.store.libraryIndex()
        XCTAssertEqual(index.tags.first { $0.name == "旅行" }?.color, .purple)

        let renamed = try await f.store.renameTag("旅行", to: "出游")
        XCTAssertEqual(renamed, "出游")
        index = try await f.store.libraryIndex()
        XCTAssertFalse(index.tags.contains { $0.name == "旅行" })
        XCTAssertEqual(index.tags.first { $0.name == "出游" }?.count, 2)
        let travel2 = try await f.store.testSnapshot(scope: .tag("出游"))
        XCTAssertEqual(Set(travel2.entries.map(\.id)), [a.id, b.id])

        do {
            _ = try await f.store.renameTag("出游", to: "开心")
            XCTFail("Must reject duplicate tag name")
        } catch { XCTAssertTrue(error is LibraryIssue) }
        do {
            _ = try await f.store.renameTag("出游", to: String(repeating: "x", count: 33))
            XCTFail("Must reject long tag name")
        } catch { XCTAssertTrue(error is LibraryIssue) }

        try await f.store.deleteTag("开心")
        index = try await f.store.libraryIndex()
        XCTAssertFalse(index.tags.contains { $0.name == "开心" })
        XCTAssertEqual(index.tags.first { $0.name == "出游" }?.count, 2)
        let deletedTag = try await f.store.testSnapshot(scope: .tag("开心"))
        XCTAssertTrue(deletedTag.entries.isEmpty)
        let travel3 = try await f.store.testSnapshot(scope: .tag("出游"))
        XCTAssertEqual(travel3.entries.count, 2)

        do {
            try await f.store.deleteTag("不存在")
            XCTFail("Missing tag should throw")
        } catch { XCTAssertTrue(error is LibraryIssue) }
    }

    func testTagEditorDataAndApplyUpdate() async throws {
        let f = try MediaFixture(self)
        let a = try await f.imported(.png)
        let b = try await f.imported(.gif)
        try await f.store.edit([a.id, b.id], .tags(["开心"], remove: false))
        try await f.store.edit([a.id], .tags(["旅行"], remove: false))
        let ids: Set<String> = [a.id, b.id]
        let data = try await f.store.tagEditorData(ids: ids)
        XCTAssertEqual(data.selectedCounts["开心"], 2)
        XCTAssertEqual(data.selectedCounts["旅行"], 1)
        XCTAssertEqual(Set(data.tags.map(\.name)), ["开心", "旅行"])

        let editor = TagEditorModel(targetIDs: ids, data: data)
        let happy = try XCTUnwrap(editor.entries.first { $0.name == "开心" })
        let travel = try XCTUnwrap(editor.entries.first { $0.name == "旅行" })
        XCTAssertEqual(happy.state, .all)
        XCTAssertEqual(travel.state, .mixed)
        editor.toggle(happy)
        XCTAssertEqual(editor.entries.first { $0.name == "开心" }?.state, TagEditorModel.CheckState.none)
        editor.toggle(travel)
        XCTAssertEqual(editor.entries.first { $0.name == "旅行" }?.state, .all)
        editor.newColor = .red
        editor.search = "全新"
        XCTAssertTrue(editor.canCreate)
        editor.submit()
        XCTAssertTrue(editor.search.isEmpty)
        XCTAssertNotNil(editor.entries.first { $0.name == "全新" })
        XCTAssertEqual(editor.entries.first { $0.name == "全新" }?.color, .red)
        XCTAssertEqual(editor.entries.first { $0.name == "全新" }?.state, .all)

        let update = editor.makeUpdate()
        XCTAssertEqual(update.removals, ["开心"])
        XCTAssertTrue(update.additions.contains("旅行"))
        XCTAssertTrue(update.additions.contains("全新"))
        XCTAssertEqual(update.newTags.first?.name, "全新")
        XCTAssertEqual(update.newTags.first?.color, .red)
        try await f.store.applyTagEditor(ids: ids, update: update)

        let index = try await f.store.libraryIndex()
        XCTAssertEqual(index.counts[.tag("开心")], 0)
        XCTAssertEqual(index.counts[.tag("旅行")], 2)
        XCTAssertEqual(index.counts[.tag("全新")], 2)
        XCTAssertEqual(index.tags.first { $0.name == "全新" }?.color, .red)
        let tagged = try await f.store.testSnapshot(scope: .tag("全新"))
        XCTAssertEqual(Set(tagged.entries.map(\.id)), [a.id, b.id])
    }

    func testTagEditorSubmitToggleAndColorChangeForExistingTag() async throws {
        let f = try MediaFixture(self)
        let a = try await f.imported(.png)
        try await f.store.edit([a.id], .tags(["旧标签"], remove: false))
        let data = try await f.store.tagEditorData(ids: [a.id])
        let editor = TagEditorModel(targetIDs: [a.id], data: data)
        let entry = try XCTUnwrap(editor.entries.first)
        editor.search = "旧标签"
        editor.submit()
        XCTAssertTrue(editor.search.isEmpty)
        XCTAssertEqual(editor.entries.first?.state, TagEditorModel.CheckState.none)
        editor.setColor(.green, for: entry)
        let update = editor.makeUpdate()
        XCTAssertEqual(update.colorChanges["旧标签"], .green)
        XCTAssertEqual(update.removals, ["旧标签"])
        editor.search = String(repeating: "x", count: 33)
        XCTAssertFalse(editor.canCreate)
        XCTAssertTrue(editor.filtered.isEmpty)
    }
}
