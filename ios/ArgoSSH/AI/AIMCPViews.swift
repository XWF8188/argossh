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
                    Text("为 AI 提供外部工具。启用后可在 AI 聊天中调用，调用前弹窗确认；发给服务器的参数先脱敏，结果脱敏后返回。计划模式不调用。公网地址强制 https；http 只允许本机与私网（局域网、Tailscale），私网 http 未加密，靠私网隔离与令牌鉴权。令牌只发给配置的那个确切地址。工具清单首次拉取时记录指纹，之后清单变化会先停用该服务器工具、等你在这里确认新清单。")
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
                        VStack(alignment: .leading, spacing: 8) {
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
                                    if AIMCPValidation.usesPrivateHTTP(url: server.url) {
                                        Text("私网 http（未加密，靠私网+令牌）")
                                            .font(.caption2)
                                            .foregroundStyle(GlassTheme.statusOrange)
                                    }
                                    Text(server.isEnabled ? "已启用，工具可供 AI 调用" : "已停用，工具不可用")
                                        .font(.caption2)
                                        .foregroundStyle(GlassTheme.readableSecondary)
                                    if let short = server.toolFingerprintShort {
                                        Text("已确认工具清单指纹 \(short)…（\(server.toolNames?.count ?? 0) 个工具）")
                                            .font(.caption2)
                                            .foregroundStyle(GlassTheme.readableSecondary)
                                    } else {
                                        Text("尚未记录工具清单指纹（首次拉取时记录）")
                                            .font(.caption2)
                                            .foregroundStyle(GlassTheme.readableSecondary)
                                    }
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
                            if server.hasPendingToolList {
                                AIMCPToolListChangeWarning(server: server)
                            }
                        }
                    }
                }
                Text("仅支持 Streamable HTTP。不支持 stdio、旧版 SSE、OAuth。直连，不走 SOCKS5 代理。服务器自报的只读标记不作数：破坏性按工具名与参数本机判定，确认档位不因自报而降低。")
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
                server: AIMCPServerConfig(name: "", url: "https://"), isNew: true,
                initialToken: "")
        }
        .sheet(item: $editing) { server in
            // 已存令牌直接传进编辑页初始值，不靠 onAppear 回填（回填时机
            // 不可靠时令牌框为空、测试误用空令牌、保存还会覆盖已存令牌）。
            AIMCPServerEditView(server: server, isNew: false,
                                initialToken: ai.mcpToken(for: server))
        }
    }
}

/// 工具清单变化警告：新旧工具名对照 + 接受/拒绝。确认前该服务器工具不放行。
struct AIMCPToolListChangeWarning: View {
    @EnvironmentObject private var ai: AIStore
    let server: AIMCPServerConfig

