import AppKit

extension GalleryModel {
    // Keep the image selection and range anchor intact while this page is open.
    func selectKaomoji(_ id: String, flags: NSEvent.ModifierFlags) {
        guard !kaomojiBusy, let end = kaomoji.firstIndex(where: { $0.id == id }) else { return }
        if flags.contains(.shift), let start = kaomoji.firstIndex(where: { $0.id == kaomojiAnchor }) {
            kaomojiSelection = Set(kaomoji[min(start, end)...max(start, end)].map(\.id))
            return
        }
        kaomojiAnchor = id
        if flags.contains(.command) {
            if !kaomojiSelection.insert(id).inserted { kaomojiSelection.remove(id) }
        } else {
            kaomojiSelection = [id]
        }
    }

    func selectAllKaomoji() {
        guard !kaomojiBusy else { return }
        kaomojiSelection = Set(kaomoji.map(\.id))
        kaomojiAnchor = kaomoji.first?.id
    }

    func clearKaomojiSelection() {
        kaomojiSelection.removeAll()
        kaomojiAnchor = nil
    }

    func kaomojiTargets(for id: String) -> Set<String> {
        kaomojiSelection.contains(id) ? kaomojiSelection : [id]
    }

    func copyKaomoji(_ ids: Set<String>) {
        let board = kaomojiPasteboard
        let values = kaomoji.filter { ids.contains($0.id) }.map(\.text)
        guard !values.isEmpty else { return }
        board.clearContents()
        guard board.setString(values.joined(separator: "\n"), forType: .string) else {
            error = "无法写入剪贴板，请重试。"
            return
        }
        showKaomojiFeedback(values.count == 1 ? "已复制" : "已复制 \(values.count) 条")
    }

    func deleteKaomoji(_ ids: Set<String>) {
        guard page == .kaomoji, !kaomojiBusy, !ids.isEmpty else { return }
        changingKaomoji = true
        Task {
            defer { changingKaomoji = false }
            do {
                try await store.deleteKaomoji(ids)
                draftMessage = nil
                await loadKaomoji(notify: true)
                showKaomojiFeedback("已删除 \(ids.count) 条")
            } catch { self.error = error.localizedDescription }
        }
    }

    func restoreDefaultKaomoji() {
        guard page == .kaomoji, !kaomojiBusy else { return }
        changingKaomoji = true
        Task {
            defer { changingKaomoji = false }
            do {
                let restored = try await store.restoreDefaultKaomoji()
                draftMessage = nil
                await loadKaomoji(notify: true)
                showKaomojiFeedback("已恢复 \(restored) 条内置颜文字")
            } catch { self.error = error.localizedDescription }
        }
    }

    private func showKaomojiFeedback(_ message: String) {
        feedbackTask?.cancel()
        kaomojiFeedback = message
        feedbackTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
            self?.kaomojiFeedback = nil
        }
    }
}
