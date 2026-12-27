import AppIntents
import Darwin
import SwiftUI
import WidgetKit

// 桌面小组件：服务器在线状态。
// 数据方式说明（名实）：Wen 的企业签描述文件 App Groups 是固定值，
// 主 App 与小组件无法靠自定义 group 共享容器数据；因此小组件不读主 App
// 的服务器列表，而是在小组件配置里填服务器名称/地址/SSH 端口，
// 小组件自己做 TCP 连接探测，显示在线/离线与延迟——是真实探测结果，
// 不是占位。探测只连端口不登录，不需要也不保存 SSH 密码。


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
    static var badPort: String { t(["SSH 端口不合法（要 1–65535），长按小组件 → 编辑改正", "SSH 連接埠不合法（要 1–65535），長按小工具 → 編輯改正", "Invalid SSH port (1–65535). Long-press the widget → Edit to fix.", "SSH ポートが不正です（1–65535）。ウィジェットを長押し → 編集で修正", "SSH 포트가 올바르지 않습니다(1–65535). 위젯 길게 누르기 → 편집에서 수정", "Ungültiger SSH-Port (1–65535). Widget lange drücken → Bearbeiten.", "Port SSH invalide (1–65535). Appui long sur le widget → Modifier.", "Puerto SSH no válido (1–65535). Mantén pulsado el widget → Editar."]) }
    static var unconfigured: String { t(["长按小组件 → 编辑，填服务器地址和 SSH 端口", "長按小工具 → 編輯，填伺服器地址和 SSH 連接埠", "Long-press the widget → Edit, enter the server address and SSH port", "ウィジェットを長押し → 編集でサーバーアドレスと SSH ポートを入力", "위젯 길게 누르기 → 편집에서 서버 주소와 SSH 포트 입력", "Widget lange drücken → Bearbeiten, Serveradresse und SSH-Port eintragen", "Appui long sur le widget → Modifier, saisissez l’adresse du serveur et le port SSH", "Mantén pulsado el widget → Editar e introduce la dirección del servidor y el puerto SSH"]) }
    static var updated: String { t(["更新", "更新", "Updated", "更新", "업데이트", "Aktualisiert", "Mis à jour", "Actualizado"]) }
    static var online: String { t(["在线", "線上", "Online", "オンライン", "온라인", "Online", "En ligne", "En línea"]) }
    static var offline: String { t(["离线", "離線", "Offline", "オフライン", "오프라인", "Offline", "Hors ligne", "Sin conexión"]) }
    static var probing: String { t(["探测中…", "探測中…", "Probing…", "確認中…", "확인 중…", "Prüfe…", "Vérification…", "Comprobando…"]) }
}

struct ServerStatusIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "服务器状态"
    static var description = IntentDescription("填写服务器地址与 SSH 端口，小组件定时探测在线状态。")

    // 参数全部可选：非可选参数在未存配置时可能让系统实例化 intent 失败，
    // timeline 永不交付、桌面一直停在骨架占位（Wen 真机 v1.1.0）。
    @Parameter(title: "名称", default: "我的服务器")
    var serverName: String?

    @Parameter(title: "地址", default: "")
    var host: String?

    @Parameter(title: "SSH 端口", default: 22)
    var port: Int?
}

struct ServerEntry: TimelineEntry {
    let date: Date
    let name: String
    let host: String
    let port: Int
    let online: Bool?
    let latencyMs: Int?
}

struct ServerProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> ServerEntry {
        ServerEntry(date: Date(), name: WL.myServer, host: "", port: 22,
                    online: nil, latencyMs: nil)
    }

    func snapshot(for configuration: ServerStatusIntent, in context: Context) async -> ServerEntry {
        // 快照必须立即返回：之前快照也做 TCP 探测（最长 3 秒），
        // 系统等不到就一直显示灰色骨架占位（Wen 真机截图白卡）。
        // 快照只回配置本身，真实探测在 timeline 里做。
        ServerEntry(date: Date(), name: (configuration.serverName ?? WL.myServer),
                    host: (configuration.host ?? "").trimmingCharacters(in: .whitespaces),
                    port: (configuration.port ?? 22), online: nil, latencyMs: nil)
    }

    func timeline(for configuration: ServerStatusIntent, in context: Context) async -> Timeline<ServerEntry> {
        // 硬超时兜底：探测无论如何 4 秒内返回，timeline 必须交付，
        // 否则系统一直显示骨架占位。
        let current = await withTaskGroup(of: ServerEntry.self) { group in
            group.addTask { await entry(for: configuration) }
            group.addTask {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                return ServerEntry(date: Date(), name: (configuration.serverName ?? WL.myServer),
                                   host: (configuration.host ?? "").trimmingCharacters(in: .whitespaces),
                                   port: (configuration.port ?? 22), online: nil, latencyMs: nil)
            }
            let first = await group.next()!
            group.cancelAll()
            return first
        }
        // 约 15 分钟刷新一次（系统最终决定实际频率）
        let next = Calendar.current.date(byAdding: .minute, value: 15, to: Date())
            ?? Date().addingTimeInterval(900)
        return Timeline(entries: [current], policy: .after(next))
    }

    private func entry(for configuration: ServerStatusIntent) async -> ServerEntry {
        let host = (configuration.host ?? "").trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, (1...65535).contains((configuration.port ?? 22)) else {
            return ServerEntry(date: Date(), name: (configuration.serverName ?? WL.myServer),
                               host: host, port: (configuration.port ?? 22),
                               online: nil, latencyMs: nil)
        }
        let result = await TCPProbe.probe(host: host, port: UInt16((configuration.port ?? 22)))
        return ServerEntry(date: Date(), name: (configuration.serverName ?? WL.myServer),
                           host: host, port: (configuration.port ?? 22),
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
        AppIntentConfiguration(kind: "ArgoSSHServerStatus",
                               intent: ServerStatusIntent.self,
                               provider: ServerProvider()) { entry in
            ServerStatusWidgetView(entry: entry)
        }
        .configurationDisplayName("服务器状态")
        .description("探测服务器 SSH 端口在线状态与延迟，约 15 分钟刷新。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct ArgoSSHWidgetBundle: WidgetBundle {
    var body: some Widget {
        ArgoSSHServerWidget()
    }
}
