import SwiftUI
import Observation

extension TagColor {
    var color: Color {
        switch self {
        case .red: .red
        case .orange: .orange
        case .yellow: .yellow
        case .green: .green
        case .blue: .blue
        case .purple: .purple
        case .gray: .gray
        }
    }
}

@MainActor @Observable
final class TagEditorModel {
    enum CheckState: String {
        case none, mixed, all
    }

    struct Entry: Identifiable, Equatable {
        let id: String
        var name: String
        var color: TagColor
        let initialColor: TagColor
        let count: Int?
        let initial: CheckState
        var state: CheckState
        let isNew: Bool
    }

    let targetIDs: Set<String>
    var entries: [Entry]
    var search = ""
    var newColor: TagColor
    var committed = false

    init(targetIDs: Set<String>, data: TagEditorData) {
        self.targetIDs = targetIDs
        let total = targetIDs.count
        entries = data.tags.map { tag in
            let selected = data.selectedCounts[tag.name.lowercased()] ?? 0
            let initial: CheckState = selected == 0 ? .none : (selected >= total && total > 0 ? .all : .mixed)
            return Entry(id: tag.name.lowercased(), name: tag.name, color: tag.color,
                         initialColor: tag.color, count: tag.count, initial: initial,
                         state: initial, isNew: false)
        }
        newColor = TagColor.allCases[data.tags.count % TagColor.allCases.count]
    }

    var trimmedSearch: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    var filtered: [Entry] {
        guard !trimmedSearch.isEmpty else { return entries }
        return entries.filter { $0.name.localizedCaseInsensitiveContains(trimmedSearch) }
    }

    var canCreate: Bool {
        let name = trimmedSearch
        guard !name.isEmpty, name.count <= 32, !name.contains("\n"),
              !name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return false }
        return !entries.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    func toggle(_ entry: Entry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        switch entries[index].state {
        case .all: entries[index].state = .none
        case .none, .mixed: entries[index].state = .all
        }
    }

    func setColor(_ color: TagColor, for entry: Entry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index].color = color
    }

    @discardableResult
    func create(name raw: String, color: TagColor) -> Bool {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 32, !name.contains("\n"),
              !name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
              !entries.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return false }
        entries.append(Entry(id: name.lowercased(), name: name, color: color, initialColor: color,
                             count: nil, initial: .none, state: .all, isNew: true))
        search = ""
        if let index = TagColor.allCases.firstIndex(of: color) {
            newColor = TagColor.allCases[(index + 1) % TagColor.allCases.count]
        }
        return true
    }

    func submit() {
        let text = trimmedSearch
        guard !text.isEmpty else { return }
        if let existing = entries.first(where: { $0.name.caseInsensitiveCompare(text) == .orderedSame }) {
            toggle(existing)
            search = ""
        } else if canCreate {
            _ = create(name: text, color: newColor)
        }
    }

    func makeUpdate() -> TagEditorUpdate {
        var update = TagEditorUpdate()
        for entry in entries {
            if entry.isNew {
                update.newTags.append(TagInfo(name: entry.name, color: entry.color, count: 0))
                if entry.state == .all { update.additions.append(entry.name) }
                continue
            }
            if entry.color != entry.initialColor {
                update.colorChanges[entry.name] = entry.color
            }
            guard entry.state != entry.initial else { continue }
            switch entry.state {
            case .all: update.additions.append(entry.name)
            case .none: update.removals.append(entry.name)
            case .mixed: break
            }
        }
        return update
    }
}

struct TagEditorView: View {
    let model: GalleryModel
    @Bindable var editor: TagEditorModel
    @FocusState private var searching: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("标签").font(.headline)
                Spacer()
                Button("完成") { close() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            searchField
            colorPicker
            if editor.canCreate {
                Button {
                    editor.create(name: editor.trimmedSearch, color: editor.newColor)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus.circle.fill").foregroundStyle(.tint)
                        Text("创建“\(editor.trimmedSearch)”").lineLimit(1)
                        Spacer()
                        Circle().fill(editor.newColor.color)
                            .frame(width: 10, height: 10)
                            .overlay(Circle().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(.primary.opacity(0.045), in: .rect(cornerRadius: 9))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(editor.filtered) { entry in
                        TagEditorRow(editor: editor, entry: entry)
                    }
                }
            }
            .frame(maxHeight: 220)
            .overlay {
                if editor.filtered.isEmpty && !editor.canCreate {
                    Text("没有匹配的标签").font(.callout).foregroundStyle(.secondary)
                }
            }
            Text("更改会在关闭后自动保存")
                .font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(16)
        .frame(width: 320, height: 400)
        .onAppear { searching = true }
        .onDisappear { model.finishTagEditing(editor) }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索或输入新标签，回车创建", text: $editor.search)
                .textFieldStyle(.plain)
                .focused($searching)
                .onSubmit { editor.submit() }
            if !editor.search.isEmpty {
                Button("清空", systemImage: "xmark.circle.fill") { editor.search = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(.primary.opacity(0.06), in: .capsule)
    }

    private var colorPicker: some View {
        HStack(spacing: 7) {
            Text("新标签颜色").font(.caption).foregroundStyle(.secondary)
            ForEach(TagColor.allCases, id: \.self) { color in
                Button {
                    editor.newColor = color
                } label: {
                    Circle()
                        .fill(color.color)
                        .frame(width: 14, height: 14)
                        .overlay {
                            Circle().strokeBorder(.primary.opacity(editor.newColor == color ? 0.65 : 0.12),
                                                  lineWidth: editor.newColor == color ? 2 : 1)
                        }
                        .scaleEffect(editor.newColor == color ? 1.15 : 1)
                        .frame(width: 22, height: 22)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .help(color.title)
                .accessibilityLabel(color.title)
            }
            Spacer(minLength: 0)
        }
    }

    private func close() {
        model.finishTagEditing(editor)
        model.tagEditorVisible = false
    }
}

private struct TagEditorRow: View {
    @Bindable var editor: TagEditorModel
    let entry: TagEditorModel.Entry
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            Button {
                editor.toggle(entry)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: symbol)
                        .foregroundStyle(entry.state == .none ? Color.secondary : Color.accentColor)
                        .frame(width: 16)
                    Text(entry.name).lineLimit(1)
                    Spacer(minLength: 4)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if let count = entry.count {
                Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Menu {
                ForEach(TagColor.allCases, id: \.self) { color in
                    Button {
                        editor.setColor(color, for: entry)
                    } label: {
                        Label(color.title, systemImage: entry.color == color ? "checkmark.circle.fill" : "circle.fill")
                    }
                }
            } label: {
                Circle()
                    .fill(entry.color.color)
                    .frame(width: 12, height: 12)
                    .overlay(Circle().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
                    .frame(width: 24, height: 24)
                    .contentShape(.circle)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("更改颜色")
        }
        .padding(.horizontal, 8)
        .frame(height: 32)
        .background(.primary.opacity(hovered ? 0.045 : 0), in: .rect(cornerRadius: 8))
        .onHover { hovered = $0 }
    }

    private var symbol: String {
        switch entry.state {
        case .all: "checkmark.square.fill"
        case .mixed: "minus.square.fill"
        case .none: "square"
        }
    }
}
