import SwiftUI

// MARK: - 模型设置（独立设置页）

struct AIModelSettingsView: View {
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    @EnvironmentObject private var ai: AIStore
    @State private var editing: AIProviderConfig?
    @State private var addingKind: AIProviderKind?
    @State private var showOAuthNote = false

    var body: some View {
        ScrollView {
            LazyVStack(spacing: GlassTheme.cardSpacing) {
                if ai.providers.isEmpty {
                    GlassCard {
                        Text(L10n.t("aiset.emptyProviders", language))
                            .foregroundStyle(GlassTheme.readableSecondary)
                    }
                }
                ForEach(ai.providers) { provider in
                    GlassCard {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(provider.name).font(.headline)
                                        Text(provider.protocolKind.title)
                                            .font(.caption2)
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(Capsule().fill(GlassTheme.accent.opacity(0.18)))
                                    }
                                    Text(provider.baseURL)
                                        .font(.caption).foregroundStyle(GlassTheme.readableSecondary)
                                        .lineLimit(1).minimumScaleFactor(0.6)
                                }
                                Spacer()
                                Button { editing = provider } label: {
                                    Image(systemName: "square.and.pencil")
                                }
                                .buttonStyle(.glass)
                                .accessibilityLabel(L10n.t("aiset.editProvider", language))
                            }
                            GlassDivider()
                            ForEach(provider.models, id: \.self) { model in
                                Button {
                                    ai.selectModel(providerID: provider.id, model: model)
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: isActive(provider, model)
                                              ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(isActive(provider, model)
                                                             ? GlassTheme.accent : GlassTheme.readableSecondary)
                                        Text(model).foregroundStyle(.primary).lineLimit(1)
                                        Spacer()
                                        if isActive(provider, model) {
                                            Text(L10n.t("aiset.inUse", language)).font(.caption)
                                                .foregroundStyle(GlassTheme.accent)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .padding(.vertical, 4)
                            }
                            if provider.models.isEmpty {
                                Text(L10n.t("aiset.noModels", language))
                                    .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, GlassTheme.pagePadding)
            .padding(.vertical, GlassTheme.cardSpacing)
        }
        .glassPage()
        .navigationTitle(L10n.t("settings.model", language))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    ForEach(AIProviderKind.allCases) { kind in
                        Button(kind.isOAuth ? L10n.tf("aiset.notYetIntegrated", language, kind.title) : kind.title) {
                            if kind.isOAuth {
                                showOAuthNote = true
                            } else {
                                addingKind = kind
                            }
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(item: $editing) { provider in
            AIProviderEditView(provider: provider, isNew: false)
        }
        .sheet(item: $addingKind) { kind in
            AIProviderEditView(provider: .preset(kind), isNew: true)
        }
        .alert(L10n.t("aiset.oauthTitle", language), isPresented: $showOAuthNote) {
            Button(L10n.t("aiset.gotIt", language), role: .cancel) {}
        } message: {
            Text(L10n.t("aiset.oauthBody", language))
        }
    }

    private func isActive(_ provider: AIProviderConfig, _ model: String) -> Bool {
        ai.activeProvider?.id == provider.id && provider.selectedModel == model
    }
}

struct AIProviderEditView: View {
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    @EnvironmentObject private var ai: AIStore
    @Environment(\.dismiss) private var dismiss
    @State var provider: AIProviderConfig
    let isNew: Bool
    @State private var apiKey: String = ""
    @State private var newModel: String = ""
    @State private var status: String?
    @State private var busy = false
    @State private var confirmDelete = false
    @State private var showAPIKey = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: GlassTheme.cardSpacing) {
                    GlassCard(title: L10n.t("aiset.provider", language)) {
                        VStack(spacing: 10) {
                            TextField(L10n.t("aiset.name", language), text: $provider.name).glassField()
                            Picker(L10n.t("deploy.protocol", language), selection: $provider.protocolKind) {
                                ForEach(AIProtocolKind.allCases) { proto in
                                    Text(proto.title).tag(proto)
                                }
                            }
                            HStack(spacing: 8) {
                                if showAPIKey {
                                    TextField(L10n.t("aiset.apiKeyPlaceholder", language), text: $apiKey)
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                        .glassField()
                                } else {
                                    SecureField(L10n.t("aiset.apiKeyPlaceholder", language), text: $apiKey)
                                        .glassField()
                                }
                                Button { showAPIKey.toggle() } label: {
                                    Image(systemName: showAPIKey ? "eye.slash" : "eye")
                                }
                                .buttonStyle(.glass)
                                .accessibilityLabel(L10n.t(showAPIKey ? "aiset.hideApiKey" : "aiset.showApiKey", language))
                            }
                            TextField("Base URL", text: $provider.baseURL)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .glassField()
                            TextField(L10n.t("aiset.uaPlaceholder", language), text: $provider.customUserAgent)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .glassField()
                            Text(L10n.t("aiset.uaNote", language))
                                .font(.caption).foregroundStyle(GlassTheme.readableSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(L10n.t("aiset.endpointPreview", language)).font(.caption).foregroundStyle(GlassTheme.readableSecondary)
                                Text(verbatim: provider.chatEndpointPreview)
                                    .font(.caption.monospaced()).lineLimit(2)
                                Text(verbatim: provider.endpoint("models")?.absoluteString ?? "")
                                    .font(.caption.monospaced()).foregroundStyle(GlassTheme.readableSecondary).lineLimit(2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    GlassCard(title: L10n.t("aiset.models", language)) {
                        VStack(spacing: 8) {
                            ForEach(provider.models, id: \.self) { model in
                                HStack {
                                    Image(systemName: provider.selectedModel == model
                                          ? "checkmark.circle.fill" : "cpu")
                                        .foregroundStyle(GlassTheme.accent)
                                    Text(model).lineLimit(1)
                                        .onTapGesture { provider.selectedModel = model }
                                    Spacer()
                                    if provider.selectedModel == model {
                                        Text(L10n.t("aiset.inUse", language)).font(.caption).foregroundStyle(GlassTheme.accent)
                                    }
                                    Button(role: .destructive) {
                                        provider.models.removeAll { $0 == model }
                                    } label: { Image(systemName: "minus.circle") }
                                }
                                .padding(.vertical, 3)
                            }
                            HStack(spacing: 8) {
                                TextField("Model ID, e.g. gpt-4o", text: $newModel)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .glassField()
                                Button(L10n.t("aiset.add", language)) {
                                    let m = newModel.trimmingCharacters(in: .whitespaces)
                                    guard !m.isEmpty, !provider.models.contains(m) else { return }
                                    provider.models.append(m)
                                    if provider.selectedModel.isEmpty { provider.selectedModel = m }
                                    newModel = ""
                                }
                                .buttonStyle(.glass)
                            }
                            HStack(spacing: 10) {
                                Button {
                                    Task { await syncModels() }
                                } label: {
                                    Label(L10n.t("aiset.syncModels", language), systemImage: "arrow.triangle.2.circlepath")
                                }
                                .buttonStyle(.glass)
                                .disabled(busy)
                                Button {
                                    Task { await test() }
                                } label: {
                                    Label(L10n.t("aiset.testConnection", language), systemImage: "bolt.horizontal.circle")
                                }
                                .buttonStyle(.glass)
                                .disabled(busy)
                            }
                            if busy { ProgressView() }
                            if let status {
                                Text(status).font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    if !isNew {
                        Button(role: .destructive) { confirmDelete = true } label: {
                            Label(L10n.t("aiset.deleteProvider", language), systemImage: "trash")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                    }
                }
                .padding(.horizontal, GlassTheme.pagePadding)
                .padding(.vertical, GlassTheme.cardSpacing)
            }
            .glassPage()
            .navigationTitle(provider.name.isEmpty ? provider.kind.title : provider.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("common.cancel", language)) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("common.save", language)) { save() }
                }
            }
            .confirmationDialog(L10n.t("aiset.deleteProviderTitle", language), isPresented: $confirmDelete, titleVisibility: .visible) {
                Button(L10n.t("common.delete", language), role: .destructive) {
                    ai.deleteProvider(provider)
                    dismiss()
                }
                Button(L10n.t("common.cancel", language), role: .cancel) {}
            } message: {
                Text(L10n.t("aiset.deleteProviderBody", language))
            }
            .onAppear {
                if apiKey.isEmpty { apiKey = ai.apiKey(for: provider) }
            }
        }
    }

    private func client() -> AIClient {
        AIClient(provider: provider, apiKey: apiKey, settings: ai.settings,
                 socks5Password: ai.socks5Password)
    }

    private func syncModels() async {
        busy = true; defer { busy = false }
        do {
            let fetched = try await client().fetchModels()
            let before = AIModelList.dedup(provider.models)
            let merged = AIModelList.merged(existing: provider.models, fetched: fetched)
            provider.models = merged
            if !merged.contains(provider.selectedModel) {
                provider.selectedModel = merged.first ?? ""
            }
            let manualKept = before.filter { !fetched.contains($0) }.count
            status = L10n.tf("aiset.syncResult", language, fetched.count, merged.count,
                             manualKept > 0
                                 ? L10n.tf("aiset.syncKeptManual", language, manualKept) : "")
        } catch {
            status = L10n.tf("aiset.syncFailed", language, error.localizedDescription)
        }
    }

    private func test() async {
        busy = true; defer { busy = false }
        do {
            status = try await client().testConnection()
        } catch {
            status = L10n.tf("aiset.connectFailed", language, error.localizedDescription)
        }
    }

    private func save() {
        provider.name = provider.name.trimmingCharacters(in: .whitespaces)
        provider.baseURL = provider.baseURL.trimmingCharacters(in: .whitespaces)
        provider.models = AIModelList.dedup(provider.models)
        if let error = AIProviderValidation.error(
            name: provider.name, baseURL: provider.baseURL,
            models: provider.models, selectedModel: provider.selectedModel,
            kind: provider.kind) {
            status = error
            return
        }
        // 新增服务商保存后自动激活为使用中
        ai.upsertProvider(provider, activate: isNew)
        ai.setAPIKey(apiKey, for: provider)
        dismiss()
    }
}

// MARK: - 聊天设置

struct AIChatSettingsView: View {
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    @EnvironmentObject private var ai: AIStore
    @State private var socks5Password: String = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                section(L10n.t("aiset.systemPrompt", language),
                        L10n.t("aiset.systemPromptNote", language)) {
                    GlassCard {
                        TextEditor(text: $ai.settings.systemPrompt)
                            .frame(minHeight: 90)
                            .scrollContentBackground(.hidden)
                            .glassField()
                    }
                }

                section(L10n.t("aiset.temperature", language),
                        L10n.t("aiset.temperatureNote", language)) {
                    GlassCard {
                        VStack(spacing: 12) {
                            Toggle(L10n.t("aiset.enableTemperature", language), isOn: $ai.settings.temperatureEnabled)
                                .tint(GlassTheme.accent)
                            if ai.settings.temperatureEnabled {
                                HStack {
                                    Slider(value: $ai.settings.temperature, in: 0...1, step: 0.01)
                                    Text(String(format: "%.2f", ai.settings.temperature))
                                        .monospacedDigit().frame(width: 44, alignment: .trailing)
                                }
                            }
                        }
                    }
                }

                section(L10n.t("aiset.maxOutput", language),
                        L10n.t("aiset.maxOutputNote", language)) {
                    GlassCard {
                        Picker(L10n.t("aiset.maxOutput", language), selection: $ai.settings.maxOutputTokens) {
                            Text(L10n.t("aiset.unlimited", language)).tag(0)
                            Text("500").tag(500)
                            Text("2000").tag(2000)
                            Text("8000").tag(8000)
                        }
                    }
                }

                section(L10n.t("aiset.reasoning", language),
                        L10n.t("aiset.reasoningNote", language)) {
                    GlassCard {
                        Picker(L10n.t("aiset.reasoning", language), selection: $ai.settings.reasoningEffort) {
                            ForEach(AIReasoningEffort.allCases) { e in
                                Text(e.title).tag(e)
                            }
                        }
                    }
                }

                section(L10n.t("aiset.replyLanguage", language),
                        L10n.t("aiset.replyLanguageNote", language)) {
                    GlassCard {
                        Picker(L10n.t("aiset.replyLanguage", language), selection: $ai.settings.replyLanguage) {
                            ForEach(AIChatSettings.languageOptions, id: \.self) { lang in
                                Text(replyLanguageTitle(lang)).tag(lang)
                            }
                        }
                    }
                }

                section(L10n.t("aiset.serverSkill", language),
                        L10n.t("aiset.serverSkillNote", language)) {
                    GlassCard {
                        VStack(spacing: 12) {
                            Picker(L10n.t("aiset.confirmCommands", language), selection: $ai.settings.confirmMode) {
                                ForEach(AICommandConfirmMode.allCases) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                            .onChange(of: ai.settings.confirmMode) { _, mode in
                                ai.settings.confirmCommands = mode != .destructiveOnly
                            }
                            Text(ai.settings.confirmMode.detail)
                                .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }

                section(L10n.t("aiset.timeout", language),
                        L10n.t("aiset.timeoutNote", language)) {
                    GlassCard {
                        Picker(L10n.t("aiset.timeoutTitle", language), selection: $ai.settings.commandTimeoutSeconds) {
                            ForEach(AIChatSettings.timeoutOptions, id: \.self) { seconds in
                                Text(L10n.tf("aiset.minutes", language, seconds / 60)).tag(seconds)
                            }
                        }
                    }
                }

                section(L10n.t("aiset.browserSkill", language),
                        L10n.t("aiset.browserSkillNote", language)) {
                    GlassCard {
                        Toggle(L10n.t("aiset.enableBrowserSkill", language), isOn: $ai.settings.browserSkillEnabled)
                            .tint(GlassTheme.accent)
                    }
                }

                section(L10n.t("aiset.userSkills", language),
                        L10n.t("aiset.userSkillsNote", language)) {
                    GlassCard {
                        NavigationLink {
                            AISkillsView()
                        } label: {
                            HStack {
                                Image(systemName: "wand.and.stars")
                                    .foregroundStyle(GlassTheme.accent)
                                Text(L10n.t("aiset.userSkills", language))
                                Spacer()
                                Text(L10n.tf("aiset.enabledCount", language, ai.enabledSkills.count, ai.skills.count))
                                    .foregroundStyle(GlassTheme.readableSecondary)
                                Image(systemName: "chevron.right")
                                    .font(.caption).foregroundStyle(GlassTheme.readableSecondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .foregroundStyle(.primary)
                    }
                }

                section(L10n.t("aiset.toolRounds", language),
                        L10n.t("aiset.toolRoundsNote", language)) {
                    GlassCard {
                        Picker(L10n.t("aiset.rounds", language), selection: $ai.settings.maxToolRounds) {
                            ForEach(AIChatSettings.toolRoundOptions, id: \.self) { rounds in
                                Text("\(rounds)").tag(rounds)
                            }
                        }
                    }
                }

                section("User Agent",
                        L10n.t("aiset.uaNoteGlobal", language)) {
                    GlassCard {
                        VStack(spacing: 10) {
                            Picker("User Agent", selection: $ai.settings.userAgentMode) {
                                Text(L10n.t("aiset.uaDefault", language)).tag("默认")
                                Text(L10n.t("aiset.uaCustom", language)).tag("自定义")
                            }
                            if ai.settings.userAgentMode == "自定义" {
                                TextField(L10n.t("aiset.uaCustomPlaceholder", language), text: $ai.settings.customUserAgent)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .glassField()
                            }
                        }
                    }
                }

                section(L10n.t("aiset.network", language),
                        L10n.t("aiset.networkNote", language)) {
                    GlassCard {
                        VStack(spacing: 10) {
                            Toggle(L10n.t("aiset.useSocks5", language), isOn: Binding(
                                get: { ai.settings.socks5Selection != "无" },
                                set: { ai.settings.socks5Selection = $0 ? "自定义 SOCKS5" : "无" }
                            ))
                            .tint(GlassTheme.accent)
                            .onChange(of: ai.settings.socks5Selection) { _, selection in
                                ai.settings.socks5Enabled = selection != "无"
                            }
                            if ai.settings.socks5Selection != "无" {
                                TextField(L10n.t("aiset.proxyHost", language), text: $ai.settings.socks5Host)
                                    .keyboardType(.URL)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .glassField()
                                HStack {
                                    Text(L10n.t("aiset.port", language))
                                    Spacer()
                                    TextField("1080", value: $ai.settings.socks5Port, format: .number)
                                        .keyboardType(.numberPad)
                                        .multilineTextAlignment(.trailing)
                                        .frame(width: 110)
                                        .glassField()
                                }
                                TextField(L10n.t("aiset.usernameOptional", language), text: $ai.settings.socks5Username)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .glassField()
                                SecureField(L10n.t("aiset.passwordOptional", language), text: $socks5Password).glassField()
                                if ai.settings.socks5Host.trimmingCharacters(in: .whitespaces).isEmpty {
                                    Label(L10n.t("aiset.proxyHostEmpty", language),
                                          systemImage: "exclamationmark.triangle")
                                        .font(.footnote).foregroundStyle(GlassTheme.statusRed)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                } else if !(1...65535).contains(ai.settings.socks5Port) {
                                    Label(L10n.t("aiset.proxyPortRange", language),
                                          systemImage: "exclamationmark.triangle")
                                        .font(.footnote).foregroundStyle(GlassTheme.statusRed)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, GlassTheme.pagePadding)
            .padding(.vertical, GlassTheme.cardSpacing)
        }
        .glassPage()
        .navigationTitle(L10n.t("settings.chat", language))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { socks5Password = ai.socks5Password }
        .onDisappear {
            ai.socks5Password = socks5Password
            ai.saveSettings()
        }
        .onChange(of: ai.settings) { _, _ in ai.saveSettings() }
    }

    /// 回复语言存值是中文哨兵（发给模型/兼容旧数据），只译显示名。
    private func replyLanguageTitle(_ value: String) -> String {
        switch value {
        case "自动": return L10n.t("aiset.replyLang.auto", language)
        case "英语": return L10n.t("aiset.replyLang.english", language)
        case "中文": return L10n.t("aiset.replyLang.chinese", language)
        case "日语": return L10n.t("aiset.replyLang.japanese", language)
        case "韩语": return L10n.t("aiset.replyLang.korean", language)
        case "西班牙语": return L10n.t("aiset.replyLang.spanish", language)
        case "法语": return L10n.t("aiset.replyLang.french", language)
        case "德语": return L10n.t("aiset.replyLang.german", language)
        default: return value
        }
    }

    /// 照参考图布局：分区标题（卡外）+ 控件卡 + 下方灰色功能解释。
    @ViewBuilder
    private func section<Content: View>(_ title: String, _ explanation: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .foregroundStyle(GlassTheme.readableSecondary)
            content()
            Text(explanation)
                .font(.footnote)
                .foregroundStyle(GlassTheme.readableSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - 技能

struct AISkillsView: View {
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    @EnvironmentObject private var ai: AIStore
    @State private var editing: AISkill?
    @State private var isAdding = false
    @State private var search = ""

    private var filteredSkills: [AISkill] {
        search.isEmpty ? ai.skills
            : ai.skills.filter {
                $0.name.localizedCaseInsensitiveContains(search)
                    || $0.description.localizedCaseInsensitiveContains(search)
            }
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: GlassTheme.cardSpacing) {
                GlassCard {
                    Label(L10n.t("aiset.skillsIntro", language),
                          systemImage: "sparkles")
                        .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                }
                Text(L10n.tf("aiset.enabledCount", language, ai.enabledSkills.count, ai.skills.count))
                    .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if filteredSkills.isEmpty {
                    GlassCard {
                        Text(L10n.t("aiset.noMatchingSkills", language))
                            .foregroundStyle(GlassTheme.readableSecondary)
                    }
                }
                ForEach(filteredSkills) { skill in
                    GlassCard {
                        HStack(spacing: 12) {
                            Image(systemName: "star.fill")
                                .foregroundStyle(GlassTheme.accent)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(skill.name).font(.headline)
                                    if skill.isBuiltIn {
                                        Text(L10n.t("aiset.builtInBadge", language)).font(.caption2)
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(Capsule().fill(GlassTheme.accent.opacity(0.18)))
                                    }
                                }
                                Text(skill.description)
                                    .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { skill.isEnabled },
                                set: { var s = skill; s.isEnabled = $0; ai.upsertSkill(s) }
                            ))
                            .labelsHidden()
                            .tint(GlassTheme.accent)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { if !skill.isBuiltIn { editing = skill } }
                    }
                }
            }
            .padding(.horizontal, GlassTheme.pagePadding)
            .padding(.vertical, GlassTheme.cardSpacing)
        }
        .glassPage()
        .navigationTitle(L10n.t("settings.skills", language))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: L10n.t("aiset.searchSkills", language))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { isAdding = true } label: { Image(systemName: "plus") }
            }
        }
        .sheet(isPresented: $isAdding) {
            AISkillEditView(skill: AISkill(name: "", description: "", instructions: ""), isNew: true)
        }
        .sheet(item: $editing) { skill in
            AISkillEditView(skill: skill, isNew: false)
        }
    }
}

struct AISkillEditView: View {
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    @EnvironmentObject private var ai: AIStore
    @Environment(\.dismiss) private var dismiss
    @State var skill: AISkill
    let isNew: Bool

    private var validationError: String? {
        AISkill.validationError(name: skill.name, description: skill.description,
                                instructions: skill.instructions,
                                existing: ai.skills, excludingID: skill.id)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: GlassTheme.cardSpacing) {
                    GlassCard(title: L10n.t("settings.skills", language)) {
                        VStack(spacing: 10) {
                            TextField(L10n.t("aiset.skillNamePlaceholder", language), text: $skill.name)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .glassField()
                            TextField(L10n.t("aiset.skillDescPlaceholder", language), text: $skill.description).glassField()
                            Toggle(L10n.t("aiset.enable", language), isOn: $skill.isEnabled).tint(GlassTheme.accent)
                        }
                    }
                    if let error = validationError {
                        GlassCard {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .font(.footnote).foregroundStyle(GlassTheme.statusRed)
                        }
                    }
                    GlassCard(title: L10n.t("aiset.instructions", language), footer: L10n.t("aiset.instructionsFooter", language)) {
                        TextEditor(text: $skill.instructions)
                            .frame(minHeight: 160)
                            .scrollContentBackground(.hidden)
                            .glassField()
                    }
                    if !isNew {
                        Button(role: .destructive) {
                            ai.deleteSkill(skill)
                            dismiss()
                        } label: {
                            Label(L10n.t("aiset.deleteSkill", language), systemImage: "trash").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                    }
                }
                .padding(.horizontal, GlassTheme.pagePadding)
                .padding(.vertical, GlassTheme.cardSpacing)
            }
            .glassPage()
            .navigationTitle(L10n.t(isNew ? "aiset.newSkill" : "aiset.editSkill", language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("common.cancel", language)) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("common.save", language)) {
                        if ai.upsertSkill(skill) == nil { dismiss() }
                    }
                    .disabled(validationError != nil)
                }
            }
        }
    }
}
