import SwiftUI
import UIKit

extension Notification.Name {
    /// AI 聊天消息列表手势滚动开始（RootTabView 收到即缩回展开的标签栏）
    static let argosshChatScrollBegan = Notification.Name("argossh.chatScrollBegan")
}


/// 服务器/部署/设置页标签栏滚动判定（纯逻辑，可单测）：
/// 上滑、下滑任一方向滚动累计超过阈值都缩成长条；停止滑动恢复完整栏
/// （传感器在滚动停稳/静止超时后展开，也可点按长条展开）。
/// anchorMin/anchorMax 记录展开后滚动到过的
/// 最低/最高位置，任一方向（含中途反向）的总行程达阈值即缩，防抖；
/// 非手势滚动（程序/布局变化）只同步 anchor，不翻转。
enum TabBarScrollLogic {
    static let collapseThreshold: Double = 28

    struct Decision: Equatable {
        var expanded: Bool
        var anchorMin: Double
        var anchorMax: Double
    }

    static func decide(expanded: Bool, anchorMin: Double?, anchorMax: Double?,
                       offset: Double, scrollable: Bool,
                       userScrolling: Bool) -> Decision {
        guard userScrolling, scrollable, expanded else {
            // 已缩起且仍在滚动时保持长条，停稳由传感器恢复；
            // 非手势/短内容不翻转。anchor 同步到当前位置。
            return Decision(expanded: expanded, anchorMin: offset, anchorMax: offset)
        }
        let low = min(anchorMin ?? offset, offset)
        let high = max(anchorMax ?? offset, offset)
        if high - low >= collapseThreshold {
            return Decision(expanded: false, anchorMin: offset, anchorMax: offset)
        }
        return Decision(expanded: true, anchorMin: low, anchorMax: high)
    }
}

/// 滚动传感器：引用类型，逐帧采样只改自身字段不触发视图重绘；
/// 仅状态翻转时回调根视图（一次动画）。服务器/部署/设置页共用一个，
/// 切标签时根视图 reset 同步展开状态。AI 页不挂传感器，逻辑不变。
final class TabBarScrollSensor {
    private(set) var expanded = true
    var onFlip: ((Bool) -> Void)?
    /// 手指按住但位置静止时，静止多久判定停止滑动并恢复完整栏
    var restoreDelay: TimeInterval = 0.35
    private var anchorMin: Double?
    private var anchorMax: Double?
    private var userScrolling = false
    private var restoreWork: DispatchWorkItem?

    func reset(expanded: Bool) {
        restoreWork?.cancel()
        restoreWork = nil
        self.expanded = expanded
        anchorMin = nil
        anchorMax = nil
        userScrolling = false
    }

    func phaseChanged(userScrolling: Bool, stopped: Bool = false) {
        self.userScrolling = userScrolling
        if stopped {
            // 滚动停稳（惯性结束）立即呈现完整栏
            restoreWork?.cancel()
            restoreWork = nil
            restoreIfCollapsed()
        }
    }

    func sample(offset: Double, distanceFromBottom: Double, scrollable: Bool) {
        let decision = TabBarScrollLogic.decide(
            expanded: expanded, anchorMin: anchorMin, anchorMax: anchorMax,
            offset: offset, scrollable: scrollable,
            userScrolling: userScrolling)
        anchorMin = decision.anchorMin
        anchorMax = decision.anchorMax
        if decision.expanded != expanded {
            expanded = decision.expanded
            onFlip?(expanded)
        }
        if userScrolling, scrollable, !expanded {
            scheduleRestore()
        }
    }

    private func scheduleRestore() {
        restoreWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.restoreWork = nil
            self?.restoreIfCollapsed()
        }
        restoreWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + restoreDelay,
                                      execute: work)
    }

    private func restoreIfCollapsed() {
        guard !expanded else { return }
        expanded = true
        anchorMin = nil
        anchorMax = nil
        onFlip?(true)
    }
}

private struct TabBarScrollSample: Equatable {
    var offset: Double
    var distanceFromBottom: Double
    var scrollable: Bool
}

extension View {
    /// 给 ScrollView 挂标签栏滚动感知（服务器/部署/设置页用）
    func tabBarScrollSensor(_ sensor: TabBarScrollSensor) -> some View {
        onScrollGeometryChange(for: TabBarScrollSample.self) { geo in
            TabBarScrollSample(
                offset: Double(geo.contentOffset.y),
                distanceFromBottom: Double(geo.contentSize.height
                    - geo.contentOffset.y - geo.containerSize.height),
                scrollable: geo.contentSize.height > geo.containerSize.height + 40)
        } action: { _, sample in
            sensor.sample(offset: sample.offset,
                          distanceFromBottom: sample.distanceFromBottom,
                          scrollable: sample.scrollable)
        }
        .onScrollPhaseChange { _, phase in
            sensor.phaseChanged(userScrolling: phase == .interacting
                                || phase == .decelerating,
                                stopped: phase == .idle)
        }
    }
}

/// 标签栏底部预留高度（终端页据此给快捷栏留位，避免被浮层遮挡）：
/// 完整栏 76 / 长条 30 / 键盘弹出（非 AI 页栏隐藏）0。
private struct TabBarBottomReserveKey: EnvironmentKey {
    static let defaultValue: CGFloat = 76
}

extension EnvironmentValues {
    var argosshTabBarBottomReserve: CGFloat {
        get { self[TabBarBottomReserveKey.self] }
        set { self[TabBarBottomReserveKey.self] = newValue }
    }
}

