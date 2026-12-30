import SwiftUI
import UIKit

struct RunRequest: Identifiable {
    let id = UUID()
    let title: String
    let command: String
    var onRecoveredCommand: ((String) -> Void)? = nil
}

/// 待确认的维护操作（重启/更新内核/卸载都要二次确认后才执行）。
struct PendingMaintenance: Identifiable {
    let id = UUID()
    let title: String
    let subcommand: String
    let message: String
    let destructive: Bool
}

struct DeployView: View {
    let server: ServerProfile
    /// 与服务器列表共用标签栏滚动传感器：部署页上滑下滑滚动都缩长条、点长条展开
    var scrollSensor: TabBarScrollSensor

    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    @State private var advancedExpanded = false
    /// 全 App 固定小字体，布局只随语言文案实际宽度自适应：
    /// 横排优先填满、放不下才上下排，不预留空缺。
    private let portFieldWidth: CGFloat = 104
    private let segmentedWidth: CGFloat = 132
    private let labeledFieldWidth: CGFloat = 168

    @State private var config: DeployConfig

    init(server: ServerProfile, scrollSensor: TabBarScrollSensor) {
        self.server = server
        self.scrollSensor = scrollSensor
        _config = State(initialValue: PresetStore.load(server: server))
    }
    @State private var runRequest: RunRequest?
    @State private var confirmDeploy = false
    @State private var repMode = false
    @State private var confirmResetParams = false
    @State private var showToken = false
    @State private var pendingMaintenance: PendingMaintenance?
    @State private var confirmCertificate = false
    @State private var showCertificateTerminal = false

    static let certificateCommand = "bash <(curl -Ls https://raw.githubusercontent.com/yonggekkk/acme-yg/main/acme.sh)"
    @State private var copiedPreview = false
    @State private var commandDraft = ""
    @State private var lastGeneratedCommand = ""
    @State private var parseMessage: String?
    @State private var loadedServerID: UUID?

    private var deployConfirmMessage: String {
        let names = ProtocolCatalog.all
            .filter { config.state(for: $0.variable).enabled }
            .map(\.title)
        let base = L10n.tf("deploy.confirmMessage", language, server.displayName, server.host, names.count, names.joined(separator: L10n.t("deploy.listSeparator", language)))
        return repMode ? base + L10n.t("deploy.confirmRepSuffix", language) : base
    }

    // 参数输入框随协议启用：没选相关协议时变灰禁用，不能输入
    private func anyEnabled(_ variables: [String]) -> Bool {
        variables.contains { config.state(for: $0).enabled }
    }
    /// CDN 优选 cfip：Vmess-ws / Vless-xhttp-tls-TCP/UDP / Vless-ws-enc / Vless-xhttp-enc
    private var cfipEnabled: Bool { anyEnabled(["vmpt", "xcpt", "vwpt", "vxpt"]) }
    /// CF 解析域名 cdnym：Vmess-ws / Vless-ws-enc / Vless-xhttp-enc
    private var cdnymEnabled: Bool { anyEnabled(["vmpt", "vwpt", "vxpt"]) }
    /// Reality 域名 reym：Vless-tcp-reality-enc / Vless-xhttp-reality-enc（Any-reality 同属 Reality）
    private var reymEnabled: Bool { anyEnabled(["vlpt", "xhpt", "arpt"]) }
    /// HY2 端口跳跃 hyjpt：选了 Hysteria2 才能输入
    private var hyjptEnabled: Bool { config.state(for: "hypt").enabled }

