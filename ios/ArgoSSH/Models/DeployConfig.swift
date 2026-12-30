import Foundation

/// 一个可选协议：变量名就是 argosbx 脚本认的环境变量名。
struct ProtocolOption: Identifiable, Hashable {
    let variable: String   // 如 vlpt
    let title: String      // 如 Vless-tcp-reality-enc
    let group: Group

    var id: String { variable }

    enum Group: String, CaseIterable {
        case xray
        case singbox

        /// 分组标题词条 key（View 层用 L10n.t 取，切换语言即时生效）
        var titleKey: String {
            switch self {
            case .xray: return "deploy.groupXray"
            case .singbox: return "deploy.groupSingbox"
            }
        }
    }
}

/// 15 个协议的目录，顺序和官方生成器一致。
enum ProtocolCatalog {
    static let all: [ProtocolOption] = [
        // Xray
        .init(variable: "vlpt", title: "Vless-tcp-reality-enc", group: .xray),
        .init(variable: "xhpt", title: "Vless-xhttp-reality-enc", group: .xray),
        .init(variable: "vxpt", title: "Vless-xhttp-enc", group: .xray),
        .init(variable: "vwpt", title: "Vless-ws-enc", group: .xray),
        .init(variable: "xupt", title: "Vless-xhttp-tls-UDP", group: .xray),
        .init(variable: "xcpt", title: "Vless-xhttp-tls-TCP/UDP", group: .xray),
        // Sing-box
        .init(variable: "vmpt", title: "Vmess-ws", group: .singbox),
        .init(variable: "hypt", title: "Hysteria2", group: .singbox),
        .init(variable: "tupt", title: "Tuic", group: .singbox),
        .init(variable: "anpt", title: "AnyTLS", group: .singbox),
        .init(variable: "snpt", title: "Snell-v6", group: .singbox),
        .init(variable: "nvpt", title: "Naiveproxy", group: .singbox),
        .init(variable: "arpt", title: "Any-reality", group: .singbox),
        .init(variable: "sspt", title: "Shadowsocks-2022", group: .singbox),
        .init(variable: "sopt", title: "Socks5", group: .singbox),
    ]

    static func options(in group: ProtocolOption.Group) -> [ProtocolOption] {
        all.filter { $0.group == group }
    }
}

/// 单个协议的开关 + 端口（端口留空 = 脚本随机分配）。
struct ProtocolState: Codable, Equatable {
    var enabled: Bool = false
    var port: String = ""
}

/// WARP 出站组合，取值与官方生成器一致，空字符串 = 不套 WARP。
struct WarpOption: Identifiable, Hashable {
    let value: String
    var id: String { value.isEmpty ? "none" : value }

    /// 选项文案词条 key（View 层用 L10n.t 取，切换语言即时生效）
    var titleKey: String { "deploy.warp.\(id)" }

    /// 收起状态的短文案；展开菜单仍显示 titleKey 的完整说明。
    var shortTitleKey: String { "deploy.warpShort.\(id)" }

    static let all: [WarpOption] = [
        .init(value: ""),
        .init(value: "s"),
        .init(value: "s4"),
        .init(value: "s6"),
        .init(value: "x"),
        .init(value: "x4"),
        .init(value: "x6"),
        .init(value: "s4x4"),
        .init(value: "s4x6"),
        .init(value: "s6x4"),
        .init(value: "s6x6"),
        .init(value: "sx4"),
        .init(value: "sx6"),
        .init(value: "s4x"),
        .init(value: "s6x"),
        .init(value: "sx"),
    ]
}

/// 部署参数全集，可 Codable 存本地当预设，下次打开沿用。
struct DeployConfig: Codable, Equatable {
    var protocols: [String: ProtocolState] = [:]

    // 全局参数
    var uuid: String = ""                 // 留空脚本随机生成
    var reym: String = "apple.com"        // Reality 域名
    var name: String = ""                 // 节点名称前缀，留空用协议名
    var warp: String = ""                 // WarpOption.value

    // 订阅
    var subEnabled: Bool = false
    var subid: String = ""                // 订阅密码，留空默认用 uuid 路径
    var subpt: String = ""                // 订阅端口，留空随机

    // Argo 隧道
    var argoMode: String = ""             // "" 不开 / vmpt / vwpt / vxpt
    var agn: String = ""                  // 固定隧道 CF 域名，留空临时隧道
    var agk: String = ""                  // 固定隧道 Token
    var agqcUDP: Bool = false             // true = UDP(QUIC) 模式，false = TCP

    // 高级
    var cfip: String = ""                 // CDN 优选 IP/域名，留空默认
    var cdnym: String = ""                // CF 解析 IP 的域名
    var alns: Bool = false                // 域名 IP 证书 TLS
    var hyjpt: String = ""                // Hysteria2 端口跳跃，如 20000:30000
    var ippz: String = ""                 // "" 自动 / "4" / "6"
    var oap: Bool = false                 // 开放所有端口（清防火墙）

    // 命令类型（可选字段，兼容旧预设）：nil/"curl" 用 curl，"wget" 用 wget
    var commandType: String? = nil

    func state(for variable: String) -> ProtocolState {
        protocols[variable] ?? ProtocolState()
    }