/// ui-rework 分支：底部三标签（服务器 / AI 聊天 / 设置），主题来自移植的 APP 主题系统。
struct RootTabView: View {
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    @State private var selectedTab = 0
    /// 自定义标签栏（系统栏全隐藏，tabBarMinimizeBehavior 只能缩圆图标，
    /// 达不到长条效果）：AI 页进页即缩长条、点按展开、3.5 秒自动再缩；
    /// 服务器/部署/设置页默认完整栏，上滑下滑任一方向滚动都缩长条，
    /// 停止滑动恢复完整栏（也可点长条展开）。点当前标签立即缩回。
    @State private var tabExpanded = true
    @State private var aiTabCollapseTask: Task<Void, Never>?
    @State private var scrollSensor = TabBarScrollSensor()
    /// 键盘弹出时服务器/设置页隐藏标签栏（同系统栏行为，免遮终端快捷栏）；
    /// AI 页保持原样（长条在输入栏下方）。
    @State private var keyboardVisible = false

    var body: some View {
        TabView(selection: $selectedTab) {
            ServerListView(scrollSensor: scrollSensor)
                // 浮层栏不占布局：滚动内容底部留白，最后一张卡可滚到栏上方
                .contentMargins(.bottom, 84, for: .scrollContent)
                .toolbar(.hidden, for: .tabBar)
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
            AppSettingsView(scrollSensor: scrollSensor)
                .contentMargins(.bottom, 84, for: .scrollContent)
                .toolbar(.hidden, for: .tabBar)
                .tabItem { Label(L10n.t("tab.settings", language), systemImage: "gearshape") }
                .tag(2)
        }
        .overlay(alignment: .bottom) {
            if selectedTab == 1 || !keyboardVisible {
                // 两栏常驻叠放，展开/缩回只动 offset+opacity（transform），
                // 不触发布局重排；动画只挂在浮层上，不挂整个 TabView。
                ZStack(alignment: .bottom) {
                    collapsedTabBar
                        .opacity(tabExpanded ? 0 : 1)
                        .offset(y: tabExpanded ? 16 : 0)
                        .allowsHitTesting(!tabExpanded)
                    expandedTabBar
                        .opacity(tabExpanded ? 1 : 0)
                        .offset(y: tabExpanded ? 0 : 72)
                        .allowsHitTesting(tabExpanded)
                }
                .animation(.spring(response: 0.32, dampingFraction: 0.9),
                           value: tabExpanded)
            }
        }
        .environment(\.argosshTabBarBottomReserve, bottomReserve)
        // 聊天一开始手势滚动就立即平滑缩回（一次性动画，不逐帧跟手），
        // 并取消 3.5 秒计时，避免计时在滚动中途触发与手势抢帧。
        .onReceive(NotificationCenter.default.publisher(
            for: .argosshChatScrollBegan)) { _ in
            if selectedTab == 1, tabExpanded { collapseTabBar() }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: .argosshOpenBackupFile)) { _ in
            selectedTab = 2
        }
        .onChange(of: selectedTab) { _, tab in
            // 进 AI 页默认缩成长条；服务器/设置页默认完整栏
            aiTabCollapseTask?.cancel()
            tabExpanded = tab != 1
            scrollSensor.reset(expanded: tabExpanded)
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false
        }
        // 选中气泡跟随强调紫（日间 #5B3DF0 / 夜间 #9D8CFF），气泡呈浅紫半透，
        // 与标签栏玻璃协调；不设 tint 时系统默认灰气泡，与栏体色差突兀。
        .tint(GlassTheme.accent)
        // 主题系统的日夜必须跟随 App 实际外观（日间/夜间/跟随系统），
        // 否则卡面按夜间色、文字按日间色，会黑卡黑字。
        .onAppear {
            syncTheme()
            scrollSensor.onFlip = { expanded in
                // 传感器只在服务器/部署/设置页翻转；AI 页不响应
                if selectedTab != 1 { tabExpanded = expanded }
            }
        }
        .onChange(of: colorScheme) { _, _ in syncTheme() }
    }

    /// 缩起状态：贴底长条（玻璃胶囊 + 中央把手线），点按展开
    private var collapsedTabBar: some View {
        Button {
            expandTabBar()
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
            tabBarItem(2, title: L10n.t("tab.settings", language), icon: "gearshape")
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
                collapseTabBar()
            } else {
                // 切页状态由 onChange(selectedTab) 统一复位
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

    private var bottomReserve: CGFloat {
        if selectedTab != 1, keyboardVisible { return 0 }
        return tabExpanded ? 76 : 30
    }

    private func expandTabBar() {
        tabExpanded = true
        scrollSensor.reset(expanded: true)
        aiTabCollapseTask?.cancel()
        // 只有 AI 页展开后自动再缩；服务器/部署/设置页滚动缩、停稳恢复
        if selectedTab == 1 {
            aiTabCollapseTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 3_500_000_000)
                if !Task.isCancelled { tabExpanded = false }
            }
        }
    }

    private func collapseTabBar() {
        aiTabCollapseTask?.cancel()
        tabExpanded = false
        scrollSensor.reset(expanded: false)
    }

    private func syncTheme() {
        let target: AppTheme = colorScheme == .dark ? .dark : .light
        if themeManager.selectedTheme != target {
            themeManager.selectedTheme = target
        }
    }
}

struct AppSettingsView: View {
    var scrollSensor: TabBarScrollSensor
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
                    AppLogSettingsSection()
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
            .tabBarScrollSensor(scrollSensor)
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
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
