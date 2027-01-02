import AppKit

@main
enum MojiDeckApp {
    @MainActor static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = LibraryStore()
    private lazy var indexing = IndexController(store: store)
    private let imports = ImportSession()
    private let windows = AppWindows()
    private let paste = PasteService()
    private lazy var status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private lazy var shortcut = GlobalShortcut { [weak self] in self?.togglePanel() }
    private var loading: Task<Void, Never>?
    private var feedback: Task<Void, Never>?
    private var model: PickerModel?
    private var panel: PickerPanel?
    private var persistent = true
    private let defaults = UserDefaults.standard
    private var pressure: DispatchSourceMemoryPressure?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard NSClassFromString("XCTestCase") == nil else { return }
        installMainMenu()
        imports.onCommit = { [weak self] in self?.indexing.wake() }
        indexing.onUpdate = { [weak self] in
            if let gallery = self?.windows.model, !gallery.query.isEmpty { gallery.reload() }
            if self?.panel?.isVisible == true, self?.model?.query.isEmpty == false {
                self?.model?.reloadLibrary()
            }
        }
        indexing.wake()
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        self.pressure = pressure
        pressure.setEventHandler {
            Task {
                await ThumbnailCache.shared.clearMemory()
                await ChineseCLIP.text.unload()
                await ChineseCLIP.image.unload()
            }
        }
        pressure.resume()
        defaults.register(defaults: ["shortcut": "M", "restoreClipboard": true])
        status.button?.target = self
        status.button?.action = #selector(statusPressed)
        status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        setIcon("face.smiling", hint: "MojiDeck · 点击打开，右键显示选项")
        NotificationCenter.default.addObserver(self, selector: #selector(shortcutSettingsDidChange),
                                               name: .shortcutSettingsDidChange, object: nil)
        applyShortcutConfiguration()
    }

    func applicationWillTerminate(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self, name: .shortcutSettingsDidChange, object: nil)
        SystemShortcutInterceptor.shared.stop()
        shortcut.stop()
        indexing.stop()
        pressure?.cancel()
        imports.cancel()
        loading?.cancel()
        panel?.dismiss()
        paste.restoreIfUnchanged()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard NSClassFromString("XCTestCase") == nil else { return }
        if shortcut.key == .globe && !SystemShortcutInterceptor.permissionStatus.isAuthorized {
            shortcut.stop()
            applyShortcutConfiguration()
            return
        }
        guard defaults.bool(forKey: SettingsModel.interceptKey) else { return }
        if !SystemShortcutInterceptor.permissionStatus.isAuthorized {
            handleInterceptorFailure()
        } else if !SystemShortcutInterceptor.shared.isRunning {
            applyShortcutConfiguration()
        }
    }

    @objc private func shortcutSettingsDidChange() {
        applyShortcutConfiguration()
    }

    @MainActor private func applyShortcutConfiguration() {
        let wantsIntercept = defaults.bool(forKey: SettingsModel.interceptKey)
        if wantsIntercept {
            let result = SystemShortcutInterceptor.shared.start(
                handler: { [weak self] in self?.togglePanel() },
                onFailure: { [weak self] in self?.handleInterceptorFailure() }
            )
            switch result {
            case .started, .alreadyRunning:
                shortcut.stop()
                return
            case .missingPermissions, .failed:
                // Permission missing or tap creation failed: clear the opt-in and fall back.
                defaults.set(false, forKey: SettingsModel.interceptKey)
            }
        }
        SystemShortcutInterceptor.shared.stop()
        let key = GlobalShortcut.Key(rawValue: defaults.string(forKey: "shortcut") ?? "") ?? .m
        if !shortcut.register(key) {
            if shortcut.key == nil, let available = GlobalShortcut.Key.allCases.first(where: {
                $0 != key && $0 != .globe && shortcut.register($0)
            }) {
                defaults.set(available.rawValue, forKey: "shortcut")
                flash("原快捷键不可用，已改用 " + available.title, error: true)
            } else {
                flash("快捷键不可用，请右键选择其他组合", error: true)
            }
        }
    }

    @MainActor private func handleInterceptorFailure() {
        defaults.set(false, forKey: SettingsModel.interceptKey)
        NotificationCenter.default.post(name: .shortcutSettingsDidChange, object: nil)
        if let key = shortcut.key { flash("系统快捷键接管已停止，已改用 " + key.title, error: true) }
    }

    @objc private func statusPressed() {
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            closePanel()
            showOptions()
        } else {
            togglePanel()
        }
    }

    @objc private func togglePanel() {
        if panel?.isVisible == true || loading != nil {
            closePanel()
            return
        }
        let target = NSWorkspace.shared.frontmostApplication
        let openingGallery = imports.running
        let mouse = NSEvent.mouseLocation
        let pid = target?.processIdentifier
        loading = Task { [weak self] in
            guard let self else { return }
            async let bounds = CaretPosition.lookup(pid: pid)
            if model == nil {
                let snapshot: LibrarySnapshot
                do {
                    snapshot = try await store.load()
                } catch {
                    snapshot = LibrarySnapshot(entries: Catalog.entries, usage: [:])
                    persistent = false
                }
                guard !Task.isCancelled else { return }
                model = PickerModel(library: snapshot, store: persistent ? store : nil, imports: imports)
            }
            guard !Task.isCancelled else { return }
            guard let model, target?.processIdentifier == NSWorkspace.shared.frontmostApplication?.processIdentifier
            else { loading = nil; return }
            if let summary = try? await store.libraryIndex() { model.updateGroups(summary.groups) }
            let caret = CaretPosition.appKitRect(await bounds, screens: NSScreen.screens.map(\.frame))
            let point = caret.map { NSPoint(x: $0.midX, y: $0.midY) } ?? mouse
            guard !Task.isCancelled else { return }
            loading = nil
            guard target?.processIdentifier == NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
            model.choose(openingGallery ? .images(.all) : model.tab)
            let picker = PickerPanel(model: model, persistent: persistent, anchor: point,
                pickFiles: { [weak self] in self?.chooseFiles() },
                importImages: { [weak self] in self?.beginImport($0, groupID: $1) ?? false }) {
                [weak self] item, copyOnly in
                self?.send(item, to: target, copyOnly: copyOnly)
            } openSettings: { [weak self] in self?.openSettings() }
            picker.onDismiss = { [weak self] in self?.panel = nil }
            panel = picker
            picker.present(at: point, caret: caret)
        }
    }

    private func closePanel() {
        loading?.cancel()
        loading = nil
        panel?.dismiss()
        panel = nil
    }

    private func send(_ item: DeckItem, to target: NSRunningApplication?, copyOnly: Bool) {
        guard panel?.isVisible == true else { return }
        let initialChange = NSPasteboard.general.changeCount
        let forceGIF = item.media != nil && GIFPolicy.enabled(for: target?.bundleIdentifier, defaults: defaults)
        let delivery = GIFCompatibility.delivery(for: target?.bundleIdentifier)
        let mode = defaults.string(forKey: "imageSendMode").flatMap(SendMode.init(rawValue:)) ?? .automatic
        closePanel()
        // Let AppKit return key status to the document before delivering the paste chord.
        Task {
            let payload: MediaPayload?
            do {
                if let media = item.media {
                    payload = try await MediaPayload.prepare(media, mode: mode, forceGIF: forceGIF, delivery: delivery)
                }
                else { payload = nil }
            } catch {
                flash(forceGIF ? "无法生成 GIF，请检查原图或调整转换规则" : "无法读取图片，请重新导入或尝试文件模式", error: true)
                return
            }
            try? await Task.sleep(for: .milliseconds(70))
            guard NSPasteboard.general.changeCount == initialChange else {
                flash("剪贴板已变化，已取消发送", error: true)
                return
            }
            let destination = copyOnly || panel?.isVisible == true ? nil : target
            let restore = defaults.bool(forKey: "restoreClipboard")
            let outcome = if let payload {
                paste.send(payload, target: destination, restore: restore)
            } else {
                paste.send(item.text, target: destination, restore: restore)
            }
            if outcome == .failed {
                flash("写入剪贴板失败，请重试", error: true)
                return
            }
            if outcome == .copied { flash("已复制，按 ⌘V 粘贴") }
            let time = Date()
            model?.record(item, at: time)
            if persistent {
                do { try await store.record(item.id, at: time) }
                catch {
                    persistent = false
                    flash("使用记录仅保留到本次退出", error: true)
                }
            }
        }
    }

    @objc private func chooseFiles() {
        guard !imports.running else { return }
        closePanel()
        if let urls = selectImages(), beginImport(urls.map(ImportSource.file)) { togglePanel() }
    }

    private func beginImport(_ sources: [ImportSource], groupID: String? = nil) -> Bool {
        guard !imports.running else { return false }
        let destination = PickerTab.images(groupID.map(MediaScope.group) ?? .all)
        let started = imports.start(sources: sources, store: store, groupID: groupID) { [weak self] in
            guard let self, let report = imports.report else { return }
            if panel?.isVisible == true, model?.query.isEmpty == true { refreshPicker() }
            windows.model?.reload()
            flash(report.summary, error: !report.failures.isEmpty)
        }
        if started, panel?.isVisible == true { model?.choose(destination) }
        return started
    }

    @objc private func cancelImport() { imports.cancel() }

    @objc private func showImportReport() {
        guard let report = imports.report else { return }
        closePanel()
        let alert = NSAlert()
        alert.messageText = report.summary
        alert.informativeText = "相同内容的图片会保留为独立副本并共享同一物理文件；可在「重复文件」中合并角色、标签、收藏和置顶后清理副本。"
        if !report.failures.isEmpty {
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 390, height: 150))
            let text = NSTextView(frame: scroll.bounds)
            text.isEditable = false
            text.isVerticallyResizable = true
            text.string = report.failures.joined(separator: "\n")
            scroll.documentView = text
            scroll.hasVerticalScroller = true
            alert.accessoryView = scroll
        }
        alert.runModal()
        imports.clearReport()
    }

    @objc private func manageLibrary() { showMain(.gallery) }
    @objc private func openSettings() { showMain(.settings) }
    @objc private func openAbout() { showMain(.about) }

    private func showMain(_ page: MainPage) {
        closePanel()
        windows.show(page) {
            let gallery = GalleryModel(store: store, imports: imports)
            gallery.onKaomojiChange = { [weak self] in self?.model?.updateKaomoji($0) }
            gallery.onChange = { [weak self] in
                self?.indexing.wake()
                self?.refreshPicker()
            }
            return GalleryView(model: gallery, shortcut: shortcut, indexing: indexing,
                pickFiles: { [weak self] in self?.selectImages() },
                showReport: { [weak self] in self?.showImportReport() })
        }
    }

    private func refreshPicker() {
        guard panel?.isVisible == true else { return }
        Task {
            if let summary = try? await store.libraryIndex() { model?.updateGroups(summary.groups) }
            model?.reloadLibrary()
        }
    }

    private func selectImages() -> [URL]? {
        let chooser = NSOpenPanel()
        chooser.message = "选择 GIF、PNG 或 JPG，可多选。原图会复制到本机图库。"
        chooser.allowedContentTypes = MediaKind.allCases.map(\.type)
        chooser.allowsMultipleSelection = true
        chooser.canChooseDirectories = false
        chooser.prompt = "导入"
        return chooser.runModal() == .OK ? chooser.urls : nil
    }

    private func installMainMenu() {
        let main = NSMenu()
        let app = NSMenu()
        main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = app
        app.addItem(withTitle: "关于 MojiDeck", action: #selector(openAbout), keyEquivalent: "").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "图库管理…", action: #selector(manageLibrary), keyEquivalent: "l").target = self
        app.addItem(withTitle: "设置…", action: #selector(openSettings), keyEquivalent: ",").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "退出 MojiDeck", action: #selector(quit), keyEquivalent: "q").target = self
        let edit = NSMenu(title: "编辑")
        main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = edit
        for (title, selector, key) in [("撤销", "undo:", "z"), ("重做", "redo:", "Z"),
                                       ("剪切", "cut:", "x"), ("复制", "copy:", "c"),
                                       ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(selector), keyEquivalent: key)
        }
        let window = NSMenu(title: "窗口")
        main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = window
        window.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.mainMenu = main
        NSApp.windowsMenu = window
    }

    private func showOptions() {
        guard let button = status.button else { return }
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector?) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            return item
        }
        _ = add("打开 MojiDeck", #selector(togglePanel))
        _ = add("图库管理…", #selector(manageLibrary))
        _ = add("设置…", #selector(openSettings))
        _ = add("关于 MojiDeck", #selector(openAbout))
        if imports.running {
            _ = add("取消导入 (\(imports.processed)/\(imports.total))", #selector(cancelImport))
        } else {
            _ = add("导入图片…", #selector(chooseFiles))
            if imports.report != nil { _ = add("查看导入报告…", #selector(showImportReport)) }
        }
        let keys = NSMenu()
        for key in GlobalShortcut.Key.allCases {
            let item = keys.addItem(withTitle: key.title, action: #selector(changeKey(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = key.rawValue
            item.state = defaults.string(forKey: "shortcut") == key.rawValue ? .on : .off
        }
        let current = SystemShortcutInterceptor.shared.isRunning ? "⌃⌘空格" : (shortcut.key?.title ?? "未注册")
        add("全局快捷键    " + current, nil).submenu = keys
        menu.addItem(.separator())
        add("粘贴后恢复剪贴板", #selector(toggleRestore)).state =
            defaults.bool(forKey: "restoreClipboard") ? .on : .off
        _ = add("⌥↩  仅复制", nil)
        menu.addItem(.separator())
        _ = add("退出 MojiDeck", #selector(quit))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
    }

    @objc private func changeKey(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let key = GlobalShortcut.Key(rawValue: raw) else { return }
        if SystemShortcutInterceptor.shared.isRunning {
            defaults.set(raw, forKey: "shortcut")
        } else if shortcut.register(key) {
            defaults.set(raw, forKey: "shortcut")
        } else {
            flash("快捷键注册失败，已保留原设置", error: true)
        }
    }

    @objc private func toggleRestore() {
        defaults.set(!defaults.bool(forKey: "restoreClipboard"), forKey: "restoreClipboard")
    }

    @objc private func quit() { NSApp.terminate(nil) }

    private func setIcon(_ symbol: String, hint: String) {
        status.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: hint)
        status.button?.toolTip = hint
    }

    private func flash(_ message: String, error: Bool = false) {
        feedback?.cancel()
        setIcon(error ? "exclamationmark.triangle" : "checkmark.circle", hint: message)
        feedback = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.setIcon("face.smiling", hint: "MojiDeck · 点击打开，右键显示选项")
        }
    }
}
