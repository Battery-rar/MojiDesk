import Foundation
import Observation

@MainActor @Observable
final class IndexController {
    private let store: LibraryStore
    private let analyzer: any ImageAnalysis
    private(set) var progress = IndexProgress()
    private(set) var error: String?
    private(set) var busy = false
    private(set) var running = false
    @ObservationIgnored private var runner: Task<Void, Never>?
    @ObservationIgnored private var requested = false
    @ObservationIgnored var onUpdate: (() -> Void)?

    init(store: LibraryStore, analyzer: any ImageAnalysis = LocalAnalysis()) {
        self.store = store
        self.analyzer = analyzer
    }

    func wake() {
        requested = true
        guard runner == nil else { return }
        runner = Task(priority: .utility) {
            repeat {
                requested = false
                do {
                    error = nil
                    try await drain()
                } catch {
                    if !Task.isCancelled { self.error = "无法更新本地索引。请检查磁盘空间后重试。" }
                }
                await ChineseCLIP.image.unload()
            } while requested && !Task.isCancelled
            running = false
            runner = nil
        }
    }

    func stop() { runner?.cancel() }

    var idle: Bool { runner == nil }

    func setPaused(_ paused: Bool) async { await change { try await store.pauseIndex(paused) } }
    func retry() async { await change { try await store.retryIndex() } }
    func rebuild() async { await change { try await store.rebuildIndex() } }

    private func change(_ action: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await action()
            progress = try await store.indexProgress()
            wake()
        } catch { self.error = "无法保存索引设置。请检查磁盘空间后重试。" }
    }

    private func drain() async throws {
        progress = try await store.indexProgress()
        guard !progress.paused, progress.pending > 0 else { return }
        running = true
        var lastUpdate = ContinuousClock.now
        var changed = false
        while !Task.isCancelled, let job = try await store.nextIndexJob() {
            try Task.checkCancellation()
            let result: IndexResult
            do {
                if job.isOCR {
                    result = .text(try await analyzer.recognize(job.file))
                } else {
                    let vector = try await analyzer.vector(job.file)
                    result = .vector(try CLIPVector.normalized(vector))
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                result = .failure(error.localizedDescription)
            }
            try Task.checkCancellation()
            try await store.finishIndex(job, result)
            changed = true
            if lastUpdate.duration(to: .now) >= .milliseconds(500) {
                progress = try await store.indexProgress()
                lastUpdate = .now
            }
        }
        progress = try await store.indexProgress()
        if changed { onUpdate?() }
    }
}
