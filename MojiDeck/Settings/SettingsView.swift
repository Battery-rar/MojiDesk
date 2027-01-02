import SwiftUI
import ServiceManagement

@MainActor
protocol LoginItem {
    var status: SMAppService.Status { get }
    func setEnabled(_ enabled: Bool) async throws
}

struct MainLoginItem: LoginItem {
    var status: SMAppService.Status { SMAppService.mainApp.status }

    func setEnabled(_ enabled: Bool) async throws {
        if enabled { try SMAppService.mainApp.register() }
        else { try await SMAppService.mainApp.unregister() }
    }
}

@MainActor @Observable
final class SettingsModel {
    static let interceptKey = "interceptSystemEmojiShortcut"
    private let login: any LoginItem
    private let cache: ThumbnailCache
    private let defaults: UserDefaults
    private let permissionStatus: () -> SystemShortcutInterceptor.PermissionStatus
    private(set) var status: SMAppService.Status
    private(set) var authorized = false
    private(set) var interceptEnabled = false
    private(set) var interceptPermission = SystemShortcutInterceptor.PermissionStatus(accessibility: false,
                                                                                      inputMonitoring: false)
    var permissionPrompt: SystemShortcutInterceptor.PermissionStatus?
    private(set) var updating = false
    private(set) var clearing = false
    private(set) var cacheSize: Int?
    var error: String?
    var requested: Bool { status == .enabled || status == .requiresApproval }

    init(login: any LoginItem = MainLoginItem(), cache: ThumbnailCache = .shared,
         defaults: UserDefaults = .standard,
         permissionStatus: @escaping () -> SystemShortcutInterceptor.PermissionStatus = {
             SystemShortcutInterceptor.permissionStatus
         }) {
        self.login = login
        self.cache = cache
        self.defaults = defaults
        self.permissionStatus = permissionStatus
        self.status = login.status
        self.interceptEnabled = defaults.bool(forKey: Self.interceptKey)
        self.interceptPermission = permissionStatus()
    }

    func refresh() async {
        status = login.status
        authorized = PasteService.authorized
        interceptPermission = permissionStatus()
        let saved = defaults.bool(forKey: Self.interceptKey)
        if saved && !interceptPermission.isAuthorized {
            // Permission was revoked or the preference predates authorization: fall back.
            defaults.set(false, forKey: Self.interceptKey)
            interceptEnabled = false
            NotificationCenter.default.post(name: .shortcutSettingsDidChange, object: nil)
        } else {
            interceptEnabled = saved
        }
        do { cacheSize = try await cache.diskBytes() }
        catch { self.error = error.localizedDescription }
    }

    func setIntercept(_ on: Bool) {
        interceptPermission = permissionStatus()
        if on && !interceptPermission.isAuthorized {
            permissionPrompt = interceptPermission
        } else {
            permissionPrompt = nil
        }
        let enabled = on && interceptPermission.isAuthorized
        defaults.set(enabled, forKey: Self.interceptKey)
        NotificationCenter.default.post(name: .shortcutSettingsDidChange, object: nil)
        // Installation may still fail after both preflight checks pass.
        interceptEnabled = defaults.bool(forKey: Self.interceptKey)
        if enabled && !interceptEnabled {
            error = "系统没有启用快捷键接管。请检查权限，退出并重新打开 MojiDeck 后再试。"
        }
    }

    func setLogin(_ on: Bool) async {
        guard !updating else { return }
        updating = true
        defer { status = login.status; updating = false }
        do { try await login.setEnabled(on) }
        catch { self.error = "登录项更新失败。请将 MojiDeck 放入「应用程序」后重试。\n\(error.localizedDescription)" }
    }

    func clearCache() async {
        guard !clearing else { return }
        clearing = true
        defer { clearing = false }
        do { try await cache.clear() }
        catch { self.error = "未能清空所有缩略图。\n\(error.localizedDescription)" }
        await refresh()
    }
}

enum SettingsPane: String, CaseIterable {
    case general = "通用"
    case paste = "粘贴与权限"
    case search = "搜索与索引"
    case storage = "存储"
    var icon: String {
        switch self {
        case .general: "gearshape"
        case .paste: "doc.on.clipboard"
        case .search: "text.viewfinder"
        case .storage: "internaldrive"
        }
    }
}

