import AppKit
import ServiceManagement
import XCTest
@testable import MojiDeck

final class OrganizationTests: XCTestCase {
    func testGroupsCoversOrderMembershipAndDeletion() async throws {
        let f = try MediaFixture(self)
        let db = f.store
        let one = try await db.saveGroup(title: "猫猫", icon: "cat.fill")
        let two = try await db.saveGroup(title: "抱抱", icon: "🫂")
        let source = try f.image("猫.gif", kind: .gif, frames: 2)
        _ = try await db.importFile(source, groupID: one)
        let page = try await db.testSnapshot(scope: .group(one))
        let item = try XCTUnwrap(page.entries.first)
        try await db.setCover(group: one, item: item.id)
        try await db.saveGroup(id: one, title: "大猫", icon: "🐱")
        try await db.reorderGroups([two, one])
        let reopened = LibraryStore(url: f.database)
        let summary = try await reopened.libraryIndex()
        XCTAssertEqual(summary.groups.map(\.title), ["抱抱", "大猫"])
        XCTAssertEqual(summary.groups.last?.cover, item.media)
        XCTAssertEqual(summary.groups.last?.icon, "🐱")
        let matches = try await db.testSnapshot(query: "大猫")
        XCTAssertEqual(matches.entries.map(\.id), [item.id])
        try await db.edit([item.id], .add(two, movingFrom: one))
        let diff = try await db.libraryIndex()
        XCTAssertEqual(diff.groups.map(\.count), [1, 0])
        XCTAssertNil(diff.groups.last?.cover)
        try await db.deleteGroup(two)
        let remaining = try await db.testSnapshot(scope: .ungrouped)
        XCTAssertEqual(remaining.entries.first?.id, item.id)
        try XCTUnwrap(item.media).checkFile()
        do {
            try await db.deleteGroup("media")
            XCTFail("System groups must be protected")
        } catch { XCTAssertTrue(error is LibraryIssue) }
    }

    func testTagsPinsFavoriteTrashAndRollback() async throws {
        let f = try MediaFixture(self)
        let db = f.store
        let a = try await f.imported(.gif)
        let b = try await f.imported(.png)
        let ids: Set = [a.id, b.id]
        try await db.edit(ids, .tags(["Celebration", "开心", "开心"], remove: false))
        try await db.edit(ids, .favorite(true))
        try await db.edit([a.id], .pin(true))
        let found = try await db.testSnapshot(query: "开心 celebration", scope: .favorites)
        XCTAssertEqual(found.entries.map(\.id), [a.id, b.id])
        XCTAssertTrue(found.entries[0].pinned)
        XCTAssertEqual(found.entries[0].tags.count, 2)
        do {
            try await db.edit(ids, .tags(["rollback", String(repeating: "x", count: 33)], remove: false))
            XCTFail("Must reject invalid tag")
        } catch { XCTAssertTrue(error is LibraryIssue) }
        let after = try await db.testSnapshot(query: "rollback")
        XCTAssertTrue(after.entries.isEmpty)
        try await db.edit(ids, .tags(["开心"], remove: true))
        try await db.edit(ids, .trash(true))
        let empty = try await db.testSnapshot()
        XCTAssertTrue(empty.entries.isEmpty)
        let hidden = try await db.libraryIndex()
        XCTAssertEqual(hidden.counts[.trash], 2)
        try await db.edit([a.id], .trash(false))
        let pinned = try await db.testSnapshot(scope: .pinned)
        XCTAssertEqual(pinned.entries.first?.tags, ["Celebration"])
        XCTAssertTrue(pinned.entries.first?.favorite == true)
    }

    func testReorderItemsPersists() async throws {
        let f = try MediaFixture(self)
        let db = f.store
        for kind in MediaKind.allCases { _ = try await f.imported(kind) }
        let page = try await db.testSnapshot()
        let ids = page.entries.map(\.id)
        XCTAssertEqual(ids.count, 3)
        try await db.reorderItems([ids[0]], onto: ids[2], in: nil)
        let result = try await LibraryStore(url: f.database).testSnapshot()
        XCTAssertEqual(result.entries.map(\.id), [ids[1], ids[2], ids[0]])
    }

