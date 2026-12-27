import Foundation
import SwiftUI
import CryptoKit
import CommonCrypto
import UniformTypeIdentifiers

/// 备份与恢复：导出/导入 App 全部数据。
/// 含：服务器配置、部署预设、主机指纹、终端命令片段、AI 服务商/设置/聊天历史/
/// 已发送消息/Open Chats、技能、记忆库、MCP 配置、阈值/外观/语言/文字大小等设置。
/// 凭据（SSH 密码/私钥/口令、API Key、SOCKS5 密码、MCP 令牌）只进加密备份
/// （PBKDF2-HMAC-SHA256 21 万轮 + AES-256-GCM，用户自设密码）；
/// 明文备份不含任何凭据，导入后需重填。面容解锁开关是本机安全设置，不随备份迁移。
enum BackupService {
    static let format = "argossh-backup"
    static let currentVersion = 1

    struct Envelope: Codable {
        var format: String
        var version: Int
        var createdAt: String
        var appVersion: String
        var encrypted: Bool
        var includesCredentials: Bool
        var salt: String?        // base64，加密时
        var sealedBox: String?   // base64 AES-GCM combined，加密时
        var payload: Payload?    // 明文时（不含凭据）
    }

    struct Payload: Codable {
        /// UserDefaults 键 → plist 序列化后 base64
        var defaults: [String: String]
        /// 凭据键 → 值（仅加密备份内出现）
        var credentials: [String: String]
    }

    enum BackupError: LocalizedError {
        case notBackup, unsupportedVersion(Int), wrongPassword, corrupted, io(String)
        var errorDescription: String? {
            // 错误文案跟随 App 语言（与界面同一 AppStorage 键）
            let language = AppLanguage(
                rawValue: UserDefaults.standard.string(forKey: "appLanguage") ?? "")
                ?? .zhHans
            switch self {
            case .notBackup: return L10n.t("backup.err.notBackup", language)
            case .unsupportedVersion(let v):
                return String(format: L10n.t("backup.err.unsupportedVersion", language),
                              "\(v)", "\(currentVersion)")
            case .wrongPassword: return L10n.t("backup.err.wrongPassword", language)
            case .corrupted: return L10n.t("backup.err.corrupted", language)
            case .io(let m): return m
            }
        }
    }

    // MARK: - 备份范围（白名单，一项不落但不带系统杂项）

    static let exactKeys: Set<String> = [
        "servers.v1",
        "ai.providers.v1", "ai.activeProviderID", "ai.settings.v1",
        "ai.conversations.v1", "ai.skills.v1", "ai.sentMessages.v1",
        "ai.memories.v1", "ai.mcpServers.v1", "ai.openChatIDs.v1",
        "appearance", "appLanguage", "appTextSize", "terminal.snippets.v1",
        "Feather.userInterfaceStyle",
    ]
    static let keyPrefixes = [
        "deployPreset.", "deployPreset", "hostkey.",
        "statusThresholds.", "settingsSectionExpanded.", "APP.",
    ]
    /// 本机安全设置不迁移：换机后由用户在新机重新开启。
    static let excludedKeys: Set<String> = ["faceIDLockEnabled"]

    static func isBackupKey(_ key: String) -> Bool {
        if excludedKeys.contains(key) { return false }
        if exactKeys.contains(key) { return true }
        return keyPrefixes.contains { key.hasPrefix($0) }
    }

    /// 导出前清单（与实际收集范围一致，名实审计用），文案走 L10n 跟随语言。
    static let manifestKeys = [
        "backup.m.servers", "backup.m.presets", "backup.m.hostkeys",
        "backup.m.providers", "backup.m.chats", "backup.m.skills",
        "backup.m.memory", "backup.m.mcp", "backup.m.settings",
        "backup.m.snippets",
    ]
    static func manifestLines(_ language: AppLanguage) -> [String] {
        manifestKeys.map { L10n.t($0, language) }
    }
    static func credentialManifestLine(_ language: AppLanguage) -> String {
        L10n.t("backup.m.credentials", language)
    }

    // MARK: - 收集

    static func collectDefaults(_ defaults: UserDefaults = .standard) -> [String: String] {
        var out: [String: String] = [:]
        for (key, value) in defaults.dictionaryRepresentation() where isBackupKey(key) {
            if let data = try? PropertyListSerialization.data(
                fromPropertyList: value, format: .binary, options: 0) {
                out[key] = data.base64EncodedString()
            }
        }
        return out
    }

