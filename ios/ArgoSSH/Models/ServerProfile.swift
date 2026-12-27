import Foundation

/// SSH 登录优先顺序：密码与私钥可同时保存，第一种被拒绝后自动回退第二种。
enum SSHAuthPriority: String, Codable, CaseIterable, Equatable, Hashable {
    case privateKeyFirst
    case passwordFirst
}

/// 一台 VPS 的 SSH 连接信息。密码/私钥/私钥口令不放在这里，单独存 Keychain（见 KeychainStore）。
struct ServerProfile: Identifiable, Equatable, Hashable {
    var id: UUID = UUID()
    var name: String = ""
    var host: String = ""
    var port: Int = 22
    var username: String = "root"
    var authPriority: SSHAuthPriority = .privateKeyFirst

    var displayName: String {
        name.trimmingCharacters(in: .whitespaces).isEmpty ? host : name
    }

    /// 表单校验，返回当前语言的错误提示；nil 表示没问题。
    var validationError: String? {
        if host.trimmingCharacters(in: .whitespaces).isEmpty {
            return L10n.c("deploy.hostEmpty")
        }
        if username.trimmingCharacters(in: .whitespaces).isEmpty {
            return L10n.c("deploy.usernameEmpty")
        }
        if !(1...65535).contains(port) {
            return L10n.c("deploy.portRange")
        }
        return nil
    }
}

extension ServerProfile: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, name, host, port, username, authPriority
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        host = try container.decode(String.self, forKey: .host)
        port = try container.decode(Int.self, forKey: .port)
        username = try container.decode(String.self, forKey: .username)
        // 旧版 JSON 没有 authPriority：默认私钥优先（旧数据只有密码时顺序不影响结果）
        authPriority = try container.decodeIfPresent(SSHAuthPriority.self, forKey: .authPriority) ?? .privateKeyFirst
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(host, forKey: .host)
        try container.encode(port, forKey: .port)
        try container.encode(username, forKey: .username)
        try container.encode(authPriority, forKey: .authPriority)
    }
}

/// 服务器列表的本地存储：UserDefaults 里存 Codable JSON，不含密码/私钥/口令。
@MainActor
final class ServerStore: ObservableObject {
    @Published private(set) var servers: [ServerProfile] = []

    private let defaultsKey = "servers.v1"

    init() {
        load()
    }

    func add(_ server: ServerProfile) {
        servers.append(server)
        save()
    }

    func update(_ server: ServerProfile) {
        guard let index = servers.firstIndex(where: { $0.id == server.id }) else { return }
        servers[index] = server
        save()
    }

    /// 主页排序：把服务器上移/下移一位并持久化
    func move(_ server: ServerProfile, by offset: Int) {
        guard let index = servers.firstIndex(where: { $0.id == server.id }) else { return }
        let target = index + offset
        guard servers.indices.contains(target) else { return }
        servers.swapAt(index, target)
        save()
    }

    func delete(_ server: ServerProfile) {
        servers.removeAll { $0.id == server.id }
        KeychainStore.deleteSSHCredentials(for: server.id)
        SSHPrivateKeyParser.clearCache()
        HostKeyStore.forget(host: server.host, port: server.port)
        save()
    }

    /// 备份恢复后热刷新：重读 defaults，键不存在即清空（不保留旧列表）。
    func reloadFromDefaults() { load() }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([ServerProfile].self, from: data) else {
            servers = []
            return
        }
        servers = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(servers) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }
}
