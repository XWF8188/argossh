import AppIntents
import Network
import SwiftUI
import WidgetKit

// 桌面小组件：服务器在线状态。
// 数据方式说明（名实）：Wen 的企业签描述文件 App Groups 是固定值，
// 主 App 与小组件无法靠自定义 group 共享容器数据；因此小组件不读主 App
// 的服务器列表，而是在小组件配置里填服务器名称/地址/SSH 端口，
// 小组件自己做 TCP 连接探测，显示在线/离线与延迟——是真实探测结果，
// 不是占位。探测只连端口不登录，不需要也不保存 SSH 密码。

struct ServerStatusIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "服务器状态"
    static var description = IntentDescription("填写服务器地址与 SSH 端口，小组件定时探测在线状态。")

    @Parameter(title: "名称", default: "我的服务器")
    var serverName: String

    @Parameter(title: "地址", default: "")
    var host: String

    @Parameter(title: "SSH 端口", default: 22)
    var port: Int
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
        ServerEntry(date: Date(), name: "我的服务器", host: "", port: 22,
                    online: nil, latencyMs: nil)
    }

    func snapshot(for configuration: ServerStatusIntent, in context: Context) async -> ServerEntry {
        // 快照必须立即返回：之前快照也做 TCP 探测（最长 3 秒），
        // 系统等不到就一直显示灰色骨架占位（Wen 真机截图白卡）。
        // 快照只回配置本身，真实探测在 timeline 里做。
        ServerEntry(date: Date(), name: configuration.serverName,
                    host: configuration.host.trimmingCharacters(in: .whitespaces),
                    port: configuration.port, online: nil, latencyMs: nil)
    }

    func timeline(for configuration: ServerStatusIntent, in context: Context) async -> Timeline<ServerEntry> {
        let current = await entry(for: configuration)
        // 约 15 分钟刷新一次（系统最终决定实际频率）
        let next = Calendar.current.date(byAdding: .minute, value: 15, to: Date())
            ?? Date().addingTimeInterval(900)
        return Timeline(entries: [current], policy: .after(next))
    }

    private func entry(for configuration: ServerStatusIntent) async -> ServerEntry {
        let host = configuration.host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, (1...65535).contains(configuration.port) else {
            return ServerEntry(date: Date(), name: configuration.serverName,
                               host: host, port: configuration.port,
                               online: nil, latencyMs: nil)
        }
        let result = await TCPProbe.probe(host: host, port: UInt16(configuration.port))
        return ServerEntry(date: Date(), name: configuration.serverName,
                           host: host, port: configuration.port,
                           online: result.online, latencyMs: result.latencyMs)
    }
}

/// TCP 连接探测：连上即在线并记录耗时，3 秒超时判离线。
enum TCPProbe {
    static func probe(host: String, port: UInt16) async -> (online: Bool, latencyMs: Int?) {
        await withCheckedContinuation { continuation in
            let connection = NWConnection(
                host: NWEndpoint.Host(host),
                port: NWEndpoint.Port(rawValue: port) ?? 22,
                using: .tcp)
            let started = Date()
            let lock = NSLock()
            var finished = false
            func finish(_ online: Bool) {
                lock.lock()
                defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                connection.cancel()
                let ms = online ? Int(Date().timeIntervalSince(started) * 1000) : nil
                continuation.resume(returning: (online, ms))
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(true)
                case .failed, .cancelled:
                    finish(false)
                default:
                    break
                }
            }
            connection.start(queue: .global(qos: .utility))
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
                finish(false)
            }
        }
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
                Text("SSH 端口不合法（要 1–65535），长按小组件 → 编辑改正")
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.82))
            } else if entry.host.isEmpty {
                Text("长按小组件 → 编辑，填服务器地址和 SSH 端口")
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
                Text("更新 \(entry.date, style: .time)")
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
        case .some(true): return "在线"
        case .some(false): return "离线"
        case .none: return "未探测"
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
