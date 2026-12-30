import XCTest
@testable import ArgoSSH

@MainActor
final class ThemeBlueTests: XCTestCase {

    func testDefaultAccentIsSystemBlue() {
        XCTAssertEqual(ThemeManager.defaultAccentHex, "#007AFF")
        XCTAssertEqual(ThemeManager.migratedAccentHex(saved: nil, migrationDone: false),
                       "#007AFF")
    }

    func testLegacyDefaultPurpleMigratesOnlyOnce() {
        XCTAssertEqual(
            ThemeManager.migratedAccentHex(saved: "#7359F2", migrationDone: false),
            "#007AFF")
        XCTAssertEqual(
            ThemeManager.migratedAccentHex(saved: "#7359f2", migrationDone: false),
            "#007AFF")
        // 迁移完成后用户手动选回旧紫色，应尊重其选择。
        XCTAssertEqual(
            ThemeManager.migratedAccentHex(saved: "#7359F2", migrationDone: true),
            "#7359F2")
    }

    func testCustomAccentIsPreserved() {
        XCTAssertEqual(
            ThemeManager.migratedAccentHex(saved: "#34C759", migrationDone: false),
            "#34C759")
    }

    func testDefaultPresetIsOceanBlue() {
        XCTAssertEqual(ThemeManager.defaultPresetID, "ocean")
        XCTAssertEqual(ThemeManager.migratedPresetID(saved: nil, migrationDone: false),
                       "ocean")
        XCTAssertEqual(
            ThemeManager.migratedPresetID(saved: "catppuccin-macchiato",
                                          migrationDone: false),
            "ocean")
    }

    func testOtherPresetAndClearedPresetArePreserved() {
        XCTAssertEqual(
            ThemeManager.migratedPresetID(saved: "dracula", migrationDone: false),
            "dracula")
        XCTAssertNil(
            ThemeManager.migratedPresetID(saved: "none", migrationDone: false))
        XCTAssertEqual(
            ThemeManager.migratedPresetID(saved: "catppuccin-macchiato",
                                          migrationDone: true),
            "catppuccin-macchiato")
    }
}
