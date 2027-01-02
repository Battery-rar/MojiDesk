import SwiftUI
import UniformTypeIdentifiers

enum GIFPolicy {
    static let defaultKey = "forceGIF"
    static let appsKey = "gifApplications"

    static func applications(_ data: Data?) -> [String: String] {
        guard let data else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    static func enabled(for bundleID: String?, defaults: UserDefaults) -> Bool {
        let apps = applications(defaults.data(forKey: appsKey))
        let listed = bundleID.map { apps[$0] != nil } ?? false
        return defaults.bool(forKey: defaultKey) != listed
    }
}

struct GIFOutputSettings: View {
    @AppStorage(GIFPolicy.defaultKey) private var force = false
    @AppStorage(GIFPolicy.appsKey) private var data = Data()
    @State private var running: [String: String] = [:]
    @State private var choosing = false
    @State private var invalid = false
    private var apps: [String: String] { GIFPolicy.applications(data) }

    var body: some View {
        Section {
            Toggle(isOn: $force) {
                Label("输出时强制转为 GIF", systemImage: "photo.stack")
            }
            HStack {
                Text(force ? "以下 App 不强制转换" : "仅对以下 App 强制转换")
                Spacer()
                Button("运行中的 App…") {
                    running = [:]
                    for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
                        guard let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier else { continue }
                        running[id] = app.localizedName ?? id
                    }
                    choosing = true
                }
                .popover(isPresented: $choosing) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            if running.isEmpty { Text("没有可选的 App").foregroundStyle(.secondary) }
                            ForEach(sortedIDs(running), id: \.self) { id in
                                Button {
                                    add([id: running[id] ?? id])
                                    choosing = false
                                } label: {
                                    HStack {
                                        appLabel(id, name: running[id] ?? id)
                                        Spacer()
                                        if apps[id] != nil { Image(systemName: "checkmark") }
                                    }.contentShape(.rect)
                                }.buttonStyle(.plain).disabled(apps[id] != nil)
                            }
                        }.padding()
                    }.frame(width: 320, height: 260)
                }
                Button("选择 App 位置…", action: chooseFiles)
            }
            ForEach(sortedIDs(apps), id: \.self) { id in
                HStack {
                    appLabel(id, name: apps[id] ?? id)
                    Spacer()
                    Button("移除 \(apps[id] ?? id)", systemImage: "minus.circle") {
                        var updated = apps
                        updated.removeValue(forKey: id)
                        save(updated)
                    }.labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
        } footer: {
            Text("规则按呼出面板时的前台 App 生效。强制转换优先于图片发送方式，仅输出 GIF，已有动图保留原始帧。")
        }
        .alert("部分项目缺少有效的 App 标识，已跳过。", isPresented: $invalid) { Button("好") {} }
    }

    private func appLabel(_ id: String, name: String) -> some View {
        HStack {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 28, height: 28)
            }
            VStack(alignment: .leading) {
                Text(name).lineLimit(1)
                Text(id).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private func sortedIDs(_ entries: [String: String]) -> [String] {
        entries.keys.sorted { (entries[$0] ?? $0).localizedStandardCompare(entries[$1] ?? $1) == .orderedAscending }
    }

    private func save(_ entries: [String: String]) {
        if let encoded = try? JSONEncoder().encode(entries) { data = encoded }
    }

    private func add(_ entries: [String: String]) {
        save(apps.merging(entries) { _, updated in updated })
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.prompt = "添加"
        guard panel.runModal() == .OK else { return }
        var additions = [String: String]()
        for url in panel.urls {
            guard let id = Bundle(url: url)?.bundleIdentifier, !id.isEmpty else { invalid = true; continue }
            additions[id] = url.deletingPathExtension().lastPathComponent
        }
        add(additions)
    }
}
