import XCTest
import UIKit
@testable import ArgoSSH

final class AppExtrasTests: XCTestCase {

    func testL10nAllLanguagesHaveCoreKeys() {
        let keys = ["tab.servers", "tab.ai", "tab.settings",
                    "settings.language", "settings.faceID",
                    "cache.clear", "cache.clearSelected", "cache.selectHint",
                    "cache.selectedTotal", "lock.title", "servers.empty",
                    "appearance.system", "appearance.light", "appearance.dark"]
        for language in AppLanguage.allCases {
            for key in keys {
                let value = L10n.t(key, language)
                XCTAssertFalse(value.isEmpty, "\(language) \(key) empty")
                XCTAssertNotEqual(value, key, "\(language) \(key) missing")
            }
        }
        XCTAssertEqual(AppLanguage.allCases.count, 8)
        XCTAssertEqual(L10n.t("tab.settings", .zhHans), "设置")
        XCTAssertEqual(L10n.t("tab.settings", .zhHant), "設定")
        XCTAssertEqual(L10n.t("tab.settings", .en), "Settings")
    }

    /// WARP / Argo 下拉收起时显示短名称，展开菜单保留完整说明，
    /// 避免长文案把菜单挤到左侧。
    func testDeployMenuShortTitles() {
        XCTAssertEqual(WarpOption.all.count, 16)
        for option in WarpOption.all {
            for language in AppLanguage.allCases {
                XCTAssertNotEqual(L10n.t(option.shortTitleKey, language),
                                  option.shortTitleKey)
                XCTAssertFalse(L10n.t(option.shortTitleKey, language).isEmpty)
            }
        }
        XCTAssertEqual(L10n.t("deploy.warpShort.s", .zhHans),
                       "Sing-box IPv4+IPv6 · Xray 本地")
        XCTAssertEqual(L10n.t("deploy.warpShort.sx", .zhHans),
                       "Sing-box + Xray IPv4+IPv6")
        XCTAssertEqual(L10n.t("deploy.argoVlessXhttpShort", .zhHans),
                       "Vless-xhttp-enc 走 Argo")
        XCTAssertEqual(L10n.t("deploy.argoVlessXhttp", .zhHans),
                       "Vless-xhttp-enc 走 Argo（仅固定隧道）")
    }

    func testCertificateTerminalEntry() {
        XCTAssertEqual(
            DeployView.certificateCommand,
            "bash <(curl -Ls https://raw.githubusercontent.com/yonggekkk/acme-yg/main/acme.sh)")
        XCTAssertFalse(DeployView.certificateCommand.contains("\n"))
        XCTAssertFalse(DeployView.certificateCommand.contains("\r"))
        for key in [
            "deploy.certificateTitle",
            "deploy.certificateSubtitle",
            "deploy.certificateConfirmTitle",
            "deploy.certificateConfirmMessage",
            "deploy.certificateOpenTerminal",
        ] {
            for language in AppLanguage.allCases {
                XCTAssertNotEqual(L10n.t(key, language), key)
                XCTAssertFalse(L10n.t(key, language).isEmpty)
            }
        }
        XCTAssertEqual(L10n.t("deploy.certificateTitle", .zhHans), "申请域名/IP 证书")
        XCTAssertEqual(
            L10n.t("deploy.certificateSubtitle", .zhHans),
            "进终端填入命令，按回车执行；成功后打开 alns 部署。")
    }

    /// 全 App 固定小字体：聊天可选文本（UIKit）固定 .small 类别，
    /// 不跟系统字号走，与 SwiftUI dynamicTypeSize(.small) 一致。
    func testAIFontFixedSmall() {
        let expected = UIFont.preferredFont(
            forTextStyle: .body,
            compatibleWith: UITraitCollection(
                preferredContentSizeCategory: .small)).pointSize
        XCTAssertEqual(AIFont.body().pointSize, expected)
    }

    func testCacheBreakdownTotalAndFormat() {
        let breakdown = CacheBreakdown(attachments: 100, backdrop: 200,
                                       urlCache: 300, temporary: 400)
        XCTAssertEqual(breakdown.total, 1000)
        XCTAssertFalse(CacheManager.format(0).isEmpty)
        XCTAssertFalse(CacheManager.format(1_048_576).isEmpty)
    }

    /// 选择性清理：所选合计只算勾选项；空选清理不删任何东西、释放 0。
    func testCacheSelectiveClear() {
        let breakdown = CacheBreakdown(attachments: 100, backdrop: 200,
                                       urlCache: 300, temporary: 400)
        XCTAssertEqual(breakdown.selectedTotal([]), 0)
        XCTAssertEqual(breakdown.selectedTotal([.attachments]), 100)
        XCTAssertEqual(breakdown.selectedTotal([.backdrop, .temporary]), 600)
        XCTAssertEqual(breakdown.selectedTotal(Set(CacheCategory.allCases)),
                       breakdown.total)
        for category in CacheCategory.allCases {
            XCTAssertEqual(category.bytes(in: breakdown),
                           breakdown.selectedTotal([category]))
            for language in AppLanguage.allCases {
                XCTAssertNotEqual(L10n.t(category.titleKey, language),
                                  category.titleKey)
            }
        }
        let empty = CacheManager.clear([])
        XCTAssertEqual(empty.freedBytes, 0)
        XCTAssertEqual(empty.skippedFiles, 0)
    }

    @MainActor
    func testAppLockInitialStateFollowsSetting() {
        let key = "faceIDLockEnabled"
        let original = UserDefaults.standard.object(forKey: key)
        defer {
            if let original {
                UserDefaults.standard.set(original, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        UserDefaults.standard.set(false, forKey: key)
        XCTAssertFalse(AppLockManager().isLocked)
        UserDefaults.standard.set(true, forKey: key)
        XCTAssertTrue(AppLockManager().isLocked)
    }

    /// 全局语言适配：五张分表每行 8 列、占位符各语言一致，
    /// 隐私正文/部署/聊天/设置/服务层抽样 key 8 语都查得到且非 key 本身。
    func testGlobalLocalizationTables() {
        let tables = [L10n.tableDeploy, L10n.tableChat, L10n.tableAISettings,
                      L10n.tableServices, L10n.tablePrivacy, L10n.tableLog]
        var total = 0
        for table in tables {
            for (key, row) in table {
                total += 1
                XCTAssertEqual(row.count, 8, key)
                let placeholders = row.map {
                    $0.components(separatedBy: "%@").count
                }
                XCTAssertTrue(placeholders.allSatisfy { $0 == placeholders[0] }, key)
                for language in AppLanguage.allCases {
                    XCTAssertNotEqual(L10n.t(key, language), key, key)
                    XCTAssertFalse(L10n.t(key, language).isEmpty, key)
                }
            }
        }
        XCTAssertGreaterThan(total, 700)
        // 隐私正文全文：11 节标题+正文 8 语齐全
        for section in 1...11 {
            for language in AppLanguage.allCases {
                XCTAssertNotEqual(L10n.t("privacy.s\(section)t", language),
                                  "privacy.s\(section)t")
                XCTAssertNotEqual(L10n.t("privacy.s\(section)a", language),
                                  "privacy.s\(section)a")
            }
        }
        XCTAssertEqual(L10n.t("privacy.s8t", .es), "8. Seguimiento y analítica")
        XCTAssertEqual(L10n.t("deploy.deploy", .en), "Deploy")
    }
}
