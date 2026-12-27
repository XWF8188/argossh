import SwiftUI

extension Notification.Name {
    /// AI 聊天消息列表手势滚动开始（RootTabView 收到即缩回展开的标签栏）
    static let argosshChatScrollBegan = Notification.Name("argossh.chatScrollBegan")
}

/// ui-rework 分支：底部三标签（服务器 / AI 聊天 / 设置），主题来自移植的 APP 主题系统。
struct RootTabView: View {
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    @State private var selectedTab = 0
    /// AI 聊天页标签栏：进页即缩成贴底长条，点长条浮出完整标签栏；
    /// 展开后约 3.5 秒无操作自动再缩（点当前 AI 标签也可立即缩回）。
    /// 系统 tabBarMinimizeBehavior 只能下滑缩成圆图标，达不到长条效果，
    /// 故 AI 页隐藏系统栏 + 自定义长条/完整栏；其他页恢复系统栏。
    @State private var aiTabExpanded = false
    @State private var aiTabCollapseTask: Task<Void, Never>?

    var body: some View {
        TabView(selection: $selectedTab) {
            ServerListView()
                .tabItem { Label(L10n.t("tab.servers", language), systemImage: "server.rack") }
                .tag(0)
            NavigationStack {
                AIChatView()
            }
            // 只给缩起长条预留固定高度；展开栏是 overlay 浮层不占布局。
            // 若预留高度随展开变化，弹簧动画会让消息列表+输入栏逐帧重排
            // （LazyVStack 重测、UITextView 改高），正是缩回卡顿主因。
            .padding(.bottom, 30)
            .toolbar(.hidden, for: .tabBar)
            .tabItem { Label(L10n.t("tab.ai", language), systemImage: "bubble.left.and.bubble.right") }
            .tag(1)
            NavigationStack {
                TerminalView()
            }
            .tabItem { Label("终端", systemImage: "terminal") }
            .tag(2)
            AppSettingsView()
                .tabItem { Label(L10n.t("tab.settings", language), systemImage: "gearshape") }
                .tag(3)
        }
        .overlay(alignment: .bottom) {
            if selectedTab == 1 {
                // 两栏常驻叠放，展开/缩回只动 offset+opacity（transform），
                // 不触发布局重排；动画只挂在浮层上，不挂整个 TabView。
                ZStack(alignment: .bottom) {
                    collapsedTabBar
                        .opacity(aiTabExpanded ? 0 : 1)
                        .offset(y: aiTabExpanded ? 16 : 0)
                        .allowsHitTesting(!aiTabExpanded)
                    expandedTabBar
                        .opacity(aiTabExpanded ? 1 : 0)
                        .offset(y: aiTabExpanded ? 0 : 72)
                        .allowsHitTesting(aiTabExpanded)
                }
                .animation(.spring(response: 0.32, dampingFraction: 0.9),
                           value: aiTabExpanded)
            }
        }
        // 聊天一开始手势滚动就立即平滑缩回（一次性动画，不逐帧跟手），
        // 并取消 3.5 秒计时，避免计时在滚动中途触发与手势抢帧。
        .onReceive(NotificationCenter.default.publisher(
            for: .argosshChatScrollBegan)) { _ in
            if selectedTab == 1, aiTabExpanded { collapseAITabBar() }
        }
        .onChange(of: selectedTab) { _, tab in
            // 进 AI 页默认缩成长条；离开 AI 页复位，系统栏自动恢复
            aiTabCollapseTask?.cancel()
            aiTabExpanded = false
            _ = tab
        }
        // 选中气泡跟随强调紫（日间 #5B3DF0 / 夜间 #9D8CFF），气泡呈浅紫半透，
        // 与标签栏玻璃协调；不设 tint 时系统默认灰气泡，与栏体色差突兀。
        .tint(GlassTheme.accent)
        // 主题系统的日夜必须跟随 App 实际外观（日间/夜间/跟随系统），
        // 否则卡面按夜间色、文字按日间色，会黑卡黑字。
        .onAppear { syncTheme() }
        .onChange(of: colorScheme) { _, _ in syncTheme() }
    }