    private func namesText(_ names: [String]?) -> String {
        guard let names, !names.isEmpty else { return "（无工具）" }
        return names.joined(separator: "、")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("工具清单已变化，确认前这台服务器的工具不会提供给 AI。",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.footnote.bold())
                .foregroundStyle(GlassTheme.statusRed)
            Text("已确认清单（指纹 \(server.toolFingerprintShort ?? "未记录")…）：\(namesText(server.toolNames))")
                .font(.footnote)
                .foregroundStyle(GlassTheme.readableSecondary)
            Text("新清单（指纹 \(server.pendingToolFingerprint.map { AIMCPToolFingerprint.short($0) } ?? "—")…）：\(namesText(server.pendingToolNames))")
                .font(.footnote)
                .foregroundStyle(GlassTheme.readableSecondary)
            Text("工具名没变也可能是描述/参数定义变了。确认是你预期的更新再接受；不是就拒绝并停用，检查服务器后再启用。")
                .font(.footnote)
                .foregroundStyle(GlassTheme.readableSecondary)
            HStack(spacing: 8) {
                Button("接受新清单") { ai.acceptPendingMCPTools(server) }
                    .buttonStyle(.glass)
                Button("拒绝并停用", role: .destructive) {
                    ai.rejectPendingMCPTools(server, disable: true)
                }
                .buttonStyle(.glass)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct AIMCPServerEditView: View {
    @EnvironmentObject private var ai: AIStore
    @Environment(\.dismiss) private var dismiss
    @State var server: AIMCPServerConfig
    let isNew: Bool
    @State private var token: String
    /// 用户是否真编辑过令牌框（手动输入/清空、改地址自动清空都算）。
    /// 没编辑过时框里为空不删已存令牌：测试用已存令牌、保存不覆盖。
    @State private var tokenEdited = false
    @State private var showToken = false
    @State private var status: String?
    @State private var statusIsError = false
    @State private var busy = false
    @State private var confirmDelete = false
    /// 打开编辑页时的地址：地址一改就清空已加载令牌（令牌只属于原确切地址）。
    @State private var originalURL: String
    @State private var tokenClearedNotice = false

    init(server: AIMCPServerConfig, isNew: Bool, initialToken: String) {
        _server = State(initialValue: server)
        self.isNew = isNew
        _token = State(initialValue: initialToken)
        _originalURL = State(initialValue: server.url)
    }

    /// Keychain 里现存令牌（新服务器为 ""）。
    private var storedToken: String { isNew ? "" : ai.mcpToken(for: server) }

    /// 测试连接实际用的令牌：没编辑过令牌框且框里为空时用已存令牌。
    private var effectiveToken: String {
        AIMCPTokenEditLogic.effectiveToken(field: token, stored: storedToken,
                                           fieldEdited: tokenEdited)
    }

    /// 库里现存配置（指纹/pending 以库里为准，编辑页快照可能已过期）。
    private var storedServer: AIMCPServerConfig? {
        ai.mcpServers.first { $0.id == server.id }
    }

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
                                .onChange(of: server.url) { _, newURL in
                                    // 令牌只属于原确切地址：地址一改就清空已加载令牌
                                    if newURL != originalURL, !token.isEmpty {
                                        token = ""
                                        tokenClearedNotice = true
                                    }
                                }
                            Text("填写完整端点地址。公网必须 https；http 只允许本机（127.0.0.1、localhost、::1）与私网（10.x、172.16–31.x、192.168.x、Tailscale 100.64–127.x 与 *.ts.net）。地址不能内嵌账号密码。改地址会清空已加载的令牌并清掉工具清单指纹，需重填令牌、重新确认清单。")
                                .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if AIMCPValidation.usesPrivateHTTP(url: server.url) {
                                Label("私网 http 未加密：令牌与工具参数在私网内明文传输，靠私网隔离（Tailscale 隧道本身加密）与令牌鉴权。只填你自己可信的私网服务器。",
                                      systemImage: "exclamationmark.triangle")
                                    .font(.footnote).foregroundStyle(GlassTheme.statusOrange)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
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
                            .onChange(of: token) { _, newValue in
                                // 回填已存令牌（值与已存一致）不算用户编辑
                                if newValue != storedToken { tokenEdited = true }
                            }
                            if !isNew, !storedToken.isEmpty, !tokenEdited {
                                Text("已加载已保存的令牌，点眼睛查看；清空令牌框并保存则删除令牌。")
                                    .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            if tokenClearedNotice {
                                Label("地址已改动，原令牌已清空（令牌只发给原地址）。请为新地址重新填写令牌，不填则按无令牌保存。",
                                      systemImage: "exclamationmark.triangle")
                                    .font(.footnote).foregroundStyle(GlassTheme.statusRed)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            Text("需鉴权时填写。仅存 Keychain（按服务器分开），不发给 AI；只发给上面这个确切地址，重定向到其他域名或降为 http 时会自动剥掉令牌。发给服务器的工具参数会先脱敏（密码/token/uuid 等打码）。")
                                .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Toggle("启用（工具提供给 AI）", isOn: $server.isEnabled)
                                .tint(GlassTheme.accent)
                            Text("停用后不连接该服务器，工具不可用；配置与令牌保留。")
                                .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if let stored = storedServer {
                        GlassCard(title: "工具清单指纹") {
                            VStack(alignment: .leading, spacing: 8) {
                                if let short = stored.toolFingerprintShort {
                                    Text("已确认指纹 \(short)…（\(stored.toolNames?.count ?? 0) 个工具：\((stored.toolNames ?? []).joined(separator: "、"))）")
                                        .font(.footnote)
                                        .foregroundStyle(GlassTheme.readableSecondary)
                                } else {
                                    Text("尚未记录指纹：首次拉取工具清单时记录，之后清单变化需在这里重新确认，确认前工具不放行。")
                                        .font(.footnote)
                                        .foregroundStyle(GlassTheme.readableSecondary)
                                }
                                if stored.hasPendingToolList {
                                    AIMCPToolListChangeWarning(server: stored)
                                }
                            }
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
                            Text("使用当前地址与令牌连接并获取工具列表，失败时注明原因。已保存的服务器测试时也会比对工具清单指纹：清单变化会在上方出现待确认警告。")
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
                // 兜底回填：初始值没带上已存令牌时补一次（不算用户编辑，
                // 保存仍走「未编辑不覆盖」规则）。
                if token.isEmpty, !tokenEdited {
                    let stored = storedToken
                    if !stored.isEmpty {
                        token = stored
                        tokenEdited = false
                    }
                }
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
            let tools = try await ai.testMCPServer(candidate, token: effectiveToken)
            statusIsError = false
            status = tools.isEmpty
                ? "✓ 连接成功，但这台服务器没提供任何工具（tools/list 为空）。"
                : "✓ 连接成功，共 \(tools.count) 个工具："
                    + tools.map(\.name).joined(separator: "、")
            if storedServer?.hasPendingToolList == true {
                statusIsError = true
                status = (status ?? "")
                    + "\n⚠️ 工具清单与已确认指纹不一致，已存为待确认：请在上方「工具清单指纹」里核对新旧清单，接受新清单或拒绝并停用；确认前聊天里不会使用这台服务器的工具。"
            }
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
        // 没编辑过令牌框且框里为空时不动 Keychain，防空值覆盖已存令牌；
        // 用户真清空过（tokenEdited）才按空保存=删除令牌。
        if let toPersist = AIMCPTokenEditLogic.tokenToPersist(
            field: token, stored: storedToken, fieldEdited: tokenEdited) {
            ai.setMCPToken(toPersist, for: server)
        }
        dismiss()
    }
}