    /// 按已存配置的 ID 逐个从 Keychain 取凭据（不枚举 Keychain 全量）。
    static func collectCredentials(defaults: UserDefaults = .standard) -> [String: String] {
        var out: [String: String] = [:]
        for id in ids(in: defaults.data(forKey: "servers.v1")) {
            if let v = KeychainStore.password(for: id) { out["sshPassword.\(id.uuidString)"] = v }
            if let v = KeychainStore.privateKey(for: id) { out["sshPrivateKey.\(id.uuidString)"] = v }
            if let v = KeychainStore.privateKeyPassphrase(for: id) {
                out["sshPrivateKeyPassphrase.\(id.uuidString)"] = v
            }
        }
        for id in ids(in: defaults.data(forKey: "ai.providers.v1")) {
            if let v = KeychainStore.aiCredential(account: "apikey.\(id.uuidString)") {
                out["apiKey.\(id.uuidString)"] = v
            }
        }
        if let v = KeychainStore.aiCredential(account: "socks5.password") {
            out["socks5Password"] = v
        }
        for id in ids(in: defaults.data(forKey: "ai.mcpServers.v1")) {
            if let v = KeychainStore.mcpToken(for: id) { out["mcpToken.\(id.uuidString)"] = v }
        }
        return out
    }

    private static func ids(in data: Data?) -> [UUID] {
        guard let data,
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return [] }
        return array.compactMap { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) }
    }

    // MARK: - 导出

    static func makeBackup(password: String?) throws -> Data {
        let payload = Payload(
            defaults: collectDefaults(),
            credentials: password == nil ? [:] : collectCredentials())
        let payloadData = try JSONEncoder().encode(payload)
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        var envelope = Envelope(
            format: format, version: currentVersion,
            createdAt: ISO8601DateFormatter().string(from: Date()),
            appVersion: version, encrypted: password != nil,
            includesCredentials: password != nil,
            salt: nil, sealedBox: nil, payload: nil)
        if let password {
            let salt = randomBytes(16)
            let key = try deriveKey(password: password, salt: salt)
            let sealed = try AES.GCM.seal(payloadData, using: key)
            guard let combined = sealed.combined else { throw BackupError.corrupted }
            envelope.salt = salt.base64EncodedString()
            envelope.sealedBox = combined.base64EncodedString()
        } else {
            envelope.payload = payload
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(envelope)
    }

    // MARK: - 导入（先全量校验，失败不破坏现有数据）

    struct Preview {
        var envelope: Envelope
        var payload: Payload
    }

    /// 解析并解密（加密备份需密码），校验通过才返回；不写任何数据。
    static func parse(_ data: Data, password: String?) throws -> Preview {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.format == format else { throw BackupError.notBackup }
        guard envelope.version <= currentVersion else {
            throw BackupError.unsupportedVersion(envelope.version)
        }
        let payload: Payload
        if envelope.encrypted {
            guard let password, !password.isEmpty,
                  let saltB64 = envelope.salt, let salt = Data(base64Encoded: saltB64),
                  let boxB64 = envelope.sealedBox, let combined = Data(base64Encoded: boxB64)
            else { throw BackupError.wrongPassword }
            let key = try deriveKey(password: password, salt: salt)
            guard let box = try? AES.GCM.SealedBox(combined: combined),
                  let plain = try? AES.GCM.open(box, using: key),
                  let decoded = try? JSONDecoder().decode(Payload.self, from: plain)
            else { throw BackupError.wrongPassword }
            payload = decoded
        } else {
            guard let plain = envelope.payload else { throw BackupError.corrupted }
            payload = plain
        }
        // 逐项校验可还原，任一坏项整体拒绝
        for (key, b64) in payload.defaults {
            guard isBackupKey(key), let raw = Data(base64Encoded: b64),
                  (try? PropertyListSerialization.propertyList(
                      from: raw, options: [], format: nil)) != nil
            else { throw BackupError.corrupted }
        }
        return Preview(envelope: envelope, payload: payload)
    }

    /// 应用导入：先快照现有数据，中途失败自动回滚。
    static func apply(_ preview: Preview, defaults: UserDefaults = .standard) throws {
        let snapshotDefaults = collectDefaults(defaults)
        let snapshotCredentials = collectCredentials(defaults: defaults)
        do {
            // 清掉白名单内现有键再写入，避免旧预设/指纹残留混入
            for key in defaults.dictionaryRepresentation().keys where isBackupKey(key) {
                defaults.removeObject(forKey: key)
            }
            for (key, b64) in preview.payload.defaults {
                guard let raw = Data(base64Encoded: b64),
                      let value = try? PropertyListSerialization.propertyList(
                          from: raw, options: [], format: nil)
                else { throw BackupError.corrupted }
                defaults.set(value, forKey: key)
            }
            if preview.envelope.includesCredentials {
                // 先清旧凭据再写新凭据（按旧 ID 清，防残留）
                writeCredentials(snapshotCredentials, deleting: true)
                writeCredentials(preview.payload.credentials, deleting: false)
            }
        } catch {
            // 回滚
            for key in defaults.dictionaryRepresentation().keys where isBackupKey(key) {
                defaults.removeObject(forKey: key)
            }
            for (key, b64) in snapshotDefaults {
                if let raw = Data(base64Encoded: b64),
                   let value = try? PropertyListSerialization.propertyList(
                       from: raw, options: [], format: nil) {
                    defaults.set(value, forKey: key)
                }
            }
            if preview.envelope.includesCredentials {
                writeCredentials(preview.payload.credentials, deleting: true)
                writeCredentials(snapshotCredentials, deleting: false)
            }
            throw error
        }
    }

    private static func writeCredentials(_ credentials: [String: String], deleting: Bool) {
        for (key, value) in credentials {
            let parts = key.split(separator: ".", maxSplits: 1).map(String.init)
            switch parts.first {
            case "sshPassword":
                if let id = parts.last.flatMap(UUID.init(uuidString:)) {
                    deleting ? KeychainStore.deletePassword(for: id)
                             : KeychainStore.savePassword(value, for: id)
                }
            case "sshPrivateKey":
                if let id = parts.last.flatMap(UUID.init(uuidString:)) {
                    deleting ? KeychainStore.deletePrivateKey(for: id)
                             : KeychainStore.savePrivateKey(value, for: id)
                }
            case "sshPrivateKeyPassphrase":
                if let id = parts.last.flatMap(UUID.init(uuidString:)) {
                    deleting ? KeychainStore.deletePrivateKeyPassphrase(for: id)
                             : KeychainStore.savePrivateKeyPassphrase(value, for: id)
                }
            case "apiKey":
                if parts.count == 2 {
                    deleting ? KeychainStore.deleteAICredential(account: "apikey.\(parts[1])")
                             : KeychainStore.saveAICredential(value, account: "apikey.\(parts[1])")
                }
            case "socks5Password":
                deleting ? KeychainStore.deleteAICredential(account: "socks5.password")
                         : KeychainStore.saveAICredential(value, account: "socks5.password")
            case "mcpToken":
                if let id = parts.last.flatMap(UUID.init(uuidString:)) {
                    deleting ? KeychainStore.deleteMCPToken(for: id)
                             : KeychainStore.saveMCPToken(value, for: id)
                }
            default:
                break
            }
        }
    }

    // MARK: - 密钥派生

    private static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }

    static func deriveKey(password: String, salt: Data) throws -> SymmetricKey {
        var derived = [UInt8](repeating: 0, count: 32)
        let passwordBytes = Array(password.utf8)
        let status = salt.withUnsafeBytes { saltPtr in
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2),
                passwordBytes, passwordBytes.count,
                saltPtr.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                210_000, &derived, derived.count)
        }
        guard status == kCCSuccess else { throw BackupError.corrupted }
        return SymmetricKey(data: Data(derived))
    }
}

