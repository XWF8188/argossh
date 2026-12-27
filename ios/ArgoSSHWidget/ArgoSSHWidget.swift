import Darwin
import SwiftUI
import WidgetKit

// 桌面小组件：服务器在线状态。
// v1.1.3 换 StaticConfiguration（名实）：此前 AppIntentConfiguration 在 Wen
// 真机（企业签/全能签）配置填对仍一直骨架占位，timeline 从未交付，疑为
// 重签名后 AppIntents 元数据注册失效。Static 不依赖 AppIntents。
// 服务器配置改在主 App「设置 → 桌面组件」填，存主 App UserDefaults
// （widget.serverName / widget.host / widget.port）。企业签描述文件
// App Groups 是固定值、无共享容器，小组件扩展读不到主 App 的
// UserDefaults——读不到时界面明示（见 WL.unconfigured），不装作已配置。
// 若读到配置，小组件自己做 TCP 连接探测，显示在线/离线与延迟——是真实
// 探测结果，不是占位。探测只连端口不登录，不需要也不保存 SSH 密码。
// 若 Static 后仍骨架，说明 appex 本身被签名方式拦住，下一版移除小组件。


// 小组件语言：扩展读不到主 App 的语言设置（无共享容器），按系统首选语言
// 在 8 种支持语言内匹配，匹配不到用英文。
enum WL {
    static var index: Int {
        let lang = Locale.preferredLanguages.first?.lowercased() ?? "en"
        if lang.hasPrefix("zh") { return (lang.contains("hant") || lang.contains("tw") || lang.contains("hk") || lang.contains("mo")) ? 1 : 0 }
        if lang.hasPrefix("ja") { return 3 }
        if lang.hasPrefix("ko") { return 4 }
        if lang.hasPrefix("de") { return 5 }
        if lang.hasPrefix("fr") { return 6 }
        if lang.hasPrefix("es") { return 7 }
        return 2
    }
    static func t(_ row: [String]) -> String { row[min(index, row.count - 1)] }
    static var myServer: String { t(["我的服务器", "我的伺服器", "My Server", "マイサーバー", "내 서버", "Mein Server", "Mon serveur", "Mi servidor"]) }
    static var badPort: String { t(["SSH 端口不合法（要 1–65535），到 ArgoSSH 设置 → 桌面组件改正", "SSH 連接埠不合法（要 1–65535），到 ArgoSSH 設定 → 桌面小工具改正", "Invalid SSH port (1–65535). Fix it in ArgoSSH Settings → Home Screen Widget.", "SSH ポートが不正です（1–65535）。ArgoSSH 設定 → ホーム画面ウィジェットで修正", "SSH 포트가 올바르지 않습니다(1–65535). ArgoSSH 설정 → 홈 화면 위젯에서 수정", "Ungültiger SSH-Port (1–65535). In ArgoSSH Einstellungen → Home-Screen-Widget korrigieren.", "Port SSH invalide (1–65535). Corrigez-le dans Réglages ArgoSSH → Widget d’écran d’accueil.", "Puerto SSH no válido (1–65535). Corrígelo en Ajustes de ArgoSSH → Widget de pantalla de inicio."]) }
    static var unconfigured: String { t(["打开 ArgoSSH → 设置 → 桌面组件填写服务器；已填仍显示此提示，说明小组件读不到主 App 数据（企业签无共享容器）", "打開 ArgoSSH → 設定 → 桌面小工具填寫伺服器；已填仍顯示此提示，說明小工具讀不到主 App 資料（企業簽無共享容器）", "Open ArgoSSH → Settings → Home Screen Widget to enter a server. If this still shows after entering one, the widget cannot read the main app’s data (no shared container under this signing).", "ArgoSSH → 設定 → ホーム画面ウィジェットでサーバーを入力してください。入力後もこの表示なら、ウィジェットは本体アプリのデータを読めません（共有コンテナなし）。", "ArgoSSH → 설정 → 홈 화면 위젯에서 서버를 입력하세요. 입력 후에도 이 안내가 보이면 위젯이 메인 앱 데이터를 읽지 못하는 것입니다(공유 컨테이너 없음).", "In ArgoSSH → Einstellungen → Home-Screen-Widget einen Server eintragen. Bleibt dieser Hinweis danach, kann das Widget die Daten der Haupt-App nicht lesen (kein gemeinsamer Container bei dieser Signierung).", "Saisissez un serveur dans ArgoSSH → Réglages → Widget d’écran d’accueil. Si ce message persiste ensuite, le widget ne peut pas lire les données de l’app principale (pas de conteneur partagé avec cette signature).", "Introduce un servidor en ArgoSSH → Ajustes → Widget de pantalla de inicio. Si este aviso sigue después, el widget no puede leer los datos de la app principal (sin contenedor compartido con esta firma)."]) }
    static var updated: String { t(["更新", "更新", "Updated", "更新", "업데이트", "Aktualisiert", "Mis à jour", "Actualizado"]) }
    static var online: String { t(["在线", "線上", "Online", "オンライン", "온라인", "Online", "En ligne", "En línea"]) }
    static var offline: String { t(["离线", "離線", "Offline", "オフライン", "오프라인", "Offline", "Hors ligne", "Sin conexión"]) }
    static var probing: String { t(["探测中…", "探測中…", "Probing…", "確認中…", "확인 중…", "Prüfe…", "Vérification…", "Comprobando…"]) }
}

