import XCTest
@testable import MojiDeck

@MainActor
final class DuplicateRefactorTests: XCTestCase {
    private func waitUntil(_ predicate: @escaping @MainActor () -> Bool) async throws {
        for _ in 0..<400 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for condition")
    }

    func testDuplicateImportCreatesIndependentSharedRecordsAndTrashIsolation() async throws {
        let f = try MediaFixture(self)
        let groupA = try await f.store.saveGroup(title: "角色 A", icon: "folder")
        let groupB = try await f.store.saveGroup(title: "角色 B", icon: "folder")
        let source = try f.image("cat.png", kind: .png, width: 80, height: 80, variant: 10)
        let copy = f.folder.appendingPathComponent("cat-copy.png")
        try FileManager.default.copyItem(at: source, to: copy)

        let firstResult = try await f.store.importFile(source, groupID: groupA)
        XCTAssertEqual(firstResult, .added)
        let pageA = try await f.store.testSnapshot(scope: .group(groupA))
        let a = try XCTUnwrap(pageA.entries.first)
        try await f.store.edit([a.id], .favorite(true))
        try await f.store.edit([a.id], .tags(["旅行"], remove: false))

        let duplicateResult = try await f.store.importFile(copy, groupID: groupB)
        XCTAssertEqual(duplicateResult, .duplicate)
        let all = try await f.store.testSnapshot(scope: .all)
        XCTAssertEqual(all.entries.count, 2)
        let b = try XCTUnwrap(all.entries.first(where: { $0.id != a.id }))
        XCTAssertNotEqual(a.id, b.id)
        XCTAssertEqual(a.media?.url, b.media?.url, "Duplicate records share one physical file")
        XCTAssertEqual(a.media?.hash, b.media?.hash)

        let groups = try await f.store.duplicateGroups()
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(Set(groups[0].records.map(\.id)), [a.id, b.id])
        XCTAssertEqual(groups[0].keep.id, a.id)
        XCTAssertEqual(groups[0].duplicates.map(\.id), [b.id])
        var index = try await f.store.libraryIndex()
        XCTAssertEqual(index.counts[.duplicates], 1)
        XCTAssertEqual(index.counts[.all], 2)
        XCTAssertEqual(index.counts[.group(groupA)], 1)
        XCTAssertEqual(index.counts[.group(groupB)], 1)

        // Trashing the duplicate changes only that record ID.
        try await f.store.edit([b.id], .trash(true))
        index = try await f.store.libraryIndex()
        XCTAssertEqual(index.counts[.trash], 1)
        XCTAssertEqual(index.counts[.all], 1)
        XCTAssertEqual(index.counts[.duplicates], 0)
        XCTAssertEqual(index.counts[.group(groupA)], 1)
        XCTAssertEqual(index.counts[.group(groupB)], 0)
        let active = try await f.store.testSnapshot(scope: .all)
        XCTAssertEqual(active.entries.map(\.id), [a.id])
        try XCTUnwrap(a.media).checkFile()

        // Restoring brings it back to its original group and back into the duplicate group.
        try await f.store.edit([b.id], .trash(false))
        let restored = try await f.store.libraryIndex()
        XCTAssertEqual(restored.counts[.group(groupB)], 1)
        XCTAssertEqual(restored.counts[.duplicates], 1)
        let restoredGroups = try await f.store.duplicateGroups()
        XCTAssertEqual(Set(restoredGroups.first?.records.map(\.id) ?? []), [a.id, b.id])
    }

