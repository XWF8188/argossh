import SwiftUI

// MARK: - MCP 服务器管理（设置页 AI 区）

struct AIMCPServersView: View {
    @EnvironmentObject private var ai: AIStore
    @State private var editing: AIMCPServerConfig?
    @State private var isAdding = false

    var body: some View {
        ScrollView {
            LazyVStack(spacing: GlassTheme.cardSpacing) {
                GlassCard {
                    Text("为 AI 提供外部工具。启用后可在 AI 聊天中调用，调用前弹窗确认，结果脱敏后返回。计划模式不调用。")
                        .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if ai.mcpServers.isEmpty {
                    GlassCard {
                        Text("尚未添加 MCP 服务器。点右上角 + 添加。")
                            .foregroundStyle(GlassTheme.readableSecondary)
                    }
                }
                ForEach(ai.mcpServers) { server in
                    GlassCard {
                        HStack(spacing: 12) {
                            Image(systemName: "puzzlepiece.extension.fill")
                                .foregroundStyle(server.isEnabled
                                                 ? GlassTheme.accent
                                                 : GlassTheme.readableSecondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(server.name).font(.headline)
                                Text(verbatim: server.url)
                                    .font(.caption)
                                    .foregroundStyle(GlassTheme.readableSecondary)
                                    .lineLimit(1).minimumScaleFactor(0.6)
                                Text(server.isEnabled ? "已启用，工具可供 AI 调用" : "已停用，工具不可用")
                                    .font(.caption2)
                                    .foregroundStyle(GlassTheme.readableSecondary)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { server.isEnabled },
                                set: { ai.setMCPServerEnabled(server, enabled: $0) }
                            ))
                            .labelsHidden()
                            .tint(GlassTheme.accent)
                            Button { editing = server } label: {
                                Image(systemName: "square.and.pencil")
                            }
                            .buttonStyle(.glass)
                            .accessibilityLabel("编辑 MCP 服务器")
                        }
                    }
                }
                Text("仅支持 Streamable HTTP。不支持 stdio、旧版 SSE、OAuth。直连，不走 SOCKS5 代理。")
                    .font(.footnote)
                    .foregroundStyle(GlassTheme.readableSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, GlassTheme.pagePadding)
            .padding(.vertical, GlassTheme.cardSpacing)
        }
        .glassPage()
        .navigationTitle("MCP 服务器")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { isAdding = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("添加 MCP 服务器")
            }
        }
        .sheet(isPresented: $isAdding) {
            AIMCPServerEditView(
                server: AIMCPServerConfig(name: "", url: "https://"), isNew: true)
        }
        .sheet(item: $editing) { server in
            AIMCPServerEditView(server: server, isNew: false)
        }
    }
}

struct AIMCPServerEditView: View {
    @EnvironmentObject private var ai: AIStore
    @Environment(\.dismiss) private var dismiss
    @State var server: AIMCPServerConfig
    let isNew: Bool
    @State private var token: String = ""
    @State private var showToken = false
    @State private var status: String?
    @State private var statusIsError = false
    @State private var busy = false
    @State private var confirmDelete = false

    private var validationError: String? {
        AIMCPValidation.error(name: server.name, url: server.url,
                              existing: ai.mcpServers, excludingID: server.id)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: GlassTheme.cardSpacing) {
                    GlassCard(title: "MCP 服务器") {
                        VStack(spacing: 10) {
                            TextField("名称，如 我的工具箱", text: $server.name)
                                .glassField()
                            Text("名称用于标识工具来源，不可重名。")
                                .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            TextField("地址（Streamable HTTP），如 https://example.com/mcp",
                                      text: $server.url)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .glassField()
                            Text("填写完整端点地址。公网请使用 https；http 仅限可信局域网。")
                                .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            HStack(spacing: 8) {
                                if showToken {
                                    TextField("令牌（可空，只存 Keychain）", text: $token)
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                        .glassField()
                                } else {
                                    SecureField("令牌（可空，只存 Keychain）", text: $token)
                                        .glassField()
                                }
                                Button { showToken.toggle() } label: {
                                    Image(systemName: showToken ? "eye.slash" : "eye")
                                }
                                .buttonStyle(.glass)
                                .accessibilityLabel(showToken ? "隐藏令牌" : "显示令牌")
                            }
                            Text("需鉴权时填写。仅存 Keychain，不发给 AI。")
                                .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Toggle("启用（工具提供给 AI）", isOn: $server.isEnabled)
                                .tint(GlassTheme.accent)
                            Text("停用后不连接该服务器，工具不可用；配置与令牌保留。")
                                .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    GlassCard(title: "测试连接") {
                        VStack(alignment: .leading, spacing: 8) {
                            Button {
                                Task { await test() }
                            } label: {
                                Label("测试连接",
                                      systemImage: "bolt.horizontal.circle")
                            }
                            .buttonStyle(.glass)
                            .disabled(busy || validationError != nil)
                            Text("使用当前地址与令牌连接并获取工具列表，失败时注明原因。")
                                .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                            if busy { ProgressView() }
                            if let status {
                                Text(status)
                                    .font(.footnote)
                                    .foregroundStyle(statusIsError
                                                     ? GlassTheme.statusRed
                                                     : GlassTheme.readableSecondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    if let error = validationError {
                        GlassCard {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .font(.footnote).foregroundStyle(GlassTheme.statusRed)
                        }
                    }
                    if !isNew {
                        Button(role: .destructive) { confirmDelete = true } label: {
                            Label("删除 MCP 服务器", systemImage: "trash")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                    }
                }
                .padding(.horizontal, GlassTheme.pagePadding)
                .padding(.vertical, GlassTheme.cardSpacing)
            }
            .glassPage()
            .navigationTitle(isNew ? "添加 MCP 服务器"
                                   : (server.name.isEmpty ? "MCP 服务器" : server.name))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(validationError != nil)
                }
            }
            .confirmationDialog("删除这台 MCP 服务器？", isPresented: $confirmDelete,
                                titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    ai.deleteMCPServer(server)
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("同时删掉 Keychain 里存的令牌。聊天记录里已有的工具卡片不受影响。")
            }
            .onAppear {
                if token.isEmpty { token = ai.mcpToken(for: server) }
            }
        }
    }

    private func test() async {
        busy = true
        defer { busy = false }
        var candidate = server
        candidate.name = server.name.trimmingCharacters(in: .whitespaces)
        candidate.url = server.url.trimmingCharacters(in: .whitespaces)
        do {
            let tools = try await ai.testMCPServer(candidate, token: token)
            statusIsError = false
            status = tools.isEmpty
                ? "✓ 连接成功，但这台服务器没提供任何工具（tools/list 为空）。"
                : "✓ 连接成功，共 \(tools.count) 个工具："
                    + tools.map(\.name).joined(separator: "、")
        } catch {
            statusIsError = true
            status = "✗ 连接失败：\(error.localizedDescription)"
        }
    }

    private func save() {
        if let error = ai.upsertMCPServer(server) {
            statusIsError = true
            status = error
            return
        }
        ai.setMCPToken(token, for: server)
        dismiss()
    }
}