struct ServerEntry: TimelineEntry {
    let date: Date
    let name: String
    let host: String
    let port: Int
    let online: Bool?
    let latencyMs: Int?
}

/// 小组件配置（主 App 设置页填写，键名与主 App 一致）。
/// 扩展的 UserDefaults.standard 是扩展自己的容器；企业签无 App Groups
/// 共享容器时读不到主 App 写入的值，host 为空，界面明示读不到。
struct WidgetServerConfig {
    var name: String
    var host: String
    var port: Int

    static func load(_ defaults: UserDefaults = .standard) -> WidgetServerConfig {
        let name = (defaults.string(forKey: "widget.serverName") ?? "")
            .trimmingCharacters(in: .whitespaces)
        let host = (defaults.string(forKey: "widget.host") ?? "")
            .trimmingCharacters(in: .whitespaces)
        let portText = (defaults.string(forKey: "widget.port") ?? "")
            .trimmingCharacters(in: .whitespaces)
        return WidgetServerConfig(name: name.isEmpty ? WL.myServer : name,
                                  host: host,
                                  port: portText.isEmpty ? 22 : (Int(portText) ?? 0))
    }
}

struct ServerProvider: TimelineProvider {
    func placeholder(in context: Context) -> ServerEntry {
        ServerEntry(date: Date(), name: WL.myServer, host: "", port: 22,
                    online: nil, latencyMs: nil)
    }

    func getSnapshot(in context: Context,
                     completion: @escaping (ServerEntry) -> Void) {
        // 快照必须立即返回：之前快照也做 TCP 探测（最长 3 秒），
        // 系统等不到就一直显示灰色骨架占位（Wen 真机截图白卡）。
        // 快照只回配置本身，真实探测在 timeline 里做。
        let config = WidgetServerConfig.load()
        completion(ServerEntry(date: Date(), name: config.name,
                               host: config.host, port: config.port,
                               online: nil, latencyMs: nil))
    }

    func getTimeline(in context: Context,
                     completion: @escaping (Timeline<ServerEntry>) -> Void) {
        let config = WidgetServerConfig.load()
        Task {
            // 硬超时兜底：探测无论如何 4 秒内返回，timeline 必须交付，
            // 否则系统一直显示骨架占位。
            let current = await withTaskGroup(of: ServerEntry.self) { group in
                group.addTask { await entry(for: config) }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    return ServerEntry(date: Date(), name: config.name,
                                       host: config.host, port: config.port,
                                       online: nil, latencyMs: nil)
                }
                let first = await group.next()!
                group.cancelAll()
                return first
            }
            // 约 15 分钟刷新一次（系统最终决定实际频率）
            let next = Calendar.current.date(byAdding: .minute, value: 15, to: Date())
                ?? Date().addingTimeInterval(900)
            completion(Timeline(entries: [current], policy: .after(next)))
        }
    }

    private func entry(for config: WidgetServerConfig) async -> ServerEntry {
        guard !config.host.isEmpty, (1...65535).contains(config.port) else {
            return ServerEntry(date: Date(), name: config.name,
                               host: config.host, port: config.port,
                               online: nil, latencyMs: nil)
        }
        let result = await TCPProbe.probe(host: config.host, port: UInt16(config.port))
        return ServerEntry(date: Date(), name: config.name,
                           host: config.host, port: config.port,
                           online: result.online, latencyMs: result.latencyMs)
    }
}

