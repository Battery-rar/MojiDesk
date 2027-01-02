import AppKit
import Carbon.HIToolbox
import XCTest
@testable import MojiDeck

@MainActor
final class SystemTests: XCTestCase {
    func testPasteChordWithoutPostingToAnotherApp() throws {
        let (down, up) = try XCTUnwrap(PasteService.pasteEvents())
        XCTAssertEqual(down.type, .keyDown)
        XCTAssertEqual(up.type, .keyUp)
        for event in [down, up] {
            XCTAssertEqual(event.getIntegerValueField(.keyboardEventKeycode), Int64(kVK_ANSI_V))
            XCTAssertEqual(event.flags, .maskCommand)
        }
    }

    func testTargetGuard() {
        XCTAssertFalse(PasteService.targetIsCurrent(nil, frontmost: nil))
        XCTAssertFalse(PasteService.targetIsCurrent(42, frontmost: 43))
        XCTAssertFalse(PasteService.targetIsCurrent(getpid(), frontmost: getpid()))
        XCTAssertTrue(PasteService.targetIsCurrent(42, frontmost: 42))
    }

    func testNoTargetLeavesManualCopyAvailable() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let paste = PasteService(board: board)
        XCTAssertEqual(paste.send("🐱", target: nil, restore: true), .copied)
        paste.restoreIfUnchanged()
        XCTAssertEqual(board.string(forType: .string), "🐱")
    }

    func testPasteboardSnapshotSurvivesConsecutiveSelections() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let paste = PasteService(board: board)
        let original = NSPasteboardItem()
        original.setString("old", forType: .string)
        original.setData(Data([1, 2, 3]), forType: .init("local.mojideck.test"))
        let other = NSPasteboardItem()
        other.setString("other", forType: .string)
        XCTAssertTrue(board.writeObjects([original, other]))
        XCTAssertTrue(paste.replace(with: "😀", restore: true))
        XCTAssertTrue(paste.replace(with: "👍", restore: true))
        paste.restoreIfUnchanged()
        XCTAssertEqual(board.pasteboardItems?.count, 2)
        XCTAssertEqual(board.pasteboardItems?.first?.string(forType: .string), "old")
        XCTAssertEqual(board.pasteboardItems?.first?.data(forType: .init("local.mojideck.test")), Data([1, 2, 3]))
        XCTAssertEqual(board.pasteboardItems?.last?.string(forType: .string), "other")
    }

    func testNeverOverwriteANewerCopy() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let paste = PasteService(board: board)
        board.setString("old", forType: .string)
        XCTAssertTrue(paste.replace(with: "🐱", restore: true))
        board.clearContents()
        board.setString("new", forType: .string)
        paste.restoreIfUnchanged()
        XCTAssertEqual(board.string(forType: .string), "new")
    }

    func testRestorationCanBeDisabled() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let paste = PasteService(board: board)
        board.setString("old", forType: .string)
        XCTAssertTrue(paste.replace(with: "🌙", restore: false))
        paste.restoreIfUnchanged()
        XCTAssertEqual(board.string(forType: .string), "🌙")
    }

    func testPanelOnSecondaryScreen() {
        let screen = NSRect(x: -1440, y: -110, width: 1440, height: 860)
        let size = NSSize(width: 440, height: 370)
        for point in [NSPoint(x: -1440, y: 750), NSPoint(x: -1, y: -110)] {
            let origin = PickerPanel.origin(at: point, size: size, visible: screen)
            XCTAssertTrue(screen.contains(NSRect(origin: origin, size: size)))
        }
    }

    func testNonactivatingPanelFocus() async throws {
        // WindowServer cannot grant keyboard focus to an app while the console is locked.
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        try XCTSkipIf(session?["CGSSessionScreenIsLocked"] as? Bool == true, "需要解锁 Mac 才能验证真实键盘焦点")
        let model = PickerModel(library: LibrarySnapshot(entries: Catalog.entries, usage: [:]))
        let panel = PickerPanel(model: model, persistent: true, submit: { _, _ in }, openSettings: {})
        defer { panel.dismiss() }
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.canBecomeKey)
        let active = NSWorkspace.shared.frontmostApplication?.processIdentifier
        panel.present(at: NSEvent.mouseLocation)
        for _ in 0..<100 {
            if panel.isKeyWindow && panel.firstResponder is NSTextView { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(panel.isKeyWindow, "visible=\(panel.isVisible), appActive=\(NSApp.isActive), key=\(String(describing: NSApp.keyWindow)), main=\(String(describing: NSApp.mainWindow))")
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, active)
        XCTAssertTrue(panel.firstResponder is NSTextView)
    }

    func testRealPanelAndKeyboardRouting() async throws {
        let model = PickerModel(library: LibrarySnapshot(entries: Catalog.entries, usage: [:]))
        var chosen: DeckItem?
        var copyOnly = false
        let panel = PickerPanel(model: model, persistent: true,
                                submit: { chosen = $0; copyOnly = $1 }, openSettings: {})
        defer { panel.dismiss() }
        panel.orderFrontRegardless()
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.surfaceFrame.width, 440, accuracy: 1)
        XCTAssertEqual(panel.surfaceFrame.height, PickerPanel.panelHeight(visibleHeight: panel.screen?.visibleFrame.height ?? 800), accuracy: 1)
        XCTAssertEqual(PickerPanel.panelHeight(visibleHeight: 900), 582)
        XCTAssertLessThan(PickerPanel.panelHeight(visibleHeight: 510), 510)
        XCTAssertEqual(model.results.count, 128)
        try await Task.sleep(for: .milliseconds(120))
        try attachPanel(panel, name: "Emoji")
        func press(_ key: Int, flags: NSEvent.ModifierFlags = []) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: flags, timestamp: 0, windowNumber: panel.windowNumber,
                context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: UInt16(key)))
            panel.sendEvent(event)
        }
        try press(kVK_RightArrow, flags: .option)
        XCTAssertEqual(model.expanded, .emoji)
        try press(kVK_Tab)
        XCTAssertEqual(model.tab, .emojiDeck(.faces))
        try press(kVK_LeftArrow, flags: .option)
        XCTAssertNil(model.expanded)
        XCTAssertEqual(model.tab, .emoji)
        try press(kVK_RightArrow)
        try press(kVK_DownArrow)
        XCTAssertEqual(model.index, 9)
        try press(kVK_Tab)
        XCTAssertEqual(model.tab, .kaomoji)
        try press(kVK_Return)
        XCTAssertEqual(chosen?.text, "(≧▽≦)")
        XCTAssertFalse(copyOnly)
        try press(kVK_Tab, flags: .shift)
        try press(kVK_Return, flags: .option)
        XCTAssertTrue(copyOnly)
        XCTAssertEqual(chosen?.text, "😀")
        model.choose(.kaomoji)
        try await Task.sleep(for: .milliseconds(250))
        try attachPanel(panel, name: "Kaomoji")
        try press(kVK_Escape)
        XCTAssertFalse(panel.isVisible)
    }

    func testExpandedTabsAndPinnedPosition() async throws {
        let picker = PickerModel(library: LibrarySnapshot(entries: Catalog.entries, usage: [:]))
        let panel = PickerPanel(model: picker, persistent: true, submit: { _, _ in }, openSettings: {})
        defer { panel.dismiss() }
        panel.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(250))
        picker.activate(.emoji)
        try await Task.sleep(for: .milliseconds(450))
        try attachPanel(panel, name: "ExpandedEmoji")
        picker.activate(.emojiDeck(.animals))
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(picker.results.count, 32)
        try attachPanel(panel, name: "Animals")
        picker.activate(.kaomoji)
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertEqual(picker.results.count, 24)
        try attachPanel(panel, name: "ExpandedKaomoji")
    }

    func testReversingInlineCategoriesWithCoverAndCustomKaomoji() async throws {
        let fixture = try MediaFixture(self)
        let file = try await fixture.imported(.png)
        let picker = PickerModel(library: try await fixture.store.load())
        picker.updateKaomoji(Catalog.entries.filter { $0.deck == .kaomoji } + [DeckItem(deck: .kaomoji, text: "(•‿•)ノ", aliases: "我的")])
        let role = PickerTab.images(.group("sun"))
        picker.updateGroups([RoleGroup(id: "sun", title: "晴天", icon: "sun.max", cover: file),
                             RoleGroup(id: "cat", title: "小猫咪和朋友们的漫长夏天", icon: "cat.fill")])
        let panel = PickerPanel(model: picker, persistent: true, submit: { _, _ in }, openSettings: {})
        defer { panel.dismiss() }
        panel.orderFrontRegardless()
        let initialSize = panel.surfaceFrame.size
        picker.activate(.kaomoji)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(picker.children(of: .kaomoji).count, 5)
        picker.choose(.mood(.sad))
        try await Task.sleep(for: .milliseconds(220))
        try attachPanel(panel, name: "FiveKaomoji")
        picker.activate(.kaomoji)
        try await Task.sleep(for: .milliseconds(65))
        try attachPanel(panel, name: "KaomojiClosing")
        for tab in [PickerTab.emoji, .kaomoji, .emoji, .kaomoji] {
            picker.activate(tab)
            try await Task.sleep(for: .milliseconds(44))
        }
        try attachPanel(panel, name: "ReversingTabs")
        picker.choose(role)
        try await Task.sleep(for: .milliseconds(260))
        XCTAssertNil(picker.expanded)
        XCTAssertEqual(picker.tab, role)
        XCTAssertEqual(panel.surfaceFrame.size, initialSize)
        try attachPanel(panel, name: "AfterReversal")
        picker.activate(.emoji)
        try await Task.sleep(for: .milliseconds(225))
        picker.activate(.kaomoji)
        try await Task.sleep(for: .milliseconds(260))
        try attachPanel(panel, name: "FiveAfterEmoji")
        try await Task.sleep(for: .milliseconds(300))
        try attachPanel(panel, name: "FiveSettled")
    }

    func testContinuousScrollAndRoleTabs() async throws {
        let fixture = try MediaFixture(self)
        let store = fixture.store
        let first = try await store.saveGroup(title: "自然", icon: "leaf.fill")
        let second = try await store.saveGroup(title: "萌宠日常", icon: "dog.fill")
        for n in 0..<320 {
            let image = try fixture.image("photo-\(n).png", kind: .png, width: 48 + n / 200,
                                          height: 48, variant: n % 200)
            _ = try await store.importFile(image, groupID: n < 144 ? first : second)
        }
        let picker = PickerModel(library: try await store.load(), store: store)
        picker.updateGroups(try await store.libraryIndex().groups)
        XCTAssertEqual(picker.groups.map(\.count), [144, 176])
        picker.cycle(backward: false)
        XCTAssertEqual(picker.tab, .kaomoji)
        picker.cycle(backward: false)
        XCTAssertEqual(picker.tab, .images(.group(first)))
        let panel = PickerPanel(model: picker, persistent: true,
                                submit: { _, _ in }, openSettings: {})
        defer { panel.dismiss() }
        panel.orderFrontRegardless()
        for _ in 0..<200 where picker.results.first?.item == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(picker.results.count, 144)
        XCTAssertNotNil(picker.results.first?.item)
        XCTAssertNil(picker.results.last?.item)
        try await Task.sleep(for: .milliseconds(350))
        try attachPanel(panel, name: "RoleTabs")
        picker.cycle(backward: false)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(picker.results.count, 176)
        picker.choose(.images(.all))
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(picker.results.count, 320)
        let head = try XCTUnwrap(picker.results.first?.batch)
        let tail = try XCTUnwrap(picker.results.last?.batch)
        XCTAssertFalse(head.items.isEmpty)
        XCTAssertTrue(tail.items.isEmpty)
        picker.jump(rows: 10)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(picker.index, 60)
        XCTAssertNotNil(picker.selection)
        picker.jump(rows: 99)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(picker.index, 319)
        XCTAssertEqual(picker.selection?.text, "photo-0.png")
        XCTAssertTrue(head.items.isEmpty)
        XCTAssertFalse(tail.items.isEmpty)
        picker.jump(rows: -99)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(picker.selection?.text, "photo-319.png")
        XCTAssertTrue(tail.items.isEmpty)
        panel.dismiss()

        let gallery = GalleryModel(store: store, imports: ImportSession())
        let content = GalleryView(model: gallery, shortcut: GlobalShortcut {}, indexing: IndexController(store: store),
                                  pickFiles: { nil }, showReport: {})
        let window = AppWindows.makeWindow(content, title: "图库管理",
            size: NSSize(width: 1080, height: 720))
        defer { window.close() }
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(gallery.items.count, 320)
        let top = try XCTUnwrap(gallery.items.first)
        let bottom = try XCTUnwrap(gallery.items.last)
        XCTAssertNotNil(top.item)
        XCTAssertNil(bottom.item)
        func scrollViews(_ view: NSView) -> [NSScrollView] {
            if let scroll = view as? NSScrollView { return [scroll] }
            return view.subviews.flatMap { scrollViews($0) }
        }
        let root = try XCTUnwrap(window.contentView)
        let scroll = try XCTUnwrap(scrollViews(root).max {
            ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
        })
        let document = try XCTUnwrap(scroll.documentView)
        let end = document.bounds.height - scroll.contentView.bounds.height
        XCTAssertGreaterThan(end, 500)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: end))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertNotNil(bottom.item)
        XCTAssertNil(top.item)
        gallery.select(top.id, flags: [])
        gallery.select(bottom.id, flags: .shift)
        XCTAssertEqual(gallery.selected.count, 320)
        let offset = scroll.contentView.bounds.origin.y
        gallery.page = .settings
        try await Task.sleep(for: .milliseconds(150))
        gallery.page = .gallery
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(scroll.contentView.bounds.origin.y, offset, accuracy: 1)
        XCTAssertNotNil(bottom.item)
        XCTAssertEqual(gallery.selected.count, 320)
        gallery.selected = []
        gallery.open(.ungrouped)
        window.appearance = NSAppearance(named: .aqua)
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(gallery.items.isEmpty)
        try attachPanel(window, name: "Ungrouped")
    }

    func testMediaGridAfterBatchImport() async throws {
        let fixture = try MediaFixture(self)
        let images = try (0..<19).map { index in
            try fixture.image("grid-\(index).png", kind: MediaKind.allCases[index % 3],
                              width: 200, height: 200, frames: index % 3 == 0 ? 2 : 1, variant: index * 12)
        }
        let model = PickerModel(library: try await fixture.store.load(), store: fixture.store)
        await withCheckedContinuation { done in
            model.imports.start(images, store: fixture.store) { done.resume() }
        }
        model.choose(.images(.all))
        let panel = PickerPanel(model: model, persistent: true,
                                submit: { _, _ in }, openSettings: {})
        defer { panel.dismiss() }
        panel.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(model.results.count, 19)
        try attachPanel(panel, name: "Media")
        model.imports.clearReport()
        model.updateGroups([RoleGroup(id: "cat", title: "猫咪", icon: "cat.fill")])
        try await Task.sleep(for: .milliseconds(250))
        try attachPanel(panel, name: "MediaGIF")
        model.query = "grid-16"
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(model.results.compactMap { $0.item?.name }, ["grid-16.png"])
        model.choose(.emoji)
        XCTAssertEqual(model.results.first?.item?.text, "😀")
    }

    func testSampleMediaImport() async throws {
        let f = try MediaFixture(self)
        for kind in MediaKind.allCases {
            let file = try f.image("sample." + kind.rawValue, kind: kind, width: 256, height: 192,
                                   frames: kind == .gif ? 2 : 1, variant: kind == .png ? 160 : 45)
            let result = try await f.store.importFile(file)
            XCTAssertEqual(result, .added)
            let attachment = XCTAttachment(data: try Data(contentsOf: file), uniformTypeIdentifier: kind.type.identifier)
            attachment.name = kind.rawValue
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testManagementAndSettingsWindows() async throws {
        let f = try MediaFixture(self)
        let group = try await f.store.saveGroup(title: "周末日常", icon: "cat.fill")
        try await f.store.saveGroup(title: "开工啦", icon: "bolt.fill")
        try await f.store.saveGroup(title: "可爱动物", icon: "🐶")
        for i in 0..<16 {
            let source = try f.image("表情 \(i + 1).png", kind: .png, width: 180, height: 180, variant: i * 16)
            _ = try await f.store.importFile(source, groupID: i < 6 ? group : nil)
        }
        let page = try await f.store.testSnapshot()
        let ids = Set(page.entries.prefix(3).map(\.id))
        try await f.store.edit(ids, .pin(true))
        try await f.store.edit(ids, .favorite(true))
        try await f.store.edit(ids, .tags(["开心","周末"], remove: false))
        let model = GalleryModel(store: f.store, imports: ImportSession())
        let windows = AppWindows(autosaveName: nil)
        let content = GalleryView(model: model, shortcut: GlobalShortcut {}, indexing: IndexController(store: f.store),
                                  pickFiles: { nil }, showReport: {})
        windows.show(.gallery) { content }
        let gallery = try XCTUnwrap(windows.window)
        defer { windows.window?.close() }
        XCTAssertTrue(gallery.isOpaque)
        XCTAssertEqual(gallery.backgroundColor, .windowBackgroundColor)
        XCTAssertTrue(gallery.styleMask.contains(.fullSizeContentView))
        XCTAssertTrue(gallery.titlebarAppearsTransparent)
        XCTAssertEqual(gallery.titleVisibility, .visible)
        gallery.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(model.items.count, 16)
        model.selected = ids
        try await Task.sleep(for: .milliseconds(250))
        try attachPanel(gallery, name: "Gallery")
        model.query = "周末"
        try await Task.sleep(for: .milliseconds(300))
        model.selected = ids
        windows.show(.settings) { XCTFail("Should reuse one window"); return content }
        XCTAssertTrue(windows.window === gallery)
        XCTAssertTrue(windows.model === model)
        try await Task.sleep(for: .milliseconds(200))
        try attachPanel(gallery, name: "Settings")
        model.pane = .paste
        try await Task.sleep(for: .milliseconds(250))
        try attachPanel(gallery, name: "GIFSettings")
        windows.show(.kaomoji) { XCTFail("Should reuse one window"); return content }
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(model.kaomoji.count, 24)
        model.draft = "(o´ω｀o)\n(˶˃ ᵕ ˂˶)"
        try await Task.sleep(for: .milliseconds(350))
        try attachPanel(gallery, name: "KaomojiLibrary")
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: gallery.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: UInt16(kVK_Return)))
        XCTAssertTrue(gallery.performKeyEquivalent(with: event))
        for _ in 0..<100 where model.kaomoji.count == 24 { try await Task.sleep(for: .milliseconds(15)) }
        XCTAssertEqual(model.kaomoji.count, 26)
        XCTAssertTrue(model.draft.isEmpty)
        try await Task.sleep(for: .milliseconds(250))
        try attachPanel(gallery, name: "KaomojiImported")
        windows.show(.about) { XCTFail("Should reuse one window"); return content }
        gallery.appearance = NSAppearance(named: .aqua)
        try await Task.sleep(for: .milliseconds(250))
        try attachPanel(gallery, name: "About")
        gallery.appearance = NSAppearance(named: .darkAqua)
        try await Task.sleep(for: .milliseconds(250))
        try attachPanel(gallery, name: "AboutDark")
        windows.show(.gallery) { XCTFail("Should reuse one window"); return content }
        XCTAssertEqual(model.query, "周末")
        XCTAssertEqual(model.selected, ids)
        XCTAssertEqual(model.pane, .paste)
        gallery.close()
        XCTAssertNil(windows.window)
        XCTAssertNil(windows.model)
        windows.show(.about) { content }
        XCTAssertTrue(windows.window !== gallery)
        XCTAssertEqual(windows.model?.page, .about)
    }

    func testKaomojiCardSingleAndDoubleClick() async throws {
        let f = try MediaFixture(self)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let model = GalleryModel(store: f.store, imports: ImportSession(), kaomojiPasteboard: board)
        let windows = AppWindows(autosaveName: nil)
        windows.show(.kaomoji) {
            GalleryView(model: model, shortcut: GlobalShortcut {}, indexing: IndexController(store: f.store),
                        pickFiles: { nil }, showReport: {})
        }
        let window = try XCTUnwrap(windows.window)
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(350))
        let first = try XCTUnwrap(model.kaomoji.first)
        let content = try XCTUnwrap(window.contentView)
        let grid = try XCTUnwrap(allScrollViews(content).first {
            $0.contentView.bounds.width > 600 && $0.contentView.bounds.height > 200 &&
                $0.convert($0.bounds, to: nil).maxY < window.frame.height - 140
        })
        let bounds = grid.convert(grid.bounds, to: nil)
        // Deliver only to this test window, never post mouse events to the system.
        func click(column: Int, count: Int = 1, flags: NSEvent.ModifierFlags = []) async throws {
            let x = LiquidLayout.contentLeading + 70 + CGFloat(column) * 165
            let point = NSPoint(x: x, y: bounds.maxY - 60)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point,
                    modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    clickCount: count, pressure: type == .leftMouseDown ? 1 : 0))
                NSApp.sendEvent(event)
            }
            try await Task.sleep(for: .milliseconds(60))
        }
        try await click(column: 0)
        XCTAssertEqual(model.kaomojiSelection, [first.id])
        XCTAssertNil(board.string(forType: .string))
        try await click(column: 0, count: 2)
        XCTAssertEqual(board.string(forType: .string), first.text)
        XCTAssertEqual(model.kaomojiFeedback, "已复制")
        try await click(column: 2, flags: .command)
        XCTAssertEqual(model.kaomojiSelection, [first.id, model.kaomoji[2].id])
        try await click(column: 0, flags: .shift)
        XCTAssertEqual(model.kaomojiSelection, Set(model.kaomoji.prefix(3).map(\.id)))
    }

    func testKaomojiWindowSelectionAndKeyboardRouting() async throws {
        let f = try MediaFixture(self)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let model = GalleryModel(store: f.store, imports: ImportSession(), kaomojiPasteboard: board)
        let windows = AppWindows(autosaveName: nil)
        windows.show(.kaomoji) {
            GalleryView(model: model, shortcut: GlobalShortcut {}, indexing: IndexController(store: f.store),
                        pickFiles: { nil }, showReport: {})
        }
        let window = try XCTUnwrap(windows.window)
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(400))
        let first = try XCTUnwrap(model.kaomoji.first)
        func key(_ code: Int, _ text: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: false, keyCode: UInt16(code)))
        }
        let selectAll = try key(kVK_ANSI_A, "a", .command)
        let copy = try key(kVK_ANSI_C, "c", .command)
        let delete = try key(kVK_Delete, "\u{7f}")
        window.makeFirstResponder(nil)
        XCTAssertTrue(window.performKeyEquivalent(with: selectAll))
        XCTAssertEqual(model.kaomojiSelection.count, 24)
        XCTAssertTrue(window.performKeyEquivalent(with: copy))
        XCTAssertEqual(board.string(forType: .string), model.kaomoji.map(\.text).joined(separator: "\n"))
        window.sendEvent(try key(kVK_Escape, "\u{1b}"))
        XCTAssertTrue(model.kaomojiSelection.isEmpty)
        model.selectKaomoji(first.id, flags: [])
        model.selectKaomoji(model.kaomoji[3].id, flags: [.shift])
        XCTAssertTrue(window.performKeyEquivalent(with: copy))
        try await Task.sleep(for: .milliseconds(300))
        try attachPanel(window, name: "KaomojiSelected")
        window.sendEvent(delete)
        for _ in 0..<100 where model.kaomojiBusy { try await Task.sleep(for: .milliseconds(15)) }
        XCTAssertEqual(model.kaomoji.count, 20)
        XCTAssertEqual(model.index.kaomojiCount, 20)
        XCTAssertTrue(model.kaomojiSelection.isEmpty)
        try await Task.sleep(for: .milliseconds(250))
        try attachPanel(window, name: "KaomojiRestore")
        let editor = try XCTUnwrap(allScrollViews(try XCTUnwrap(window.contentView))
            .compactMap { $0.documentView as? NSTextView }.first { !$0.isFieldEditor })
        XCTAssertTrue(window.makeFirstResponder(editor))
        try await Task.sleep(for: .milliseconds(80))
        model.selectKaomoji(model.kaomoji[0].id, flags: [])
        _ = window.performKeyEquivalent(with: selectAll)
        _ = window.performKeyEquivalent(with: delete)
        XCTAssertEqual(model.kaomojiSelection.count, 1)
        XCTAssertFalse(model.kaomojiBusy)
        window.makeFirstResponder(nil)
        window.sendEvent(try key(kVK_ForwardDelete, "\u{f728}", .function))
        for _ in 0..<100 where model.kaomojiBusy { try await Task.sleep(for: .milliseconds(15)) }
        XCTAssertEqual(model.kaomoji.count, 19)
        model.page = .gallery
        XCTAssertFalse(window.performKeyEquivalent(with: delete))
    }

    func testGalleryToolbarTagsSidebarAndTagEditor() async throws {
        let f = try MediaFixture(self)
        let role = try await f.store.saveGroup(title: "呆猫", icon: "cat.fill")
        var ids: [String] = []
        for index in 0..<24 {
            let url = try f.image("表情-\(index).png", kind: .png, width: 160, height: 160, variant: index * 20)
            _ = try await f.store.importFile(url, groupID: index < 5 ? role : nil)
        }
        let imported = try await f.store.testSnapshot()
        ids = imported.entries.map(\.id)
        try await f.store.edit(Set(ids.prefix(2)), .tags(["开心"], remove: false))
        try await f.store.edit([ids[2]], .tags(["开心"], remove: false))
        try await f.store.edit([ids[0], ids[2]], .tags(["周末"], remove: false))
        try await f.store.edit([ids[5]], .tags(["旅行"], remove: false))

        let model = GalleryModel(store: f.store, imports: ImportSession())
        let windows = AppWindows(autosaveName: nil)
        let content = GalleryView(model: model, shortcut: GlobalShortcut {}, indexing: IndexController(store: f.store),
                                  pickFiles: { nil }, showReport: {})
        windows.show(.gallery) { content }
        let window = try XCTUnwrap(windows.window)
        defer { windows.window?.close() }
        window.appearance = NSAppearance(named: .aqua)
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(model.index.tags.map(\.name), ["开心", "周末", "旅行"])
        XCTAssertEqual(model.index.tags.first { $0.name == "开心" }?.count, 3)
        print("TOOLBAR_NORMAL", window.toolbar?.items.count ?? -1, window.toolbar?.items.map { $0.itemIdentifier.rawValue } ?? [], "title", window.title)
        XCTAssertFalse(window.toolbar?.items.isEmpty ?? true)
        try attachPanel(window, name: "GalleryToolbar")

        // Scroll the grid behind the native toolbar; glass capsules should sit over it.
        if let scroll = allScrollViews(try XCTUnwrap(window.contentView)).first(where: {
            $0.contentView.bounds.width > 600 && ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height
        }), let document = scroll.documentView {
            let target = min(260, max(0, document.bounds.height - scroll.contentView.bounds.height))
            scroll.contentView.scroll(to: NSPoint(x: 0, y: target))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await Task.sleep(for: .milliseconds(350))
            try attachPanel(window, name: "GalleryToolbarScrolled")
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            try await Task.sleep(for: .milliseconds(200))
        } else {
            XCTFail("Gallery grid should be vertically scrollable")
        }

        model.selected = Set(ids.prefix(2))
        try await Task.sleep(for: .milliseconds(350))
        try attachPanel(window, name: "GalleryToolbarSelected")

        // Tag editing state: 开心 is all, 周末 is mixed (1 of 2 selected), 旅行 is none.
        model.beginTagEditing()
        for _ in 0..<200 where model.tagEditor == nil || !model.tagEditorVisible {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(model.tagEditorVisible)
        let editor = try XCTUnwrap(model.tagEditor)
        XCTAssertEqual(editor.entries.first { $0.name == "开心" }?.state, .all)
        XCTAssertEqual(editor.entries.first { $0.name == "周末" }?.state, .mixed)
        XCTAssertEqual(editor.entries.first { $0.name == "旅行" }?.state, TagEditorModel.CheckState.none)
        editor.search = "新标签"
        editor.newColor = .green
        editor.submit()
        let updateCount = editor.entries.count
        XCTAssertEqual(updateCount, 4)
        model.finishTagEditing(editor)
        model.tagEditorVisible = false
        for _ in 0..<200 {
            let latest = try? await f.store.libraryIndex()
            if latest?.tags.first(where: { $0.name == "新标签" })?.count == 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let index = try await f.store.libraryIndex()
        XCTAssertEqual(index.tags.first { $0.name == "新标签" }?.color, .green)
        XCTAssertEqual(index.tags.first { $0.name == "新标签" }?.count, 2)
        let selectedAgain = try await f.store.testSnapshot(scope: .tag("新标签"))
        XCTAssertEqual(Set(selectedAgain.entries.map(\.id)), Set(ids.prefix(2)))

        // Host the tag editor in its own window for a visual preview.
        let previewEditor = TagEditorModel(targetIDs: Set(ids.prefix(2)),
            data: try await f.store.tagEditorData(ids: Set(ids.prefix(2))))
        let preview = TagEditorView(model: model, editor: previewEditor)
        let tagWindow = AppWindows.makeWindow(preview, title: "标签", size: NSSize(width: 320, height: 400))
        defer { tagWindow.close() }
        tagWindow.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(400))
        try attachPanel(tagWindow, name: "TagEditor")

        // Clicking a tag in the sidebar filters the main content.
        model.open(.tag("开心"))
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(Set(model.items.map(\.id)), Set([ids[0], ids[1], ids[2]]))
    }

    func testDuplicatesViewGroupsAndSidebarCount() async throws {
        let f = try MediaFixture(self)
        let source = try f.image("重复-A.png", kind: .png, width: 160, height: 160, variant: 12)
        let copy1 = f.folder.appendingPathComponent("重复-B.png")
        let copy2 = f.folder.appendingPathComponent("重复-C.png")
        try FileManager.default.copyItem(at: source, to: copy1)
        try FileManager.default.copyItem(at: source, to: copy2)
        let group = try await f.store.saveGroup(title: "小豆泥", icon: "dog.fill")
        _ = try await f.store.importFile(source, groupID: group)
        _ = try await f.store.importFile(copy1)
        _ = try await f.store.importFile(copy2)
        let other = try f.image("另一组.jpg", kind: .jpeg, width: 120, height: 120, variant: 180)
        let otherCopy = f.folder.appendingPathComponent("另一组副本.jpg")
        try FileManager.default.copyItem(at: other, to: otherCopy)
        _ = try await f.store.importFile(other)
        _ = try await f.store.importFile(otherCopy)
        let snapshot = try await f.store.testSnapshot(scope: .all)
        let first = try XCTUnwrap(snapshot.entries.first)
        try await f.store.edit([first.id], .tags(["收藏组"], remove: false))
        try await f.store.edit([first.id], .favorite(true))

        let model = GalleryModel(store: f.store, imports: ImportSession())
        let windows = AppWindows(autosaveName: nil)
        let content = GalleryView(model: model, shortcut: GlobalShortcut {}, indexing: IndexController(store: f.store),
                                  pickFiles: { nil }, showReport: {})
        windows.show(.gallery) { content }
        let window = try XCTUnwrap(windows.window)
        defer { windows.window?.close() }
        model.open(.duplicates)
        for _ in 0..<400 where model.duplicateGroups.count != 2 || model.loading {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.duplicateGroups.count, 2)
        XCTAssertEqual(model.index.counts[.duplicates], 2)
        XCTAssertEqual(model.items.count, 5)
        window.appearance = NSAppearance(named: .aqua)
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(700))
        try attachPanel(window, name: "Duplicates")
    }

    func testDashboardRolesAndKaomojiShelf() async throws {
        let f = try MediaFixture(self)
        let cats = try await f.store.saveGroup(title: "呆猫", icon: "cat.fill")
        let beans = try await f.store.saveGroup(title: "小豆泥", icon: "dog.fill")
        for index in 0..<12 {
            let kind: MediaKind = index % 3 == 0 ? .gif : .png
            let url = try f.image("cat-\(index).\(kind.rawValue)", kind: kind,
                                  width: 180, height: 180, frames: kind == .gif ? 2 : 1, variant: index * 15)
            _ = try await f.store.importFile(url, groupID: cats)
        }
        for index in 0..<6 {
            let url = try f.image("bean-\(index).png", kind: .png, width: 180, height: 180, variant: 90 + index * 20)
            _ = try await f.store.importFile(url, groupID: beans)
        }
        _ = try await f.store.importKaomoji("(๑•᎑•๑)\n(*ˊᵕˋ*)ﾉ\n(｡•̀ᴗ-)✧\n(˶ᵔ ᵕ ᵔ˶)\n(o´ω｀o)\n(๑˃ᴗ˂)ﻭ\n( T_T)＼(^-^ )")
        let model = GalleryModel(store: f.store, imports: ImportSession())
        let windows = AppWindows(autosaveName: nil)
        let content = GalleryView(model: model, shortcut: GlobalShortcut {}, indexing: IndexController(store: f.store),
                                  pickFiles: { nil }, showReport: {})
        windows.show(.dashboard) { content }
        let window = try XCTUnwrap(windows.window)
        defer { windows.window?.close() }
        XCTAssertEqual(model.page, .dashboard)
        XCTAssertEqual(window.title, "主页")
        window.appearance = NSAppearance(named: .aqua)
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(900))
        try attachPanel(window, name: "Dashboard")
        window.appearance = NSAppearance(named: .darkAqua)
        try await Task.sleep(for: .milliseconds(350))
        try attachPanel(window, name: "DashboardDark")

        let root = try XCTUnwrap(window.contentView)
        // Scroll the dashboard so the kaomoji shelf is included in the preview.
        if let scroll = allScrollViews(root).first(where: { $0.contentView.bounds.width > 600 &&
            ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height }),
           let document = scroll.documentView {
            let bottom = max(0, document.bounds.height - scroll.contentView.bounds.height)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: bottom))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await Task.sleep(for: .milliseconds(350))
            try attachPanel(window, name: "DashboardKaomoji")
        } else {
            XCTFail("Dashboard should contain a vertically scrollable shelf")
        }
        windows.show(.gallery) { XCTFail("Should reuse one window"); return content }
        XCTAssertEqual(model.page, .gallery)
        XCTAssertFalse(window.title.isEmpty)
    }

    func testIndexSettingsWindow() async throws {
        let fixture = try MediaFixture(self)
        _ = try await fixture.imported(.gif)
        let indexing = IndexController(store: fixture.store)
        await indexing.setPaused(true)
        await indexing.waitUntilIdle()
        let model = GalleryModel(store: fixture.store, imports: ImportSession())
        model.page = .settings
        model.pane = .search
        let view = GalleryView(model: model, shortcut: GlobalShortcut {}, indexing: indexing,
                               pickFiles: { nil }, showReport: {})
        let size = NSSize(width: 900, height: 580)
        let settings = AppWindows.makeWindow(view, title: "设置", size: size)
        defer { settings.close() }
        settings.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(indexing.progress.paused)
        XCTAssertEqual(indexing.progress.pending, 1)
        XCTAssertEqual(settings.contentView?.bounds.size, size)
        try attachPanel(settings, name: "IndexSettings")
    }

    func testKaomojiDraftAndPanelEdges() async throws {
        let f = try MediaFixture(self)
        let model = PickerModel(library: try await f.store.load(), store: f.store)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let panel = PickerPanel(model: model, persistent: true, submit: { _, _ in XCTFail("Editor sent a message") },
                                openSettings: {})
        defer { panel.dismiss() }
        board.setString("(*ˊᵕˋ*)ﾉ\n(๑•᎑•๑)", forType: .string)
        let gallery = GalleryModel(store: f.store, imports: ImportSession())
        gallery.onKaomojiChange = { model.updateKaomoji($0) }
        model.activate(.kaomoji)
        XCTAssertFalse(panel.pasteImages(from: board))
        gallery.page = .kaomoji
        XCTAssertTrue(gallery.paste(from: board))
        XCTAssertEqual(gallery.draft, "(*ˊᵕˋ*)ﾉ\n(๑•᎑•๑)")
        XCTAssertEqual(model.results.count, 24)
        await gallery.saveDraft()
        XCTAssertTrue(gallery.draft.isEmpty)
        XCTAssertEqual(gallery.kaomoji.count, 26)
        XCTAssertEqual(model.results.count, 26)
        model.choose(.customKaomoji)
        XCTAssertEqual(model.selection?.text, "(*ˊᵕˋ*)ﾉ")
        panel.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertFalse(panel.hasShadow)
        XCTAssertFalse(panel.isOpaque)
        XCTAssertEqual(panel.backgroundColor, .clear)
        for style in [NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua] {
            panel.appearance = NSAppearance(named: style)
            try await Task.sleep(for: .milliseconds(200))
            let view = try XCTUnwrap(panel.contentView)
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let w = bitmap.pixelsWide - 1, h = bitmap.pixelsHigh - 1
            for (x,y) in [(0,0), (0,h), (w,0), (w,h), (w/2,0), (w/2,h), (0,h/2), (w,h/2)] {
                XCTAssertLessThan(try XCTUnwrap(bitmap.colorAt(x: x, y: y)).alphaComponent, 0.02)
            }
            try attachPanel(panel, name: "Panel-" + style.rawValue)
        }
    }

    private func allScrollViews(_ view: NSView) -> [NSScrollView] {
        if let scroll = view as? NSScrollView { return [scroll] }
        return view.subviews.flatMap { allScrollViews($0) }
    }

    private func attachPanel(_ panel: NSWindow, name: String) throws {
        let content = try XCTUnwrap(panel.contentView)
        let view = panel is NSPanel ? content : (content.superview ?? content)
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        // cacheDisplay omits the WindowServer backdrop. Supply a neutral surface for inspection.
        let rendered = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rendered))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            view.bounds.fill()
        }
        bitmap.draw(in: view.bounds, from: .zero, operation: .sourceOver, fraction: 1,
                    respectFlipped: false, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        let png = try XCTUnwrap(rendered.representation(using: .png, properties: [:]))
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
