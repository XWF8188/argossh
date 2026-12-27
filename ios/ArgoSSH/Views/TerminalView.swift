import SwiftUI

/// SSH 终端页（v1.1.0）：手动输入命令在所选服务器执行。
/// 名实说明：每条命令单独 SSH 连接执行（非 PTY 长连接），
/// 工作目录用 pwd 标记跨命令保持；Ctrl+C = 断开当前命令连接
/// （服务器上进程可能继续），不是向 PTY 发 SIGINT。界面明示。
/// 危险命令走与 AI 相同的 AIDestructiveGuard 红色二次确认，
/// 不可逆黑名单命令直接拦截（与 AI 工具同一标准）。
@MainActor
final class TerminalSession: ObservableObject {
    @Published var output: String = ""
    @Published var isRunning = false
    @Published var cwd: String = "~"
    @Published private(set) var history: [String] = []

    private var task: Task<Void, Never>?
    private let historyKey = "terminal.history.v1"
    private static let pwdMarker = "__ARGOSSH_PWD__"

    init() {
        history = UserDefaults.standard.stringArray(forKey: historyKey) ?? []
    }

    func clear() { output = "" }

    func interrupt() {
        guard isRunning else { return }
        task?.cancel()
        append("\n^C（已断开当前命令连接，服务器上进程可能还在跑）\n")
    }

    func run(command raw: String, server: ServerProfile) {
        let command = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty, !isRunning else { return }
        if command == "clear" { clear(); record(command); return }
        record(command)
        append("\n\(server.username)@\(server.displayName):\(cwd)$ \(command)\n")
        isRunning = true
        // 跨命令保持工作目录：先 cd 到记录的 cwd，执行后打印 pwd 标记回收
        let wrapped = "cd \(CommandBuilder.shellQuoted(cwd == "~" ? "$HOME" : cwd)) 2>/dev/null; "
            + "{ \(command); }; echo \(Self.pwdMarker):$(pwd)"
        // cd 目标含 $HOME 时不能加引号，单独处理
        let finalCommand = cwd == "~"
            ? "{ \(command); }; echo \(Self.pwdMarker):$(pwd)"
            : wrapped
        task = Task { [weak self] in
            guard let self else { return }
            var buffer = ""
            for await event in SSHService.run(server: server, command: finalCommand) {
                if Task.isCancelled { break }
                switch event {
                case .log(let text):
                    buffer += text
                    // 标记行不显示，回收 cwd
                    if let range = buffer.range(of: "\(Self.pwdMarker):") {
                        let before = String(buffer[..<range.lowerBound])
                        let after = String(buffer[range.upperBound...])
                        if let newline = after.firstIndex(of: "\n") {
                            let newCwd = String(after[..<newline])
                                .trimmingCharacters(in: .whitespaces)
                            if !newCwd.isEmpty { self.cwd = newCwd }
                            buffer = String(after[newline...].dropFirst())
                        } else {
                            buffer = ""
                            self.cwd = after.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                        if !before.isEmpty { self.append(before) }
                        if !buffer.isEmpty { self.append(buffer); buffer = "" }
                    } else if buffer.count > 4096 {
                        self.append(buffer); buffer = ""
                    }
                case .notice:
                    break
                case .finished:
                    if !buffer.isEmpty { self.append(buffer); buffer = "" }
                case .failed(let message):
                    if !buffer.isEmpty { self.append(buffer); buffer = "" }
                    self.append("[\(message)]\n")
                }
            }
            self.isRunning = false
        }
    }

    private func append(_ text: String) {
        output += text
        // 输出上限防内存膨胀，保留尾部
        if output.count > 200_000 {
            output = String(output.suffix(150_000))
        }
    }

    private func record(_ command: String) {
        history.removeAll { $0 == command }
        history.insert(command, at: 0)
        history = Array(history.prefix(100))
        UserDefaults.standard.set(history, forKey: historyKey)
    }
}

struct TerminalView: View {
    @StateObject private var store = ServerStore()
    @StateObject private var session = TerminalSession()
    @State private var selectedID: UUID?
    @State private var input: String = ""
    @State private var historyIndex: Int?
    @State private var pendingDangerous: String?
    @State private var dangerStep = 0
    @FocusState private var inputFocused: Bool

    /// 固定服务器（从部署页进入时传入）；nil = 终端标签页自选
    var fixedServer: ServerProfile?

    private var server: ServerProfile? {
        if let fixedServer { return fixedServer }
        return store.servers.first { $0.id == selectedID } ?? store.servers.first
    }

