import AppKit
import ApplicationServices
import Carbon.HIToolbox
import UniformTypeIdentifiers

@MainActor
final class PasteService {
    enum Outcome: Equatable { case posted, copied, failed }

    private let board: NSPasteboard
    private var pending: (generation: Int, items: [NSPasteboardItem])?
    private var restoreTask: Task<Void, Never>?

    init(board: NSPasteboard = .general) { self.board = board }

    static var authorized: Bool { AXIsProcessTrusted() && CGPreflightPostEventAccess() }

    static func openPermissions() {
        if !AXIsProcessTrusted() {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func targetIsCurrent(_ pid: pid_t?, frontmost: pid_t?) -> Bool {
        guard let pid, pid > 0, pid != getpid() else { return false }
        return pid == frontmost
    }

    // Called after orderOut. A successful post cannot confirm that the target accepted the text.
    func send(_ text: String, target: NSRunningApplication?, restore: Bool) -> Outcome {
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string) else { return .failed }
        return send(item, target: target, restore: restore)
    }

    func send(_ payload: MediaPayload, target: NSRunningApplication?, restore: Bool) -> Outcome {
        if payload.forcedGIF, let gif = payload.original, let url = payload.gifFileURL {
            return sendGIF(gif, fileURL: url, delivery: payload.delivery, target: target, restore: restore)
        }
        let item = NSPasteboardItem()
        if let original = payload.original {
            item.setData(original, forType: .init(payload.outputKind.type.identifier))
        }
        if payload.includeFile { item.setString(payload.file.url.absoluteString, forType: .fileURL) }
        if let png = payload.png { item.setData(png, forType: .png) }
        guard !item.types.isEmpty else { return .failed }
        return send(item, target: target, restore: restore)
    }

    private func sendGIF(_ data: Data, fileURL: URL, delivery: GIFDelivery,
                         target: NSRunningApplication?, restore: Bool) -> Outcome {
        let pid = target?.processIdentifier
        let canPost = target?.isTerminated == false && Self.authorized &&
            Self.targetIsCurrent(pid, frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier)
        let type = NSPasteboard.PasteboardType(UTType.gif.identifier)
        let wrote = replace(restore: restore && canPost) { board in
            // NSURL first: AppKit attaches the sandbox extension for the receiving app.
            guard board.writeObjects([fileURL as NSURL]) else { return false }
            guard delivery == .fileAndData else { return true }
            board.addTypes([type], owner: nil)
            return board.setData(data, forType: type)
        }
        guard wrote else { return .failed }
        return post(target: target, pid: pid, canPost: canPost, restoreDelay: .seconds(2))
    }

    private func send(_ item: NSPasteboardItem, target: NSRunningApplication?, restore: Bool) -> Outcome {
        let pid = target?.processIdentifier
        let canPost = target?.isTerminated == false && Self.authorized &&
            Self.targetIsCurrent(pid, frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier)
        guard replace(with: item, restore: restore && canPost) else { return .failed }
        return post(target: target, pid: pid, canPost: canPost, restoreDelay: .milliseconds(800))
    }

    private func post(target: NSRunningApplication?, pid: pid_t?, canPost: Bool,
                      restoreDelay: Duration) -> Outcome {
        guard canPost, let pid, target?.isTerminated == false,
              Self.targetIsCurrent(pid, frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier),
              let (down, up) = Self.pasteEvents()
        else {
            pending = nil // Keep the content available for manual paste.
            return .copied
        }
        down.postToPid(pid)
        up.postToPid(pid)
        if pending != nil {
            restoreTask = Task { [weak self] in
                do { try await Task.sleep(for: restoreDelay) } catch { return }
                self?.restoreIfUnchanged()
            }
        }
        return .posted
    }

    static func pasteEvents() -> (CGEvent, CGEvent)? {
        let v = CGKeyCode(kVK_ANSI_V)
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: false)
        else { return nil }
        down.flags = .maskCommand
        up.flags = .maskCommand
        return (down, up)
    }

    // Preserve the original snapshot over rapid consecutive sends, including an empty pasteboard.
    func replace(with text: String, restore: Bool) -> Bool {
        let item = NSPasteboardItem()
        return item.setString(text, forType: .string) && replace(with: item, restore: restore)
    }

    private func replace(with item: NSPasteboardItem, restore: Bool) -> Bool {
        replace(restore: restore) { board in board.writeObjects([item]) }
    }

    // Snapshot once, replace the pasteboard atomically from this app's point of view, and keep
    // the previous items until the target has had time to read the new payload.
    private func replace(restore: Bool, _ write: (NSPasteboard) -> Bool) -> Bool {
        restoreTask?.cancel()
        let generation = board.changeCount
        let saved: [NSPasteboardItem]?
        if restore, let pending, generation == pending.generation {
            saved = pending.items
        } else {
            saved = restore ? snapshot() : nil
        }
        pending = nil
        guard board.changeCount == generation else { return false }
        board.clearContents()
        guard write(board) else {
            if let saved, !saved.isEmpty { board.writeObjects(saved) }
            return false
        }
        if let saved { pending = (board.changeCount, saved) }
        return true
    }

    func restoreIfUnchanged() {
        restoreTask?.cancel()
        guard let pending else { return }
        self.pending = nil
        guard board.changeCount == pending.generation else { return }
        board.clearContents()
        if !pending.items.isEmpty { board.writeObjects(pending.items) }
    }

    private func snapshot() -> [NSPasteboardItem]? {
        guard let items = board.pasteboardItems else { return board.types?.isEmpty == false ? nil : [] }
        var remaining = 8 * 1024 * 1024
        var copies = [NSPasteboardItem]()
        for item in items {
            let copy = NSPasteboardItem()
            for type in item.types {
                guard !type.rawValue.contains("ConcealedType"),
                      let data = item.data(forType: type), data.count <= remaining,
                      copy.setData(data, forType: type) else { return nil }
                remaining -= data.count
            }
            copies.append(copy)
        }
        return copies
    }
}
