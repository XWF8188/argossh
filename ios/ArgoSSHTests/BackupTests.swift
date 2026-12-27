import XCTest
@testable import ArgoSSH

final class BackupTests: XCTestCase {
    func testBackupKeyAllowlist() {
        for key in ["servers.v1", "ai.conversations.v1", "ai.memories.v1",
                    "ai.mcpServers.v1", "terminal.history.v1",
                    "deployPreset.v2.x", "hostkey.example.com:22",
                    "statusThresholds.cpu.yellow", "APP.glassIntensity",
                    "appearance", "appLanguage"] {
            XCTAssertTrue(BackupService.isBackupKey(key), key)
        }
        XCTAssertFalse(BackupService.isBackupKey("faceIDLockEnabled"))
        XCTAssertFalse(BackupService.isBackupKey("com.apple.something"))
    }

    func testPlainBackupHasNoCredentials() throws {
        let data = try BackupService.makeBackup(password: nil)
        let preview = try BackupService.parse(data, password: nil)
        XCTAssertFalse(preview.envelope.encrypted)
        XCTAssertFalse(preview.envelope.includesCredentials)
        XCTAssertTrue(preview.payload.credentials.isEmpty)
    }

    func testEncryptedRoundTripAndWrongPassword() throws {
        let data = try BackupService.makeBackup(password: "correct-horse-8")
        let preview = try BackupService.parse(data, password: "correct-horse-8")
        XCTAssertTrue(preview.envelope.encrypted)
        XCTAssertTrue(preview.envelope.includesCredentials)
        XCTAssertThrowsError(try BackupService.parse(data, password: "wrong-password"))
        XCTAssertThrowsError(try BackupService.parse(data, password: nil))
        // 密文里不应出现明文凭据字段名
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("sshPassword."))
    }

    func testRejectsNonBackupAndFutureVersion() {
        XCTAssertThrowsError(try BackupService.parse(Data("{}".utf8), password: nil))
        let future = """
        {"format":"argossh-backup","version":99,"createdAt":"x","appVersion":"9",
         "encrypted":false,"includesCredentials":false,
         "payload":{"defaults":{},"credentials":{}}}
        """
        XCTAssertThrowsError(try BackupService.parse(Data(future.utf8), password: nil))
    }

    func testApplyRestoresDefaults() throws {
        let suite = "backup-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("old", forKey: "appearance")
        let payload = BackupService.Payload(defaults: [
            "appearance": try PropertyListSerialization.data(
                fromPropertyList: "dark", format: .binary, options: 0).base64EncodedString(),
        ], credentials: [:])
        let envelope = BackupService.Envelope(
            format: BackupService.format, version: 1, createdAt: "x",
            appVersion: "1.1.0", encrypted: false, includesCredentials: false,
            salt: nil, sealedBox: nil, payload: payload)
        try BackupService.apply(
            BackupService.Preview(envelope: envelope, payload: payload),
            defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: "appearance"), "dark")
    }
}
