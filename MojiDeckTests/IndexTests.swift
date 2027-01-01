import Foundation
import XCTest
@testable import MojiDeck

extension IndexController {
    // Observe the worker without donating the foreground test task's priority to it.
    func waitUntilIdle() async {
        for _ in 0..<6000 {
            if idle { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        stop()
        XCTFail("Timed out waiting for indexing")
    }
}

private func axis(_ i: Int) -> [Float] {
    var values = [Float](repeating: 0, count: CLIPVector.dimension)
    values[i] = 1
    return values
}

private actor ProbeAnalysis: ImageAnalysis {
    var calls: [String] = []
    private var failVector: Bool
    init(failVector: Bool = false) { self.failVector = failVector }
    func recognize(_ file: MediaFile) throws -> String {
        calls.append("ocr")
        return "周 末\n快乐"
    }
    func vector(_ file: MediaFile) throws -> [Float] {
        calls.append("vector")
        if failVector {
            failVector = false
            throw MediaError.damaged
        }
        return axis(0)
    }
}

@MainActor
final class IndexTests: XCTestCase {
    func testCheckpointAndPauseSurviveRelaunch() async throws {
        let f = try MediaFixture(self)
        let file = try await f.imported(.gif)
        XCTAssertEqual(file.sampleFrames, [0, 1])
        let pending = try await f.store.nextIndexJob()
        let ocr = try XCTUnwrap(pending)
        XCTAssertTrue(ocr.isOCR)
        try await f.store.pauseIndex(true)
        try await f.store.finishIndex(ocr, .text(""))
        let restarted = LibraryStore(url: f.database)
        let probe = ProbeAnalysis()
        let controller = IndexController(store: restarted, analyzer: probe)
        controller.wake()
        await controller.waitUntilIdle()
        XCTAssertTrue(controller.progress.paused)
        XCTAssertEqual(controller.progress.pending, 1)
        XCTAssertEqual(controller.progress.recognized, 1)
        let pausedJob = try await restarted.nextIndexJob()
        XCTAssertNil(pausedJob)
        await controller.setPaused(false)
        controller.wake()
        await controller.waitUntilIdle()
        XCTAssertNil(controller.error)
        XCTAssertEqual(controller.progress.complete, 1)
        let calls = await probe.calls
        XCTAssertEqual(calls, ["vector"])
        let last = try await LibraryStore(url: f.database).nextIndexJob()
        XCTAssertNil(last)
    }

    func testFailuresAreIsolatedAndRetrySkipsFinishedStages() async throws {
        let f = try MediaFixture(self)
        _ = try await f.imported(.png)
        let probe = ProbeAnalysis(failVector: true)
        let controller = IndexController(store: f.store, analyzer: probe)
        controller.wake()
        await controller.waitUntilIdle()
        XCTAssertEqual(controller.progress.failed, 1)
        XCTAssertEqual(controller.progress.pending, 0)
        XCTAssertNotNil(controller.progress.example)
        let matches = try await f.store.mediaIndex(query: "周末快乐")
        XCTAssertEqual(matches.count, 1)
        await controller.retry()
        await controller.waitUntilIdle()
        let calls = await probe.calls
        XCTAssertEqual(calls, ["ocr", "vector", "vector"])
        XCTAssertEqual(controller.progress.complete, 1)
        XCTAssertEqual(controller.progress.failed, 0)
        XCTAssertNil(controller.progress.example)
        await controller.setPaused(true)
        await controller.rebuild()
        await controller.waitUntilIdle()
        XCTAssertEqual(controller.progress.pending, 1)
        XCTAssertEqual(controller.progress.embedded, 0)
        XCTAssertTrue(controller.progress.paused)
    }

    func testRebuildTrashAndRepairRejectStaleResults() async throws {
        let f = try MediaFixture(self)
        let file = try await f.imported(.png)
        let old = try await f.store.nextIndexJob()
        try await f.store.rebuildIndex()
        try await f.store.finishIndex(XCTUnwrap(old), .text("过期"))
        let job = try await f.store.nextIndexJob()
        let current = try XCTUnwrap(job)
        XCTAssertTrue(current.isOCR)
        XCTAssertNotEqual(current.token, old?.token)
        try await f.store.edit([file.id], .trash(true))
        try await f.store.finishIndex(current, .text("过期"))
        let state = try await f.store.indexProgress()
        XCTAssertEqual(state.total, 0)
        try await f.store.edit([file.id], .trash(false))
        let restored = try await f.store.nextIndexJob()
        XCTAssertTrue(restored?.isOCR == true)
        try FileManager.default.removeItem(at: file.url)
        let repair = try await f.store.importFile(f.folder.appendingPathComponent("demo.png"))
        XCTAssertEqual(repair, .repaired)
        try await f.store.finishIndex(current, .text("过期"))
        let after = try await f.store.indexProgress()
        XCTAssertEqual(after.recognized, 0)
        XCTAssertEqual(after.pending, 1)
    }

    func testHybridRankingUsageAndFilters() async throws {
        let f = try MediaFixture(self)
        let a = try await f.imported(.jpeg)
        let b = try await f.imported(.png)
        let c = try await f.imported(.gif)
        let d = f.store
        let group = try await d.saveGroup(title: "小鱼", icon: "🐟")
        try await d.edit([a.id], .add(group))
        try await d.edit([b.id], .tags(["小鱼"], remove: false))
        try await d.record(b.id, at: Date())
        while let job = try await d.nextIndexJob() {
            if job.isOCR {
                try await d.finishIndex(job, .text(job.file.id == c.id ? "来条小鱼" : ""))
            } else {
                try await d.finishIndex(job, .vector(axis(job.file.id == c.id ? 0 : 1)))
            }
        }
        let ranked = try await d.mediaIndex(query: "小鱼", queryVector: axis(0))
        XCTAssertEqual(ranked.map(\.id), [b.id, a.id, c.id])
        let semantic = try await d.mediaIndex(query: "无字画面", queryVector: axis(0))
        XCTAssertEqual(semantic.map(\.id), [c.id])
        let scoped = try await d.mediaIndex(query: "小鱼", scope: .group(group), queryVector: axis(0))
        XCTAssertEqual(scoped.map(\.id), [a.id])
        let none = try await d.mediaIndex(query: "无关词")
        XCTAssertTrue(none.isEmpty)
    }

    func testV3BackfillAndModelVersionChange() async throws {
        let f = try MediaFixture(self)
        let file = try await f.imported(.png)
        try await f.store.edit([file.id], .tags(["旧标签"], remove: false))
        do {
            let db = try Database(url: f.database)
            try db.run("DROP TRIGGER enqueue_media")
            try db.run("DROP TABLE local_index")
            try db.run("DROP TABLE index_state")
            try db.run("PRAGMA user_version=3")
        }
        let migrated = LibraryStore(url: f.database)
        let before = try await migrated.nextIndexJob()
        XCTAssertEqual(before?.file.id, file.id)
        try await migrated.finishIndex(XCTUnwrap(before), .text("旧识别"))
        try await migrated.pauseIndex(true)
        try Database(url: f.database).run("UPDATE index_state SET revision='old'")
        let fresh = LibraryStore(url: f.database)
        let progress = try await fresh.indexProgress()
        XCTAssertTrue(progress.paused)
        XCTAssertEqual(progress.recognized, 0)
        let kept = try await fresh.mediaIndex(query: "旧标签")
        XCTAssertEqual(kept.map(\.id), [file.id])
    }
}
