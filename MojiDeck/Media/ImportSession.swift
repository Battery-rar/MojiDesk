import Foundation
import Observation

struct ImportReport {
    var added = 0
    var duplicates = 0
    var repaired = 0
    var failures: [String] = []
    var cancelled = false

    var summary: String {
        var parts = ["新增 \(added)"]
        if duplicates > 0 { parts.append("重复副本 \(duplicates)") }
        if repaired > 0 { parts.append("修复 \(repaired)") }
        if !failures.isEmpty { parts.append("跳过 \(failures.count)") }
        if cancelled { parts.append("已取消") }
        return parts.joined(separator: " · ")
    }
}

@MainActor @Observable
final class ImportSession {
    private(set) var processed = 0
    private(set) var total = 0
    private(set) var report: ImportReport?
    var running: Bool { total > 0 }
    @ObservationIgnored private var job: Task<Void, Never>?

    @ObservationIgnored var onCommit: (() -> Void)?

    func cancel() { job?.cancel() }
    func clearReport() { report = nil }

    func reportPasteError(_ error: Error) {
        report = ImportReport(failures: [error.localizedDescription])
    }

    @discardableResult
    func start(_ urls: [URL], store: LibraryStore, groupID: String? = nil, completion: @escaping () -> Void) -> Bool {
        start(sources: urls.map(ImportSource.file), store: store, groupID: groupID, completion: completion)
    }

    @discardableResult
    func start(sources: [ImportSource], store: LibraryStore, groupID: String? = nil,
               completion: @escaping () -> Void) -> Bool {
        guard !running, !sources.isEmpty else { return false }
        report = nil
        total = sources.count
        processed = 0
        job = Task(priority: .utility) {
            var result = ImportReport()
            for source in sources {
                if Task.isCancelled { break }
                do {
                    switch try await source.save(in: store, groupID: groupID) {
                    case .added: result.added += 1
                    case .duplicate: result.duplicates += 1
                    case .repaired: result.repaired += 1
                    }
                    if processed % 16 == 0 { onCommit?() }
                } catch is CancellationError {
                    break
                } catch {
                    let reason = (error as? MediaError)?.errorDescription
                        ?? "无法读写文件，请检查权限、文件和磁盘空间"
                    result.failures.append("\(source.name) — \(reason)")
                }
                processed += 1
            }
            result.cancelled = processed < total
            report = result
            total = 0
            job = nil
            onCommit?()
            completion()
        }
        return true
    }
}