    func testDuplicateReviewChecksActualBytesAgain() async throws {
        let f = try MediaFixture(self)
        let file = try await f.imported(.jpeg)
        let extra = file.url.deletingLastPathComponent().appendingPathComponent("extra.jpg")
        try FileManager.default.copyItem(at: file.url, to: extra)
        let copies = try await f.store.scanCopies()
        XCTAssertEqual(copies.count, 1)
        let copy = try XCTUnwrap(copies.first)
        try await f.store.validateCopy(copy)
        try Data("changed".utf8).write(to: extra)
        do {
            try await f.store.validateCopy(copy)
            XCTFail("Changed copy must be protected")
        } catch { XCTAssertTrue(error is LibraryIssue) }
        try file.checkFile()
    }
}

@MainActor
final class PreferenceTests: XCTestCase {
    final class FakeLogin: LoginItem {
        var status: SMAppService.Status = .notRegistered
        var fail = false
        func setEnabled(_ enabled: Bool) async throws {
            if fail { throw LibraryIssue.changed }
            status = enabled ? .requiresApproval : .notRegistered
        }
    }

    func testLoginApprovalAndFailureReflectSystem() async {
        let service = FakeLogin()
        let model = SettingsModel(login: service)
        XCTAssertFalse(model.requested)
        await model.setLogin(true)
        XCTAssertTrue(model.requested)
        XCTAssertEqual(model.status, .requiresApproval)
        service.status = .enabled
        service.fail = true
        await model.setLogin(false)
        XCTAssertEqual(model.status, .enabled)
        XCTAssertNotNil(model.error)
        service.fail = false
        await model.setLogin(false)
        XCTAssertFalse(model.requested)
    }

    func testOnlyManagedThumbnailsAreCleared() async throws {
        let f = try MediaFixture(self)
        let file = try await f.imported(.png)
        let directory = f.folder.appendingPathComponent("cache")
        let cache = ThumbnailCache(directory: directory)
        let image = try await cache.image(for: file)
        let other = directory.appendingPathComponent("keep.png")
        try Data("outside".utf8).write(to: other)
        let model = SettingsModel(login: FakeLogin(), cache: cache)
        await model.refresh()
        XCTAssertGreaterThan(model.cacheSize ?? 0, 0)
        await model.clearCache()
        XCTAssertEqual(model.cacheSize, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
        try file.checkFile()
        let new = try await cache.image(for: file)
        XCTAssertFalse(new === image)
    }

    func testGroupReorderUsesInsertionSlot() async throws {
        let f = try MediaFixture(self)
        let a = try await f.store.saveGroup(title: "A", icon: "folder.fill")
        let b = try await f.store.saveGroup(title: "B", icon: "folder.fill")
        let c = try await f.store.saveGroup(title: "C", icon: "folder.fill")
        let model = GalleryModel(store: f.store, imports: ImportSession())
        model.reload()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.index.groups.map(\.id), [a, b, c])
        // Drop A in the top half of C: A lands immediately above C.
        XCTAssertTrue(model.drop("mojideck.group:" + a, onGroup: c, above: true, copy: false))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.index.groups.map(\.id), [b, a, c])
        // Drop B in the bottom half of C: B lands immediately below C.
        XCTAssertTrue(model.drop("mojideck.group:" + b, onGroup: c, above: false, copy: false))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.index.groups.map(\.id), [a, c, b])
        model.close()
    }

    func testGalleryDragSelectionAndPickerSync() async throws {
        let f = try MediaFixture(self)
        let a = try await f.imported(.png)
        let b = try await f.imported(.gif)
        let first = try await f.store.saveGroup(title: "First", icon: "folder.fill")
        let second = try await f.store.saveGroup(title: "Second", icon: "folder.fill")
        let model = GalleryModel(store: f.store, imports: ImportSession())
        model.reload()
        try await Task.sleep(for: .milliseconds(100))
        model.select(a.id, flags: [])
        model.select(b.id, flags: .command)
        XCTAssertEqual(model.selected.count, 2)
        XCTAssertTrue(model.drop(model.payload(for: a.id), onGroup: first, copy: false))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.index.counts[.group(first)], 2)
        XCTAssertTrue(model.drop("mojideck.group:" + first, onGroup: second, copy: false))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.index.groups.first?.id, second)
        let picker = PickerModel(library: try await f.store.load(), store: f.store)
        picker.updateGroups(model.index.groups)
        picker.choose(.images(.group(first)))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(Set(picker.results.map(\.id)), [a.id, b.id])
        picker.suspend()
        model.close()
    }
}
