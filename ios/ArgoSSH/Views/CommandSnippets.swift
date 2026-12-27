import SwiftUI

/// 命令片段：常用命令存本机，终端内点按插入（不自动回车），
/// 长按可直接执行/编辑/删除。纳入备份与恢复（terminal.snippets.v1）。
struct CommandSnippet: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var command: String
}

@MainActor
final class CommandSnippetStore: ObservableObject {
    static let defaultsKey = "terminal.snippets.v1"
    @Published private(set) var snippets: [CommandSnippet] = []
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([CommandSnippet].self, from: data) {
            snippets = decoded
        }
    }

    func add(title: String, command: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let c = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !c.isEmpty else { return }
        snippets.append(CommandSnippet(title: t, command: c))
        save()
    }

    func update(_ snippet: CommandSnippet) {
        let t = snippet.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let c = snippet.command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !c.isEmpty,
              let index = snippets.firstIndex(where: { $0.id == snippet.id }) else { return }
        snippets[index].title = t
        snippets[index].command = c
        save()
    }

    func delete(_ snippet: CommandSnippet) {
        snippets.removeAll { $0.id == snippet.id }
        save()
    }

    func move(from source: IndexSet, to destination: Int) {
        snippets.move(fromOffsets: source, toOffset: destination)
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(snippets) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }

    /// 插入终端的字节：括号粘贴包裹，多行命令不会逐行误执行，
    /// 插入后由用户检查再回车。执行则在粘贴后补回车。
    static func payload(command: String, execute: Bool) -> Data {
        let body = command.replacingOccurrences(of: "\r\n", with: "\n")
        var text = "\u{1B}[200~\(body)\u{1B}[201~"
        if execute { text += "\r" }
        return Data(text.utf8)
    }
}

struct CommandSnippetListView: View {
    @ObservedObject var store: CommandSnippetStore
    var isConnected: Bool
    var onInsert: (CommandSnippet, Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var editing: CommandSnippet?
    @State private var adding = false
    @State private var search = ""

    private var visible: [CommandSnippet] {
        guard !search.isEmpty else { return store.snippets }
        return store.snippets.filter {
            $0.title.localizedCaseInsensitiveContains(search)
                || $0.command.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.snippets.isEmpty {
                    ContentUnavailableView(
                        "还没有命令片段",
                        systemImage: "chevron.left.forwardslash.chevron.right",
                        description: Text("点右上角 + 添加常用命令，之后在终端里点按插入。"))
                } else {
                    List {
                        ForEach(visible) { snippet in
                            Button {
                                onInsert(snippet, false)
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(snippet.title)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Text(snippet.command)
                                        .font(.subheadline.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .padding(.vertical, 4)
                            }
                            .contextMenu {
                                Button {
                                    onInsert(snippet, false)
                                    dismiss()
                                } label: { Label("插入终端", systemImage: "text.insert") }
                                Button {
                                    onInsert(snippet, true)
                                    dismiss()
                                } label: { Label("插入并执行", systemImage: "play.fill") }
                                Button { editing = snippet } label: {
                                    Label("编辑", systemImage: "pencil")
                                }
                                Button(role: .destructive) {
                                    store.delete(snippet)
                                } label: { Label("删除", systemImage: "trash") }
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) { store.delete(snippet) } label: {
                                    Label("删除", systemImage: "trash")
                                }
                                Button { editing = snippet } label: {
                                    Label("编辑", systemImage: "pencil")
                                }
                            }
                        }
                        .onMove { source, destination in
                            if search.isEmpty { store.move(from: source, to: destination) }
                        }
                    }
                    .searchable(text: $search, prompt: "搜索片段")
                }
            }
            .navigationTitle("命令片段")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !store.snippets.isEmpty { EditButton() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { adding = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("新增命令片段")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Text(isConnected
                     ? "点按插入终端（不自动回车，检查后再按回车）；长按可直接执行。"
                     : "终端未连接，插入不会发送。先连接服务器再插入。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(10)
            }
            .sheet(isPresented: $adding) {
                CommandSnippetEditor(title: "", command: "") { t, c in
                    store.add(title: t, command: c)
                }
            }
            .sheet(item: $editing) { snippet in
                CommandSnippetEditor(title: snippet.title, command: snippet.command) { t, c in
                    var updated = snippet
                    updated.title = t
                    updated.command = c
                    store.update(updated)
                }
            }
        }
    }
}

struct CommandSnippetEditor: View {
    @State var title: String
    @State var command: String
    var onSave: (String, String) -> Void
    @Environment(\.dismiss) private var dismiss

    private var valid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("标题") {
                    TextField("例如：查看节点信息", text: $title)
                }
                Section("命令") {
                    TextEditor(text: $command)
                        .font(.body.monospaced())
                        .frame(minHeight: 120)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                Section {
                    Text("片段只存本机并随备份迁移。命令里不要写密码、令牌等凭据。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("命令片段")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(title, command)
                        dismiss()
                    }
                    .disabled(!valid)
                }
            }
        }
    }
}
