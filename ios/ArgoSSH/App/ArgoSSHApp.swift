import SwiftUI
import UIKit

@main
struct ArgoSSHApp: App {
    init() {
        // 未选中标签用次要色（日间 #55565C / 夜间 #C7CBD1），与选中强调紫拉开层级；
        // 只改图标文字色，不动标签栏玻璃背景与选中气泡（气泡由 RootTabView 的 tint 驱动）。
        UITabBar.appearance().unselectedItemTintColor = UIColor { traits in
            UIColor(Color(hex: traits.userInterfaceStyle == .dark ? "#C7CBD1" : "#55565C"))
        }
    }
    @StateObject private var serverStore = ServerStore()
    @StateObject private var aiStore = AIStore()
    @AppStorage("appearance") private var appearance: AppearanceMode = .system

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(serverStore)
                .environmentObject(aiStore)
                .environment(ThemeManager.shared)
                .preferredColorScheme(appearance.colorScheme)
        }
    }
}
