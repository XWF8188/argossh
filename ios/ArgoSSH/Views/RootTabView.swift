import SwiftUI

/// ui-rework 分支：底部三标签（服务器 / AI 聊天 / 设置），主题来自移植的 APP 主题系统。
struct RootTabView: View {
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        TabView {
            ServerListView()
                .tabItem { Label("服务器", systemImage: "server.rack") }
            NavigationStack {
                AIChatView()
            }
            .tabItem { Label("AI 聊天", systemImage: "bubble.left.and.bubble.right") }
            AppSettingsView()
                .tabItem { Label("设置", systemImage: "gearshape") }
        }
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
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
