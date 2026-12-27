import XCTest
@testable import ArgoSSH

final class AppExtrasTests: XCTestCase {

    func testL10nAllLanguagesHaveCoreKeys() {
        let keys = ["tab.servers", "tab.ai", "tab.settings",
                    "settings.language", "settings.textSize", "settings.faceID",
                    "cache.clear", "cache.clearSelected", "cache.selectHint",
                    "cache.selectedTotal", "lock.title", "servers.empty",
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

    /// 聊天可选文本（UIKit）必须跟 App 文字大小走，不能只跟系统字号。
    func testAIFontFollowsAppTextSize() {
        XCTAssertEqual(AIFont.contentSizeCategory(for: .small), .small)
        XCTAssertEqual(AIFont.contentSizeCategory(for: .standard), .large)
        XCTAssertEqual(AIFont.contentSizeCategory(for: .large), .extraLarge)
        XCTAssertEqual(AIFont.contentSizeCategory(for: .xlarge), .extraExtraLarge)
        let key = "appTextSize"
        let original = UserDefaults.standard.object(forKey: key)
        defer {
            if let original {
                UserDefaults.standard.set(original, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        UserDefaults.standard.set(AppTextSize.small.rawValue, forKey: key)
        let small = AIFont.body().pointSize
        UserDefaults.standard.set(AppTextSize.xlarge.rawValue, forKey: key)
        let xlarge = AIFont.body().pointSize
        XCTAssertLessThan(small, xlarge)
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
}