    func testMergeDuplicatesMergesMetadataAndTrashesOnlyCopies() async throws {
        let f = try MediaFixture(self)
        let group1 = try await f.store.saveGroup(title: "组一", icon: "folder")
        let group2 = try await f.store.saveGroup(title: "组二", icon: "folder")
        let group3 = try await f.store.saveGroup(title: "组三", icon: "folder")
        let source = try f.image("one.png", kind: .png, width: 64, height: 64, variant: 20)
        let copy1 = f.folder.appendingPathComponent("two.png")
        let copy2 = f.folder.appendingPathComponent("three.png")
        try FileManager.default.copyItem(at: source, to: copy1)
        try FileManager.default.copyItem(at: source, to: copy2)

        _ = try await f.store.importFile(source, groupID: group1)
        let all = try await f.store.testSnapshot(scope: .all)
        let a = try XCTUnwrap(all.entries.first { $0.name == "one.png" })
        _ = try await f.store.importFile(copy1, groupID: group2)
        _ = try await f.store.importFile(copy2, groupID: group3)
        let all3 = try await f.store.testSnapshot(scope: .all)
        let b = try XCTUnwrap(all3.entries.first { $0.name == "two.png" })
        let c = try XCTUnwrap(all3.entries.first { $0.name == "three.png" })
        try await f.store.edit([a.id], .tags(["标签A"], remove: false))
        try await f.store.edit([b.id], .favorite(true))
        try await f.store.edit([b.id], .pin(true))
        try await f.store.edit([b.id], .tags(["标签B"], remove: false))
        try await f.store.edit([c.id], .tags(["标签C"], remove: false))
        try await f.store.setCover(group: group2, item: b.id)

        let groups = try await f.store.duplicateGroups()
        let group = try XCTUnwrap(groups.first)
        XCTAssertEqual(group.records.count, 3)
        XCTAssertEqual(group.keep.id, a.id)

        try await f.store.mergeDuplicates([DuplicateMergePlan(keepID: a.id, duplicateIDs: [b.id, c.id])])

        let index = try await f.store.libraryIndex()
        XCTAssertEqual(index.counts[.all], 1)
        XCTAssertEqual(index.counts[.duplicates], 0)
        XCTAssertEqual(index.counts[.trash], 2)
        XCTAssertEqual(index.counts[.group(group1)], 1)
        XCTAssertEqual(index.counts[.group(group2)], 1)
        XCTAssertEqual(index.counts[.group(group3)], 1)
        XCTAssertEqual(index.counts[.tag("标签A")], 1)
        XCTAssertEqual(index.counts[.tag("标签B")], 1)
        XCTAssertEqual(index.counts[.tag("标签C")], 1)
        let active = try await f.store.testSnapshot(scope: .all)
        let keep = try XCTUnwrap(active.entries.first)
        XCTAssertEqual(keep.id, a.id)
        XCTAssertTrue(keep.favorite)
        XCTAssertTrue(keep.pinned)
        XCTAssertEqual(Set(keep.tags), ["标签A", "标签B", "标签C"])
        let tagged = try await f.store.testSnapshot(scope: .tag("标签B"))
        XCTAssertEqual(tagged.entries.map(\.id), [a.id])
        XCTAssertEqual(index.groups.first { $0.id == group2 }?.cover?.id, a.id)
        let trashed = try await f.store.testSnapshot(scope: .trash)
        XCTAssertEqual(Set(trashed.entries.map(\.id)), [b.id, c.id])

        let file = try XCTUnwrap(keep.media)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.url.path))
        // Deleting one trashed copy must not unlink the shared file while the keep still uses it.
        try await f.store.permanentlyDelete([b.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.url.path))
        let keptDetails = try await f.store.mediaDetails(ids: [a.id])
        XCTAssertNotNil(keptDetails[a.id])
        // Another trashed copy shares the file; deleting it still keeps the file for the keep.
        try await f.store.permanentlyDelete([c.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.url.path))
        try file.checkFile()
    }

    func testPermanentDeletionRemovesSharedFileOnlyAfterLastReference() async throws {
        let f = try MediaFixture(self)
        let source = try f.image("shared.png", kind: .png, width: 60, height: 60, variant: 30)
        let copy = f.folder.appendingPathComponent("shared-copy.png")
        try FileManager.default.copyItem(at: source, to: copy)
        _ = try await f.store.importFile(source)
        _ = try await f.store.importFile(copy)
        let all = try await f.store.testSnapshot(scope: .all)
        XCTAssertEqual(all.entries.count, 2)
        let a = try XCTUnwrap(all.entries.first)
        let b = try XCTUnwrap(all.entries.last)
        let url = try XCTUnwrap(a.media).url
        XCTAssertEqual(url, b.media?.url)
        try await f.store.edit([a.id, b.id], .trash(true))
        try await f.store.permanentlyDelete([a.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "File still referenced by the other record")
        let remaining = try await f.store.testSnapshot(scope: .trash)
        XCTAssertEqual(remaining.entries.map(\.id), [b.id])
        try await f.store.permanentlyDelete([b.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let emptyTrash = try await f.store.testSnapshot(scope: .trash)
        XCTAssertTrue(emptyTrash.entries.isEmpty)
        let emptyAll = try await f.store.testSnapshot(scope: .all)
        XCTAssertTrue(emptyAll.entries.isEmpty)
    }

    func testGalleryModelPreventsEmptyingDuplicateGroupsAndMergesWithKeepOverride() async throws {
        let f = try MediaFixture(self)
        let sourceA = try f.image("a.png", kind: .png, width: 64, height: 64, variant: 1)
        let copyA = f.folder.appendingPathComponent("a-copy.png")
        try FileManager.default.copyItem(at: sourceA, to: copyA)
        let sourceB = try f.image("b.jpg", kind: .jpeg, width: 90, height: 90, variant: 40)
        let copyB = f.folder.appendingPathComponent("b-copy.jpg")
        try FileManager.default.copyItem(at: sourceB, to: copyB)
        for url in [sourceA, copyA, sourceB, copyB] {
            _ = try await f.store.importFile(url)
        }
        let model = GalleryModel(store: f.store, imports: ImportSession())
        model.open(.duplicates)
        try await waitUntil { model.duplicateGroups.count == 2 && model.items.count == 4 && !model.loading }

        // Selecting every record across both groups and deleting must keep one per group.
        model.selected = Set(model.items.map(\.id))
        model.requestTrash()
        let warning = try XCTUnwrap(model.duplicateTrashWarning)
        XCTAssertEqual(warning.keptCount, 2)
        XCTAssertEqual(warning.ids.count, 2)
        model.confirmDuplicateTrash()
        try await waitUntil { model.duplicateGroups.isEmpty && !model.loading }
        let remaining = try await f.store.testSnapshot(scope: .all)
        XCTAssertEqual(remaining.entries.count, 2)
        model.close()

        // Merge with an explicit keep override should merge metadata into the chosen record.
        let f2 = try MediaFixture(self)
        let keepCandidate = try f2.image("first.png", kind: .png, width: 50, height: 50, variant: 5)
        let copy = f2.folder.appendingPathComponent("second.png")
        try FileManager.default.copyItem(at: keepCandidate, to: copy)
        _ = try await f2.store.importFile(keepCandidate)
        let firstPage = try await f2.store.testSnapshot(scope: .all)
        let first = try XCTUnwrap(firstPage.entries.first)
        _ = try await f2.store.importFile(copy)
        let all2 = try await f2.store.testSnapshot(scope: .all)
        let second = try XCTUnwrap(all2.entries.first { $0.id != first.id })
        try await f2.store.edit([first.id], .tags(["合并标签"], remove: false))
        try await f2.store.edit([first.id], .favorite(true))
        let model2 = GalleryModel(store: f2.store, imports: ImportSession())
        model2.open(.duplicates)
        try await waitUntil { model2.duplicateGroups.count == 1 && model2.items.count == 2 && !model2.loading }
        let group = try XCTUnwrap(model2.duplicateGroups.first)
        model2.setDuplicateKeep(second.id, for: group)
        XCTAssertEqual(model2.duplicateKeepID(for: group), second.id)
        model2.mergeAllDuplicates()
        try await waitUntil { model2.duplicateGroups.isEmpty && !model2.loading }
        let mergedPage = try await f2.store.testSnapshot(scope: .all)
        let merged = try XCTUnwrap(mergedPage.entries.first)
        XCTAssertEqual(merged.id, second.id)
        XCTAssertEqual(merged.tags, ["合并标签"])
        XCTAssertTrue(merged.favorite)
        let trash2 = try await f2.store.testSnapshot(scope: .trash)
        XCTAssertEqual(trash2.entries.map(\.id), [first.id])
        model2.close()
    }

    func testLegacyDuplicateLogMigratesIntoIndependentRecords() async throws {
        let f = try MediaFixture(self)
        let file = try await f.imported(.png)
        do {
            let db = try Database(url: f.database)
            try db.run("INSERT INTO duplicates(item_id, filename, hits) VALUES (?, ?, 2)", [file.id, "legacy.png"])
            try db.run("PRAGMA user_version=5")
        }
        let reopened = LibraryStore(url: f.database)
        let snapshot = try await reopened.testSnapshot(scope: .all)
        XCTAssertEqual(snapshot.entries.count, 3)
        let groups = try await reopened.duplicateGroups()
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.records.count, 3)
        XCTAssertEqual(groups.first?.keep.id, file.id)
        XCTAssertEqual(Set(snapshot.entries.compactMap { $0.media?.url.path }).count, 1)
        let raw = try Database(url: f.database)
        let leftovers = try raw.strings("SELECT item_id FROM duplicates")
        XCTAssertTrue(leftovers.isEmpty)
    }
}
