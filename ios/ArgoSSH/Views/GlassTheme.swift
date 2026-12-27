import SwiftUI
import UIKit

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
    /// 人体工程学色彩（WCAG 对比度审计后）：日间加深、夜间柔化降饱和，
    /// 卡面各强度下正文 ≥4.5:1；主文字不用纯黑/纯白防眩光。
    static func adaptive(light: String, dark: String) -> Color {
        Color(uiColor: UIColor { traits in
            UIColor(Color(hex: traits.userInterfaceStyle == .dark ? dark : light))
        })
    }
    static let accent = adaptive(light: "#5B3DF0", dark: "#9D8CFF")
    static let readablePrimary = adaptive(light: "#1C1E24", dark: "#E8EAEE")
    static let readableSecondary = adaptive(light: "#55565C", dark: "#C7CBD1")
    static let statusBlue = adaptive(light: "#0B63CE", dark: "#5EA8FF")
    static let statusCyan = adaptive(light: "#0B6E8C", dark: "#6FD3E7")
    static let statusPurple = adaptive(light: "#8E44AD", dark: "#C792EA")
    static let statusPink = adaptive(light: "#C2185B", dark: "#FF7A9C")
    static let statusOrange = adaptive(light: "#9A5400", dark: "#FFB25E")
    static let statusRed = adaptive(light: "#C62828", dark: "#FF7A70")
    /// 浮层栏面（标签长条/展开栏）：近实色填充不用 backdrop 模糊，
    /// 展开/缩回动画与滚动合成时不逐帧重采样背景，避免卡顿。
    static let barSurface = adaptive(light: "#F7F9FB", dark: "#16222E")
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
    var shadow: Bool = true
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
                    .foregroundStyle(GlassTheme.readableSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(GlassTheme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .themedGlassCard(cornerRadius: GlassTheme.cardRadius, shadow: shadow)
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
        .foregroundStyle(GlassTheme.readablePrimary)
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
