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
    private let login: any LoginItem
    private let cache: ThumbnailCache
    private(set) var status: SMAppService.Status
    private(set) var authorized = false
    private(set) var updating = false
    private(set) var clearing = false
    private(set) var cacheSize: Int?
    var error: String?
    var requested: Bool { status == .enabled || status == .requiresApproval }

    init(login: any LoginItem = MainLoginItem(), cache: ThumbnailCache = .shared) {
        self.login = login
        self.cache = cache
        self.status = login.status
    }

    func refresh() async {
        status = login.status
        authorized = PasteService.authorized
        do { cacheSize = try await cache.diskBytes() }
        catch { self.error = error.localizedDescription }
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
    static let windowSize = NSSize(width: 756, height: 454)
    @State var pane: SettingsPane = .general
    let shortcut: GlobalShortcut
    let indexing: IndexController
    @State private var model = SettingsModel()
    @AppStorage("imageSendMode") private var sendMode = SendMode.automatic
    @AppStorage("restoreClipboard") private var restore = true
    @AppStorage("shortcut") private var key = "M"
    @State private var confirm = false
    @State private var cleared = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(SettingsPane.allCases, id: \.self) { option in
                    SidebarChoice(name: option.rawValue, active: pane == option, action: { pane = option }) {
                        Image(systemName: option.icon).foregroundStyle(.tint)
                    }
                }
                Spacer()
                HStack(spacing: 8) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 36, height: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("MojiDeck").font(.headline)
                        Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(.leading, 9).padding(.bottom, 4)
            }
            .modifier(WindowSidebar(width: 196))
            VStack(alignment: .leading, spacing: 0) {
                Text(pane.rawValue).font(.system(size: 29, weight: .bold))
                    .padding(.leading, 31).padding(.top, 49)
                Form {
                    switch pane {
                    case .general: general
                    case .paste: paste
                    case .search: IndexSettings(indexing: indexing)
                    case .storage: storage
                    }
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 11)
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .top)
        .task(id: pane) { await model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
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
                if let next = GlobalShortcut.Key(rawValue: value), shortcut.register(next) { key = value }
                else { model.error = "该快捷键不可用，已保留原设置。" }
            })) {
                ForEach(GlobalShortcut.Key.allCases, id: \.rawValue) { option in
                    Text(option.title).tag(option.rawValue)
                }
            } label: { Label("呼出面板", systemImage: "keyboard") }
            if shortcut.key == nil {
                Text("快捷键未注册，请更换组合。").foregroundStyle(.orange)
            }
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
