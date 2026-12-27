import SwiftUI

// MARK: - 关于（关于 ArgoSSH / 隐私政策）
//
// 结构参照同类 App 的关于区（Wen 截图），隐私政策章节结构参照
// https://openminis.app/privacy-policy.html 的目录组织，正文按
// ArgoSSH 实际数据流原创，不照抄对方文本。
// 名实边界：隐私正文暂为简体中文。

struct AboutSettingsSection: View {
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans

    var body: some View {
        GlassCard(title: L10n.t("settings.about", language), collapseKey: "about") {
            aboutLink(L10n.t("about.app", language), icon: "info.circle") { AboutAppView() }
            GlassDivider()
            aboutLink(L10n.t("about.privacy", language), icon: "hand.raised") { PrivacyPolicyView() }
        }
    }

    private func aboutLink<Destination: View>(
        _ title: String, icon: String, @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink {
            destination()
        } label: {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote)
                    .foregroundStyle(GlassTheme.readableSecondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private var appVersionText: String {
    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
    return "\(version) (\(build))"
}

struct AboutAppView: View {
    var body: some View {
        ScrollView {
            LazyVStack(spacing: GlassTheme.cardSpacing) {
                // 居中图标 + 名称 + 版本 + 一句话简介（布局借鉴 Wen 截图）
                VStack(spacing: 10) {
                    appIcon
                        .frame(width: 96, height: 96)
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    Text("ArgoSSH")
                        .font(.title.bold())
                    Text("版本 \(appVersionText)")
                        .foregroundStyle(GlassTheme.readableSecondary)
                    Text("通过 SSH 在你的 VPS 上一键部署 argosbx 节点，带 AI 聊天、终端与服务器状态监控。")
                        .font(.callout)
                        .foregroundStyle(GlassTheme.readableSecondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)

                GlassCard(title: "链接") {
                    linkRow("项目主页", icon: "globe",
                            url: "https://argossh.weibreeze.com")
                }
                GlassCard(title: "致谢") {
                    Text("节点脚本来自 yonggekkk 的 argosbx 项目，部署时从其仓库实时拉取，ArgoSSH 不打包该脚本，与其作者无隶属或背书关系。MIT 许可证，最低 iOS 26.0。")
                        .font(.callout)
                }
            }
            .padding(GlassTheme.pagePadding)
        }
        .glassPage()
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var appIcon: some View {
        if let icon = Bundle.main.appIconImage {
            Image(uiImage: icon)
                .resizable()
                .scaledToFill()
        } else {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(GlassTheme.accent.opacity(0.18))
                .overlay {
                    Image(systemName: "terminal.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(GlassTheme.accent)
                }
        }
    }

    private func linkRow(_ title: String, icon: String, url: String) -> some View {
        Link(destination: URL(string: url)!) {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                Image(systemName: "arrow.up.right.square")
                    .font(.footnote)
                    .foregroundStyle(GlassTheme.readableSecondary)
            }
            .contentShape(Rectangle())
        }
    }
}

private extension Bundle {
    /// 从包内 CFBundleIcons 读取 App 图标，读不到返回 nil 走占位。
    var appIconImage: UIImage? {
        guard let icons = infoDictionary?["CFBundleIcons"] as? [String: Any],
              let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
              let files = primary["CFBundleIconFiles"] as? [String],
              let name = files.last else { return nil }
        return UIImage(named: name)
    }
}

struct PrivacyPolicyView: View {
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: GlassTheme.cardSpacing) {
                GlassCard(title: "隐私政策") {
                    Text("生效日期：2026 年 12 月 27 日")
                        .font(.caption)
                        .foregroundStyle(GlassTheme.readableSecondary)
                    Text("ArgoSSH 不运营任何服务器，不收集、存储或处理你的个人数据。你的配置与凭据只存在这台设备上；只有当你主动使用 AI 聊天、SSH 或 MCP 功能时，数据才会从你的设备直连你自己配置的服务。")
                }
                section("1. 概述", [
                    "ArgoSSH 是运行在你设备上的 SSH 部署与 AI 聊天客户端。它把你的请求从设备直接发往你选定的目标——你的 VPS、你配置的 AI 服务商、你添加的 MCP 服务器——并显示返回结果，中间不经过开发者的任何服务器。"
                ])
                section("2. 我们收集的数据", [
                    "无。ArgoSSH 没有账号系统、分析服务、崩溃上报或广告框架，开发者无法访问你的服务器配置、聊天记录、文件或任何凭据。"
                ])
                section("3. 只存在你设备上的数据", [
                    "服务器配置与部署预设、终端命令历史、聊天记录与附件、技能与记忆库、应用设置，存放在 App 本地存储中。",
                    "SSH 密码、私钥及口令、AI 服务商 API Key、SOCKS5 密码、MCP 令牌，存放在 iOS Keychain 中，仅 ArgoSSH 可读，不同步到云端。",
                    "桌面小组件中你填写的服务器名称、地址与端口，由系统保存在本机，小组件只做 TCP 在线探测，不登录服务器。",
                    "这些数据你可以随时在 App 内逐项删除；删除 App 会清除本地数据，凭据建议删除 App 前先在 App 内逐个清除。"
                ])
                section("4. 发往第三方 AI 服务商的数据", [
                    "当你配置 AI 服务商并对话时，以下内容会从你的设备直连该服务商以生成回复：你的消息与当前会话历史、你附带的文件与图片、以及经脱敏处理后的工具执行结果。",
                    "SSH 密码、节点配置等已保存凭据不会进入发往服务商的内容；工具结果在发送前会做凭据打码处理，但自动脱敏是启发式的，不能保证拦截所有变体，请勿在服务器输出中主动打印秘密。",
                    "数据不经过开发者的服务器。服务商如何处理这些数据，由其自身隐私政策决定；你可以随时移除服务商及其凭据。"
                ])
                section("5. SSH 与 MCP 直连", [
                    "SSH 连接从你的设备直连你添加的服务器，凭据只用于登录该服务器。部署时拉取的 argosbx 脚本来自其上游仓库，执行内容以你确认的命令为准。",
                    "MCP 工具调用从你的设备直连你添加的 MCP 服务器；调用前弹窗确认，参数发送前脱敏，令牌只发往你配置的确切地址。公网地址强制 HTTPS，私网 HTTP 未加密、靠私网隔离与令牌鉴权，界面会明示。"
                ])
                section("6. 敏感权限", [
                    "相机与相册：仅在你拍照或选图作为聊天附件时使用，图片只在你发送时发往所选 AI 服务商。",
                    "麦克风与语音识别：仅在你使用语音输入时启用，识别由系统完成，转写文本进入输入框，不自动发送。",
                    "面容解锁：验证在本机完成，ArgoSSH 不接触面容数据。",
                    "本地网络：用于连接你配置的局域网或私网地址（如私网 MCP 服务器）。"
                ])
                section("7. 备份与恢复", [
                    "备份文件由你主动导出到你选择的位置。含凭据的备份使用你设置的密码加密；明文备份不含任何凭据。备份文件不上传到任何服务器，保管责任在你。"
                ])
                section("8. 跟踪与分析", [
                    "ArgoSSH 不跟踪你：无分析 SDK、无广告、无设备标识收集、无使用统计。"
                ])
                section("9. 儿童隐私", [
                    "ArgoSSH 面向服务器管理者，不面向儿童，也不收集任何人的数据。"
                ])
                section("10. 数据保留与删除", [
                    "数据都在你的设备上，由你完全控制：可在 App 内删除单台服务器、单条会话、记忆或凭据，删除 App 清除本地数据。已发往 AI 服务商的数据，其保留与删除请查阅该服务商的政策。"
                ])
                section("11. 政策变更", [
                    "本政策如有更新，会随 App 新版本发布并更新生效日期。继续使用即视为接受更新后的政策。"
                ])
            }
            .padding(GlassTheme.pagePadding)
        }
        .glassPage()
        .navigationTitle("隐私政策")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func section(_ title: String, _ paragraphs: [String]) -> some View {
        GlassCard(title: title) {
            ForEach(paragraphs, id: \.self) { paragraph in
                Text(paragraph)
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