    mutating func setState(_ state: ProtocolState, for variable: String) {
        protocols[variable] = state
    }

    var enabledVariables: [String] {
        ProtocolCatalog.all.map(\.variable).filter { state(for: $0).enabled }
    }
}

/// 预设的本地存取：每台服务器一份，各管各的。
enum PresetStore {
    private static let legacyKey = "deployPreset.v1"
    private static func key(for serverID: UUID) -> String { "deployPreset.v2.\(serverID.uuidString)" }

    /// 读一份预设：键不存在/损坏返回 nil，与「存了空配置」严格区分——
    /// 空配置是用户明确清空的墓碑，读到就返回空，绝不回退旧兜底复活。
    private static func storedConfig(forKey key: String) -> DeployConfig? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(DeployConfig.self, from: data)
    }

    static func load(serverID: UUID) -> DeployConfig {
        // 只认本机专属预设。旧的全局预设会让新服务器串到置顶那台的命令，已废弃并清掉
        UserDefaults.standard.removeObject(forKey: legacyKey)
        return storedConfig(forKey: key(for: serverID)) ?? DeployConfig()
    }

    static func save(_ config: DeployConfig, serverID: UUID) {
        guard let data = try? JSONEncoder().encode(config) else { return }
        UserDefaults.standard.set(data, forKey: key(for: serverID))
    }

    // 按「用户名@主机:端口」再存一份兜底：服务器条目重建/ID 变化时预设不丢。
    // 键里带用户名：同主机不同账号是两台逻辑服务器，预设（含 agk）不能串。
    // 用户名/主机做百分号编码防分隔符歧义（如用户名本身带 @ 或冒号）。
    private static func hostKey(for server: ServerProfile) -> String {
        "deployPreset.v4.\(escaped(server.username))@\(escaped(server.host.lowercased())):\(server.port)"
    }
    /// 旧兜底键（只有主机:端口）：只读迁移，save/delete 时清掉。
    private static func legacyHostKey(for server: ServerProfile) -> String {
        "deployPreset.v3.\(server.host):\(server.port)"
    }
    private static func escaped(_ text: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._")
        return text.trimmingCharacters(in: .whitespaces)
            .addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    static func load(server: ServerProfile) -> DeployConfig {
        UserDefaults.standard.removeObject(forKey: legacyKey)
        // ID 份存在就以它为准，哪怕是空配置（用户已清空），不回退兜底
        if let config = storedConfig(forKey: key(for: server.id)) {
            return config
        }
        // 兜底份同理：存在（含空墓碑）就以它为准；新键优先，旧键迁移兼容
        if let config = storedConfig(forKey: hostKey(for: server)) {
            return config
        }
        if let config = storedConfig(forKey: legacyHostKey(for: server)) {
            return config
        }
        return DeployConfig()
    }

    static func save(_ config: DeployConfig, server: ServerProfile) {
        save(config, serverID: server.id)
        guard let data = try? JSONEncoder().encode(config) else { return }
        // 兜底份无条件同步写入，空配置也写（墓碑）：以前空配置不写兜底，
        // 旧兜底残留，清空/重置后下次打开旧预设（含 agk）又复活。
        UserDefaults.standard.set(data, forKey: hostKey(for: server))
        // 迁移完成：旧键清掉，免得之后清空了新键、旧键又把预设带回来
        UserDefaults.standard.removeObject(forKey: legacyHostKey(for: server))
    }

    static func delete(serverID: UUID) {
        UserDefaults.standard.removeObject(forKey: key(for: serverID))
    }

    /// 删服务器时连主机兜底预设一起删：预设里有固定 Token（agk），
    /// 只删 ID 份会让同主机重加时把旧 Token 带回来。旧键一并删。
    static func delete(server: ServerProfile) {
        delete(serverID: server.id)
        UserDefaults.standard.removeObject(forKey: hostKey(for: server))
        UserDefaults.standard.removeObject(forKey: legacyHostKey(for: server))
    }

    /// 全部部署预设里已知的真实凭据（uuid / subid / agk），供出站脱敏精确打码：
    /// 扫所有 deployPreset* 键（ID 份、主机兜底份、旧全局份），不只当前服务器那份——
    /// AI 参数/工具输出里可能混进任何一台的节点凭据。去重、去空白、排序保确定性。
    /// 只在本机内存里传给脱敏器，绝不进模型上下文/日志。
    static func allKnownSecrets(defaults: UserDefaults = .standard) -> [String] {
        var secrets: Set<String> = []
        for (key, value) in defaults.dictionaryRepresentation()
        where key.hasPrefix("deployPreset") {
            guard let data = value as? Data else { continue }
            if let config = try? JSONDecoder().decode(DeployConfig.self, from: data) {
                for secret in [config.uuid, config.subid, config.agk] {
                    let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { secrets.insert(trimmed) }
                }
            } else if let object = try? JSONSerialization.jsonObject(with: data)
                        as? [String: Any] {
                // 预设格式将来变了也尽量把这三个字段捞出来打码
                for field in ["uuid", "subid", "agk"] {
                    if let secret = object[field] as? String {
                        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { secrets.insert(trimmed) }
                    }
                }
            }
        }
        return secrets.sorted()
    }
}
