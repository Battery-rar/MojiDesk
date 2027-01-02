import SwiftUI

enum Notice: String, CaseIterable, Identifiable {
    case components = "随包组件与隐私"
    case model = "模型与词表"
    case project = "MojiDeck 源码"
    case upstream = "Chinese-CLIP 源码"
    case apache = "Apache 2.0"

    var id: Self { self }
    var resource: String {
        switch self {
        case .components: "Components"
        case .model: "Model-Attribution"
        case .project: "MojiDeck-LICENSE"
        case .upstream: "ChineseCLIP-LICENSE"
        case .apache: "Apache-2.0"
        }
    }

    func read(bundle: Bundle = .main) throws -> String {
        guard let url = bundle.url(forResource: resource, withExtension: "txt") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    static func version(_ bundle: Bundle = .main) -> String {
        let info = bundle.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "版本 \(version)（\(build)）"
    }
}

struct AboutView: View {
    @State private var selection: Notice = .components
    @State private var search = ""
    @State private var index = 0
    @State private var copied = false
    @FocusState private var finding: Bool
    private static let documents = Dictionary(uniqueKeysWithValues: Notice.allCases.map {
        ($0, (try? $0.read()) ?? "无法加载资源 \($0.resource).txt")
    })

    var body: some View {
        let document = Self.documents[selection, default: ""]
        let matches = Self.matches(in: document, query: search)
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 76, height: 76)
                VStack(alignment: .leading, spacing: 4) {
                    Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "MojiDeck")
                        .font(.system(size: 29, weight: .bold))
                    Text(Notice.version() + "  ·  Battery-rar").foregroundStyle(.secondary)
                }
                Spacer()
                Link(destination: URL(string: "https://github.com/Battery-rar/MojiDesk")!) {
                    Label("项目仓库", systemImage: "arrow.up.right.square")
                }
            }
            HStack {
                Picker("许可与声明", selection: $selection) {
                    ForEach(Notice.allCases) { Text($0.rawValue).tag($0) }
                }.labelsHidden().fixedSize()
                Spacer()
                TextField("在本文中查找", text: $search)
                    .focused($finding).frame(maxWidth: 190)
                    .onSubmit { advance(1, count: matches.count) }
                if !search.isEmpty {
                    Text("\(matches.isEmpty ? 0 : index + 1)/\(matches.count)").monospacedDigit()
                    Button("上一处", systemImage: "chevron.up") { advance(-1, count: matches.count) }
                        .disabled(matches.isEmpty).labelStyle(.iconOnly)
                    Button("下一处", systemImage: "chevron.down") { advance(1, count: matches.count) }
                        .disabled(matches.isEmpty).labelStyle(.iconOnly)
                }
            }
            NoticeText(text: document, match: matches.indices.contains(index) ? matches[index] : nil)
                .clipShape(.rect(cornerRadius: 10))
            HStack {
                Text("本地文档 · 可选择文字复制").foregroundStyle(.secondary)
                Spacer()
                Button(copied ? "已复制" : "复制全文", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(document, forType: .string)
                }
            }
        }
        .padding(.leading, LiquidLayout.contentLeading)
        .padding(.trailing, LiquidLayout.contentTrailing)
        .padding(.top, LiquidLayout.contentTop)
        .padding(.bottom, LiquidLayout.contentBottom)
        .onChange(of: selection) { index = 0; copied = false }
        .onChange(of: search) { index = 0 }
        .background {
            Button("查找") { finding = true }.keyboardShortcut("f").hidden()
        }
    }

    static func matches(in text: String, query: String) -> [NSRange] {
        guard !query.isEmpty else { return [] }
        let source = text as NSString
        var cursor = 0
        var results = [NSRange]()
        while cursor < source.length {
            let range = source.range(of: query, options: .caseInsensitive,
                                     range: NSRange(location: cursor, length: source.length - cursor))
            guard range.location != NSNotFound, range.length > 0 else { break }
            results.append(range)
            cursor = NSMaxRange(range)
        }
        return results
    }

    private func advance(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        index = (index + count + delta) % count
    }
}

private struct NoticeText: NSViewRepresentable {
    let text: String
    let match: NSRange?

    func makeNSView(context: Context) -> NSScrollView {
        let view = NSTextView.scrollableTextView()
        if let editor = view.documentView as? NSTextView {
            editor.isEditable = false
            editor.isSelectable = true
            editor.isRichText = false
            editor.font = .systemFont(ofSize: 14)
            editor.textContainerInset = NSSize(width: 14, height: 14)
            editor.textColor = .textColor
            editor.backgroundColor = .textBackgroundColor
        }
        return view
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        guard let editor = view.documentView as? NSTextView else { return }
        if editor.string != text {
            editor.string = text
            editor.scrollToBeginningOfDocument(nil)
        }
        guard let layout = editor.layoutManager else { return }
        layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: editor.textStorage?.length ?? 0))
        if let match {
            layout.addTemporaryAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.48),
                                         forCharacterRange: match)
            editor.scrollRangeToVisible(match)
        }
    }
}
