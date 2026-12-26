import SwiftUI

// 本目录主题系统移植自 pxx917144686/APP（Unlicense 许可证，允许复制/修改/商用）。
// 出处：https://github.com/pxx917144686/APP
// 适配说明：切断对方业务/语言/图标资源依赖，本文件补齐其工程内的基础扩展。

extension Color {
    init(hex: String) {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        var rgb: UInt64 = 0
        Scanner(string: value).scanHexInt64(&rgb)
        let r, g, b, a: Double
        switch value.count {
        case 8:
            r = Double((rgb >> 24) & 0xFF) / 255
            g = Double((rgb >> 16) & 0xFF) / 255
            b = Double((rgb >> 8) & 0xFF) / 255
            a = Double(rgb & 0xFF) / 255
        default:
            r = Double((rgb >> 16) & 0xFF) / 255
            g = Double((rgb >> 8) & 0xFF) / 255
            b = Double(rgb & 0xFF) / 255
            a = 1
        }
        self.init(red: r, green: g, blue: b, opacity: a)
    }
}

extension String {
    /// 对方工程的本地化扩展占位：我们只用中文，键名即文案或回退中文映射。
    var localized: String {
        switch self {
        case "a11y_on": return "开"
        case "a11y_off": return "关"
        case "searching": return "搜索中…"
        case "search_return_to_complete": return "按回车完成"
        case "light_mode": return "浅色"
        case "dark_mode": return "深色"
        case "search": return "搜索"
        default: return self
        }
    }
}
