import SwiftUI

/// ui-rework 分支：底部三标签（服务器 / AI 聊天 / 设置），主题来自移植的 APP 主题系统。
struct RootTabView: View {
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedTab = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            ServerListView()
                .tabItem { Label("服务器", systemImage: "server.rack") }
                .tag(0)
            NavigationStack {
                AIChatView()
            }
            .tabItem { Label("AI 聊天", systemImage: "bubble.left.and.bubble.right") }
            .tag(1)
            AppSettingsView()
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(2)
        }
        // 只在 AI 聊天页生效：消息列表向下滚动时标签栏自动缩成小条
        // （像 Safari），回滚或触碰底部恢复；服务器/设置页不缩。
        // tabBarMinimizeBehavior 是 TabView 级修饰符，靠选中标签动态
        // 切换行为来限定范围。输入框在聊天页底部 VStack 内，键盘弹起
        // 时系统把整页上推，缩起的标签栏在键盘下方，不挡输入。
        .tabBarMinimizeBehavior(selectedTab == 1 ? .onScrollDown : .never)
        // 选中气泡跟随强调紫（日间 #5B3DF0 / 夜间 #9D8CFF），气泡呈浅紫半透，
        // 与标签栏玻璃协调；不设 tint 时系统默认灰气泡，与栏体色差突兀。
        .tint(GlassTheme.accent)
        // 主题系统的日夜必须跟随 App 实际外观（日间/夜间/跟随系统），
        // 否则卡面按夜间色、文字按日间色，会黑卡黑字。
        .onAppear { syncTheme() }
        .onChange(of: colorScheme) { _, _ in syncTheme() }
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
    @Environment(ThemeManager.self) private var themeManager

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlassTheme.cardSpacing) {
                    GlassCard(title: "外观") {
                        Picker("显示模式", selection: $appearance) {
                            ForEach(AppearanceMode.allCases, id: \.self) { mode in
                                Label(mode.title, systemImage: mode.icon).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        Toggle("液态玻璃", isOn: Binding(
                            get: { themeManager.liquidGlassEnabled },
                            set: { themeManager.liquidGlassEnabled = $0 }
                        ))
                        HStack {
                            Text("玻璃强度")
                            Slider(value: Binding(
                                get: { themeManager.glassIntensity },
                                set: { themeManager.glassIntensity = $0 }
                            ), in: 0...1)
                        }
                    }
                    GlassCard(title: "AI") {
                        settingsLink("模型设置", icon: "cpu") { AIModelSettingsView() }
                        GlassDivider()
                        settingsLink("聊天设置", icon: "bubble.left") { AIChatSettingsView() }
                        GlassDivider()
                        settingsLink("技能", icon: "wand.and.stars") { AISkillsView() }
                        GlassDivider()
                        settingsLink("记忆库", icon: "brain") { AIMemoryLibraryView() }
                    }
                }
                .padding(GlassTheme.pagePadding)
            }
            .glassPage()
            .navigationTitle("设置")
        }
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
