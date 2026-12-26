import SwiftUI

/// Liquid Glass 主题层（iOS 26+ 原生 API）。
/// 统一尺度：页面边距 16、卡片间距 14、卡片圆角 24、卡内边距 16。
/// 原则：玻璃不叠玻璃——卡片是玻璃，卡内的输入框/代码块只用半透明填充，不再套 glassEffect。
/// 显示模式：日间 / 夜间 / 跟随系统，存 AppStorage("appearance")。
enum AppearanceMode: String, CaseIterable {
    case system
    case light
    case dark

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "日间"
        case .dark: return "夜间"
        }
    }

    var icon: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum GlassTheme {
    static let pagePadding: CGFloat = 16
    static let cardSpacing: CGFloat = 14
    static let cardRadius: CGFloat = 24
    static let cardPadding: CGFloat = 16
    static let accent = Color(red: 0.45, green: 0.35, blue: 0.95)
}

/// 全局固定背景：蓝/紫/粉光晕渐变，滚动时不跟滚，给玻璃提供折射内容。
/// 深色/浅色各一套（colorScheme 适配），浅色是淡彩光晕，深色是深蓝紫光晕。
struct GlassBackground: View {
    var body: some View {
        LiquidGlassBackdrop()
    }

}

/// 玻璃卡片：一个模块一个框，标题在框内顶部。
struct GlassCard<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title)
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            content
            if let footer {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(GlassTheme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .themedGlassCard(cornerRadius: GlassTheme.cardRadius)
    }
}

/// 卡内输入框底：半透明填充 + 细边框（不是玻璃，避免玻璃叠玻璃）。
struct GlassFieldModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.10), lineWidth: 1)
            )
    }
}

extension View {
    func glassField() -> some View {
        modifier(GlassFieldModifier())
    }

    /// 页面骨架：固定光晕背景 + 内容滚动，导航栏透明让玻璃工具栏自己呈现。
    func glassPage() -> some View {
        ZStack {
            GlassBackground()
            self
        }
        .toolbarBackground(.hidden, for: .navigationBar)
    }
}

/// 卡内行分隔线，与玻璃协调的淡线。
struct GlassDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 1)
    }
}