/// TCP 连接探测：POSIX 非阻塞 connect + poll，2 秒超时。
/// 不用 Network 框架：小组件扩展里 NWConnection 行为不稳定，
/// 曾导致 timeline 不交付、桌面停在骨架占位。
enum TCPProbe {
    static func probe(host: String, port: UInt16) async -> (online: Bool, latencyMs: Int?) {
        await Task.detached(priority: .utility) { () -> (Bool, Int?) in
            let started = Date()
            var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM,
                                 ai_protocol: IPPROTO_TCP, ai_addrlen: 0, ai_canonname: nil,
                                 ai_addr: nil, ai_next: nil)
            var result: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, String(port), &hints, &result) == 0, let first = result else {
                return (false, nil)
            }
            defer { freeaddrinfo(result) }
            var node: UnsafeMutablePointer<addrinfo>? = first
            while let current = node {
                let fd = socket(current.pointee.ai_family, current.pointee.ai_socktype,
                                current.pointee.ai_protocol)
                if fd >= 0 {
                    let flags = fcntl(fd, F_GETFL, 0)
                    _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
                    let rc = connect(fd, current.pointee.ai_addr, current.pointee.ai_addrlen)
                    if rc == 0 {
                        close(fd)
                        return (true, Int(Date().timeIntervalSince(started) * 1000))
                    }
                    if errno == EINPROGRESS {
                        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                        if poll(&pfd, 1, 2000) > 0 {
                            var err: Int32 = 0
                            var len = socklen_t(MemoryLayout<Int32>.size)
                            getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
                            close(fd)
                            if err == 0 {
                                return (true, Int(Date().timeIntervalSince(started) * 1000))
                            }
                        } else {
                            close(fd)
                        }
                    } else {
                        close(fd)
                    }
                }
                node = current.pointee.ai_next
            }
            return (false, nil)
        }.value
    }
}

struct ServerStatusWidgetView: View {
    var entry: ServerEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "server.rack")
                    .foregroundStyle(Color(red: 0.36, green: 0.24, blue: 0.94))
                Text(entry.name)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            if !(1...65535).contains(entry.port) {
                Text(WL.badPort)
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.82))
            } else if entry.host.isEmpty {
                Text(WL.unconfigured)
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.82))
            } else {
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 10, height: 10)
                    Text(statusText)
                        .font(.subheadline.bold())
                        .foregroundStyle(statusColor)
                    if let latencyMs = entry.latencyMs {
                        Text("\(latencyMs) ms")
                            .font(.caption)
                            .foregroundStyle(Color.white.opacity(0.82))
                    }
                }
                if family != .systemSmall {
                    Text("\(entry.host):\(String(entry.port))")
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.82))
                        .lineLimit(1)
                }
                Text("\(WL.updated) \(entry.date, style: .time)")
                    .font(.caption2)
                    .foregroundStyle(Color.white.opacity(0.82))
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(for: .widget) {
            LinearGradient(colors: [Color(red: 0.10, green: 0.07, blue: 0.28),
                                    Color(red: 0.16, green: 0.10, blue: 0.42)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private var statusColor: Color {
        switch entry.online {
        case .some(true): return Color(red: 0.45, green: 0.95, blue: 0.55)
        case .some(false): return Color(red: 1.0, green: 0.55, blue: 0.50)
        case .none: return Color.white.opacity(0.7)
        }
    }

    private var statusText: String {
        switch entry.online {
        case .some(true): return WL.online
        case .some(false): return WL.offline
        case .none: return WL.probing
        }
    }
}

struct ArgoSSHServerWidget: Widget {
    var body: some WidgetConfiguration {
        // StaticConfiguration：不依赖 AppIntents 元数据注册，
        // 避开企业签重签名后 intent 注册失效导致 timeline 不交付。
        // kind 不变，桌面已有小组件实例沿用同一 kind。
        StaticConfiguration(kind: "ArgoSSHServerStatus",
                            provider: ServerProvider()) { entry in
            ServerStatusWidgetView(entry: entry)
        }
        .configurationDisplayName("服务器状态")
        .description("在 ArgoSSH 设置 → 桌面组件填写服务器，探测 SSH 端口在线状态与延迟，约 15 分钟刷新。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct ArgoSSHWidgetBundle: WidgetBundle {
    var body: some Widget {
        ArgoSSHServerWidget()
    }
}
