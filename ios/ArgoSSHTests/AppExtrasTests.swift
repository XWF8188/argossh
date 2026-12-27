import XCTest
@testable import ArgoSSH

final class AppExtrasTests: XCTestCase {

    func testL10nAllLanguagesHaveCoreKeys() {
        let keys = ["tab.servers", "tab.ai", "tab.settings",
                    "settings.language", "settings.textSize", "settings.faceID",
                    "cache.clear", "lock.title", "servers.empty",
                    "appearance.system", "appearance.light", "appearance.dark",
                    "textSize.small", "textSize.standard",
                    "textSize.large", "textSize.xlarge"]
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

    func testTextSizeMapping() {
        XCTAssertEqual(AppTextSize.small.dynamicTypeSize, .small)
        XCTAssertEqual(AppTextSize.standard.dynamicTypeSize, .large)
        XCTAssertEqual(AppTextSize.large.dynamicTypeSize, .xLarge)
        XCTAssertEqual(AppTextSize.xlarge.dynamicTypeSize, .xxLarge)
    }

    func testCacheBreakdownTotalAndFormat() {
        let breakdown = CacheBreakdown(attachments: 100, backdrop: 200,
                                       urlCache: 300, temporary: 400)
        XCTAssertEqual(breakdown.total, 1000)
        XCTAssertFalse(CacheManager.format(0).isEmpty)
        XCTAssertFalse(CacheManager.format(1_048_576).isEmpty)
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
}