struct SettingsView: View {
    @Binding var pane: SettingsPane
    let shortcut: GlobalShortcut
    let indexing: IndexController
    @State private var model = SettingsModel()
    @AppStorage("imageSendMode") private var sendMode = SendMode.automatic
    @AppStorage("restoreClipboard") private var restore = true
    @AppStorage("shortcut") private var key = "M"
    @State private var confirm = false
    @State private var cleared = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker("设置分类", selection: $pane) {
                ForEach(SettingsPane.allCases, id: \.self) { option in
                    Label(option.rawValue, systemImage: option.icon).tag(option)
                }
            }
            .labelsHidden().pickerStyle(.segmented).controlSize(.large)
            .padding(.horizontal, 11).padding(.top, LiquidLayout.contentTop)
            Form {
                switch pane {
                case .general: general
                case .paste:
                    paste
                    GIFOutputSettings()
                case .search: IndexSettings(indexing: indexing)
                case .storage: storage
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .padding(.horizontal, 11)
        }
        .padding(.leading, LiquidLayout.contentLeading - 11)
        .padding(.trailing, LiquidLayout.contentTrailing - 11)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .task(id: pane) { await model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .shortcutSettingsDidChange)) { _ in
            Task { await model.refresh() }
        }
        .alert("清理所有缩略图缓存？", isPresented: $confirm) {
            Button("取消", role: .cancel) {}
            Button("清理", role: .destructive) {
                Task { await model.clearCache(); cleared = model.error == nil }
            }
        } message: { Text("原图和图库数据会保留。") }
        .alert("设置未完成", isPresented: Binding(get: { model.error != nil },
              set: { if !$0 { model.error = nil } })) {
            Button("好") { model.error = nil }
        } message: { Text(model.error ?? "") }
        .alert("需要系统权限", isPresented: Binding(get: { model.permissionPrompt != nil },
              set: { if !$0 { model.permissionPrompt = nil } })) {
            if let prompt = model.permissionPrompt {
                if prompt.missingInputMonitoring {
                    Button("打开输入监控设置") {
                        SystemShortcutInterceptor.openSystemSettings(for: .inputMonitoring)
                    }
                }
                if prompt.missingAccessibility {
                    Button("打开辅助功能设置") {
                        SystemShortcutInterceptor.openSystemSettings(for: .accessibility)
                    }
                }
            }
            Button("稍后", role: .cancel) {}
        } message: {
            Text("请在「系统设置 → 隐私与安全性」中为 MojiDeck 开启缺少的权限。macOS 26 请查看「辅助功能」，macOS 27 请查看「设备控制与数据访问」（Device Control and Data Access），并检查「输入监控」（Input Monitoring）。授权后回到这里重新开启接管。当前使用普通快捷键。")
        }
    }

    private var general: some View {
        Section("启动与快捷键") {
            Toggle(isOn: Binding(get: { model.requested }, set: { value in
                Task { await model.setLogin(value) }
            })) {
                Label("登录时启动 MojiDeck", systemImage: "power")
            }.disabled(model.updating)
            if model.status == .requiresApproval || model.status == .notFound {
                HStack {
                    Text(model.status == .requiresApproval ? "等待系统批准" : "系统未找到应用，请检查安装位置")
                    Spacer()
                    Button("打开登录项设置") { SMAppService.openSystemSettingsLoginItems() }
                }
            }
            Picker(selection: Binding(get: { key }, set: { value in
                guard let next = GlobalShortcut.Key(rawValue: value) else { return }
                if next == .globe && !SystemShortcutInterceptor.permissionStatus.isAuthorized {
                    model.error = "Globe 单键需要辅助功能和输入监控权限。请先在下方授权，或选择普通组合键。"
                    return
                }
                let previous = key
                key = value
                if !SystemShortcutInterceptor.shared.isRunning && !shortcut.register(next) {
                    key = previous
                    model.error = "该快捷键不可用，已保留原设置。"
                }
            })) {
                ForEach(GlobalShortcut.Key.allCases, id: \.rawValue) { option in
                    Text(option.title).tag(option.rawValue)
                }
            } label: { Label(model.interceptEnabled ? "备用快捷键" : "呼出面板", systemImage: "keyboard") }
            if shortcut.key == nil && !model.interceptEnabled {
                Text("快捷键未注册，请更换组合。").foregroundStyle(.orange)
            }
            Toggle(isOn: Binding(get: { model.interceptEnabled }, set: { model.setIntercept($0) })) {
                Label("接管系统 Control + Command + Space", systemImage: "command")
            }
            Text(model.interceptEnabled ? "已接管 ⌃⌘空格。关闭后恢复普通快捷键。" : "当前使用普通快捷键。开启后，⌃⌘空格将切换 MojiDeck 面板。")
                .font(.caption).foregroundStyle(.secondary)
            permissionRow("辅助功能 / 设备控制与数据访问", granted: model.interceptPermission.accessibility,
                          permission: .accessibility)
            permissionRow("输入监控", granted: model.interceptPermission.inputMonitoring, permission: .inputMonitoring)
            Text("想用 🌐 (fn) 呼出？在「系统设置 → 键盘 → 按下 🌐 键时」选择“不执行任何操作”，再将普通快捷键设为 Globe。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func permissionRow(_ name: String, granted: Bool,
                               permission: SystemShortcutInterceptor.Permission) -> some View {
        LabeledContent(name) {
            Label(granted ? "已授权" : "未授权", systemImage: granted ? "checkmark.circle" : "lock")
                .foregroundStyle(.secondary)
            Button("打开系统设置…") { SystemShortcutInterceptor.openSystemSettings(for: permission) }
        }
    }

    private var paste: some View {
        Section {
            Picker(selection: $sendMode) {
                ForEach(SendMode.allCases) { mode in Text(mode.rawValue).tag(mode) }
            } label: { Label("图片发送方式", systemImage: "photo") }
            Toggle(isOn: $restore) { Label("自动粘贴后恢复剪贴板", systemImage: "doc.on.clipboard") }
            LabeledContent {
                Text(model.authorized ? "已授权" : "未授权 · 仅复制").foregroundStyle(.secondary)
                Button("打开系统设置…") { PasteService.openPermissions() }
            } label: { Label("辅助功能", systemImage: "accessibility") }
        } footer: {
            Text("自动粘贴需要辅助功能权限。未授权时，选择表情会复制到剪贴板，可按 ⌘V 手动粘贴。")
        }
    }

    private var storage: some View {
        Section {
            LabeledContent {
                Text(model.cacheSize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "计算中…")
                    .foregroundStyle(.secondary)
                Button("清理缓存…") { confirm = true }.disabled(model.clearing)
            } label: { Label("缩略图缓存", systemImage: "internaldrive") }
        } header: { Text("存储") } footer: {
            Text(cleared ? "已清理。浏览图库时将按需重新生成缩略图。" : "仅清理内存和磁盘缩略图，保留原图、角色分组和标签。")
        }
    }
}