// MARK: - 设置页分区

struct BackupSettingsSection: View {
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    @State private var exportPassword = ""
    @State private var exportPasswordConfirm = ""
    @State private var includeCredentials = true
    @State private var exportFile: BackupFile?
    @State private var showImporter = false
    @State private var pendingData: Data?
    @State private var importPassword = ""
    @State private var preview: BackupService.Preview?
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        GlassCard(title: L10n.t("backup.title", language), collapseKey: "backup", defaultExpanded: false) {
            Text(L10n.t("backup.includes", language))
                .font(.subheadline.bold())
            ForEach(BackupService.manifestLines(language), id: \.self) { line in
                Label(line, systemImage: "checkmark.circle")
                    .font(.footnote)
                    .foregroundStyle(GlassTheme.readableSecondary)
            }
            Label(BackupService.credentialManifestLine(language),
                  systemImage: includeCredentials ? "lock.fill" : "lock.open")
                .font(.footnote)
                .foregroundStyle(includeCredentials
                                 ? GlassTheme.readableSecondary : GlassTheme.statusRed)
            Text(L10n.t(includeCredentials ? "backup.noteEncrypted" : "backup.notePlain",
                        language))
                .font(.footnote)
                .foregroundStyle(GlassTheme.readableSecondary)

            Toggle(L10n.t("backup.encryptedToggle", language), isOn: $includeCredentials)
            if includeCredentials {
                SecureField(L10n.t("backup.passwordPlaceholder", language), text: $exportPassword)
                    .glassField()
                SecureField(L10n.t("backup.passwordConfirm", language), text: $exportPasswordConfirm)
                    .glassField()
            }
            Button {
                export()
            } label: {
                Label(L10n.t("backup.export", language), systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.glassProminent)
            .disabled(busy || (includeCredentials &&
                        (exportPassword.count < 8 || exportPassword != exportPasswordConfirm)))

            GlassDivider()

            Button {
                showImporter = true
            } label: {
                Label(L10n.t("backup.import", language), systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.glass)
            .disabled(busy)
            Text(L10n.t("backup.importNote", language))
                .font(.footnote)
                .foregroundStyle(GlassTheme.readableSecondary)

            if let message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(GlassTheme.readableSecondary)
            }
        }
        .fileExporter(isPresented: Binding(
            get: { exportFile != nil }, set: { if !$0 { exportFile = nil } }),
            document: exportFile,
            contentType: .json,
            defaultFilename: BackupFile.defaultName) { result in
            if case .failure(let error) = result {
                message = String(format: L10n.t("backup.exportFailed", language), error.localizedDescription)
            } else {
                message = L10n.t("backup.exportDone", language)
            }
            exportFile = nil
        }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [.json, .data, .item]) { result in
            switch result {
            case .success(let url):
                loadImport(url)
            case .failure(let error):
                message = String(format: L10n.t("backup.readFailed", language), error.localizedDescription)
            }
        }
        .alert(L10n.t("backup.importTitle", language), isPresented: Binding(
            get: { pendingData != nil && preview == nil },
            set: { if !$0 { pendingData = nil } })) {
            SecureField(L10n.t("backup.importPassword", language), text: $importPassword)
            Button(L10n.t("common.cancel", language), role: .cancel) { pendingData = nil }
            Button(L10n.t("backup.validatePreview", language)) { validateImport() }
        } message: {
            Text(L10n.t("backup.importPasswordNote", language))
        }
        .alert(L10n.t("backup.confirmOverwriteTitle", language), isPresented: Binding(
            get: { preview != nil }, set: { if !$0 { preview = nil } })) {
            Button(L10n.t("common.cancel", language), role: .cancel) { preview = nil }
            Button(L10n.t("backup.overwrite", language), role: .destructive) { applyImport() }
        } message: {
            if let preview {
                Text(String(format: L10n.t(
                        preview.envelope.includesCredentials
                            ? "backup.previewWithCred" : "backup.previewNoCred",
                        language),
                    preview.envelope.createdAt, preview.envelope.appVersion))
            }
        }
    }

    private func export() {
        busy = true
        defer { busy = false }
        do {
            let data = try BackupService.makeBackup(
                password: includeCredentials ? exportPassword : nil)
            exportFile = BackupFile(data: data)
            exportPassword = ""
            exportPasswordConfirm = ""
        } catch {
            message = String(format: L10n.t("backup.exportFailed", language), error.localizedDescription)
        }
    }

    private func loadImport(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            pendingData = try Data(contentsOf: url)
            importPassword = ""
        } catch {
            message = String(format: L10n.t("backup.readFailed", language), error.localizedDescription)
        }
    }

    private func validateImport() {
        guard let pendingData else { return }
        do {
            preview = try BackupService.parse(
                pendingData, password: importPassword.isEmpty ? nil : importPassword)
            self.pendingData = nil
            importPassword = ""
        } catch {
            message = error.localizedDescription
            self.pendingData = nil
            importPassword = ""
        }
    }

    private func applyImport() {
        guard let preview else { return }
        busy = true
        defer { busy = false; self.preview = nil }
        do {
            try BackupService.apply(preview)
            message = L10n.t("backup.importDone", language)
        } catch {
            message = String(format: L10n.t("backup.importFailed", language), error.localizedDescription)
        }
    }
}

struct BackupFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
    static var defaultName: String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmm"
        return "argossh-backup-\(f.string(from: Date())).json"
    }
}
