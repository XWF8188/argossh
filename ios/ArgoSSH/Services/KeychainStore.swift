import Foundation
import Security

/// 轻量 Keychain 封装：SSH 密码/私钥/私钥口令、AI 凭据、MCP 令牌分 service 存。
/// 凭据只存在手机 Keychain 里，不进 UserDefaults/JSON、不上传任何地方。
enum KeychainStore {
    private static let service = "com.weibreeze.argossh.ssh-password"
    private static let privateKeyService = "com.weibreeze.argossh.ssh-private-key"
    private static let passphraseService = "com.weibreeze.argossh.ssh-private-key-passphrase"

    // MARK: - SSH 凭据（密码与私钥可同时保存）

    static func savePassword(_ password: String, for serverID: UUID) {
        save(password, service: service, account: serverID.uuidString)
    }

    static func password(for serverID: UUID) -> String? {
        read(service: service, account: serverID.uuidString)
    }

    static func deletePassword(for serverID: UUID) {
        delete(service: service, account: serverID.uuidString)
    }

    static func savePrivateKey(_ privateKey: String, for serverID: UUID) {
        save(privateKey, service: privateKeyService, account: serverID.uuidString)
    }

    static func privateKey(for serverID: UUID) -> String? {
        read(service: privateKeyService, account: serverID.uuidString)
    }

    static func deletePrivateKey(for serverID: UUID) {
        delete(service: privateKeyService, account: serverID.uuidString)
    }

    static func savePrivateKeyPassphrase(_ passphrase: String, for serverID: UUID) {
        save(passphrase, service: passphraseService, account: serverID.uuidString)
    }

    static func privateKeyPassphrase(for serverID: UUID) -> String? {
        read(service: passphraseService, account: serverID.uuidString)
    }

    static func deletePrivateKeyPassphrase(for serverID: UUID) {
        delete(service: passphraseService, account: serverID.uuidString)
    }

    /// 删除一台服务器的全部 SSH 凭据（删服务器时调用）。
    static func deleteSSHCredentials(for serverID: UUID) {
        deletePassword(for: serverID)
        deletePrivateKey(for: serverID)
        deletePrivateKeyPassphrase(for: serverID)
    }

    // MARK: - 通用读写（空值=删除）

    private static func save(_ value: String, service: String, account: String) {
        delete(service: service, account: account)
        guard !value.isEmpty, let data = value.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    private static func read(service: String, account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private static func delete(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }

    // MARK: - AI 凭据（API Key / SOCKS5 密码），与 SSH 密码分开的 service

    private static let aiService = "com.weibreeze.argossh.ai-credential"

    static func saveAICredential(_ value: String, account: String) {
        save(value, service: aiService, account: account)
    }

    static func aiCredential(account: String) -> String? {
        read(service: aiService, account: account)
    }

    static func deleteAICredential(account: String) {
        delete(service: aiService, account: account)
    }

    // MARK: - MCP 服务器令牌（独立 service，与 SSH 密码/AI 凭据分开）

    private static let mcpService = "com.weibreeze.argossh.mcp-token"

    static func saveMCPToken(_ token: String, for serverID: UUID) {
        save(token, service: mcpService, account: serverID.uuidString)
    }

    static func mcpToken(for serverID: UUID) -> String? {
        read(service: mcpService, account: serverID.uuidString)
    }

    static func deleteMCPToken(for serverID: UUID) {
        delete(service: mcpService, account: serverID.uuidString)
    }
}