    private var problems: [String] { CommandBuilder.validate(config) }
    private var deployCommand: String { CommandBuilder.deployCommand(config) }
    /// 实际执行/预览的命令：repMode 时命令末尾多出 rep（调整并更新）
    private var effectiveCommand: String { repMode ? deployCommand + " rep" : deployCommand }
    /// 预览草稿被改过/粘贴过、还没解析应用：框里看到的 ≠ 复制/部署实际执行的。
    /// 这种状态下禁用复制与部署，必须先「解析应用」或「恢复生成命令」，
    /// 不让用户以为部署的是框里那条、实际跑的是开关生成的那条。
    private var draftMismatch: Bool { commandDraft != effectiveCommand }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: GlassTheme.cardSpacing) {
                serverSection
                statusSection
                protocolSections
                globalSection
                subscriptionSection
                argoSection
                advancedSection
                previewSection
                maintenanceSection
            }
            .padding(.horizontal, GlassTheme.pagePadding)
            .padding(.vertical, GlassTheme.cardSpacing)
        }
        .tabBarScrollSensor(scrollSensor)
        .glassPage()
        .navigationTitle(server.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: config) { _, newValue in
            // 页面状态还没按本台服务器载入时不保存，防止复用的旧状态串写到新服务器
            guard loadedServerID == server.id else { return }
            PresetStore.save(newValue, server: server)
        }
        .onDisappear {
            scrollSensor.reset(expanded: scrollSensor.expanded)
            guard loadedServerID == server.id else { return }
            PresetStore.save(config, server: server)
        }
        .onAppear {
            scrollSensor.reset(expanded: scrollSensor.expanded)
            // 每次进入都按本台服务器重新载入预设，绝不沿用上一台的页面状态
            config = PresetStore.load(server: server)
            loadedServerID = server.id
            // Naiveproxy 依赖域名 IP 证书 TLS：预设里有 Naiveproxy 就把 alns 补开，
            // 不能反过来关协议（查看节点恢复的命令可能只有 Naiveproxy，关掉就变空命令）
            if !config.alns, config.state(for: "nvpt").enabled {
                config.alns = true
            }
            commandDraft = effectiveCommand
            lastGeneratedCommand = effectiveCommand
        }
        .onChange(of: commandDraft) { _, _ in
            if draftMismatch { copiedPreview = false }
        }
        .onChange(of: effectiveCommand) { _, newCommand in
            // 用户没改过预览框时，开关变化自动同步；改过/粘贴过则保留，等解析应用
            if commandDraft == lastGeneratedCommand {
                commandDraft = newCommand
            }
            lastGeneratedCommand = newCommand
        }
        .fullScreenCover(item: $runRequest) { request in
            RunLogView(server: server, title: request.title, command: request.command, onRecoveredCommand: request.onRecoveredCommand)
        }
        .confirmationDialog(repMode ? L10n.t("deploy.confirmRepTitle", language) : L10n.t("deploy.confirmDeployTitle", language), isPresented: $confirmDeploy, titleVisibility: .visible) {
            Button(repMode ? L10n.t("deploy.startRep", language) : L10n.t("deploy.startDeploy", language)) {
                runRequest = RunRequest(title: repMode ? L10n.t("deploy.repAdjust", language) : L10n.t("deploy.deploy", language), command: effectiveCommand)
            }
            Button(L10n.t("deploy.cancel", language), role: .cancel) {}
        } message: {
            Text(deployConfirmMessage)
        }
        .confirmationDialog(L10n.t("deploy.resetTitle", language), isPresented: $confirmResetParams, titleVisibility: .visible) {
            Button(L10n.t("deploy.resetButton", language), role: .destructive) {
                config = DeployConfig()
                repMode = false
                commandDraft = CommandBuilder.deployCommand(DeployConfig())
                lastGeneratedCommand = commandDraft
                parseMessage = nil
                copiedPreview = false
            }
            Button(L10n.t("deploy.cancel", language), role: .cancel) {}
        } message: {
            Text(L10n.t("deploy.resetMessage", language))
        }
        .confirmationDialog(
            L10n.t("deploy.certificateConfirmTitle", language),
            isPresented: $confirmCertificate,
            titleVisibility: .visible
        ) {
            Button(L10n.t("deploy.certificateOpenTerminal", language)) {
                showCertificateTerminal = true
            }
            Button(L10n.t("deploy.cancel", language), role: .cancel) {}
        } message: {
            Text(L10n.tf(
                "deploy.certificateConfirmMessage", language,
                server.displayName, server.host, Self.certificateCommand))
        }
        .navigationDestination(isPresented: $showCertificateTerminal) {
            TerminalView(fixedServer: server, initialCommand: Self.certificateCommand)
        }
        .confirmationDialog(
            pendingMaintenance.map { L10n.tf("deploy.maintenanceConfirm", language, $0.title) } ?? "",
            isPresented: Binding(
                get: { pendingMaintenance != nil },
                set: { if !$0 { pendingMaintenance = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingMaintenance
        ) { pending in
            Button(pending.title, role: pending.destructive ? .destructive : nil) {
                runRequest = RunRequest(
                    title: pending.title,
                    command: CommandBuilder.maintenanceCommand(pending.subcommand, config: config)
                )
                pendingMaintenance = nil
            }
            Button(L10n.t("deploy.cancel", language), role: .cancel) { pendingMaintenance = nil }
        } message: { pending in
            Text(pending.message)
        }
    }

    // MARK: - 服务器信息

    private var serverSection: some View {
        GlassCard {
            VStack(spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Text(L10n.t("deploy.serverAddress", language))
                            .font(.headline)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 8)
                        Text("\(server.username)@\(server.host):" + String(server.port))
                            .foregroundStyle(GlassTheme.readableSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .minimumScaleFactor(0.75)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.t("deploy.serverAddress", language))
                            .font(.headline)
                        Text("\(server.username)@\(server.host):" + String(server.port))
                            .foregroundStyle(GlassTheme.readableSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .minimumScaleFactor(0.75)
                    }
                }
                AdaptiveButtonPair(spacing: 8) {
                NavigationLink {
                    AIChatView(preselectedServer: server, collapsesTabBar: true)
                } label: {
                    Label(L10n.t("deploy.askAI", language), systemImage: "sparkles")
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(GlassTheme.accent)
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.glass)
                .tint(GlassTheme.accent)
                } second: {
                NavigationLink {
                    TerminalView(fixedServer: server)
                } label: {
                    Label(L10n.t("deploy.terminal", language), systemImage: "terminal")
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(GlassTheme.accent)
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.glass)
                .tint(GlassTheme.accent)
                }
            }
        }
    }

    private var statusSection: some View {
        GlassCard(title: L10n.t("deploy.serverStatus", language)) {
            ServerStatusSection(server: server, detailed: true)
        }
    }

    // MARK: - 协议选择

    private var protocolSections: some View {
        ForEach(ProtocolOption.Group.allCases, id: \.self) { group in
            GlassCard(
                title: L10n.t(group.titleKey, language),
                footer: group == .xray ? L10n.t("deploy.protocolFooter", language) : nil
            ) {
                VStack(spacing: 0) {
                    let options = ProtocolCatalog.options(in: group)
                    ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                        protocolRow(option)
                        if index < options.count - 1 {
                            GlassDivider()
                        }
                    }
                }
            }
        }
    }

    private func protocolRow(_ option: ProtocolOption) -> some View {
        let state = config.state(for: option.variable)
        // 三个隧道协议互斥：一个打开时另外两个变灰禁用，关掉当前才恢复
        let lockedByOtherArgo = Self.argoVariables.contains(option.variable)
            && !state.enabled
            && Self.argoVariables.contains { $0 != option.variable && config.state(for: $0).enabled }
        // Naiveproxy 依赖域名 IP 证书 TLS（alns）：未开启时变灰禁用，不能手动打开；
        // alns 开启后恢复可操作（默认关，白色），由用户手动打开才算最终开启
        let lockedByAlns = option.variable == "nvpt" && !config.alns
        let toggle = Toggle(isOn: bindingEnabled(option.variable)) {
            VStack(alignment: .leading, spacing: 1) {
                // 协议名允许换行（长名与端口框同排时不截断），
                // 先换行、单行仍过宽才缩字。
                Text(option.title)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .fixedSize(horizontal: false, vertical: true)
                Text(lockedByAlns ? L10n.tf("deploy.naiveLocked", language, option.variable) : option.variable)
                    .font(.caption)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(GlassTheme.readableSecondary)
            }
        }
        .tint(GlassTheme.accent)
        .disabled(lockedByOtherArgo || lockedByAlns)
        // 启用行开关与端口框同排填满，协议名在剩余宽内换行不截断。
        return HStack(spacing: 10) {
            toggle
            if state.enabled {
                portField(option.variable)
                    .frame(width: portFieldWidth)
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(state.enabled ? GlassTheme.accent.opacity(0.14) : Color.clear)
        )
        .opacity(lockedByOtherArgo || lockedByAlns ? 0.45 : 1)
    }

    private func portField(_ variable: String) -> some View {
        TextField(L10n.t("deploy.randomPort", language), text: bindingPort(variable))
            .keyboardType(.numberPad)
            .multilineTextAlignment(.trailing)
            .glassField()
    }

    private func bindingEnabled(_ variable: String) -> Binding<Bool> {
        Binding(
            get: { config.state(for: variable).enabled },
            set: { newValue in
                var state = config.state(for: variable)
                state.enabled = newValue
                if !newValue { state.port = "" }
                config.setState(state, for: variable)
                // Argo 联动（互斥）：三个可走 Argo 的协议同时只能开一个。
                // 打开其中一个时自动切到对应 Argo 模式并关掉另外两个；
                // 关掉正在走 Argo 的协议时 Argo 回到不开。其余协议不影响 Argo。
                if newValue, Self.argoVariables.contains(variable) {
                    config.argoMode = variable
                    disableOtherArgoProtocols(except: variable)
                } else if !newValue, config.argoMode == variable {
                    config.argoMode = ""
                }
            }
        )
    }

    private static let argoVariables = ["vwpt", "vmpt", "vxpt"]

    /// 关掉三个 Argo 协议里除指定协议外的另外两个（互斥切换）。
    private func disableOtherArgoProtocols(except keep: String) {
        for variable in Self.argoVariables where variable != keep {
            var state = config.state(for: variable)
            if state.enabled {
                state.enabled = false
                state.port = ""
                config.setState(state, for: variable)
            }
        }
    }

    /// Argo 选择器双向联动（互斥）：手动选某个协议走 Argo 时，
    /// 同步打开上面对应的协议开关，并关掉另外两个 Argo 协议。
    private var argoModeBinding: Binding<String> {
        Binding(
            get: { config.argoMode },
            set: { newMode in
                config.argoMode = newMode
                guard !newMode.isEmpty else { return }
                var state = config.state(for: newMode)
                if !state.enabled {
                    state.enabled = true
                    config.setState(state, for: newMode)
                }
                disableOtherArgoProtocols(except: newMode)
            }
        )
    }

    private func applyPastedCommand() {
        guard let result = CommandParser.parse(commandDraft) else {
            parseMessage = L10n.t("deploy.parseFailed", language)
            return
        }
        var parsedConfig = result.config
        var extraNote = ""
        if !parsedConfig.alns, parsedConfig.state(for: "nvpt").enabled {
            parsedConfig.alns = true
            extraNote = L10n.t("deploy.naiveAutoAlns", language)
        }
        config = parsedConfig
        PresetStore.save(parsedConfig, server: server)
        repMode = commandDraft.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(" rep")
        // 应用后预览框同步为重新生成的规范命令
        let regenerated = CommandBuilder.deployCommand(parsedConfig) + (repMode ? " rep" : "")
        commandDraft = regenerated
        lastGeneratedCommand = regenerated
        var message = L10n.tf("deploy.parsedVars", language, result.recognized)
        if !result.notes.isEmpty {
            message += result.notes.joined()
        }
        message += extraNote
        parseMessage = message
    }

    /// 查看节点恢复到服务器上次完整命令：同步协议开关/参数，预览呈现完整原命令。
    private func applyRecoveredCommand(_ recovered: String) {
        guard let result = CommandParser.parse(recovered) else { return }
        var parsedConfig = result.config
        if !parsedConfig.alns, parsedConfig.state(for: "nvpt").enabled {
            parsedConfig.alns = true
        }
        // 保留当前命令类型选择（curl/wget 是本机偏好，不被服务器旧命令覆盖）
        parsedConfig.commandType = config.commandType
        config = parsedConfig
        PresetStore.save(parsedConfig, server: server)
        repMode = recovered.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(" rep")
        commandDraft = recovered
        lastGeneratedCommand = recovered
        parseMessage = L10n.t("deploy.recoveredCommand", language)
        copiedPreview = false
    }

    /// alns 关闭时 Naiveproxy 一并关闭并变灰；开启后 Naiveproxy 恢复可手动开启（不自动打开）。
    private var alnsBinding: Binding<Bool> {
        Binding(
            get: { config.alns },
            set: { newValue in
                config.alns = newValue
                if !newValue, config.state(for: "nvpt").enabled {
                    var naive = config.state(for: "nvpt")
                    naive.enabled = false
                    naive.port = ""
                    config.setState(naive, for: "nvpt")
                }
            }
        )
    }

    private var commandTypeBinding: Binding<String> {
        Binding(
            get: { config.commandType ?? "curl" },
            set: { config.commandType = $0 }
        )
    }

    private func bindingPort(_ variable: String) -> Binding<String> {
        Binding(
            get: { config.state(for: variable).port },
            set: { newValue in
                var state = config.state(for: variable)
                state.port = newValue
                config.setState(state, for: variable)
            }
        )
    }

    private var selectedWarpOption: WarpOption {
        WarpOption.all.first { $0.value == config.warp } ?? WarpOption.all[0]
    }

    private var selectedArgoShortTitle: String {
        switch config.argoMode {
        case "vmpt": return L10n.t("deploy.argoVmess", language)
        case "vwpt": return L10n.t("deploy.argoVlessWs", language)
        case "vxpt": return L10n.t("deploy.argoVlessXhttpShort", language)
        default: return L10n.t("deploy.argoOff", language)
        }
    }

    // MARK: - 全局参数

    private var globalSection: some View {
        GlassCard(title: L10n.t("deploy.globalParams", language)) {
            VStack(spacing: 8) {
                // UUID 与生成按钮横排优先，长语言按钮放不下才上下排
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        uuidField
                        generateButton(fullWidth: false)
                    }
                    VStack(spacing: 8) {
                        uuidField
                        generateButton(fullWidth: true)
                    }
                }
                labeledField(L10n.t("deploy.realityDomain", language), enabled: reymEnabled) {
                    TextField("apple.com", text: $config.reym)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                labeledField(L10n.t("deploy.nodeNamePrefix", language)) {
                    TextField(L10n.t("deploy.nodeNamePlaceholder", language), text: $config.name)
                        .multilineTextAlignment(.trailing)
                }
                menuRow(
                    L10n.t("deploy.warpOutbound", language),
                    selectedTitle: L10n.t(selectedWarpOption.shortTitleKey, language)
                ) {
                    Picker(L10n.t("deploy.warpOutbound", language), selection: $config.warp) {
                        ForEach(WarpOption.all) { option in
                            Text(L10n.t(option.titleKey, language)).tag(option.value)
                        }
                    }
                    .pickerStyle(.inline)
                }
            }
        }
    }

    private var uuidField: some View {
        TextField(L10n.t("deploy.uuidPlaceholder", language), text: $config.uuid)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .font(.system(.body, design: .monospaced))
            .glassField()
    }

    private func generateButton(fullWidth: Bool) -> some View {
        Button {
            config.uuid = UUID().uuidString.lowercased()
        } label: {
            Text(L10n.t("deploy.generate", language))
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: 36)
        }
        .buttonStyle(.glass)
    }

    /// 开关行：标签强制换行不截断（长语言时开关不挤压文字）。
    private func deployToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .tint(GlassTheme.accent)
    }

    // MARK: - 订阅

    private var subscriptionSection: some View {
        GlassCard(
            title: L10n.t("deploy.subscription", language),
            footer: L10n.t("deploy.subscriptionFooter", language)
        ) {
            VStack(spacing: 8) {
                deployToggle(L10n.t("deploy.enableSubscription", language), isOn: $config.subEnabled)
                if config.subEnabled {
                    labeledField(L10n.t("deploy.subscriptionPassword", language)) {
                        TextField(L10n.t("deploy.subscriptionPasswordPlaceholder", language), text: $config.subid)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    labeledField(L10n.t("deploy.subscriptionPort", language)) {
                        TextField(L10n.t("deploy.leaveEmptyRandom", language), text: $config.subpt)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                }
            }
        }
    }

    // MARK: - Argo

    private var argoSection: some View {
        GlassCard(
            title: L10n.t("deploy.argoTitle", language),
            footer: L10n.t("deploy.argoFooter", language)
        ) {
            VStack(spacing: 8) {
                menuRow(
                    L10n.t("deploy.argoTunnel", language),
                    selectedTitle: selectedArgoShortTitle
                ) {
                    Picker(L10n.t("deploy.argoTunnel", language), selection: argoModeBinding) {
                        Text(L10n.t("deploy.argoOff", language)).tag("")
                        Text(L10n.t("deploy.argoVmess", language)).tag("vmpt")
                        Text(L10n.t("deploy.argoVlessWs", language)).tag("vwpt")
                        Text(L10n.t("deploy.argoVlessXhttp", language)).tag("vxpt")
                    }
                    .pickerStyle(.inline)
                }
                if !config.argoMode.isEmpty {
                    deployToggle(L10n.t("deploy.udpMode", language), isOn: $config.agqcUDP)
                    labeledField(L10n.t("deploy.fixedDomain", language)) {
                        TextField(L10n.t("deploy.tempTunnelPlaceholder", language), text: $config.agn)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    labeledField(L10n.t("deploy.fixedToken", language)) {
                        HStack(spacing: 8) {
                            if showToken {
                                TextField(L10n.t("deploy.tokenPlaceholder", language), text: $config.agk)
                                    .multilineTextAlignment(.trailing)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            } else {
                                SecureField(L10n.t("deploy.tokenPlaceholder", language), text: $config.agk)
                                    .multilineTextAlignment(.trailing)
                            }
                            Button {
                                showToken.toggle()
                            } label: {
                                Image(systemName: showToken ? "eye.slash" : "eye")
                            }
                            .buttonStyle(.glass)
                            .accessibilityLabel(showToken ? L10n.t("deploy.hideToken", language) : L10n.t("deploy.showToken", language))
                        }
                    }
                }
            }
        }
    }

    // MARK: - 高级

    private var advancedSection: some View {
        GlassCard {
            VStack(spacing: 0) {
                // 整行按钮热区：原 DisclosureGroup 标签只有文字可点，
                // 玻璃卡内易被滚动手势吞掉，点不展开。
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        advancedExpanded.toggle()
                    }
                } label: {
                    HStack {
                        Text(L10n.t("deploy.advanced", language))
                            .font(.headline)
                            .lineLimit(2)
                            .minimumScaleFactor(0.85)
                            .fixedSize(horizontal: false, vertical: true)
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.bold())
                            .foregroundStyle(GlassTheme.readableSecondary)
                            .rotationEffect(.degrees(advancedExpanded ? 90 : 0))
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if advancedExpanded {
                VStack(spacing: 8) {
                    labeledField(L10n.t("deploy.cdnPreferred", language), enabled: cfipEnabled) {
                        TextField(L10n.t("deploy.cdnPreferredPlaceholder", language), text: $config.cfip)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    labeledField(L10n.t("deploy.cfDomain", language), enabled: cdnymEnabled) {
                        TextField(L10n.t("deploy.cfDomainPlaceholder", language), text: $config.cdnym)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    deployToggle(L10n.t("deploy.alnsToggle", language), isOn: alnsBinding)
                    VStack(alignment: .leading, spacing: 4) {
                        Button {
                            confirmCertificate = true
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark.seal")
                                Text(L10n.t("deploy.certificateTitle", language))
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.85)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.footnote.bold())
                                    .foregroundStyle(GlassTheme.readableSecondary)
                            }
                            .foregroundStyle(GlassTheme.accent)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.glass)
                        .tint(GlassTheme.accent)
                        Text(L10n.t("deploy.certificateSubtitle", language))
                            .font(.footnote)
                            .foregroundStyle(GlassTheme.readableSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    labeledField(L10n.t("deploy.hy2PortHopping", language), enabled: hyjptEnabled) {
                        TextField(L10n.t("deploy.hy2Placeholder", language), text: $config.hyjpt)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    pickerRow(L10n.t("deploy.exportIppz", language)) {
                        Picker(L10n.t("deploy.exportIppz", language), selection: $config.ippz) {
                            Text(L10n.t("deploy.auto", language)).tag("")
                            Text(L10n.t("deploy.exportIPv4", language)).tag("4")
                            Text(L10n.t("deploy.exportIPv6", language)).tag("6")
                        }
                        .labelsHidden()
                        .tint(GlassTheme.accent)
                    }
                    deployToggle(L10n.t("deploy.openAllPorts", language), isOn: $config.oap)
                    if config.oap {
                        Text(L10n.t("deploy.oapWarning", language))
                            .font(.footnote)
                            .foregroundStyle(GlassTheme.statusRed)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.top, 10)
                }
            }
        }
    }

    // MARK: - 命令预览 + 部署

    private var previewSection: some View {
        GlassCard(
            title: L10n.t("deploy.previewTitle", language),
            footer: L10n.t("deploy.previewFooter", language)
        ) {
            VStack(spacing: 8) {
                // 命令类型 + curl/wget + 重置同排填满；长语言
                // （法语 Réinitialiser）同排放不下才把重置拆到下一行右对齐，
                // 不再无条件独占一行留左侧空缺。
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        commandTypeLabel
                        Spacer(minLength: 4)
                        commandTypePicker
                            .frame(width: segmentedWidth)
                            .layoutPriority(1)
                        resetButton
                    }
                    VStack(spacing: 8) {
                        HStack(spacing: 10) {
                            commandTypeLabel
                            Spacer(minLength: 4)
                            commandTypePicker
                                .frame(width: segmentedWidth)
                                .layoutPriority(1)
                        }
                        HStack {
                            Spacer()
                            resetButton
                        }
                    }
                }
                TextField(L10n.t("deploy.deployCommand", language), text: $commandDraft, axis: .vertical)
                    .font(.system(.footnote, design: .monospaced))
                    .lineLimit(3...10)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color(red: 0.07, green: 0.07, blue: 0.12))
                    )
                    .foregroundStyle(Color.white.opacity(0.92))
                    .tint(GlassTheme.codeCyan)

                if draftMismatch {
                    AdaptiveButtonPair {
                        parseApplyButton
                    } second: {
                        restoreGeneratedButton
                    }
                }

                if let parseMessage {
                    Label(parseMessage, systemImage: "checkmark.circle")
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(GlassTheme.statusGreen)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if !problems.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(problems, id: \.self) { problem in
                            Label(problem, systemImage: "exclamationmark.triangle")
                                .font(.footnote)
                                .fixedSize(horizontal: false, vertical: true)
                                .foregroundStyle(GlassTheme.statusOrange)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                AdaptiveButtonPair {
                    copyCommandButton
                } second: {
                    deployButton
                }
            }
        }
    }

    private var commandTypeLabel: some View {
        Text(L10n.t("deploy.commandType", language))
            .lineLimit(2)
            .minimumScaleFactor(0.85)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var commandTypePicker: some View {
        Picker(L10n.t("deploy.commandType", language), selection: commandTypeBinding) {
            Text("curl").tag("curl")
            Text("wget").tag("wget")
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private var resetButton: some View {
        Button(role: .destructive) {
            confirmResetParams = true
        } label: {
            Label(L10n.t("deploy.reset", language), systemImage: "arrow.counterclockwise")
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minHeight: 36)
                .foregroundStyle(GlassTheme.statusOrange)
        }
        .buttonStyle(.glass)
        .tint(GlassTheme.statusOrange)
        .accessibilityLabel(L10n.t("deploy.reset", language))
    }

    /// 气泡按钮标签统一口径：允许换行到 3 行兜底、单行过宽才缩字，
    /// 固定最小高，高度随文字生长，不横向拉长也不截断关键文字。
    private func bubbleLabel(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .lineLimit(3)
            .minimumScaleFactor(0.8)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 32)
    }

    private var parseApplyButton: some View {
        Button {
            applyPastedCommand()
        } label: {
            bubbleLabel(L10n.t("deploy.parseApply", language), icon: "wand.and.stars")
        }
        .buttonStyle(SolidCapsuleButtonStyle(fill: GlassTheme.deployBlue,
                                             foreground: .white))
    }

    private var restoreGeneratedButton: some View {
        Button {
            commandDraft = effectiveCommand
            parseMessage = nil
        } label: {
            bubbleLabel(L10n.t("deploy.restoreGenerated", language), icon: "arrow.uturn.backward")
        }
        .buttonStyle(.glass)
    }

    private var copyCommandButton: some View {
        Button {
            UIPasteboard.general.string = effectiveCommand
            copiedPreview = true
        } label: {
            bubbleLabel(copiedPreview ? L10n.t("deploy.copied", language) : L10n.t("deploy.copyCommand", language),
                        icon: "doc.on.doc")
        }
        .buttonStyle(.glass)
        .disabled(draftMismatch)
    }

    private var deployButton: some View {
        Button {
            confirmDeploy = true
        } label: {
            bubbleLabel(L10n.t("deploy.deploy", language), icon: "bolt.fill")
                .font(.headline)
        }
        .buttonStyle(SolidCapsuleButtonStyle(fill: GlassTheme.deployBlue,
                                             foreground: .white))
        .disabled(!problems.isEmpty || draftMismatch)
    }

    // MARK: - 维护

    private var maintenanceSection: some View {
        GlassCard(title: L10n.t("deploy.maintenanceTitle", language)) {
            VStack(spacing: 8) {
                // 维护网格固定两列填满，长语言标题在气泡内换行
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 10),
                              GridItem(.flexible(), spacing: 10)],
                    spacing: 10
                ) {
                    maintenanceButton(L10n.t("deploy.viewNodes", language), "list", icon: "list.bullet")
                    maintenanceButton(L10n.t("deploy.restartService", language), "res", icon: "arrow.clockwise",
                                      confirm: L10n.t("deploy.restartConfirm", language))
                    maintenanceButton(L10n.t("deploy.updateXray", language), "upx", icon: "arrow.up.circle",
                                      confirm: L10n.t("deploy.updateXrayConfirm", language))
                    maintenanceButton(L10n.t("deploy.updateSingbox", language), "ups", icon: "arrow.up.circle",
                                      confirm: L10n.t("deploy.updateSingboxConfirm", language))
                    maintenanceButton(L10n.t("deploy.updateArgo", language), "upa", icon: "arrow.up.circle",
                                      confirm: L10n.t("deploy.updateArgoConfirm", language))
                    Button {
                        repMode.toggle()
                    } label: {
                        bubbleLabel(repMode ? L10n.t("deploy.repAdded", language) : L10n.t("deploy.repAdjust", language),
                                    icon: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(SolidCapsuleButtonStyle(fill: GlassTheme.solidOrange,
                                                         foreground: .white))
                    .disabled(!problems.isEmpty || draftMismatch)
                }

                Button(role: .destructive) {
                    pendingMaintenance = PendingMaintenance(
                        title: L10n.t("deploy.uninstallTitle", language),
                        subcommand: "del",
                        message: L10n.t("deploy.uninstallConfirm", language),
                        destructive: true
                    )
                } label: {
                    bubbleLabel(L10n.t("deploy.uninstallButton", language),
                                icon: "exclamationmark.triangle.fill")
                        .font(.headline)
                }
                .buttonStyle(SolidCapsuleButtonStyle(fill: GlassTheme.solidRed,
                                                     foreground: .white))
            }
        }
    }

    private func maintenanceButton(
        _ title: String,
        _ subcommand: String,
        icon: String,
        confirm: String? = nil
    ) -> some View {
        Button {
            if let confirm {
                pendingMaintenance = PendingMaintenance(
                    title: title,
                    subcommand: subcommand,
                    message: confirm,
                    destructive: false
                )
            } else {
                runRequest = RunRequest(
                    title: title,
                    command: CommandBuilder.maintenanceCommand(subcommand, config: config),
                    onRecoveredCommand: subcommand == "list" ? { recovered in
                        applyRecoveredCommand(recovered)
                    } : nil
                )
            }
        } label: {
            bubbleLabel(title, icon: icon)
        }
        .buttonStyle(.glass)
    }

    // MARK: - 通用行

    /// 左标签 + 右输入框；长语言标签放不下时改上下排，输入框全宽，
    /// 不再 fixedSize 硬撑把输入框压窄/占位符截断。
    private func labeledField<Field: View>(
        _ label: String,
        enabled: Bool = true,
        @ViewBuilder field: () -> Field
    ) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Text(label)
                    .lineLimit(2)
                    .minimumScaleFactor(0.9)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                field()
                    .frame(minWidth: 120, maxWidth: labeledFieldWidth)
                    .glassField()
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                    .fixedSize(horizontal: false, vertical: true)
                field()
                    .frame(maxWidth: .infinity)
                    .glassField()
            }
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
    }

    private func pickerRow<PickerContent: View>(
        _ label: String,
        @ViewBuilder picker: () -> PickerContent
    ) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                Text(label)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 8)
                picker()
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(label)
                    .fixedSize(horizontal: false, vertical: true)
                picker()
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// 标签 + 下拉菜单行：收起时只显示短名称并固定靠右，
    /// 展开菜单仍显示完整选项；避免长文案触发上下排导致菜单跑到左侧。
    private func menuRow<MenuContent: View>(
        _ label: String,
        selectedTitle: String,
        @ViewBuilder menu: () -> MenuContent
    ) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 8)
            Menu {
                menu()
            } label: {
                HStack(spacing: 6) {
                    Text(selectedTitle)
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(GlassTheme.accent)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(label)
            .accessibilityValue(selectedTitle)
        }
    }
}