    /// 缩起状态：贴底长条（玻璃胶囊 + 中央把手线），点按展开
    private var collapsedTabBar: some View {
        Button {
            expandAITabBar()
        } label: {
            Capsule()
                .fill(GlassTheme.barSurface.opacity(0.94))
                .overlay {
                    Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                }
                .overlay {
                    Capsule()
                        .fill(Color.primary.opacity(0.35))
                        .frame(width: 56, height: 5)
                }
                .frame(width: 240, height: 22)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .padding(.bottom, 6)
        .accessibilityLabel(L10n.t("tab.expand", language))
    }

    /// 展开状态：完整三标签，可切换；点当前 AI 标签立即缩回
    private var expandedTabBar: some View {
        HStack(spacing: 4) {
            tabBarItem(0, title: L10n.t("tab.servers", language), icon: "server.rack")
            tabBarItem(1, title: L10n.t("tab.ai", language), icon: "bubble.left.and.bubble.right")
            tabBarItem(2, title: "终端", icon: "terminal")
            tabBarItem(3, title: L10n.t("tab.settings", language), icon: "gearshape")
        }
        .padding(6)
        .background(GlassTheme.barSurface.opacity(0.94), in: Capsule())
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        .overlay {
            Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
        }
        .padding(.bottom, 8)
    }

    private func tabBarItem(_ tab: Int, title: String, icon: String) -> some View {
        let selected = selectedTab == tab
        return Button {
            if tab == selectedTab {
                collapseAITabBar()
            } else {
                aiTabCollapseTask?.cancel()
                aiTabExpanded = false
                selectedTab = tab
            }
        } label: {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 20))
                Text(title)
                    .font(.caption2)
            }
            .foregroundStyle(selected ? GlassTheme.accent : GlassTheme.readableSecondary)
            .frame(width: 72, height: 52)
            .background {
                if selected {
                    Capsule().fill(GlassTheme.accent.opacity(0.16))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func expandAITabBar() {
        aiTabExpanded = true
        aiTabCollapseTask?.cancel()
        aiTabCollapseTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled { aiTabExpanded = false }
        }
    }

    private func collapseAITabBar() {
        aiTabCollapseTask?.cancel()
        aiTabExpanded = false
    }

    private func syncTheme() {
        let target: AppTheme = colorScheme == .dark ? .dark : .light
        if themeManager.selectedTheme != target {
            themeManager.selectedTheme = target
        }
    }
}

struct AppSettingsView: View {
    @AppStorage("appearance") private var appearance: AppearanceMode = .system
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    @Environment(ThemeManager.self) private var themeManager

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: GlassTheme.cardSpacing) {
                    GlassCard(title: L10n.t("settings.appearance", language),
                              collapseKey: "appearance") {
                        Picker(L10n.t("settings.displayMode", language), selection: $appearance) {
                            ForEach(AppearanceMode.allCases, id: \.self) { mode in
                                Label(L10n.t("appearance.\(mode.rawValue)", language),
                                      systemImage: mode.icon).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        Toggle(L10n.t("settings.liquidGlass", language), isOn: Binding(
                            get: { themeManager.liquidGlassEnabled },
                            set: { themeManager.liquidGlassEnabled = $0 }
                        ))
                        HStack {
                            Text(L10n.t("settings.glassIntensity", language))
                            Slider(value: Binding(
                                get: { themeManager.glassIntensity },
                                set: { themeManager.glassIntensity = $0 }
                            ), in: 0...1)
                        }
                        // 液态玻璃关时卡面是实色，强度不起作用，滑杆禁用防误以为有效
                        .disabled(!themeManager.liquidGlassEnabled)
                        .opacity(themeManager.liquidGlassEnabled ? 1 : 0.45)
                    }
                    StatusThresholdSettingsSection()
                    AppExtrasSettingsSections()
                    BackupSettingsSection()
                    GlassCard(title: L10n.t("settings.ai", language),
                              collapseKey: "ai") {
                        settingsLink(L10n.t("settings.model", language), icon: "cpu") { AIModelSettingsView() }
                        GlassDivider()
                        settingsLink(L10n.t("settings.chat", language), icon: "bubble.left") { AIChatSettingsView() }
                        GlassDivider()
                        settingsLink(L10n.t("settings.skills", language), icon: "wand.and.stars") { AISkillsView() }
                        GlassDivider()
                        settingsLink(L10n.t("settings.memory", language), icon: "brain") { AIMemoryLibraryView() }
                        GlassDivider()
                        settingsLink(L10n.t("settings.mcp", language), icon: "puzzlepiece.extension") { AIMCPServersView() }
                    }
                    AboutSettingsSection()
                    Text(versionText)
                        .font(.caption)
                        .foregroundStyle(GlassTheme.readableSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 4)
                }
                .padding(GlassTheme.pagePadding)
            }
            .glassPage()
            .navigationTitle(L10n.t("tab.settings", language))
        }
    }

    private var versionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        return "ArgoSSH v\(version) (\(build))"
    }

    private func settingsLink<Destination: View>(
        _ title: String, icon: String, @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink {
            destination()
        } label: {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote)
                    .foregroundStyle(GlassTheme.readableSecondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