    var body: some View {
        VStack(spacing: 10) {
            if fixedServer == nil {
                serverPicker
            }
            outputView
            shortcutBar
            inputBar
            Text("每条命令单独连接执行，工作目录自动保持；Ctrl+C 断开当前命令。危险命令二次确认。")
                .font(.caption2)
                .foregroundStyle(GlassTheme.readableSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(GlassTheme.pagePadding)
        .glassPage()
        .navigationTitle("终端")
        .navigationBarTitleDisplayMode(.inline)
        .alert("危险命令确认", isPresented: Binding(
            get: { pendingDangerous != nil },
            set: { if !$0 { pendingDangerous = nil; dangerStep = 0 } }
        )) {
            if dangerStep == 0 {
                Button("我看清了，继续", role: .destructive) { dangerStep = 1 }
            } else {
                Button("再次确认，执行", role: .destructive) {
                    if let command = pendingDangerous, let server {
                        session.run(command: command, server: server)
                        input = ""
                    }
                    pendingDangerous = nil; dangerStep = 0
                }
            }
            Button("取消", role: .cancel) { pendingDangerous = nil; dangerStep = 0 }
        } message: {
            Text(dangerMessage)
        }
    }

    private var dangerMessage: String {
        guard let command = pendingDangerous else { return "" }
        let warnings = AIDestructiveGuard.warnings(for: command)
        return "这条命令可能造成破坏：\n\(command)\n"
            + warnings.map { "· \($0)" }.joined(separator: "\n")
            + (dangerStep == 0 ? "\n确认要执行吗？" : "\n最后确认：真的执行？")
    }

    private var serverPicker: some View {
        GlassCard {
            if store.servers.isEmpty {
                Text("还没有服务器，先在服务器页添加。")
                    .foregroundStyle(GlassTheme.readableSecondary)
            } else {
                Picker("服务器", selection: Binding(
                    get: { server?.id },
                    set: { selectedID = $0 }
                )) {
                    ForEach(store.servers) { item in
                        Text("\(item.displayName)（\(item.username)@\(item.host):\(String(item.port))）")
                            .tag(Optional(item.id))
                    }
                }
                .pickerStyle(.menu)
            }
        }
    }

    private var outputView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(session.output.isEmpty
                     ? "输入命令后回车执行，例如 ls、df -h、cat ~/agsbx/sh.txt"
                     : session.output)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(session.output.isEmpty
                        ? Color.white.opacity(0.55) : Color(red: 0.62, green: 0.95, blue: 0.68))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(12)
                Color.clear.frame(height: 1).id("terminalBottom")
            }
            .background(Color.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 16))
            .onChange(of: session.output) { _, _ in
                withAnimation(.easeOut(duration: 0.15)) {
                    proxy.scrollTo("terminalBottom", anchor: .bottom)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var shortcutBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                shortcut("Ctrl+C") { session.interrupt() }
                shortcut("↑ 历史") { stepHistory(1) }
                shortcut("↓ 历史") { stepHistory(-1) }
                shortcut("清屏") { session.clear() }
                ForEach(["ls -la", "pwd", "df -h", "free -m", "uptime",
                         "cat ~/agsbx/sh.txt"], id: \.self) { cmd in
                    shortcut(cmd) { input = cmd; submit() }
                }
            }
        }
    }

    private func shortcut(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.caption.monospaced())
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(GlassTheme.barSurface, in: Capsule())
            .buttonStyle(.plain)
    }

    private var inputBar: some View {
        HStack(spacing: 8) {
            TextField(session.isRunning ? "执行中…" : "输入命令", text: $input)
                .font(.system(.body, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($inputFocused)
                .onSubmit { submit() }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(GlassTheme.barSurface, in: RoundedRectangle(cornerRadius: 12))
            Button {
                submit()
            } label: {
                Image(systemName: session.isRunning ? "hourglass" : "return")
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.glassProminent)
            .tint(GlassTheme.accent)
            .disabled(session.isRunning || server == nil
                      || input.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private func stepHistory(_ delta: Int) {
        guard !session.history.isEmpty else { return }
        let next: Int
        if let historyIndex {
            next = min(max(historyIndex + delta, -1), session.history.count - 1)
        } else {
            next = delta > 0 ? 0 : -1
        }
        historyIndex = next < 0 ? nil : next
        input = next < 0 ? "" : session.history[next]
    }

    private func submit() {
        let command = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty, let server, !session.isRunning else { return }
        historyIndex = nil
        if AIDestructiveGuard.isDestructive(command) {
            pendingDangerous = command
            dangerStep = 0
            return
        }
        session.run(command: command, server: server)
        input = ""
    }
}
