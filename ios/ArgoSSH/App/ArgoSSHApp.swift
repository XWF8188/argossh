import SwiftUI
import UIKit

@main
struct ArgoSSHApp: App {
    init() {
        AppLog.success(.app, operation: "app.launch")
        // v1.1.4 移除桌面小组件：清掉旧版残留配置与折叠状态，不再备份/恢复。
        for key in ["widget.serverName", "widget.host", "widget.port",
                    "settingsSectionExpanded.widget"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        // 未选中标签用次要色（日间 #55565C / 夜间 #C7CBD1），与选中强调紫拉开层级；
        // 只改图标文字色，不动标签栏玻璃背景与选中气泡（气泡由 RootTabView 的 tint 驱动）。
        UITabBar.appearance().unselectedItemTintColor = UIColor { traits in
            UIColor(Color(hex: traits.userInterfaceStyle == .dark ? "#C7CBD1" : "#55565C"))
        }
    }
    @StateObject private var serverStore = ServerStore()
    @StateObject private var aiStore = AIStore()
    @StateObject private var lockManager = AppLockManager()
    @AppStorage("appearance") private var appearance: AppearanceMode = .system
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    @AppStorage("appTextSize") private var textSize: AppTextSize = .standard
    @AppStorage("faceIDLockEnabled") private var faceIDEnabled = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ZStack {
                // 首次解锁前不渲染内容页：首帧只有锁定页，面容弹窗不和
                // 服务器列表/背景图渲染抢主线程（提速）；解锁过一次后保持
                // 挂载，再锁不丢导航/聊天状态。
                if lockManager.hasEnteredContent {
                    RootTabView()
                        .environmentObject(serverStore)
                        .environmentObject(aiStore)
                        .environment(ThemeManager.shared)
                }
                // 面容锁定全屏盖住内容；非活跃（切后台/弹窗）时先上隐私遮罩，
                // 防 App 切换器快照泄露（仅开启面容解锁时）。无动画直显。
                if lockManager.isLocked {
                    AppLockView(lockManager: lockManager)
                } else if faceIDEnabled, scenePhase != .active {
                    AppPrivacyCover()
                }
            }
            .onAppear { lockManager.startUnlock() }
            .preferredColorScheme(appearance.colorScheme)
            // 文字大小真缩放全 App（固定档位覆盖系统动态字体，见 AppTextSize 说明）
            .dynamicTypeSize(textSize.dynamicTypeSize)
            // 语言切换即时生效：locale 驱动系统控件/日期格式，文案走 L10n 查表
            .environment(\.locale, Locale(identifier: language.localeID))
            .onChange(of: scenePhase) { _, phase in
                lockManager.handleScenePhase(phase)
            }
            // Files 里点备份文件用 ArgoSSH 打开：拷贝读入收件箱，
            // 切到设置页后由备份分区弹出导入页（锁定中也不丢）。
            .onOpenURL { url in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    BackupImportInbox.shared.store(data)
                    NotificationCenter.default.post(
                        name: .argosshOpenBackupFile, object: nil)
                } else {
                    AppLog.record(.app, .warning, operation: "app.exception",
                                  success: false, errorCode: "openURLReadFailed")
                }
            }
        }
    }
}
