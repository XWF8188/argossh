import SwiftUI
import PhotosUI
import Combine
import UIKit
import UniformTypeIdentifiers


enum AIAvatarImageCache {
    private static let cache = NSCache<NSData, UIImage>()
    static func image(for data: Data) -> UIImage? {
        let key = data as NSData
        if let cached = cache.object(forKey: key) { return cached }
        guard let image = UIImage(data: data) else { return nil }
        cache.setObject(image, forKey: key, cost: data.count)
        return image
    }
}

// MARK: - 聊天引擎

@MainActor
final class AIChatEngine: ObservableObject {
    @Published var conversation: AIConversation
    @Published var isStreaming = false
    @Published var planMode = false
    @Published var pendingCommand: PendingCommand?
    @Published var errorMessage: String?
    /// 失败后可点「重试」续接（只重试模型请求，不重跑已执行的服务器命令）
    @Published var canRetry = false
    /// /compact 压缩中（调模型生成摘要；失败保留原文）
    @Published var isCompacting = false
    /// 上一轮服务商没返回 usage（用量统计没计入，要明示不能装作 0）
    @Published var lastUsageMissing = false

    struct PendingCommand: Identifiable {
        let id = UUID()
        let toolName: String
        let command: String
        let serverName: String
        /// 破坏性命令标红原因；非空时确认弹窗红色警告 + 二次确认
        var destructiveWarnings: [String] = []
        /// MCP 工具确认：标题/说明/复制按钮文案与服务器命令不同，command 存参数全文
        var isMCP: Bool = false
        var heading: String? = nil
        var detail: String? = nil
    }

    private var confirmContinuation: CheckedContinuation<Bool, Never>?
    private var streamTask: Task<Void, Never>?
    private let backgroundKeeper = BackgroundTaskKeeper()
    private var lifecycleCancellables: Set<AnyCancellable> = []
    /// 本轮期间切过后台（断流多半因此，回前台自动重试一次）
    private var appWasBackgroundedThisTurn = false
    private var autoRetriedThisTurn = false
    private var pendingAutoRetry = false
    private var executedToolCountThisTurn = 0
    /// 本轮对话已确认过普通命令（每轮确认一次策略用；发新消息重置）
    private var confirmedThisTurn = false
    /// 本轮已确认过 MCP 工具（与服务器命令分开记：确认过命令不等于确认过 MCP）
    private var mcpConfirmedThisTurn = false
    /// 递增令牌：用户停止/新发消息后，旧的延迟自动重试作废
    private var retryGeneration = 0
    /// 引擎代次：stop/新一轮/compact 时递增。在途旧任务落盘、改状态、
    /// 弹确认前都比对代次，删除/恢复/clear 后旧任务不复活会话、
    /// 不清掉新一轮的 isStreaming/isCompacting。
    private var generation = 0
    /// 本轮已知凭据缓存：runTurn 开始时后台收集一次，
    /// 历史脱敏/工具结果/工具命令/MCP 参数共用。收集要
    /// 读全部服务器钥匙串 + 扫全部部署预设（dictionary
    /// Representation 复制全部 defaults），此前每轮每
    /// 工具调用都在主线程重跑，是发送空白的阻塞点之一。
    private var turnSecrets: [String]?

    private func isCurrentGeneration(_ gen: Int) -> Bool {
        gen == generation && !Task.isCancelled
    }

    /// 代次守卫落盘：旧任务的 upsert 直接丢弃。
    private func upsertIfCurrent(ai: AIStore, generation gen: Int) {
        guard gen == generation else { return }
        ai.beginDeferredSave()
        ai.upsertConversation(conversation)
        ai.endDeferredSave()
    }

    /// 消息截断/压缩后清理被删消息的附件原文件：确认无现存会话、
    /// 当前会话剩余消息与待发附件仍引用同一路径才删。
    private func deleteStoredFiles(candidates: Set<String>, ai: AIStore,
                                   retainedAttachments: [AIAttachment]) {
        AIAttachmentFileStore.deleteUnreferencedStoredFiles(
            candidates: candidates,
            retainedConversations: ai.conversations + [conversation],
            retainedAttachments: retainedAttachments)
    }

    private struct TurnContext {
        weak var ai: AIStore?
        var server: ServerProfile?
        var extraSystem: String?
        /// 本轮是否为需 MCP 的技能调用：重试保持同样的 MCP 加载，
        /// 不靠解析 extraSystem 字符串猜。
        var invokesMCPSkill: Bool = false
    }
    private var lastContext: TurnContext?

    init(conversation: AIConversation) {
        self.conversation = conversation
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                Task { @MainActor in
                    if self.isStreaming { self.appWasBackgroundedThisTurn = true }
                }
            }
            .store(in: &lifecycleCancellables)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                Task { @MainActor in
                    guard self.pendingAutoRetry, !self.isStreaming else { return }
                    self.pendingAutoRetry = false
                    self.retryInternal()
                }
            }
            .store(in: &lifecycleCancellables)
    }

    func stop() {
        retryGeneration += 1
        generation += 1
        pendingAutoRetry = false
        canRetry = false
        streamTask?.cancel()
        streamTask = nil
        isStreaming = false
        isCompacting = false
        backgroundKeeper.end()
        resolveConfirm(false)
    }

    /// 用户点「重试」：只重新发模型请求续接，历史里的工具结果保留，
    /// 已执行的服务器命令绝不重跑。
    func retry() {
        guard !isStreaming, !isCompacting else { return }
        pendingAutoRetry = false
        autoRetriedThisTurn = false
        appWasBackgroundedThisTurn = false
        retryInternal()
    }

    /// 长按用户消息重试：保留该消息，删掉其后的回复/工具结果后重新生成。
    /// 已在服务器执行过的命令不会被撤销；新一轮若再发命令仍走确认。
    func retryUserMessage(id: UUID, ai: AIStore, server: ServerProfile?,
                          retainedAttachments: [AIAttachment] = []) {
        guard !isStreaming, !isCompacting,
              let provider = ai.activeProvider, !provider.selectedModel.isEmpty,
              let index = conversation.messages.firstIndex(where: {
                  $0.id == id && $0.role == .user
              }) else {
            if ai.activeProvider?.selectedModel.isEmpty != false {
                errorMessage = L10n.c("chat.noModel")
            }
            return
        }
        let removedPaths = AIAttachmentFileStore.storedPaths(
            in: Array(conversation.messages[(index + 1)...])
                .flatMap(\.attachments))
        conversation.messages.removeSubrange((index + 1)...)
        conversation.serverID = server?.id
        conversation.serverName = server?.displayName
        ai.upsertConversation(conversation)
        deleteStoredFiles(candidates: removedPaths, ai: ai,
                          retainedAttachments: retainedAttachments)
        retryGeneration += 1
        confirmedThisTurn = false
        mcpConfirmedThisTurn = false
        canRetry = false
        errorMessage = nil
        runTurn(ai: ai, server: server, extraSystem: nil)
    }

    /// /compact：调当前模型把历史压成摘要，成功才替换；失败保留原文。
    func compact(ai: AIStore,
                 retainedAttachments: [AIAttachment] = []) {
        guard !isStreaming, !isCompacting else { return }
        guard AICompactLogic.canCompact(messages: conversation.messages) else {
            errorMessage = L10n.c("chat.compact.tooShort")
            return
        }
        guard let provider = ai.activeProvider, !provider.selectedModel.isEmpty else {
            errorMessage = L10n.c("chat.noModel")
            return
        }
        let original = conversation.messages
        generation += 1
        let gen = generation
        isCompacting = true
        errorMessage = nil
        backgroundKeeper.begin(name: "AICompact")
        streamTask = Task {
            defer {
                // 旧任务收尾不清新一轮的状态（stop 已清过，这里只清自己的）
                if gen == generation {
                    isCompacting = false
                    backgroundKeeper.end()
                }
            }
            let client = AIClient(provider: provider, apiKey: ai.apiKey(for: provider),
                                  settings: ai.settings, socks5Password: ai.socks5Password)
            // 压缩转录是全历史脱敏扫描，密钥收集+转录放后台，
            // 不阻塞主线程整屏冻结。
            await prepareTurnSecrets(ai: ai, server: lastContext?.server, generation: gen)
            guard isCurrentGeneration(gen) else { return }
            let secrets = knownSecrets(ai: ai, server: lastContext?.server)
            let transcript = await Task.detached(
                priority: .userInitiated) {
                AICompactLogic.transcript(messages: original,
                                          knownSecrets: secrets)
            }.value
            guard isCurrentGeneration(gen) else { return }
            var summary = ""
            do {
                for try await event in client.streamChat(
                    system: AICompactLogic.summaryInstruction,
                    history: [AIMessage(role: .user, content: transcript)],
                    toolsEnabled: false) {
                    switch event {
                    case .textDelta(let delta): summary += delta
                    case .usage(let usage):
                        if isCurrentGeneration(gen) {
                            conversation.usage.add(usage)
                            ai.recordUsage(provider: provider, usage: usage)
                        }
                    default: break
                    }
                }
            } catch {
                if gen == generation, !(error is CancellationError) {
                    errorMessage = L10n.cf("chat.compact.failed", error.localizedDescription)
                }
                return
            }
            guard isCurrentGeneration(gen) else { return }
            guard !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                errorMessage = L10n.c("chat.compact.noSummary")
                return
            }
            let removedPaths = AIAttachmentFileStore.storedPaths(
                in: conversation.messages.flatMap(\.attachments))
            conversation.messages = AICompactLogic.replacedMessages(summary: summary)
            conversation.contextTokens = 0
            upsertIfCurrent(ai: ai, generation: gen)
            deleteStoredFiles(candidates: removedPaths, ai: ai,
                              retainedAttachments: retainedAttachments)
        }
    }

    /// 本机已知真实凭据（脱敏器精确打码用）：各服务商 API Key、SOCKS5 密码、
    /// 全部服务器 SSH 密码/私钥/私钥口令、全部部署预设的节点密钥（uuid/subid/agk）、MCP 令牌。
    /// 只在本机内存里传给脱敏器，绝不进系统提示词/模型上下文/MCP 参数。
    /// 本轮已收集则直接用缓存；未收集（压缩等单点路径）才同步收集。
    private func knownSecrets(ai: AIStore, server: ServerProfile?) -> [String] {
        if let turnSecrets { return turnSecrets }
        return Self.collectKnownSecrets(
            providerIDs: ai.providers.map(\.id),
            mcpServerIDs: ai.mcpServers.map(\.id),
            serverID: server?.id)
    }

    /// 凭据收集本体（只读钥匙串/UserDefaults，可后台执行）：
    /// 全部已存服务器的 SSH 密码/私钥/私钥口令（不只目标机），
    /// 参数/输出里出现哪台的都不许外发。
    private nonisolated static func collectKnownSecrets(
        providerIDs: [UUID], mcpServerIDs: [UUID],
        serverID: UUID?) -> [String] {
        var secrets = providerIDs.map {
            KeychainStore.aiCredential(
                account: "apikey.\($0.uuidString)") ?? ""
        }
        secrets.append(KeychainStore.aiCredential(
            account: "socks5.password") ?? "")
        secrets += mcpServerIDs.map {
            KeychainStore.mcpToken(for: $0) ?? ""
        }
        secrets += PresetStore.allKnownSecrets()
        if let data = UserDefaults.standard.data(forKey: "servers.v1"),
           let servers = try? JSONDecoder().decode(
               [ServerProfile].self, from: data) {
            for item in servers {
                if let value = KeychainStore.password(for: item.id) { secrets.append(value) }
                if let value = KeychainStore.privateKey(for: item.id) { secrets.append(value) }
                if let value = KeychainStore.privateKeyPassphrase(for: item.id) { secrets.append(value) }
            }
        }
        if let serverID {
            if let value = KeychainStore.password(for: serverID) { secrets.append(value) }
            if let value = KeychainStore.privateKey(for: serverID) { secrets.append(value) }
            if let value = KeychainStore.privateKeyPassphrase(for: serverID) { secrets.append(value) }
        }
        return secrets.filter { !$0.isEmpty }
    }

    /// 本轮开始后台收集凭据并缓存：发送首屏不被钥匙串/
    /// 预设扫描阻塞，后续脱敏全部复用同一份。
    private func prepareTurnSecrets(ai: AIStore,
                                    server: ServerProfile?,
                                    generation gen: Int? = nil) async {
        let providerIDs = ai.providers.map(\.id)
        let mcpServerIDs = ai.mcpServers.map(\.id)
        let serverID = server?.id
        let collected = await Task.detached(priority: .userInitiated) {
            Self.collectKnownSecrets(
                providerIDs: providerIDs,
                mcpServerIDs: mcpServerIDs, serverID: serverID)
        }.value
        // 旧代次收集结果不覆盖新一轮缓存（互审 P1）；
        // 新旧合并：轮中新建密钥补入，轮换掉的旧值
        // 本轮内仍打码。
        if let gen, gen != generation { return }
        turnSecrets = Array(Set((turnSecrets ?? []) + collected))
    }

    private func retryInternal() {
        guard !isStreaming, !isCompacting,
              let context = lastContext, let ai = context.ai else { return }
        // 重试是新的一轮确认：普通命令重新确认，不沿用上一轮的「已确认」
        confirmedThisTurn = false
        mcpConfirmedThisTurn = false
        canRetry = false
        errorMessage = nil
        runTurn(ai: ai, server: context.server, extraSystem: context.extraSystem,
                invokesMCPSkill: context.invokesMCPSkill)
    }

    func resolveConfirm(_ approved: Bool) {
        confirmContinuation?.resume(returning: approved)
        confirmContinuation = nil
        pendingCommand = nil
    }

    private func askConfirm(tool: String, command: String, server: ServerProfile) async -> Bool {
        guard !Task.isCancelled else { return false }
        resolveConfirm(false)   // 防上一个未决确认的 continuation 泄漏
        pendingCommand = PendingCommand(toolName: tool, command: command, serverName: server.displayName,
                                        destructiveWarnings: AIDestructiveGuard.warnings(for: command))
        return await withCheckedContinuation { confirmContinuation = $0 }
    }

    /// MCP 工具确认：弹窗显示服务器 + 工具 + 脱敏后参数全文（即实际发送内容）。
    /// 破坏性自判命中时标红二次确认；服务器自报只读不作免确认依据。
    private func askConfirmMCP(resolved: AIMCPResolvedTool, redactedArgumentsJSON: String,
                               redactedCount: Int, warnings: [String]) async -> Bool {
        guard !Task.isCancelled else { return false }
        resolveConfirm(false)
        let redactionNote = redactedCount > 0
            ? L10n.cf("chat.mcp.redactedNote", redactedCount)
            : L10n.c("chat.mcp.fullParamsNote")
        pendingCommand = PendingCommand(
            toolName: resolved.exposedName,
            command: AIMCPJSONRPC.prettyArguments(redactedArgumentsJSON),
            serverName: resolved.server.name,
            destructiveWarnings: warnings,
            isMCP: true,
            heading: warnings.isEmpty ? L10n.c("chat.mcp.callTitle") : L10n.c("chat.mcp.destructiveTitle"),
            detail: L10n.cf("chat.mcp.detail", resolved.server.name, resolved.tool.name, redactionNote))
        return await withCheckedContinuation { confirmContinuation = $0 }
    }

    /// 发送一轮：流式回复 + 工具调用循环（上限 settings.maxToolRounds）。
    /// attachmentParseTasks 为仍在解析的占位附件任务（key=附件
    /// id）：消息先上屏（附件卡显示解析中），runTurn 组装
    /// 发送请求前等解析完成并写回附件，绝不把未解析占位
    /// 当已发送内容。
    func send(text: String, attachments: [AIAttachment] = [], ai: AIStore, server: ServerProfile?, extraSystem: String? = nil,
              invokesMCPSkill: Bool = false,
              replacingFrom messageID: UUID? = nil,
              retainedAttachments: [AIAttachment] = [],
              attachmentParseTasks: [UUID: Task<AIAttachment, Error>] = [:]) {
        // 与生成/压缩互斥：进行中不追加消息、不起第二轮（UI 本就禁用，
        // 这里是引擎层硬边界，斜杠技能等入口同样受约束）
        guard !isStreaming, !isCompacting else {
            errorMessage = L10n.c("chat.generatingSwitchNote")
            discardRejectedParses(attachmentParseTasks, ai: ai)
            return
        }
        guard let provider = ai.activeProvider, !provider.selectedModel.isEmpty else {
            errorMessage = L10n.c("chat.noModel")
            discardRejectedParses(attachmentParseTasks, ai: ai)
            return
        }
        var removedPaths: Set<String> = []
        if let messageID,
           let index = conversation.messages.firstIndex(where: { $0.id == messageID }) {
            removedPaths = AIAttachmentFileStore.storedPaths(
                in: Array(conversation.messages[index...])
                    .flatMap(\.attachments))
            conversation.messages.removeSubrange(index...)
        }
        conversation.messages.append(AIMessage(role: .user, content: text, attachments: attachments))
        conversation.serverID = server?.id
        // 服务器名快照：历史分组用；服务器删掉后靠它认出是哪台
        conversation.serverName = server?.displayName
        // 工具模式成功才锁：技能调用轮 fetch 拿到可用工具后才在
        // runTurn 置位落盘；发送时不预锁，失败不锁（Plan 同样不锁）。
        // 落盘批量后台合并写：用户消息先上屏，不被全量
        // JSON 编码（附件全文/base64）阻塞整屏空白。
        ai.beginDeferredSave()
        ai.recordSent(text)
        ai.markOpen(conversation.id)
        ai.upsertConversation(conversation)
        ai.endDeferredSave()
        // 编辑重发：被截断消息的原文件若不再被新消息/待发/其它会话
        // 引用才删（编辑回填共用路径时新消息仍引用，不误删）。
        deleteStoredFiles(candidates: removedPaths, ai: ai,
                          retainedAttachments: retainedAttachments + attachments)
        retryGeneration += 1
        appWasBackgroundedThisTurn = false
        autoRetriedThisTurn = false
        pendingAutoRetry = false
        executedToolCountThisTurn = 0
        confirmedThisTurn = false
        mcpConfirmedThisTurn = false
        lastUsageMissing = false
        runTurn(ai: ai, server: server, extraSystem: extraSystem,
                invokesMCPSkill: invokesMCPSkill,
                attachmentParseTasks: attachmentParseTasks)
    }

    /// 等占位附件解析完成并写回消息内附件（id 不变，卡片
    /// 原地从解析中更新为真实内容/失败明说），全部完成才
    /// 返回组装发送请求。用户中途停止（代次变化）也照常
    /// 写回附件内容，只是不再发送请求（调用方代次守卫）。
    /// 消息已被截断/清屏时解析出的原文件无引用即清理。
    /// 发送被拒（生成中/无模型）时接管解析任务：取消
    /// 解析，解析出的原文件无引用清理，不留永久解析中
    /// 占位无人接收（互审 P1）。
    private func discardRejectedParses(
        _ tasks: [UUID: Task<AIAttachment, Error>], ai: AIStore) {
        guard !tasks.isEmpty else { return }
        for task in tasks.values { task.cancel() }
        Task { @MainActor in
            for task in tasks.values {
                if let parsed = try? await task.value {
                    deleteStoredFiles(
                        candidates: AIAttachmentFileStore
                            .storedPaths(in: [parsed]),
                        ai: ai, retainedAttachments: [])
                }
            }
        }
    }

    private func resolveAttachmentParses(
        _ tasks: [UUID: Task<AIAttachment, Error>], ai: AIStore) async {
        guard !tasks.isEmpty else { return }
        // 按附件在消息中的顺序逐个等，视觉总量兜底口径稳定
        let orderedIDs = conversation.messages
            .flatMap(\.attachments).map(\.id)
            .filter { tasks[$0] != nil }
        for id in orderedIDs {
            guard let task = tasks[id] else { continue }
            do {
                // 停止（streamTask 取消）同步取消解析；
                // 解析超时明说失败，不无限等待请求
                let parsed = try await withTaskCancellationHandler {
                    try await Self.parseWithTimeout(task)
                } onCancel: {
                    task.cancel()
                }
                applyParsedAttachment(id: id, parsed: parsed, ai: ai)
            } catch {
                applyFailedAttachment(
                    id: id, reason: error.localizedDescription, ai: ai)
            }
        }
    }

    /// 解析超时上限（秒）：大文档/视频抽帧转写给足时间，
    /// 超时取消解析并明说失败，请求不无限等待。
    private static let attachmentParseTimeoutSeconds: UInt64 = 180

    private static func parseWithTimeout(
        _ task: Task<AIAttachment, Error>) async throws -> AIAttachment {
        try await withThrowingTaskGroup(of: AIAttachment.self) { group in
            group.addTask { try await task.value }
            group.addTask {
                try await Task.sleep(
                    nanoseconds: attachmentParseTimeoutSeconds
                        * 1_000_000_000)
                task.cancel()
                throw AIAttachmentContentError.parseTimedOut(
                    Int(attachmentParseTimeoutSeconds))
            }
            guard let result = try await group.next() else {
                throw CancellationError()
            }
            group.cancelAll()
            return result
        }
    }

    private func applyParsedAttachment(id: UUID,
                                       parsed: AIAttachment,
                                       ai: AIStore) {
        guard let messageIndex = conversation.messages.firstIndex(
            where: { $0.attachments.contains { $0.id == id } }),
              let attachmentIndex = conversation.messages[messageIndex]
                .attachments.firstIndex(where: { $0.id == id })
        else {
            // 消息已不在会话里：解析出的原文件无引用，清理不残留
            deleteStoredFiles(
                candidates: AIAttachmentFileStore.storedPaths(in: [parsed]),
                ai: ai, retainedAttachments: [])
            return
        }
        let others = conversation.messages[messageIndex].attachments
            .filter { $0.id != id }
            .reduce(0) { $0 + $1.visualBase64Chars }
        conversation.messages[messageIndex]
            .attachments[attachmentIndex] =
            AIAttachmentParseLogic.completed(
                parsed, placeholderID: id,
                otherVisualBase64Chars: others)
        ai.beginDeferredSave()
        ai.upsertConversation(conversation)
        ai.endDeferredSave()
    }

    private func applyFailedAttachment(id: UUID, reason: String,
                                       ai: AIStore) {
        guard let messageIndex = conversation.messages.firstIndex(
            where: { $0.attachments.contains { $0.id == id } }),
              let attachmentIndex = conversation.messages[messageIndex]
                .attachments.firstIndex(where: { $0.id == id })
        else { return }
        let placeholder = conversation.messages[messageIndex]
            .attachments[attachmentIndex]
        conversation.messages[messageIndex]
            .attachments[attachmentIndex] =
            AIAttachmentParseLogic.failed(
                placeholder: placeholder, reason: reason)
        ai.beginDeferredSave()
        ai.upsertConversation(conversation)
        ai.endDeferredSave()
    }

    /// 跑一轮模型请求 + 工具循环。重试也走这里：不追加用户消息，
    /// 历史（含已执行的工具结果）原样发给模型续接，不重跑命令。
    private func runTurn(ai: AIStore, server: ServerProfile?, extraSystem: String?,
                         invokesMCPSkill: Bool = false,
                         attachmentParseTasks: [UUID: Task<AIAttachment, Error>] = [:]) {
        guard let provider = ai.activeProvider, !provider.selectedModel.isEmpty else {
            errorMessage = L10n.c("chat.noModel")
            canRetry = false
            return
        }
        lastContext = TurnContext(ai: ai, server: server, extraSystem: extraSystem,
                                  invokesMCPSkill: invokesMCPSkill)
        generation += 1
        let gen = generation
        turnSecrets = nil
        let maxRounds = ai.settings.effectiveMaxToolRounds
        isStreaming = true
        isCompacting = false
        errorMessage = nil
        canRetry = false
        lastUsageMissing = false
        // 流式回复/工具执行期间申请后台时间，切后台不立刻断流
        backgroundKeeper.begin(name: "AIChatTurn")

        streamTask = Task {
            defer {
                // 只有本代任务收尾才清状态：stop 后新一轮已开始时，
                // 旧任务 defer 不能把新一轮的 isStreaming 清掉
                if gen == generation {
                    isStreaming = false
                    backgroundKeeper.end()
                }
                if gen == generation, pendingAutoRetry,
                   UIApplication.shared.applicationState == .active {
                    pendingAutoRetry = false
                    let generation = retryGeneration
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        guard !self.isStreaming,
                              self.retryGeneration == generation else { return }
                        self.retryInternal()
                    }
                }
            }
            // 附件解析不阻塞发送首屏（消息已上屏、附件卡显示
            // 解析中），但发送请求必须等解析完成写回附件后
            // 才组装；解析失败已在附件 note 明说，请求照常
            // 发出并把失败说明带给模型，不假装内容已发送。
            await resolveAttachmentParses(attachmentParseTasks, ai: ai)
            guard isCurrentGeneration(gen) else { return }
            await prepareTurnSecrets(ai: ai, server: server, generation: gen)
            guard isCurrentGeneration(gen) else { return }
            let client = AIClient(provider: provider, apiKey: ai.apiKey(for: provider),
                                  settings: ai.settings, socks5Password: ai.socks5Password)
            // 正常聊天模式不拉 MCP：只有显式调用需 MCP 的技能、或
            // 本会话已锁定工具模式时才 fetch；Plan 模式不拉、不发送。
            // 拉不到的服务器明说并跳过，警告只在工具模式轮次出现。
            var mcpResolved: [AIMCPResolvedTool] = []
            if AIMCPLogic.shouldLoadMCP(
                planMode: planMode,
                toolModeEnabled: conversation.mcpToolModeEnabled,
                skillRequiresMCP: invokesMCPSkill,
                hasEnabledServers: !ai.enabledMCPServers.isEmpty) {
                let fetched = await ai.fetchMCPTools()
                guard isCurrentGeneration(gen) else { return }
                mcpResolved = fetched.resolved
                // 成功才锁：技能调用轮至少拿到一个可用工具才锁定
                // 本会话工具模式并落盘；全失败/无工具不锁，下次
                // 再调用技能重试。已锁定会话失败保持锁定不解锁。
                let nextMode = AIMCPLogic.nextToolMode(
                    current: conversation.mcpToolModeEnabled,
                    skillInvoked: invokesMCPSkill,
                    fetchSucceededWithTools: !mcpResolved.isEmpty)
                if nextMode != conversation.mcpToolModeEnabled {
                    conversation.mcpToolModeEnabled = nextMode
                    upsertIfCurrent(ai: ai, generation: gen)
                }
                if !fetched.failures.isEmpty {
                    conversation.messages.append(AIMessage(
                        role: .assistant,
                        content: L10n.cf("chat.mcp.fetchFailed",
                                          fetched.failures.joined(separator: "\n")),
                        isLocalOnly: true))
                    upsertIfCurrent(ai: ai, generation: gen)
                }
            }
            if !isCurrentGeneration(gen) { return }
            let mcpForTurn = AIMCPLogic.toolsForTurn(planMode: planMode, resolved: mcpResolved)
            let system = buildSystemPrompt(
                ai: ai, server: server, extra: extraSystem,
                mcpServerNames: Array(Set(mcpForTurn.map(\.server.name))).sorted(),
                invokesMCPSkill: invokesMCPSkill)
            var rounds = 0
            while rounds < maxRounds {
                guard isCurrentGeneration(gen) else { return }
                rounds += 1
                var assistantText = ""
                var reasoningText = ""
                var toolCalls: [AIToolCall] = []
                let assistantIndex = conversation.messages.count
                // 流式节流：逐字 delta 合并到约 30fps 再发布，避免整表逐字重绘
                var lastFlush = ContinuousClock.now - .seconds(1)
                @MainActor func flushStreaming(force: Bool = false) {
                    guard gen == generation else { return }
                    let now = ContinuousClock.now
                    guard force || now - lastFlush >= .milliseconds(33) else { return }
                    lastFlush = now
                    if conversation.messages.indices.contains(assistantIndex) {
                        if conversation.messages[assistantIndex].content != assistantText {
                            conversation.messages[assistantIndex].content = assistantText
                        }
                        if !reasoningText.isEmpty, conversation.messages[assistantIndex].reasoning != reasoningText {
                            conversation.messages[assistantIndex].reasoning = reasoningText
                        }
                    }
                }
                conversation.messages.append(AIMessage(role: .assistant, content: ""))
                var sawUsageThisRound = false
                do {
                    let toolsEnabled = AIPlanGuard.toolsEnabled(planMode: planMode, hasServer: server != nil)
                    let secrets = knownSecrets(ai: ai, server: server)
                    // 本地命令消息不进模型历史；其余全角色（含用户消息与附件文本）
                    // 发出前脱敏，已知凭据精确打码。脱敏是多正则
                    // 全历史扫描（附件全文可达 6 万字），放后台
                    // 执行，发送首屏与流式渲染不被主线程阻塞。
                    let historySnapshot = Array(
                        conversation.messages.dropLast())
                    let historyForModel = await Task.detached(
                        priority: .userInitiated) {
                        historySnapshot
                            // 本地提示不进历史；正文为空的助手消息（只有思考/占位）
                            // 也不发回模型，免得空 content 被接口拒或占上下文
                            .filter { !$0.isLocalOnly && !($0.role == .assistant && !$0.hasVisibleContent) }
                            .map { message -> AIMessage in
                                var copy = message
                                copy.content = AISecretRedactor.redacted(message.content,
                                                                         knownSecrets: secrets)
                                copy.attachments = message.attachments.map { att in
                                    var a = att
                                    if let text = a.textContent {
                                        a.textContent = AISecretRedactor.redacted(text, knownSecrets: secrets)
                                    }
                                    if let note = a.note {
                                        a.note = AISecretRedactor.redacted(note, knownSecrets: secrets)
                                    }
                                    return a
                                }
                                return copy
                            }
                    }.value
                    guard isCurrentGeneration(gen) else { return }
                    for try await event in client.streamChat(system: system,
                                                             history: historyForModel,
                                                             toolsEnabled: toolsEnabled,
                                                             browserEnabled: ai.settings.browserSkillEnabled && !planMode,
                                                             memoryEnabled: conversation.memoryEnabled && !planMode,
                                                             skillCreatorEnabled: !planMode && ai.enabledSkills.contains { $0.name == AISkill.skillCreator.name },
                                                             mcpTools: mcpForTurn) {
                        switch event {
                        case .textDelta(let delta):
                            assistantText += delta
                            flushStreaming()
                        case .reasoningDelta(let delta):
                            reasoningText += delta
                            flushStreaming()
                        case .toolCalls(let calls):
                            toolCalls = calls
                        case .usage(let usage):
                            sawUsageThisRound = true
                            if gen == generation {
                                conversation.usage.add(usage)
                                ai.recordUsage(provider: provider, usage: usage)
                                conversation.contextTokens = usage.inputTokens
                            }
                        case .finished:
                            flushStreaming(force: true)
                        }
                    }
                    flushStreaming(force: true)
                } catch {
                    // stop/删除/恢复后旧代任务的失败收尾整体跳过：
                    // assistantIndex 可能已是新一轮的消息，不能误删/落盘
                    guard gen == generation else { return }
                    // 失败的这一截回复丢弃，重试时模型重新生成，避免重复/半截
                    if conversation.messages.indices.contains(assistantIndex) {
                        conversation.messages.remove(at: assistantIndex)
                    }
                    upsertIfCurrent(ai: ai, generation: gen)
                    let isCancellation = error is CancellationError
                        || (error as? URLError)?.code == .cancelled
                    let errorCode = (error as? URLError)?.code.rawValue
                    let decision = AIRetryPolicy.decide(
                        errorCode: errorCode,
                        isCancellation: isCancellation,
                        alreadyAutoRetried: autoRetriedThisTurn,
                        appWasBackgrounded: appWasBackgroundedThisTurn,
                        executedToolCount: executedToolCountThisTurn)
                    switch decision {
                    case .none:
                        break
                    case .autoRetryModelOnly:
                        autoRetriedThisTurn = true
                        if UIApplication.shared.applicationState == .active {
                            errorMessage = L10n.c("chat.retry.autoBackground")
                            let generation = retryGeneration
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 1_000_000_000)
                                guard !self.isStreaming,
                                      self.retryGeneration == generation else { return }
                                self.retryInternal()
                            }
                        } else {
                            // 还在后台：等回前台再自动重试，不在后台空耗
                            pendingAutoRetry = true
                            errorMessage = L10n.c("chat.retry.background")
                            canRetry = true
                        }
                    case .manualRetry:
                        errorMessage = AIRetryPolicy.friendlyMessage(
                            errorCode: errorCode,
                            original: error.localizedDescription,
                            appWasBackgrounded: appWasBackgroundedThisTurn)
                        canRetry = true
                    }
                    return
                }
                guard isCurrentGeneration(gen) else { return }
                lastUsageMissing = !sawUsageThisRound
                // 空正文不留占位气泡：工具轮次模型常只回工具调用（正文为空
                // 或纯空白），旧逻辑只在正文/思考/工具全空时才删，占位就
                // 残留成只有复制按钮的空卡并落盘。只有思考时保留思考卡，
                // 正文清空、渲染层不画空正文卡。
                let bodyEmpty = assistantText
                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let reasoningEmpty = reasoningText
                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if bodyEmpty, reasoningEmpty {
                    if conversation.messages.indices.contains(assistantIndex) {
                        conversation.messages.remove(at: assistantIndex)
                    }
                } else if conversation.messages.indices.contains(assistantIndex) {
                    if bodyEmpty {
                        conversation.messages[assistantIndex].content = ""
                    }
                    conversation.messages[assistantIndex].reasoning =
                        reasoningEmpty ? nil : reasoningText
                }
                upsertIfCurrent(ai: ai, generation: gen)

                guard !toolCalls.isEmpty, !planMode,
                      server != nil || ai.settings.browserSkillEnabled
                        || conversation.memoryEnabled
                        || !mcpForTurn.isEmpty
                        || ai.enabledSkills.contains(where: { $0.name == AISkill.skillCreator.name })
                else { return }
                for call in toolCalls {
                    guard isCurrentGeneration(gen) else { return }
                    let started = Date()
                    let result = await runTool(call, ai: ai, server: server, mcpTools: mcpForTurn)
                    guard isCurrentGeneration(gen) else { return }
                    executedToolCountThisTurn += 1
                    let mcpResolvedTool = mcpForTurn.first { $0.exposedName == call.name }
                    let command = mcpResolvedTool != nil
                        ? AIMCPJSONRPC.prettyArguments(
                            AISecretRedactor.redactJSONArguments(
                                call.argumentsJSON,
                                knownSecrets: knownSecrets(ai: ai, server: server)).json)
                        : (call.name == "browser_open" ? call.url
                           : (call.name == "save_memory" ? call.argument("content")
                              : (call.name == "create_skill"
                                 ? "\(call.argument("name"))：\(call.argument("description"))"
                                 : call.command)))
                    conversation.messages.append(AIMessage(
                        role: .tool, content: result, toolName: call.name,
                        toolCommand: command.isEmpty ? nil : AISecretRedactor.redacted(command, knownSecrets: knownSecrets(ai: ai, server: server)),
                        toolDurationSeconds: Date().timeIntervalSince(started),
                        toolSucceeded: !AIToolCardLogic.isFailureResult(result),
                        toolSource: mcpResolvedTool?.sourceLabel))
                    upsertIfCurrent(ai: ai, generation: gen)
                }
                if rounds >= maxRounds {
                    conversation.messages.append(AIMessage(
                        role: .assistant,
                        content: L10n.cf("chat.toolLimit", maxRounds)))
                    upsertIfCurrent(ai: ai, generation: gen)
                    return
                }
            }
        }
    }

    private func buildSystemPrompt(ai: AIStore, server: ServerProfile?, extra: String?,
                                   mcpServerNames: [String] = [],
                                   invokesMCPSkill: Bool = false) -> String {
        AISystemPromptBuilder.build(
            userPrompt: ai.settings.systemPrompt,
            replyLanguage: ai.settings.replyLanguage,
            planMode: planMode,
            browserEnabled: ai.settings.browserSkillEnabled,
            serverName: server?.displayName,
            skills: ai.enabledSkills,
            contextFiles: ai.contextFiles,
            memories: ai.memories,
            memoryEnabled: conversation.memoryEnabled,
            mcpServerNames: mcpServerNames,
            // 技能调用轮 fetch 失败未锁定也要走「工具不可用」文案，
            // 不能误导模型说用户还没调用技能。
            mcpToolModeEnabled: conversation.mcpToolModeEnabled || invokesMCPSkill,
            extra: extra)
    }

    /// 工具结果回喂模型前统一脱敏；存进历史/UI 展示的也是脱敏版。
    private func runTool(_ call: AIToolCall, ai: AIStore, server: ServerProfile?,
                         mcpTools: [AIMCPResolvedTool] = []) async -> String {
        let raw = await runToolRaw(call, ai: ai, server: server, mcpTools: mcpTools)
        // 工具执行中可能新建服务器/密钥/预设：脱敏前
        // 刷新凭据缓存，新密钥不漏打码（互审 P1）
        await prepareTurnSecrets(ai: ai, server: server,
                                 generation: generation)
        let secrets = knownSecrets(ai: ai, server: server)
        // 工具输出脱敏是多正则全文扫描，放后台不冻主线程
        let result = await Task.detached(priority: .userInitiated) {
            AISecretRedactor.redact(raw, knownSecrets: secrets)
        }.value
        // 先脱敏后截断并标注，免得凭据被切一半漏残片、也免得模型以为输出就这么多
        var text = AISecretRedactor.redactedTruncated(result.text, limit: 12_000)
        if result.count > 0 {
            text += "\n" + L10n.cf("chat.tool.redactedNote", result.count)
        }
        return text
    }

    private func runToolRaw(_ call: AIToolCall, ai: AIStore, server: ServerProfile?,
                            mcpTools: [AIMCPResolvedTool] = []) async -> String {
        // 已停止：不执行工具、不弹确认（结果会被上层代次守卫丢弃）
        guard !Task.isCancelled else { return AIPlanGuard.blockedMessage }
        // Plan 模式硬边界：即使模型硬发工具调用也直接拒绝，绝不执行（MCP 同样）
        guard !planMode else { return AIPlanGuard.blockedMessage }
        // MCP 工具：按暴露名映射回服务器+原始工具；不在本轮清单里的 mcp_ 名不执行
        if let resolved = mcpTools.first(where: { $0.exposedName == call.name }) {
            return await runMCPTool(call, resolved: resolved, ai: ai, server: server)
        }
        // 未知工具名直接拒绝（模型编的工具不许落到服务器命令分支）
        let knownTools: Set<String> = ["inspect_server", "execute_script",
                                       "browser_open", "save_memory", "create_skill"]
        guard knownTools.contains(call.name) else {
            return L10n.cf("chat.tool.unknown", call.name)
        }
        if call.name == "create_skill" {
            guard ai.enabledSkills.contains(where: { $0.name == AISkill.skillCreator.name }) else {
                return L10n.c("chat.tool.skillCreatorOff")
            }
            return ai.createSkillFromTool(
                name: call.argument("name"),
                description: call.argument("description"),
                instructions: call.argument("instructions"),
                knownSecrets: knownSecrets(ai: ai, server: server))
        }
        if call.name == "save_memory" {
            guard conversation.memoryEnabled else {
                return L10n.c("chat.tool.memoryOff")
            }
            return ai.addMemory(call.argument("content"),
                                knownSecrets: knownSecrets(ai: ai, server: server))
                ? L10n.c("chat.tool.memorySaved")
                : L10n.c("chat.tool.memoryEmpty")
        }
        if call.name == "browser_open" {
            guard ai.settings.browserSkillEnabled else { return L10n.c("chat.tool.browserOff") }
            return await AIBrowserTool.fetchText(urlString: call.url)
        }
        guard let server else { return L10n.c("chat.tool.noServer") }
        let command = call.command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return L10n.c("chat.tool.noCommand") }
        if let reason = DangerCommandGuard.blockReason(for: command) {
            return L10n.cf("chat.tool.dangerBlocked", reason, command)
        }
        if call.name == "inspect_server", !DangerCommandGuard.isReadOnly(command) {
            return L10n.cf("chat.tool.inspectReadOnly", command)
        }
        let decision = AIConfirmPolicy.decide(
            mode: ai.settings.confirmMode,
            isReadOnly: call.name == "inspect_server",
            isDestructive: AIDestructiveGuard.isDestructive(command),
            alreadyConfirmedThisTurn: confirmedThisTurn)
        if decision != .execute {
            let approved = await askConfirm(tool: call.name, command: command, server: server)
            guard approved else { return L10n.cf("chat.tool.userRejected", command) }
            if decision == .confirm { confirmedThisTurn = true }
        }
        guard !Task.isCancelled else { return AIPlanGuard.blockedMessage }
        return await executeSSH(command: command, server: server,
                                timeout: ai.settings.effectiveCommandTimeoutSeconds)
    }

    /// MCP 工具执行安全边界：
    /// - Plan 模式零调用（连只读也不调，执行层硬拒绝）；
    /// - 执行前复核工具清单指纹/pending/地址，中途变脸拒绝；
    /// - 参数发出前过同一层脱敏（SSH 密码/私钥/口令/节点配置永不进参数），只发脱敏版；
    /// - 破坏性自判（工具名+参数），不信服务器自报 readOnly；命中标红二次确认；
    /// - 输出回模型前由 runTool 统一脱敏。
    private func runMCPTool(_ call: AIToolCall, resolved: AIMCPResolvedTool,
                            ai: AIStore, server: ServerProfile?) async -> String {
        guard !Task.isCancelled else { return AIPlanGuard.blockedMessage }
        guard !planMode else { return AIPlanGuard.blockedMessage }
        guard let current = ai.mcpServers.first(where: { $0.id == resolved.server.id }),
              current.isEnabled else {
            return L10n.cf("chat.mcp.disabled", resolved.server.name, resolved.tool.name)
        }
        guard current.pendingToolFingerprint == nil,
              current.toolFingerprint == resolved.toolListFingerprint,
              current.url == resolved.server.url else {
            return L10n.cf("chat.mcp.changed", resolved.server.name)
        }
        let secrets = knownSecrets(ai: ai, server: server)
        let redacted = AISecretRedactor.redactJSONArguments(
            call.argumentsJSON, knownSecrets: secrets)
        let warnings = AIMCPDestructiveLogic.warnings(
            toolName: resolved.tool.name, argumentsJSON: call.argumentsJSON)
        let decision = AIConfirmPolicy.decide(
            mode: ai.settings.confirmMode,
            isReadOnly: false,
            isDestructive: !warnings.isEmpty,
            alreadyConfirmedThisTurn: mcpConfirmedThisTurn)
        if decision != .execute {
            let approved = await askConfirmMCP(
                resolved: resolved, redactedArgumentsJSON: redacted.json,
                redactedCount: redacted.count, warnings: warnings)
            guard approved else {
                return L10n.cf("chat.mcp.userRejected", resolved.sourceLabel)
            }
            if decision == .confirm { mcpConfirmedThisTurn = true }
        }
        guard !Task.isCancelled else { return AIPlanGuard.blockedMessage }
        let client = AIMCPClient(server: current, token: ai.mcpToken(for: current),
                                 timeoutSeconds: ai.settings.effectiveCommandTimeoutSeconds)
        do {
            return try await client.callTool(name: resolved.tool.name,
                                             argumentsJSON: redacted.json)
        } catch {
            return "[失败] " + L10n.cf("chat.mcp.callFailed", resolved.sourceLabel, error.localizedDescription)
        }
    }

    private func executeSSH(command: String, server: ServerProfile, timeout: Int) async -> String {
        await withTaskGroup(of: String?.self) { group in
            group.addTask {
                var output = ""
                // 与部署/状态探测同一认证：密码+私钥双套，优先顺序+失败回退
                for await event in SSHService.run(server: server, command: command) {
                    switch event {
                    case .log(let text): output += text
                    case .failed(let message, _): output += "\n[失败] \(message)"
                    case .notice, .finished: break
                    }
                    if output.count > 200_000 { break }
                }
                if output.isEmpty { return L10n.c("chat.ssh.noOutput") }
                // 这里只防内存爆；给模型的 12000 字截断在 runTool 脱敏后做并标注
                if output.count > 200_000 {
                    return String(output.prefix(200_000))
                        + "\n" + L10n.c("chat.ssh.outputTruncated")
                }
                return output
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(max(timeout, 1)) * 1_000_000_000)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? L10n.cf("chat.ssh.timeout", timeout)
        }
    }
}

// MARK: - 多会话管理（Open Chats 后台切换，流式不中断）

@MainActor
final class AIChatSessionManager: ObservableObject {
    @Published private(set) var currentID: UUID
    private var engines: [UUID: AIChatEngine] = [:]
    private var cancellable: AnyCancellable?

    init(conversation: AIConversation) {
        currentID = conversation.id
        engines[conversation.id] = AIChatEngine(conversation: conversation)
        observeCurrent()
    }

    var current: AIChatEngine {
        if let engine = engines[currentID] { return engine }
        let engine = AIChatEngine(conversation: AIConversation(id: currentID))
        engines[currentID] = engine
        return engine
    }

    func switchTo(_ conversation: AIConversation) {
        if engines[conversation.id] == nil {
            engines[conversation.id] = AIChatEngine(conversation: conversation)
        }
        currentID = conversation.id
        observeCurrent()
    }

    @discardableResult
    func newChat() -> AIConversation {
        let conversation = AIConversation()
        engines[conversation.id] = AIChatEngine(conversation: conversation)
        currentID = conversation.id
        observeCurrent()
        return conversation
    }

    /// 重命名后同步内存引擎副本：当前/后台会话改名后引擎标题即时更新，
    /// 之后引擎落盘不会拿旧标题覆盖库里的自定义标题。引擎不在内存则无操作
    /// （下次从历史打开时读到的就是新标题）。
    func applyRenamedTitle(conversationID: UUID, title: String) {
        guard let engine = engines[conversationID] else { return }
        engine.conversation.title = title
        engine.conversation.titleIsCustom = true
    }

    /// 历史里置顶/取消置顶后同步内存引擎副本，防旧副本落盘覆盖。
    func applyPinned(conversationID: UUID, pinned: Bool, pinnedAt: Date?) {
        guard let engine = engines[conversationID] else { return }
        engine.conversation.isPinned = pinned
        engine.conversation.pinnedAt = pinnedAt
    }

    /// Open Chats 徽标：生成中 / 待确认（引擎还在内存里才有，关掉的没有）
    func badge(for conversationID: UUID) -> String? {
        guard let engine = engines[conversationID] else { return nil }
        if engine.pendingCommand != nil { return L10n.c("chat.badge.pending") }
        if engine.isStreaming || engine.isCompacting { return L10n.c("chat.badge.generating") }
        return nil
    }

    /// 关闭/删除会话时处理引擎：停流、拒掉待确认、移出内存；
    /// 关的是当前会话则切到另一个打开的（没有就新建空会话，不入库）。
    func closeEngine(_ conversationID: UUID, fallback: AIConversation?) {
        if let engine = engines[conversationID] {
            engine.stop()
            engines[conversationID] = nil
        }
        if currentID == conversationID {
            if let fallback, fallback.id != conversationID {
                switchTo(fallback)
            } else {
                _ = newChat()
            }
        }
    }

    /// 备份恢复后热刷新：停掉全部旧引擎、丢弃内存会话副本，
    /// 切到恢复后的会话（无则新建空会话），不重启 App 即生效，
    /// 也防旧引擎落盘把恢复的聊天历史盖回去。
    func resetAfterRestore(to conversation: AIConversation?) {
        for engine in engines.values { engine.stop() }
        engines = [:]
        if let conversation {
            currentID = conversation.id
            engines[conversation.id] = AIChatEngine(conversation: conversation)
        } else {
            let fresh = AIConversation()
            currentID = fresh.id
            engines[fresh.id] = AIChatEngine(conversation: fresh)
        }
        observeCurrent()
    }

    private func observeCurrent() {
        cancellable = engines[currentID]?.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }
}

// MARK: - 聊天页

/// 滚动跟随状态盒（引用型）：延后滚底任务执行前读实时值，
/// 用户刚上滑查看历史时待执行的滚底不会按旧状态强拉；
/// 且状态变化不触发整页重绘。
final class AIChatScrollFollowState {
    var followBottom = true
    var userScrolling = false
    var userPhase: AIScrollBottomLogic.UserPhase = .idle
    /// 最近一次距底距离（滚动几何回调写入，不触发重绘），
    /// 只供手动位移状态机（跟随开关/闩锁/按住停看/逃逸）
    /// 与停稳判定读实时值；跟随触发不读距底。
    var lastDistanceFromBottom: Double = 0
    var coalescer = AIScrollCoalescer()
    /// 内容高度基线追踪器：单一跟随通道的触发判定，
    /// 生成中内容总高增长超一行且未手动位移才贴底。
    var heightTracker = AIScrollFollowHeightTracker()
    /// 最近内容总高（几何回调写入）：强制贴底/恢复跟随
    /// 时对齐高度基线用。
    var lastContentHeight: Double = 0
    /// 本轮用户滚动是否实际位移过（拖动/惯性）：纯 tracking 按住
    /// 未移动不算，停稳时不做跟随判定；拖动后按住再松手仍判定。
    var userDisplacedSinceSettle = false
    /// 停稳判定已排队待下一 runloop 执行：期间跟随贴底
    /// 先让路，避免判定关跟随前先被补滚强拉回底部。
    var settlePending = false
    /// 停稳落点距底超阈值的闩锁：用户主动上滑停在远处后，
    /// 跟随贴底不拉回，直到滑回底部恢复跟随才清。
    /// 只由用户滚动停稳判定置位，生成中长高不置位。
    var settledAway = false
    /// 按住停看：用户已位移超小阈值并按住停在距底 9-90，
    /// 跟随贴底全部让路，松手停稳判定或滑回底部清除。
    /// 只由用户真实位移置位。
    var userHeldAway = false
    /// 待执行强制贴底：按住/停稳判定期间离散 force
    /// （生成结束/新消息）被守卫挡下时记下，松手停稳
    /// 或回 idle 时补纠正，不停半空无通道（互审 P1）。
    /// 用户明确上滑停稳闩锁时清除，不强拉停看。
    var pendingForceScroll = false
    /// 上次贴底执行时刻（单调时钟秒）：签名通道节流与
    /// 高度通道去重共用，150ms 内已贴过底不重复 scrollTo。
    var lastFollowScrollAt: Double = 0
    /// 签名通道尾随是否已排队：节流窗口内多次变化只排一次，
    /// 到期按最新签名补滚，思考暂停在小增量也不停半空。
    var signatureTrailingScheduled = false
    /// 内容是否一屏放得下（状态盒镜像）：几何回调读实时值，
    /// 不读捕获的 View 副本 @State。
    var contentFits = true
    /// 用户打开会话后是否手动位移过：短内容滑到顶部距底
    /// 小、跟随开关可能仍为 true、停稳闩锁可能尚未判定，
    /// 只靠那两项挡不住延迟贴底（约 0.5 秒后跳回底部）。
    /// 置位后一切自动贴底/扩窗重新贴底/待执行补滚让路，
    /// 直到滑回长内容底部、发新消息或点浮钮才清
    /// （见 shouldClearManualDisplacement 与 resumeFollowBottom）。
    var userDisplacedSinceOpen = false
    /// 打开历史会话的几何定位是否已发出：首帧内容高度
    /// 一上报就主动滚到哨兵实现最近内容，不等哨兵
    /// onAppear（空屏时哨兵不在可视区、onAppear 不触发，
    /// 内容要手滑动才呈现）也不等常驻视图 onAppear 重触发。
    var openingScrollIssued = false
    /// 滚动容器高度（几何回调写入）：算内容总溢出用，
    /// 区分短内容滑到顶部与长内容滑回底部。
    var containerHeight: Double = 0
    /// 代次标记：reset/用户重新滚动时递增，旧排队闭包（合并滚底/
    /// 停稳判定）凭代次作废，不污染新会话。
    var generation = 0
}

/// 胶囊行自然尺寸 / 可用宽度上报（单行等比缩放用）
private struct CapsuleRowSizePreferenceKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        value = nextValue()
    }
}

private struct CapsuleRowWidthPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

struct AIChatView: View {
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    /// 全 App 固定小字体，布局只随语言文案自适应。输入栏下方
    /// 胶囊行始终单行，放不下时整行等比缩小，见 inputCapsuleRow。
    @EnvironmentObject private var ai: AIStore
    @EnvironmentObject private var serverStore: ServerStore
    @StateObject private var sessions: AIChatSessionManager
    @StateObject private var voice = AIVoiceInputController()
    @State private var swipeHomeOffset: CGFloat = 0
    @State private var input: String = ""
    @State private var editingMessageID: UUID?
    @State private var pendingEditMessage: AIMessage?
    @State private var pendingRetryMessageID: UUID?
    @State private var expandedProcessGroups: Set<UUID> = []
    /// 历史长会话分页窗口：打开只渲染最近 N 条防空屏，
    /// 点「加载更早」逐页展开；切会话重置。
    @State private var visibleMessageLimit =
        AIHistoryWindowLogic.initialLimit
    @State private var attachments: [AIAttachment] = []
    @State private var showHistory = false
    /// 历史点选暂存：sheet 关闭动画完成（onDismiss）后才切会话，
    /// 不在 dismiss 动画中途整树重建 ScrollView——旧会话画面与
    /// 新会话懒加载首帧叠加正是转场重影与整屏空白的来源。
    @State private var pendingHistoryPick: AIConversation?
    /// 切入有消息的会话后首帧布局未稳期间显示加载指示，
    /// 不让用户对着空白等懒加载测量完成。指示只由内容
    /// 已显示信号（底部哨兵 onAppear）清除，不按固定
    /// 时长猜——旧版 1.2 秒兜底清掉后剩余空白仍裸露，
    /// 正常首帧又被迫多转满 1.2 秒。
    @State private var isOpeningConversation = false
    /// 正在打开的会话 id：哨兵出现时核对，旧会话残留
    /// onAppear 不误清新会话指示、不误扩窗口。
    @State private var openingConversationID: UUID?
    @State private var renameTarget: AIConversation?
    @State private var renameDraft = ""
    @State private var showSentMessages = false
    @State private var showUsage = false
    @State private var showSkillPanel = false
    @State private var showBrowser = false
    @State private var showServerPicker = false
    @State private var showModelSettings = false
    @State private var showChatSettings = false
    @State private var showSkills = false
    @State private var showMemories = false
    @State private var filePicker = AIFilePickerPresenter()
    @State private var attachmentError: String?
    /// 照片/视频处理中数量（抽帧/转写），>0 时显示处理中并禁用发送。
    /// 文件/文档解析不走这里：占位附件立即上屏、解析后台进行、
    /// 发送不被解析阻塞（见 startFileAttachmentParse）。
    @State private var attachmentProcessingCount = 0
    /// 待发区占位附件的解析任务（key=附件 id）：解析完成
    /// 原地更新待发附件；发送时转移给引擎等解析写回消息。
    @State private var attachmentParseTasks:
        [UUID: Task<AIAttachment, Error>] = [:]
    @State private var previewAttachment: AIAttachment?
    @State private var showPhotoPicker = false
    @State private var showVideoPicker = false
    @State private var showCamera = false
    @State private var cameraUnavailable = false
    @State private var photoItem: PhotosPickerItem?
    @State private var videoItem: PhotosPickerItem?
    @State private var selectedServerID: UUID?
    /// 自动滚动跟随状态：流式时跟到底；手动上滑后停，滑回底部/点浮钮
    /// 恢复。只由用户真实上滑改变，见 AIScrollBottomLogic.followBottom
    @State private var scrollFollow = AIChatScrollFollowState()
    /// 底部哨兵 id：只作离散贴底（进会话定位/回到底部
    /// 浮钮）的 scrollTo 目标，不做 scrollPosition 绑定——
    /// 生成中跟随走内容高度增量单一通道，不依赖哨兵绑定。
    private static let bottomSentinelID =
        UUID(uuidString: "B0770B07-7B07-7B07-7B07-B0770B0770B0")!
    /// 生成中思考指示行 id：生成贴底落点（见执行器）。
    private static let streamingIndicatorID =
        UUID(uuidString: "B0770B07-7B07-7B07-7B07-B0770B0770B1")!
    /// 是否在底部（只由滚动位置决定，带滞回防闪烁）
    @State private var isNearBottom = true
    /// 内容一屏放得下（空会话欢迎区/少量提示）：禁滚顶锚定，
    /// 划上去不回落中间；内容长高后自动恢复滚动与贴底跟随。
    @State private var scrollContentFits = true
    /// 用户滚动活跃（含停滚后约 1 秒淡出窗口）：回到底部浮钮只在此期间
    /// 且不在底部、未生成时出现；思考运行中和屏幕静止时隐藏
    @State private var isScrollActive = false
    @State private var scrollIdleTask: Task<Void, Never>?
    /// 会话切换/清屏时递增，强制重建 ScrollView 丢弃上一会话的
    /// 滚动偏移（同一 ScrollView 复用会把历史会话的 offset 带进
    /// 新聊天，欢迎区空白或被顶到标题栏下半截）。
    @State private var scrollResetToken = 0
    /// 输入栏胶囊行未缩放时的自然尺寸（单行等比缩放用）
    @State private var capsuleRowNaturalSize: CGSize = .zero
    @State private var capsuleRowAvailableWidth: CGFloat = 0

    private var engine: AIChatEngine { sessions.current }

    /// 切会话/新聊天/回首页的整树重建不带动画：身份变化若被
    /// 外层隐式动画补间，旧画面会与新画面交叉淡入成重影。
    private func withoutAnimation(_ action: () -> Void) {
        var transaction = Transaction()
        transaction.animation = nil
        transaction.disablesAnimations = true
        withTransaction(transaction, action)
    }

    /// 生成中内容签名：消息条数 + 最近一条助手消息思考/正文
    /// 的 utf8 字节数（utf8.count 为 O(1)，不逐帧扫长文本；
    /// 旧 String.count 逐 grapheme 扫描，长思考每帧全扫）。
    /// 折叠思考卡高度不变、总高不增时高度通道不触发，靠
    /// 签名变化补贴底；末条变工具结果时仍盯最近助手消息，
    /// 口径不跳变。触发侧 150ms 节流+尾随（见 onChange），
    /// 不再按 40 字分桶——思考暂停在小增量也补滚到底。
    private struct StreamingSignature: Equatable {
        var messageCount = 0
        var utf8Length = 0
    }

    private var streamingContentSignature: StreamingSignature {
        guard engine.isStreaming || engine.isCompacting
        else { return StreamingSignature() }
        let messages = engine.conversation.messages
        // 只回扫最近几条找助手消息（工具轮次末条是 tool），
        // 不全表扫描
        let assistant = messages.suffix(8).last { $0.role == .assistant }
        return StreamingSignature(
            messageCount: messages.count,
            utf8Length: (assistant?.reasoning?.utf8.count ?? 0)
                + (assistant?.content.utf8.count ?? 0))
    }

    /// 签名通道贴底：150ms 节流+尾随，执行器合并器去重，
    /// 不与高度通道互相让路。旧版待增长超阈值直接返回
    /// 不排尾随，文件发送后附件卡高度大涨而高度通道被
    /// 一屏放得下/几何回调顺序挡下时，签名整段思考静默、
    /// 镜头锁不住底部（见 signatureFollowAction）。
    private func followStreamingSignature(_ proxy: ScrollViewProxy) {
        let pendingGrowth = scrollFollow.lastContentHeight
            - (scrollFollow.heightTracker.baselineHeight
               ?? scrollFollow.lastContentHeight)
        let now = ProcessInfo.processInfo.systemUptime
        if AIScrollBottomLogic.signatureFollowAction(
            pendingGrowth: pendingGrowth,
            secondsSinceLastFollow:
                now - scrollFollow.lastFollowScrollAt) == .scrollNow {
            scrollToBottomImmediate(proxy, allowPending: true)
            return
        }
        guard !scrollFollow.signatureTrailingScheduled else { return }
        scrollFollow.signatureTrailingScheduled = true
        let generation = scrollFollow.generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [self] in
            scrollFollow.signatureTrailingScheduled = false
            guard generation == scrollFollow.generation,
                  engine.isStreaming || engine.isCompacting
            else { return }
            followStreamingSignature(proxy)
        }
    }

    /// 打开历史会话首帧已显示（底部哨兵 onAppear 或几何
    /// 高度上报后的主动定位）：清加载指示，后台预解析待扩
    /// 窗口几条的 Markdown（解析缓存线程安全），预解析完
    /// 再无动画扩到 initialLimit 并重新贴底，用户不在首帧
    /// 同步等全部解析排版。用户已手动位移则只清指示、
    /// 不扩窗不贴底（扩窗前置插入会让阅读位跳动，延迟
    /// 贴底会把短内容顶部拉回底部）；窗口保持首帧条数，
    /// 滑回底部或点「加载更早」再扩（见几何回调）。
    private func openingContentDisplayed(_ proxy: ScrollViewProxy) {
        guard isOpeningConversation,
              openingConversationID == sessions.currentID
        else { return }
        isOpeningConversation = false
        openingConversationID = nil
        guard visibleMessageLimit
                < AIHistoryWindowLogic.initialLimit,
              AIScrollBottomLogic.shouldRepositionAfterOpening(
                userDisplacedSinceOpen:
                    scrollFollow.userDisplacedSinceOpen,
                userScrolling: scrollFollow.userScrolling,
                settlePending: scrollFollow.settlePending,
                settledAway: scrollFollow.settledAway,
                userHeldAway: scrollFollow.userHeldAway,
                followBottom: scrollFollow.followBottom)
        else { return }
        let openingID = sessions.currentID
        let messages = engine.conversation.messages
        let expandStart = AIHistoryWindowLogic.startIndex(
            total: messages.count,
            limit: AIHistoryWindowLogic.initialLimit)
        let firstFrameStart = AIHistoryWindowLogic.startIndex(
            total: messages.count,
            limit: AIHistoryWindowLogic.openingFirstFrameLimit)
        let toPrewarm = messages[expandStart..<firstFrameStart]
            .filter { $0.role == .assistant }
            .map(\.content)
        Task.detached(priority: .userInitiated) {
            for text in toPrewarm {
                _ = AIMarkdownParser.parse(text)
            }
            await MainActor.run { [self] in
                // 预解析期间用户已手动位移：不扩窗不贴底，
                // 阅读位不动（短内容约 0.5 秒后跳回底部
                // 正是此处只查 followBottom/userScrolling，
                // 停稳闩锁未判定、距底小跟随未关时漏放）
                guard sessions.currentID == openingID,
                      visibleMessageLimit
                        < AIHistoryWindowLogic.initialLimit,
                      AIScrollBottomLogic.shouldRepositionAfterOpening(
                        userDisplacedSinceOpen:
                            scrollFollow.userDisplacedSinceOpen,
                        userScrolling: scrollFollow.userScrolling,
                        settlePending: scrollFollow.settlePending,
                        settledAway: scrollFollow.settledAway,
                        userHeldAway: scrollFollow.userHeldAway,
                        followBottom: scrollFollow.followBottom)
                else { return }
                withoutAnimation {
                    visibleMessageLimit =
                        AIHistoryWindowLogic.initialLimit
                }
                // 扩窗前置插入行后重新贴底，阅读位不跳；
                // 异步执行前再复查手动位移，不按旧状态强拉
                DispatchQueue.main.async { [self] in
                    guard sessions.currentID == openingID,
                          AIScrollBottomLogic
                            .shouldRepositionAfterOpening(
                                userDisplacedSinceOpen:
                                    scrollFollow.userDisplacedSinceOpen,
                                userScrolling:
                                    scrollFollow.userScrolling,
                                settlePending:
                                    scrollFollow.settlePending,
                                settledAway: scrollFollow.settledAway,
                                userHeldAway:
                                    scrollFollow.userHeldAway,
                                followBottom: scrollFollow.followBottom)
                    else { return }
                    proxy.scrollTo(Self.bottomSentinelID,
                                   anchor: .bottom)
                }
            }
        }
    }

    /// 部署页「问 AI」推入时为 true：仍在服务器标签内，须通知
    /// 根视图缩起标签栏并给输入栏留长条高度，否则完整标签栏
    /// 盖住输入栏胶囊。AI 标签内实例为 false（切页逻辑已处理）。
    var collapsesTabBar = false
    /// 缩起长条高度（与 RootTabView collapsedBarHeight 同口径）
    private let collapsedBarHeight: CGFloat = 22

    init(conversation: AIConversation = AIConversation(), preselectedServer: ServerProfile? = nil,
         collapsesTabBar: Bool = false) {
        self.collapsesTabBar = collapsesTabBar
        _sessions = StateObject(wrappedValue: AIChatSessionManager(conversation: conversation))
        _selectedServerID = State(initialValue: preselectedServer?.id ?? conversation.serverID)
    }

    private var selectedServer: ServerProfile? {
        serverStore.servers.first { $0.id == selectedServerID }
    }

    /// 切新聊天/回首页/清屏/切历史会话时重置滚动与贴底状态，
    /// 并重建 ScrollView 清掉残留偏移；历史会话重建后由
    /// onAppear/defaultScrollAnchor 定位到底部，空会话定位顶部。
    private func resetScrollState() {
        scrollFollow.generation += 1
        scrollFollow.coalescer.reset()
        scrollFollow.heightTracker.reset()
        scrollFollow.userPhase = .idle
        scrollFollow.userDisplacedSinceSettle = false
        scrollFollow.settlePending = false
        scrollFollow.pendingForceScroll = false
        scrollFollow.userDisplacedSinceOpen = false
        scrollFollow.openingScrollIssued = false
        setSettledAway(false)
        setUserHeldAway(false)
        scrollFollow.lastDistanceFromBottom = 0
        scrollFollow.lastContentHeight = 0
        setFollowBottom(true)
        scrollFollow.userScrolling = false
        scrollContentFits = engine.conversation.messages.isEmpty
        scrollFollow.contentFits = scrollContentFits
        scrollIdleTask?.cancel()
        isScrollActive = false
        isNearBottom = true
        scrollResetToken += 1
    }

    /// 同步跟随开关到状态盒。通用同步不清 settledAway
    /// 闩锁：闩锁只在滑回距底小阈值内、点回到底部浮钮、
    /// 发新消息三处显式清（见 resumeFollowBottom 与几何
    /// 回调），否则停稳刚置闩锁紧接 setFollowBottom 就会
    /// 把闩锁清掉、下一拍拉回。
    private func setFollowBottom(_ value: Bool) {
        if scrollFollow.followBottom != value {
            scrollFollow.followBottom = value
        }
    }

    /// 同步 settledAway 闩锁到状态盒。
    private func setSettledAway(_ value: Bool) {
        if scrollFollow.settledAway != value {
            scrollFollow.settledAway = value
        }
    }

    /// 同步按住停看到状态盒。
    private func setUserHeldAway(_ value: Bool) {
        if scrollFollow.userHeldAway != value {
            scrollFollow.userHeldAway = value
        }
    }

    /// 显式恢复跟随并清 settledAway 闩锁：只用于点回到底部
    /// 浮钮与发新消息（submit/快捷提问/重试）。高度基线
    /// 对齐当前内容高，后续只对新增长跟随。滑回底部清
    /// 闩锁走几何回调的 shouldClearSettledAwayOnScroll。
    private func resumeFollowBottom() {
        setUserHeldAway(false)
        setSettledAway(false)
        scrollFollow.userDisplacedSinceOpen = false
        setFollowBottom(true)
        scrollFollow.heightTracker.rebase(
            to: scrollFollow.lastContentHeight)
    }

    /// 单一贴底执行器：生成中跟随（内容高度增量触发）与
    /// 离散事件（新消息/生成开始结束/报错/停稳回底）共用
    /// 同一通道，无动画滚到末条消息底边（无消息时滚底部
    /// 哨兵）。请求经合并器做同帧合并+尾随，高频触发不
    /// 反复取消待执行贴底；执行前复查手动位移状态机，
    /// 用户已上滑/按住停看/闩锁/停稳判定待执行时不强拉。
    /// 不读距底读数、不依赖哨兵绑定——旧锚底/钉底/签名
    /// 通道都曾被陈旧距底或绑定状态静默关掉（思考阶段
    /// 折叠卡高度不增、距底落在盲区时整段不跟）。force
    /// 为离散事件贴底，执行后高度基线对齐当前内容高。
    /// 滚底不带动画，动画追赶会被输出甩开。allowPending
    /// 只给新消息/发送与生成跟随：被按住守卫挡下时记
    /// 待执行、松手补纠正；报错等非生成离散事件被挡下
    /// 直接放弃，不在用户停看时事后拉回。用户打开后已
    /// 手动位移一律不贴底也不记待执行（发新消息/点浮钮
    /// 先 resumeFollowBottom 清标记再贴）。
    private func scrollToBottomImmediate(_ proxy: ScrollViewProxy,
                                         force: Bool = false,
                                         allowPending: Bool = false) {
        guard !scrollFollow.contentFits else {
            if force {
                scrollFollow.heightTracker.rebase(
                    to: scrollFollow.lastContentHeight)
            }
            // 一屏放得下底部本就可见：记贴底时刻节流签名
            // 通道，不逐签名变化空转执行器；内容超出一屏
            // 由 fits 翻转回调补贴底。
            scrollFollow.lastFollowScrollAt =
                ProcessInfo.processInfo.systemUptime
            return
        }
        guard scrollFollow.followBottom,
              !scrollFollow.userDisplacedSinceOpen,
              !scrollFollow.userScrolling,
              !scrollFollow.settlePending,
              !scrollFollow.userDisplacedSinceSettle,
              !scrollFollow.userHeldAway,
              !scrollFollow.settledAway else {
            // 被按住/停稳守卫挡下且允许待执行（新消息/
            // 生成跟随）：记待执行，松手回 idle 补纠正，
            // 不停半空；已闩锁停看或已手动位移不记，
            // 非生成离散事件（报错）不记。
            if allowPending,
               scrollFollow.followBottom,
               !scrollFollow.userDisplacedSinceOpen,
               !scrollFollow.settledAway {
                scrollFollow.pendingForceScroll = true
            }
            return
        }
        guard scrollFollow.coalescer.request(
            force: force, allowPending: allowPending) else { return }
        let generation = scrollFollow.generation
        DispatchQueue.main.async { [self] in
            let trailing = scrollFollow.coalescer.consume()
            // reset 后旧排队闭包作废，不滚新会话
            guard generation == scrollFollow.generation else { return }
            if scrollFollow.followBottom,
               !scrollFollow.userDisplacedSinceOpen,
               !scrollFollow.userScrolling,
               !scrollFollow.settlePending,
               !scrollFollow.userDisplacedSinceSettle,
               !scrollFollow.userHeldAway,
               !scrollFollow.settledAway,
               !scrollFollow.contentFits {
                if engine.isStreaming || engine.isCompacting {
                    // 生成中贴到思考指示行本身（真实行、已实测
                    // 高度）：只贴末条底边会把指示行留在可视区
                    // 外；贴 1pt 哨兵则落点靠懒加载估算高度，
                    // 估算修正时跳位。指示行底边即生成落点。
                    proxy.scrollTo(Self.streamingIndicatorID,
                                   anchor: .bottom)
                } else if let lastID = engine.conversation.messages.last?.id {
                    proxy.scrollTo(lastID, anchor: .bottom)
                } else {
                    proxy.scrollTo(Self.bottomSentinelID, anchor: .bottom)
                }
                // 执行成功才推进高度基线（触发时不推进，
                // 被挡下的增长不被吞掉）
                scrollFollow.heightTracker.rebase(
                    to: scrollFollow.lastContentHeight)
                scrollFollow.pendingForceScroll = false
                scrollFollow.lastFollowScrollAt =
                    ProcessInfo.processInfo.systemUptime
            } else if allowPending || trailing.allowPending,
                      scrollFollow.followBottom,
                      !scrollFollow.userDisplacedSinceOpen,
                      !scrollFollow.settledAway {
                scrollFollow.pendingForceScroll = true
            }
            if trailing.needsTrailing {
                scrollToBottomImmediate(
                    proxy, force: trailing.force,
                    allowPending: trailing.allowPending)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    // 懒加载：长对话只渲染可见区附近消息，滚动不全表布局
                    LazyVStack(spacing: GlassTheme.cardSpacing) {
                        if engine.conversation.messages.isEmpty {
                            emptyState.id("chat-top")
                        }
                        let allMessages = engine.conversation.messages
                        let windowStart = AIHistoryWindowLogic.startIndex(
                            total: allMessages.count,
                            limit: visibleMessageLimit)
                        // 过程分组只算窗口所在段起的消息，
                        // 不每帧全量扫描全部历史
                        let segmentStart = AIProcessGroupLogic
                            .segmentStartIndex(messages: allMessages,
                                               windowStart: windowStart)
                        let processGroups = AIProcessGroupLogic.groups(
                            messages: allMessages[segmentStart...],
                            isGenerating: engine.isStreaming
                                || engine.isCompacting)
                        if windowStart > 0 {
                            Button {
                                // 展开前记录首条可见消息，展开后
                                // 滚回锚定它，阅读位不因前置
                                // 内容插入丢失跳位
                                let anchorID =
                                    allMessages[windowStart].id
                                visibleMessageLimit =
                                    AIHistoryWindowLogic.expandedLimit(
                                        current: visibleMessageLimit,
                                        total: allMessages.count)
                                DispatchQueue.main.async {
                                    proxy.scrollTo(anchorID,
                                                   anchor: .top)
                                }
                            } label: {
                                Label(
                                    L10n.tf("chat.loadEarlier", language,
                                            String(windowStart)),
                                    systemImage: "arrow.up.circle")
                                    .font(.caption)
                                    .frame(maxWidth: .infinity,
                                           minHeight: 36)
                            }
                            .buttonStyle(.glass)
                        }
                        ForEach(Array(allMessages.dropFirst(windowStart))) { message in
                            messageRow(message, processGroups: processGroups)
                                .id(message.id)
                        }
                        if engine.isStreaming || engine.isCompacting {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text(L10n.t(engine.isCompacting ? "chat.compacting"
                                            : (engine.planMode ? "chat.planning" : "chat.thinking"),
                                            language))
                                    .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                                Spacer()
                            }
                            .id(Self.streamingIndicatorID)
                        }
                        if let error = engine.errorMessage {
                            GlassCard {
                                VStack(alignment: .leading, spacing: 8) {
                                    Label(error, systemImage: "exclamationmark.triangle")
                                        .font(.footnote).foregroundStyle(GlassTheme.statusRed)
                                    if engine.canRetry && !engine.isStreaming {
                                        Button {
                                            resumeFollowBottom()
                                            engine.retry()
                                        } label: {
                                            Label(L10n.t("chat.retry", language),
                                                  systemImage: "arrow.clockwise")
                                                .lineLimit(2).minimumScaleFactor(0.85)
                                                .multilineTextAlignment(.leading)
                                                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                                        }
                                        .buttonStyle(.glass)
                                    }
                                }
                            }
                        }
                        Color.clear.frame(height: 1)
                            .id(Self.bottomSentinelID)
                            .onAppear {
                                // 内容已显示信号：底部哨兵进入
                                // 可视区 = 首帧已布局呈现
                                openingContentDisplayed(proxy)
                            }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, GlassTheme.pagePadding)
                    .padding(.vertical, GlassTheme.cardSpacing)
                }
                // 左边缘右划回 AI 首页：simultaneous 不阻断纵向滚动与文本选择，
                // 只在松手时按纯逻辑判定（起点<28、横移>80、横向占优）。
                // 只挂消息滚动区，输入框里拖光标不会误触发清输入
                .id("\(sessions.currentID)-\(scrollResetToken)")
                // 初始定位与短内容对齐保持顶锚（欢迎区/进会话定位不变）；
                // 生成中跟随不靠系统锚底/哨兵绑定，走内容高度
                // 增量单一通道（见下方高度几何回调）。
                .defaultScrollAnchor(
                    AIScrollBottomLogic.shouldUseTopInitialAnchor(
                        contentFits: scrollContentFits)
                        ? .top : .bottom,
                    for: .initialOffset)
                // 对齐顶锚只给空会话欢迎区：短内容高度测量
                // 变化时 fits 翻转会让 alignment 锚在顶锚/nil
                // 间切换，内容时上时下跳动。非空短内容不设
                // alignment 锚，位置只由用户滚动决定。
                .defaultScrollAnchor(
                    engine.conversation.messages.isEmpty
                        ? .top : nil,
                    for: .alignment)
                .onScrollGeometryChange(for: Bool.self) { geo in
                    geo.contentSize.height <= geo.containerSize.height + 1
                } action: { _, fits in
                    let wasFits = scrollFollow.contentFits
                    scrollFollow.contentFits = fits
                    if fits != scrollContentFits { scrollContentFits = fits }
                    // 生成中内容刚超出一屏（文件发送后附件卡+
                    // 思考把短会话顶过一屏）：高度回调可能已
                    // 先于本回调按旧 fits=true 被挡下，折叠
                    // 思考高度又不再变化，不补这一次贴底镜头
                    // 就停在半空。执行器守卫保手动停看。
                    if wasFits, !fits,
                       engine.isStreaming || engine.isCompacting {
                        scrollToBottomImmediate(
                            proxy, allowPending: true)
                    }
                }
                .onScrollGeometryChange(for: Double.self) { geo in
                    Double(geo.containerSize.height)
                } action: { _, containerHeight in
                    scrollFollow.containerHeight = containerHeight
                }
                .offset(x: swipeHomeOffset)
                .opacity(1 - min(Double(swipeHomeOffset) / 600, 0.35))
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { value in
                            // 跟手位移：左边缘起、横向占优才跟，带阻尼
                            guard value.startLocation.x < AISwipeHomeLogic.edgeWidth,
                                  value.translation.width > 0,
                                  value.translation.width > abs(value.translation.height)
                            else { return }
                            let w = value.translation.width
                            swipeHomeOffset = w <= 120 ? w : 120 + (w - 120) * 0.35
                        }
                        .onEnded { value in
                            if AISwipeHomeLogic.shouldGoHome(
                                startX: value.startLocation.x,
                                translationWidth: value.translation.width,
                                translationHeight: value.translation.height) {
                                // 过阈值：滑出后回首页，再无动画复位
                                withAnimation(.easeOut(duration: 0.22)) {
                                    swipeHomeOffset = 440
                                }
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.23) {
                                    withoutAnimation {
                                        swipeHomeOffset = 0
                                        goHome()
                                    }
                                }
                            } else if swipeHomeOffset != 0 {
                                // 未过阈值：弹簧回弹
                                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                                    swipeHomeOffset = 0
                                }
                            }
                        })
                .onScrollGeometryChange(for: Double.self) { geo in
                    Double(geo.contentSize.height - geo.contentOffset.y
                        - geo.containerSize.height)
                } action: { _, distance in
                    // 只在状态真正变化时写 @State：逐帧写会让整页每帧重绘
                    //（Markdown 重解析+全部 UITextView 重测），是拖影主因
                    let previousDistance =
                        scrollFollow.lastDistanceFromBottom
                    scrollFollow.lastDistanceFromBottom = distance
                    // 按住停看：已位移超小阈值停在距底 9-90
                    // 时跟随贴底让路不拉回；滑回小阈值内清除
                    // 恢复跟随。
                    if AIScrollBottomLogic.shouldHoldAway(
                        distanceFromBottom: distance,
                        phase: scrollFollow.userPhase,
                        userDisplaced:
                            scrollFollow.userDisplacedSinceSettle) {
                        setUserHeldAway(true)
                    } else if distance
                        <= AIScrollBottomLogic.manualScrollSkipDistance {
                        setUserHeldAway(false)
                    }
                    // 滑回距底小阈值内显式清闩锁恢复跟随；生成长高/
                    // 程序滚动（idle/tracking）不清，闩锁不被误清
                    if AIScrollBottomLogic.shouldClearSettledAwayOnScroll(
                        distanceFromBottom: distance,
                        phase: scrollFollow.userPhase) {
                        setSettledAway(false)
                    }
                    // 滑回长内容底部清手动位移标记恢复跟随；
                    // 短内容滑到顶部距底也小但总溢出小，不清
                    // （见 shouldClearManualDisplacement）
                    if scrollFollow.userDisplacedSinceOpen,
                       scrollFollow.containerHeight > 0,
                       AIScrollBottomLogic
                        .shouldClearManualDisplacement(
                            distanceFromBottom: distance,
                            previousDistance: previousDistance,
                            contentOverflow:
                                scrollFollow.lastContentHeight
                                - scrollFollow.containerHeight,
                            phase: scrollFollow.userPhase) {
                        scrollFollow.userDisplacedSinceOpen = false
                    }
                    let near = AIScrollBottomLogic.isNearBottom(
                        distanceFromBottom: distance, wasNearBottom: isNearBottom)
                    if near != isNearBottom { isNearBottom = near }
                    // 只认用户真实上滑：拖动中离底关跟随、滑回恢复；
                    // 惯性/流式长高/程序滚动不关跟随（见纯逻辑）
                    setFollowBottom(AIScrollBottomLogic.followBottom(
                        current: scrollFollow.followBottom,
                        distanceFromBottom: distance,
                        phase: scrollFollow.userPhase))
                    // 逃逸保证：用户真实位移距底超阈值即关跟随
                    // （惯性阶段 followBottom 保持现值不关，
                    // 快速输出时靠这里一次上滑停跟随）；
                    // 滑回阈值内上面 followBottom 恢复跟随。
                    if AIScrollBottomLogic.shouldEscapeFollow(
                        distanceFromBottom: distance,
                        phase: scrollFollow.userPhase,
                        userDisplaced:
                            scrollFollow.userDisplacedSinceSettle) {
                        setFollowBottom(false)
                    }
                }
                // 单一跟随通道：生成中内容总高（流式长高、工具卡
                // 追加、懒加载实测高度修正估算）自上次贴底以来
                // 增长超一行（约 8pt）且未手动位移，立即贴底到
                // 末条消息底边。不读距底读数、不依赖哨兵绑定；
                // 高度不增（同行 token/思考折叠卡行数涨）不滚，
                // 贴底选字不打断，小增量累积超阈值再滚。非生成
                // 时不跟随：进历史会话懒加载高度变化不强拉。
                .onScrollGeometryChange(for: Double.self) { geo in
                    Double(geo.contentSize.height)
                } action: { _, newHeight in
                    // 状态盒写入不触发重绘
                    scrollFollow.lastContentHeight = newHeight
                    // 打开历史会话首帧高度一上报就主动定位到
                    // 底部哨兵实现最近内容：懒加载底锚首帧
                    // 可能落在未实现区整屏空白，哨兵不在可视
                    // 区 onAppear 不触发、常驻视图 onAppear
                    // 未必重触发，旧版要手滑动才呈现。定位后
                    // 走 openingContentDisplayed 清指示扩窗；
                    // 用户已手动位移则不定位只清指示。
                    if isOpeningConversation,
                       openingConversationID == sessions.currentID,
                       newHeight > 0,
                       !scrollFollow.openingScrollIssued {
                        scrollFollow.openingScrollIssued = true
                        let openingID = sessions.currentID
                        DispatchQueue.main.async { [self] in
                            guard openingConversationID == openingID,
                                  sessions.currentID == openingID
                            else { return }
                            if !scrollFollow.userDisplacedSinceOpen {
                                proxy.scrollTo(Self.bottomSentinelID,
                                               anchor: .bottom)
                            }
                            openingContentDisplayed(proxy)
                        }
                    }
                    let allowed = AIScrollBottomLogic
                        .isFollowHeightGrowthAllowed(
                            isGenerating: engine.isStreaming
                                || engine.isCompacting,
                            followBottom: scrollFollow.followBottom,
                            userScrolling: scrollFollow.userScrolling,
                            settlePending: scrollFollow.settlePending,
                            settleAwaiting:
                                scrollFollow.userDisplacedSinceSettle,
                            settledAway: scrollFollow.settledAway,
                            userHeldAway: scrollFollow.userHeldAway,
                            contentFits: scrollFollow.contentFits,
                            userDisplacedSinceOpen:
                                scrollFollow.userDisplacedSinceOpen)
                    if scrollFollow.heightTracker.noteHeight(
                        newHeight, allowed: allowed) {
                        scrollToBottomImmediate(
                            proxy, allowPending: true)
                    }
                }
                .onScrollPhaseChange { _, phase in
                    // 只认用户手势滚动，程序自动跟随滚动（animating）不算。
                    // 跟随关闭只认拖动中离底或停稳后距底超 30，惯性阶段
                    // 不关、tracking 按住未移动不关跟随
                    // （见 AIScrollBottomLogic.followBottom）。
                    switch phase {
                    case .tracking:
                        // 手指按住未移动（长按菜单/按住阅读）：跟随
                        // 不变，松手无跳位；贴底通道先让路，不在
                        // 手指下跳。纯 tracking 不置位移标记，停稳
                        // 时不做跟随判定。若停稳判定待执行时按住，
                        // 先作废判定并恢复位移标记，松手停稳再判定，
                        // 判定前贴底仍让路不抢拉。
                        if scrollFollow.settlePending {
                            scrollFollow.settlePending = false
                            scrollFollow.generation += 1
                            scrollFollow.userDisplacedSinceSettle = true
                        }
                        // 位移后按住停看同样算手动位移，自动
                        // 贴底让路；纯按住未位移不置标记
                        if scrollFollow.userDisplacedSinceSettle {
                            scrollFollow.userDisplacedSinceOpen = true
                            scrollFollow.pendingForceScroll = false
                        }
                        scrollFollow.userPhase = .tracking
                        scrollFollow.userScrolling = true
                        scrollIdleTask?.cancel()
                        if !isScrollActive { isScrollActive = true }
                    case .interacting, .decelerating:
                        // 用户真实位移：此后一切自动贴底/扩窗
                        // 重新贴底/待执行补滚让路，直到滑回
                        // 长内容底部、发新消息或点浮钮。短内容
                        // 滑到顶部距底小、跟随未关、闩锁未判
                        // 时也靠此标记挡住延迟拉回。
                        scrollFollow.userDisplacedSinceOpen = true
                        scrollFollow.pendingForceScroll = false
                        // 用户已能滚动 = 内容已呈现，清打开指示；
                        // 不在此扩窗——前置插入行会让阅读位
                        // 跳动，滑回底部或点「加载更早」再扩
                        if isOpeningConversation {
                            isOpeningConversation = false
                            openingConversationID = nil
                        }
                        // 用户重新滚动：作废待执行的停稳判定
                        if scrollFollow.settlePending {
                            scrollFollow.settlePending = false
                            scrollFollow.generation += 1
                        }
                        scrollFollow.userPhase = phase == .decelerating
                            ? .decelerating : .interacting
                        scrollFollow.userDisplacedSinceSettle = true
                        scrollFollow.userScrolling = true
                        // 通知根视图立即缩回展开的标签栏（与滚动解耦，
                        // 一次性 transform 动画，不逐帧跟手）
                        if phase == .interacting {
                            NotificationCenter.default.post(
                                name: .argosshChatScrollBegan, object: nil)
                        }
                        scrollIdleTask?.cancel()
                        if !isScrollActive { isScrollActive = true }
                    case .idle:
                        scrollFollow.userPhase = .idle
                        scrollFollow.userScrolling = false
                        // 按住期间生成结束的 force 被挡：松手
                        // 回 idle 且未位移停看时补纠正贴底，
                        // 不停半空（互审 P1）
                        if scrollFollow.pendingForceScroll,
                           !scrollFollow.userDisplacedSinceSettle,
                           !scrollFollow.userDisplacedSinceOpen,
                           scrollFollow.followBottom,
                           !scrollFollow.settledAway {
                            scrollFollow.pendingForceScroll = false
                            scrollToBottomImmediate(
                                proxy, force: true, allowPending: true)
                        }
                        if scrollFollow.userDisplacedSinceSettle {
                            // 用户滚动停稳：几何回调与阶段回调顺序无
                            // 保证，延后一帧再读最新距底判定（停稳距底
                            // 超 30 关跟随，轻 flick 不被强拉回底部）；
                            // 判定前贴底通道先让路，期间用户重新
                            // 滚动则判定作废。
                            scrollFollow.userDisplacedSinceSettle = false
                            scrollFollow.settlePending = true
                            let generation = scrollFollow.generation
                            DispatchQueue.main.async { [self] in
                                guard generation == scrollFollow.generation,
                                      scrollFollow.settlePending,
                                      scrollFollow.userPhase == .idle
                                else { return }
                                scrollFollow.settlePending = false
                                setUserHeldAway(false)
                                let distance =
                                    scrollFollow.lastDistanceFromBottom
                                let settledFollow = AIScrollBottomLogic
                                    .followBottom(
                                        current: scrollFollow.followBottom,
                                        distanceFromBottom: distance,
                                        phase: .settled)
                                // 只认用户主动滚动停稳落点：距底超
                                // 阈值闩锁 settledAway，跟随不再拉回；
                                // 生成中长高（idle）不走这里不误关。
                                // 置/清闩锁只认停稳落点：超小阈值
                                // 置位、小阈值内清位；随后
                                // setFollowBottom 不清闩锁，轻
                                // flick 落点不被拉回。
                                setSettledAway(AIScrollBottomLogic
                                    .settledAwayAfterSettle(
                                        distanceFromBottom: distance))
                                if scrollFollow.settledAway {
                                    // 用户停稳停看：待执行 force
                                    // 作废，不强拉
                                    scrollFollow.pendingForceScroll = false
                                }
                                setFollowBottom(settledFollow)
                                // 停稳补滚只在生成中距底小阈值内
                                // （生成跟随落点纠正）；非生成一律
                                // 不自动贴底，短内容滑到顶部距底
                                // 小也不拉回。微滑停更远处是手动
                                // 上滑看历史，不强拉。
                                if AIScrollBottomLogic
                                    .shouldScrollAfterSettle(
                                        distanceFromBottom: distance,
                                        isGenerating: engine.isStreaming
                                            || engine.isCompacting) {
                                    scrollToBottomImmediate(proxy, force: true)
                                }
                                // 打开时因手动位移延后的扩窗：
                                // 用户已滑回底部停稳才扩并保持
                                // 贴底，不在停看位置前置插入
                                if visibleMessageLimit
                                    < AIHistoryWindowLogic.initialLimit,
                                   distance <= AIScrollBottomLogic
                                    .manualScrollSkipDistance,
                                   !scrollFollow
                                    .userDisplacedSinceOpen {
                                    withoutAnimation {
                                        visibleMessageLimit =
                                            AIHistoryWindowLogic
                                            .initialLimit
                                    }
                                    DispatchQueue.main.async { [self] in
                                        guard !scrollFollow
                                            .userDisplacedSinceOpen,
                                              !scrollFollow.userScrolling
                                        else { return }
                                        proxy.scrollTo(
                                            Self.bottomSentinelID,
                                            anchor: .bottom)
                                    }
                                }
                            }
                        }
                        if isScrollActive {
                            // 停滚约 1 秒后淡出
                            scrollIdleTask?.cancel()
                            scrollIdleTask = Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 1_000_000_000)
                                if !Task.isCancelled {
                                    withAnimation(.easeOut(duration: 0.25)) { isScrollActive = false }
                                }
                            }
                        }
                    case .animating:
                        scrollFollow.userPhase = .idle
                        scrollFollow.userScrolling = false
                    @unknown default:
                        scrollFollow.userPhase = .idle
                        scrollFollow.userScrolling = false
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if AIScrollBottomLogic.showsBackToBottomButton(
                        distanceFromBottom: isNearBottom ? 0 : 1000,
                        wasNearBottom: isNearBottom,
                        isGenerating: engine.isStreaming || engine.isCompacting,
                        isScrollActive: isScrollActive) {
                        Button {
                            resumeFollowBottom()
                            isNearBottom = true
                            withAnimation { proxy.scrollTo(Self.bottomSentinelID, anchor: .bottom) }
                        } label: {
                            Label(L10n.t("chat.backToBottom", language), systemImage: "arrow.down")
                                .font(.caption.bold())
                                .padding(.horizontal, 12).padding(.vertical, 8)
                        }
                        .buttonStyle(.glass)
                        .padding(.trailing, GlassTheme.pagePadding)
                        .padding(.bottom, 10)
                        .accessibilityLabel(L10n.t("chat.backToBottomA11y", language))
                        .transition(.opacity)
                        .animation(.easeInOut(duration: 0.2),
                                   value: isScrollActive)
                    }
                }
                // 不给整个 ScrollView 挂 value 动画：isStreaming/
                // isScrollActive 翻转会把同期全部布局变化（切会话
                // 重建、菜单返回、消息插入）一起补间成交叉重影。
                // 浮钮淡入淡出动画只挂浮钮自身（见 overlay）。
                .onChange(of: engine.conversation.messages.count) {
                    oldCount, newCount in
                    // 历史窗口截断时 limit 随新消息同步增长，
                    // 起始下标不变，最旧可见条不被顶出消失
                    visibleMessageLimit =
                        AIHistoryWindowLogic.limitAfterCountChange(
                            currentLimit: visibleMessageLimit,
                            oldTotal: oldCount, newTotal: newCount)
                    // 非生成（用户新消息）离散强制贴底；生成中
                    // 消息追加（文件解析等待后助手消息上屏、
                    // 工具卡追加）同样离散贴底一次，不只靠
                    // 高度增量——附件卡估算高度下增量可能被
                    // 基线吞掉，思考随后整段不跟。执行器
                    // 守卫保手动上滑停看不强拉。
                    if !(engine.isStreaming || engine.isCompacting) {
                        scrollToBottomImmediate(
                            proxy, force: true, allowPending: true)
                    } else if newCount > oldCount {
                        scrollToBottomImmediate(
                            proxy, allowPending: true)
                    }
                }
                .onChange(of: engine.isStreaming) { _, _ in
                    // 生成开始/结束离散贴底一次（指示行增减、
                    // 最终落底）；生成中连续跟随走高度增量通道。
                    // 手动上滑停跟随时执行器内守卫不强拉。
                    scrollToBottomImmediate(
                        proxy, force: true, allowPending: true)
                }
                .onChange(of: engine.isCompacting) { _, _ in
                    scrollToBottomImmediate(
                        proxy, force: true, allowPending: true)
                }
                .onChange(of: streamingContentSignature) { _, _ in
                    // 思考增长（折叠卡高度不变）也贴底；高度
                    // 通道优先+150ms 节流尾随，不与高度通道
                    // 双触发重复滚动；执行器守卫保手动停看
                    followStreamingSignature(proxy)
                }
                .onChange(of: engine.errorMessage) { _, _ in
                    scrollToBottomImmediate(proxy, force: true)
                }
                .onChange(of: sessions.currentID) { _, _ in
                    editingMessageID = nil
                    // 首帧只渲染最近几条降首帧同步成本
                    // （Markdown 解析+富文本+排版测量），
                    // 内容已显示后扩到 initialLimit
                    // （见哨兵 onAppear 的 openingContentDisplayed）
                    // 空会话（新聊天）直接给完整窗口，不压到
                    // 首帧条数，否则聊几条就冒「加载更早」
                    visibleMessageLimit =
                        engine.conversation.messages.isEmpty
                        ? AIHistoryWindowLogic.initialLimit
                        : AIHistoryWindowLogic.openingFirstFrameLimit
                    isOpeningConversation =
                        !engine.conversation.messages.isEmpty
                    openingConversationID =
                        isOpeningConversation ? sessions.currentID : nil
                    resetScrollState()
                    // 防永久转圈的最后兜底：8 秒仍无已显示
                    // 信号才清指示（正常路径几何定位/哨兵
                    // 出现即清，不按固定时长猜首帧）；兜底
                    // 只清指示不扩窗，用户可能正在停看，
                    // 前置插入会让阅读位跳动
                    let openingID = sessions.currentID
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 8_000_000_000)
                        if sessions.currentID == openingID,
                           openingConversationID == openingID {
                            isOpeningConversation = false
                            openingConversationID = nil
                        }
                    }
                }
                .onChange(of: scrollResetToken) { _, _ in
                    // 打开定位兜底：几何高度回调若因高度与上一
                    // 会话相同未触发，100ms 后主动定位实现
                    // 最近内容，不等手滑动；几何已定位则跳过，
                    // 用户已手动位移只清指示不拉回
                    guard isOpeningConversation,
                          let openingID = openingConversationID
                    else { return }
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 100_000_000)
                        guard openingConversationID == openingID,
                              sessions.currentID == openingID,
                              !scrollFollow.openingScrollIssued
                        else { return }
                        scrollFollow.openingScrollIssued = true
                        if !scrollFollow.userDisplacedSinceOpen {
                            proxy.scrollTo(Self.bottomSentinelID,
                                           anchor: .bottom)
                        }
                        openingContentDisplayed(proxy)
                    }
                }
                .overlay(alignment: .center) {
                    if isOpeningConversation {
                        ProgressView()
                            .padding(14)
                            .background(Capsule()
                                .fill(GlassTheme.barSurface.opacity(0.94)))
                            .allowsHitTesting(false)
                    }
                }
                .onAppear {
                    if engine.conversation.messages.isEmpty {
                        isOpeningConversation = false
                        openingConversationID = nil
                        proxy.scrollTo("chat-top", anchor: .top)
                    } else {
                        // 首次出现定位到底部；切页返回时用户
                        // 已手动位移停看则不拉回
                        if !scrollFollow.userDisplacedSinceOpen {
                            proxy.scrollTo(Self.bottomSentinelID,
                                           anchor: .bottom)
                        }
                        // 懒加载高度测准后再补一次落底，用户已
                        // 手动位移（短内容滑到顶部距底小、跟随
                        // 未关、闩锁未判）/正在滚动/停稳判定
                        // 待执行/已闩锁/按住停看一律放弃，
                        // 不在约 0.35 秒后把顶部内容拉回底部；
                        // 切会话 reset 后旧任务凭代次作废。加载
                        // 指示不在此按时长清——几何定位/哨兵
                        // 已显示信号负责（常驻视图 onAppear
                        // 未必重触发，旧版靠它清指示不可靠）。
                        let generation = scrollFollow.generation
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 350_000_000)
                            guard generation == scrollFollow.generation,
                                  AIScrollBottomLogic
                                    .shouldRepositionAfterOpening(
                                        userDisplacedSinceOpen:
                                            scrollFollow
                                            .userDisplacedSinceOpen,
                                        userScrolling:
                                            scrollFollow.userScrolling,
                                        settlePending:
                                            scrollFollow.settlePending,
                                        settledAway:
                                            scrollFollow.settledAway,
                                        userHeldAway:
                                            scrollFollow.userHeldAway,
                                        followBottom:
                                            scrollFollow.followBottom)
                            else { return }
                            proxy.scrollTo(Self.bottomSentinelID, anchor: .bottom)
                        }
                    }
                }
            }
            .alert(L10n.t("chat.truncateConfirmTitle", language),
                   isPresented: Binding(
                    get: { pendingEditMessage != nil },
                    set: { if !$0 { pendingEditMessage = nil } })) {
                Button(L10n.t("common.edit", language)) {
                    if let pending = pendingEditMessage {
                        let discarded = attachments
                        input = pending.content
                        attachments = pending.attachments
                        editingMessageID = pending.id
                        deletePendingStoredFiles(
                            candidates: discarded,
                            retainedPending: attachments)
                    }
                    pendingEditMessage = nil
                }
                Button(L10n.t("common.cancel", language), role: .cancel) {
                    pendingEditMessage = nil
                }
            } message: {
                Text(L10n.t("chat.truncateConfirmBody", language))
            }
            .alert(L10n.t("chat.retryShort", language),
                   isPresented: Binding(
                    get: { pendingRetryMessageID != nil },
                    set: { if !$0 { pendingRetryMessageID = nil } })) {
                Button(L10n.t("chat.retryShort", language)) {
                    if let id = pendingRetryMessageID {
                        resumeFollowBottom()
                        engine.retryUserMessage(
                            id: id, ai: ai, server: selectedServer,
                            retainedAttachments: attachments)
                    }
                    pendingRetryMessageID = nil
                }
                Button(L10n.t("common.cancel", language), role: .cancel) {
                    pendingRetryMessageID = nil
                }
            } message: {
                Text(L10n.t("chat.retryConfirmBody", language))
            }
            if engine.planMode {
                Label(L10n.t("chat.planBanner", language), systemImage: "list.bullet.clipboard")
                    .font(.footnote.bold())
                    .foregroundStyle(GlassTheme.onAccent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, GlassTheme.pagePadding)
                    .padding(.vertical, 8)
                    .background(GlassTheme.accent.opacity(0.85))
            }
            inputBar
        }
        // 推入实例底部给缩起长条留位（AI 标签内由 RootTabView 预留，
        // 此处不重复垫高）
        .padding(.bottom, collapsesTabBar ? collapsedBarHeight + 8 : 0)
        .glassPage()
        .onAppear {
            if collapsesTabBar {
                NotificationCenter.default.post(
                    name: .argosshAIChatAppeared, object: nil)
            }
        }
        .onDisappear {
            if collapsesTabBar {
                NotificationCenter.default.post(
                    name: .argosshAIChatDisappeared, object: nil)
            }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: .argosshBackupRestored)) { _ in
            let discarded = attachments
            sessions.resetAfterRestore(
                to: ai.openConversations.first ?? ai.conversations.first)
            selectedServerID = sessions.current.conversation.serverID
            input = ""
            attachments = []
            editingMessageID = nil
            deletePendingStoredFiles(candidates: discarded,
                                     retainedPending: [])
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Menu {
                    ForEach(ai.providers) { provider in
                        Menu(provider.name) {
                            ForEach(provider.models, id: \.self) { model in
                                Button {
                                    ai.selectModel(providerID: provider.id, model: model)
                                } label: {
                                    if ai.activeProvider?.id == provider.id,
                                       provider.selectedModel == model {
                                        Label(model, systemImage: "checkmark")
                                    } else {
                                        Text(model)
                                    }
                                }
                                .disabled(engine.isStreaming)
                            }
                            if provider.models.isEmpty {
                                Text(L10n.t("chat.noModels", language))
                            }
                        }
                    }
                    if ai.providers.isEmpty {
                        Text(L10n.t("chat.noProviders", language))
                    }
                    if engine.isStreaming {
                        Text(L10n.t("chat.generatingSwitchNote", language))
                    }
                    Divider()
                    Button { showServerPicker = true } label: {
                        Label(selectedServer.map { L10n.tf("chat.targetServer", language, $0.displayName) }
                                ?? L10n.t("chat.targetServerNone", language),
                              systemImage: "server.rack")
                    }
                    .disabled(engine.isStreaming)
                    Button { showModelSettings = true } label: {
                        Label(L10n.t("settings.model", language), systemImage: "cpu")
                    }
                } label: {
                    VStack(spacing: 1) {
                        HStack(spacing: 4) {
                            Text(ai.activeProvider?.selectedModel.isEmpty == false
                                 ? ai.activeProvider!.selectedModel : L10n.t("tab.ai", language))
                                .font(.headline).lineLimit(1).truncationMode(.middle)
                                .minimumScaleFactor(0.85)
                            Image(systemName: "chevron.down").font(.caption.bold())
                        }
                        // 当前聊天标题，与历史列表中的标题一致；空标题不占高
                        let chatTitle = engine.conversation.title
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if !chatTitle.isEmpty {
                            Text(chatTitle)
                                .font(.caption)
                                .foregroundStyle(GlassTheme.readableSecondary)
                                .lineLimit(1).truncationMode(.middle)
                                .frame(maxWidth: 220)
                        }
                    }
                    .foregroundStyle(.primary)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { newChat() } label: { Label(L10n.t("chat.new", language), systemImage: "plus.circle") }
                    Button {
                        renameDraft = engine.conversation.title
                        renameTarget = engine.conversation
                    } label: { Label(L10n.t("chat.rename.current", language), systemImage: "pencil") }
                    Button { showHistory = true } label: { Label(L10n.t("chat.history", language), systemImage: "clock.arrow.circlepath") }
                    Button { showSentMessages = true } label: { Label(L10n.t("chat.sent", language), systemImage: "paperplane") }
                    Divider()
                    Button { showModelSettings = true } label: { Label(L10n.t("settings.model", language), systemImage: "cpu") }
                    Button { showChatSettings = true } label: { Label(L10n.t("settings.chat", language), systemImage: "slider.horizontal.3") }
                    Button { showSkills = true } label: { Label(L10n.t("settings.skills", language), systemImage: "sparkles") }
                    Button { showMemories = true } label: { Label(L10n.t("settings.memory", language), systemImage: "brain.head.profile") }
                    if ai.settings.browserSkillEnabled {
                        Button { showBrowser = true } label: { Label(L10n.t("chat.browser", language), systemImage: "globe") }
                    }
                    Divider()
                    Section {
                        Text(L10n.tf("chat.usage.total", language, TokenUsage.exact(engine.conversation.usage.totalTokens)))
                        Text(L10n.tf("chat.usage.input", language, TokenUsage.exact(engine.conversation.usage.inputTokens)))
                        Text(L10n.tf("chat.usage.cacheRead", language, TokenUsage.exact(engine.conversation.usage.cachedInputTokens)))
                        Text(L10n.tf("chat.usage.cacheWrite", language, TokenUsage.exact(engine.conversation.usage.cacheCreationTokens)))
                        Text(L10n.tf("chat.usage.output", language, TokenUsage.exact(engine.conversation.usage.outputTokens)))
                        Text(L10n.tf("chat.usage.requests", language, engine.conversation.usage.requestCount, TokenUsage.exact(engine.conversation.contextTokens)))
                        if engine.lastUsageMissing {
                            Text(L10n.t("chat.usage.missing", language))
                        }
                    } header: {
                        Text(L10n.t("chat.usage.token", language))
                    }
                    Button { showUsage = true } label: { Label(L10n.t("chat.usage.detail", language), systemImage: "chart.bar") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $showHistory, onDismiss: {
            // 关闭动画完成后再切会话整树重建，不与 sheet
            // 转场叠加（重影/空屏根因之一）
            guard let conversation = pendingHistoryPick else { return }
            pendingHistoryPick = nil
            withoutAnimation {
                sessions.switchTo(conversation)
                selectedServerID = conversation.serverID
            }
            ai.markOpen(conversation.id)
        }) {
            AIHistoryView(onPick: { conversation in
                pendingHistoryPick = conversation
            }, onDelete: { conversation in
                // 删的是正在编辑的会话：待发回填随会话一起丢弃；
                // 其它待发附件保留并作为原文件引用计数的一部分。
                if engine.conversation.id == conversation.id,
                   editingMessageID != nil {
                    attachments = []
                    input = ""
                    editingMessageID = nil
                }
                let fallback = ai.openConversations.first { $0.id != conversation.id }
                sessions.closeEngine(conversation.id, fallback: fallback)
                ai.deleteConversation(conversation,
                                      retainedAttachments: attachments)
                selectedServerID = sessions.current.conversation.serverID ?? selectedServerID
            }, onRename: { conversation, title in
                sessions.applyRenamedTitle(conversationID: conversation.id, title: title)
            }, onPin: { conversation, pinned, pinnedAt in
                sessions.applyPinned(conversationID: conversation.id,
                                     pinned: pinned, pinnedAt: pinnedAt)
            })
        }
        .sheet(isPresented: $showSentMessages) {
            AISentMessagesView { input = $0 }
        }
        .sheet(isPresented: $showUsage) {
            AIUsageDetailView(conversation: engine.conversation, modelStats: ai.modelUsageStats)
        }
        .sheet(isPresented: $showSkillPanel) {
            AISkillPanelView(memoryEnabled: engine.conversation.memoryEnabled,
                             thinkingEffort: ai.settings.reasoningEffort,
                             onPickSkill: { skill in
                input = "/skill \(skill.name) "
            }, onPickCommand: { input = $0 },
                             onRunCommand: { text in
                if let command = AISlashCommand.parse(text) {
                    handleSlash(command, raw: text)
                }
            }, onSetThinking: { effort in
                ai.settings.reasoningEffort = effort
                ai.saveSettings()
            })
        }
        .sheet(isPresented: $showBrowser) {
            AIBrowserView()
        }
        .sheet(isPresented: $showServerPicker) {
            AIServerPickerView(selectedServerID: $selectedServerID)
        }
        .sheet(isPresented: $showModelSettings) {
            NavigationStack { AIModelSettingsView() }
        }
        .sheet(isPresented: $showChatSettings) {
            NavigationStack { AIChatSettingsView() }
        }
        .sheet(isPresented: $showSkills) {
            NavigationStack { AISkillsView() }
        }
        .sheet(isPresented: $showMemories) {
            AIMemoryLibraryView()
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItem, matching: .images)
        .photosPicker(isPresented: $showVideoPicker, selection: $videoItem, matching: .videos)
        .sheet(isPresented: $showCamera) {
            AICameraPicker { image in
                if let att = AIAttachmentLoader.imageAttachment(image, name: "camera.jpg") {
                    appendAttachment(att)
                }
            }
            .ignoresSafeArea()
        }
        .alert(L10n.t("chat.voice.title", language), isPresented: Binding(
            get: { voice.alertMessage != nil },
            set: { if !$0 { voice.alertMessage = nil } })) {
            Button(L10n.t("chat.voice.openSettings", language)) {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
                voice.alertMessage = nil
            }
            Button(L10n.t("chat.voice.gotIt", language), role: .cancel) { voice.alertMessage = nil }
        } message: {
            Text(voice.alertMessage ?? "")
        }
        .alert(L10n.t("chat.camera.unavailableTitle", language), isPresented: $cameraUnavailable) {
            Button(L10n.t("chat.ok", language), role: .cancel) {}
        } message: {
            Text(L10n.t("chat.camera.unavailableBody", language))
        }
        .sheet(item: $previewAttachment) { att in
            AIAttachmentPreviewView(attachment: att)
        }
        .alert(L10n.t("chat.attach.file", language), isPresented: Binding(
            get: { attachmentError != nil },
            set: { if !$0 { attachmentError = nil } })) {
            Button(L10n.t("chat.ok", language), role: .cancel) { attachmentError = nil }
        } message: {
            Text(attachmentError ?? "")
        }
        .aiConversationRenameAlert(target: $renameTarget, draft: $renameDraft,
                                   language: language) { conversation, raw in
            guard let title = AIConversationTitleLogic.normalizedCustomTitle(raw)
            else { return }
            // 引擎副本与库里同步改：已入库的直接落盘；还没发过消息的空会话
            // 不入库（原有规则），标题先记在引擎里，首条消息入库时随之保存，
            // 且 titleIsCustom 保证不被自动标题覆盖
            sessions.applyRenamedTitle(conversationID: conversation.id, title: title)
            ai.renameConversation(id: conversation.id, title: title)
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                attachmentProcessingCount += 1
                defer {
                    attachmentProcessingCount -= 1
                    photoItem = nil
                }
                guard let data = try? await item.loadTransferable(type: Data.self)
                else { return }
                // 解码/缩放放后台，不卡主线程
                let att = await Task.detached(priority: .userInitiated) {
                    UIImage(data: data).flatMap {
                        AIAttachmentLoader.imageAttachment($0)
                    }
                }.value
                if let att { appendAttachment(att) }
            }
        }
        .onChange(of: videoItem) { _, item in
            guard let item else { return }
            Task {
                attachmentProcessingCount += 1
                defer {
                    attachmentProcessingCount -= 1
                    videoItem = nil
                }
                guard let data = try? await item.loadTransferable(type: Data.self) else {
                    attachmentError = L10n.cf("chat.attach.videoFailed", "video.mov")
                    return
                }
                if AIAttachmentLimits.exceedsLimit(
                    size: data.count, limit: AIAttachmentLimits.maxVideoBytes) {
                    attachmentError = AIAttachmentContentError.fileTooLarge(
                        "video.mov", data.count,
                        AIAttachmentLimits.maxVideoBytes).localizedDescription
                    return
                }
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("argossh-video-\(UUID().uuidString).mov")
                do {
                    try data.write(to: url)
                    // 真实抽帧 + 音轨转写；失败明确报错，不生成占位附件
                    let att = try await AIAttachmentLoader.videoAttachment(
                        url: url, name: "video.mov", previewPath: url.path)
                    appendAttachment(att)
                    // 原视频已存 AIWorkspace 唯一名，临时副本可删；
                    // 存储失败时保留临时文件作旧 previewPath 兜底。
                    if att.storedRelativePath != nil {
                        try? FileManager.default.removeItem(at: url)
                    }
                } catch {
                    try? FileManager.default.removeItem(at: url)
                    attachmentError = error.localizedDescription
                }
            }
        }
        .sheet(item: Binding(get: { engine.pendingCommand },
                             set: { if $0 == nil { engine.resolveConfirm(false) } })) { pending in
            AIConfirmSheetView(pending: pending) { approved in
                engine.resolveConfirm(approved)
            }
                .interactiveDismissDisabled(true)
                .presentationDetents([.medium, .large])
        }
    }

    /// 快捷提问卡文案随界面语言（原文定义在 AIModels，按图标映射词条；显示与发送一致）
    private func quickPromptText(_ prompt: AIQuickPrompt) -> String {
        switch prompt.icon {
        case "internaldrive": return L10n.t("chat.quick.disk", language)
        case "gauge.with.dots.needle.67percent": return L10n.t("chat.quick.load", language)
        case "shippingbox": return L10n.t("chat.quick.docker", language)
        case "doc.text.magnifyingglass": return L10n.t("chat.quick.nginx", language)
        default: return prompt.text
        }
    }

    private var emptyState: some View {
        VStack(spacing: GlassTheme.cardSpacing) {
            VStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 34))
                    .foregroundStyle(GlassTheme.accent)
                    .frame(width: 60, height: 60)
                    .glassEffect(.regular, in: .circle)
                Text(L10n.t("chat.empty.title", language)).font(.title3.bold())
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text(selectedServer == nil
                     ? L10n.t("chat.empty.noServer", language)
                     : L10n.tf("chat.empty.withServer", language,
                               selectedServer?.displayName ?? ""))
                    .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                    .multilineTextAlignment(.center)
                if selectedServer == nil {
                    Button { showServerPicker = true } label: {
                        Label(L10n.t("chat.selectServer", language), systemImage: "server.rack")
                            .lineLimit(2).minimumScaleFactor(0.85)
                            .multilineTextAlignment(.center)
                    }
                    .buttonStyle(.glass)
                }
            }
            .padding(.top, 8)
            // 快捷提问卡固定双列填满宽度，长语言文案在卡内换行
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())],
                      spacing: GlassTheme.cardSpacing) {
                ForEach(AIQuickPrompt.all) { prompt in
                    Button {
                        resumeFollowBottom()
                        engine.send(text: quickPromptText(prompt), ai: ai, server: selectedServer)
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            Image(systemName: prompt.icon)
                                .foregroundStyle(GlassTheme.accent)
                            Text(quickPromptText(prompt))
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(GlassTheme.cardPadding)
                        .themedGlassCard(cornerRadius: GlassTheme.cardRadius)
                    }
                    .buttonStyle(.plain)
                    .disabled(selectedServer == nil)
                    .opacity(selectedServer == nil ? 0.45 : 1)
                }
            }
            if selectedServer == nil {
                Text(L10n.t("chat.quick.needServer", language))
                    .font(.caption).foregroundStyle(GlassTheme.readableSecondary)
            }
        }
    }


    @ViewBuilder
    private func processSummaryBar(key: UUID, items: [AIMessage]) -> some View {
        let expanded = expandedProcessGroups.contains(key)
        let failed = items.contains { $0.toolSucceeded == false }
        let count = items.reduce(0) { partial, item in
            if item.role == .tool { return partial + 1 }
            if item.id == items.last?.id {
                return partial + (item.hasVisibleReasoning ? 1 : 0)
            }
            return partial + (item.role == .assistant
                              && (item.hasVisibleContent || item.hasVisibleReasoning)
                              ? 1 : 0)
        }
        Button {
            if expanded { expandedProcessGroups.remove(key) }
            else { expandedProcessGroups.insert(key) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: failed ? "exclamationmark.triangle.fill"
                      : "checkmark.circle.fill")
                    .foregroundStyle(failed ? GlassTheme.statusRed : GlassTheme.statusGreen)
                Text(L10n.tf(failed ? "chat.processFailed" : "chat.processDone",
                             language, String(max(count, 1))))
                    .font(.caption)
                    .foregroundStyle(GlassTheme.readableSecondary)
                Spacer()
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.caption2)
                    .foregroundStyle(GlassTheme.readableSecondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Capsule().fill(GlassTheme.accent.opacity(0.10)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func messageRow(_ message: AIMessage,
                            processGroups: [UUID: (key: UUID, items: [AIMessage])]) -> some View {
        if let group = processGroups[message.id],
           !expandedProcessGroups.contains(group.key) {
            if group.key == message.id {
                processSummaryBar(key: group.key, items: group.items)
            }
            if message.id == group.items.last?.id,
               message.role == .assistant, message.hasVisibleContent,
               message.hasVisibleReasoning {
                assistantRow(message, showReasoning: false)
            }
        } else if let group = processGroups[message.id],
                  group.key == message.id {
            VStack(alignment: .leading, spacing: 8) {
                processSummaryBar(key: group.key, items: group.items)
                messageRowContent(message)
            }
        } else {
            messageRowContent(message)
        }
    }

    @ViewBuilder
    private func assistantRow(_ message: AIMessage, showReasoning: Bool) -> some View {
        // 渲染层防御：正文为空（纯空白也算）不画正文卡、不出复制按钮；
        // 只有思考时只留思考卡；全空占位什么都不画（流式等待有下方
        // 「思考中…」指示，不靠空卡占位）。
        VStack(alignment: .leading, spacing: 8) {
            if message.hasVisibleContent || message.hasVisibleReasoning {
                HStack(spacing: 8) {
                    chatAvatar(data: ai.profiles.assistantAvatarData,
                               fallback: "sparkles")
                    Text(ai.assistantDisplayName)
                        .font(.caption)
                        .foregroundStyle(GlassTheme.readableSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            if showReasoning, message.hasVisibleReasoning, let reasoning = message.reasoning {
                AIReasoningView(
                    text: reasoning,
                    isStreaming: engine.isStreaming
                        && engine.conversation.messages.last?.id == message.id)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if message.hasVisibleContent {
                // 聊天卡关双层大模糊阴影：滚动时逐卡合成是拖影来源之一
                GlassCard(shadow: false) {
                    VStack(alignment: .leading, spacing: 8) {
                        AIMarkdownView(text: message.content).equatable()
                        HStack {
                            Spacer()
                            // 整篇复制原文（保留段落/Markdown 原样）；
                            // 流式生成中的最后一条只能复制已生成部分，标签明说
                            AICopyButton(
                                text: message.content,
                                label: L10n.t(engine.isStreaming
                                    && engine.conversation.messages.last?.id == message.id
                                    ? "cards.copyGenerated" : "cards.copyFull", language))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func messageRowContent(_ message: AIMessage) -> some View {
        switch message.role {
        case .user:
            HStack(alignment: .top, spacing: 8) {
                Spacer(minLength: 40)
                VStack(alignment: .trailing, spacing: 6) {
                    Text(ai.userDisplayName)
                        .font(.caption)
                        .foregroundStyle(GlassTheme.readableSecondary)
                        .lineLimit(1)
                    if !message.attachments.isEmpty {
                        AIAttachmentMessageView(
                            attachments: message.attachments,
                            language: language,
                            onPreview: { previewAttachment = $0 })
                    }
                    AISelectableText(text: message.content, font: AIFont.body(),
                                     color: UIColor(GlassTheme.onAccent))
                    .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(GlassTheme.accent.opacity(0.85)))
                }
                .contextMenu {
                    Button {
                        UIPasteboard.general.string = message.content
                    } label: {
                        Label(L10n.t("chat.copy", language),
                              systemImage: "doc.on.doc")
                    }
                    Button {
                        pendingEditMessage = message
                    } label: {
                        Label(L10n.t("common.edit", language),
                              systemImage: "square.and.pencil")
                    }
                    .disabled(engine.isStreaming || engine.isCompacting)
                    Button {
                        pendingRetryMessageID = message.id
                    } label: {
                        Label(L10n.t("chat.retryShort", language),
                              systemImage: "arrow.counterclockwise")
                    }
                    .disabled(engine.isStreaming || engine.isCompacting)
                }
                chatAvatar(data: ai.profiles.userAvatarData,
                           fallback: "person.fill")
            }
        case .assistant:
            assistantRow(message, showReasoning: true)
        case .tool:
            AIToolCardsView(message: message)
        case .system:
            EmptyView()
        }
    }


    @ViewBuilder
    private func chatAvatar(data: Data?, fallback: String) -> some View {
        if let data, let image = AIAvatarImageCache.image(for: data) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 30, height: 30)
                .clipShape(Circle())
        } else {
            Image(systemName: fallback)
                .font(.footnote)
                .foregroundStyle(GlassTheme.accent)
                .frame(width: 30, height: 30)
                .background(Circle().fill(GlassTheme.accent.opacity(0.14)))
        }
    }

    /// 斜杠命令菜单：输入以 / 开头即出，继续输入按命令名过滤；
    /// 点选无参命令直接执行，带参命令填入输入框补参数。
    private var slashCommands: [(name: String, detailKey: String, needsArg: Bool)] {
        [("clear", "extras.cmd.clearDetail", false),
         ("compact", "extras.cmd.compactDetail", false),
         ("memory", "extras.memory.note", true),
         ("thinking", "extras.thinking.detail", true),
         ("new", "chat.new", false),
         ("plan", "extras.cmd.plan", false),
         ("model", "settings.model", false),
         ("server", "extras.cmd.server", false),
         ("skills", "settings.skills", false),
         ("skill", "settings.skills", true),
         ("usage", "extras.cmd.usage", false),
         ("help", "extras.cmd.help", false)]
    }

    private var slashMenu: some View {
        let query = String(input.dropFirst())
            .split(separator: " ").first.map(String.init) ?? ""
        let filtered = slashCommands.filter {
            query.isEmpty || $0.name.hasPrefix(query.lowercased())
        }
        return Group {
            if input.hasPrefix("/"), !input.contains(" "), !filtered.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(filtered, id: \.name) { cmd in
                            Button {
                                if cmd.needsArg {
                                    input = "/\(cmd.name) "
                                } else {
                                    input = ""
                                    if let command = AISlashCommand.parse("/\(cmd.name)") {
                                        handleSlash(command, raw: "/\(cmd.name)")
                                    }
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Text("/\(cmd.name)").font(.headline)
                                        .foregroundStyle(GlassTheme.accent)
                                    Text(L10n.t(cmd.detailKey, language))
                                        .font(.footnote)
                                        .foregroundStyle(GlassTheme.readableSecondary)
                                        .lineLimit(1).truncationMode(.tail)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 12).padding(.vertical, 9)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 240)
                .themedGlassCard(cornerRadius: GlassTheme.cardRadius)
            }
        }
    }

    private var inputBar: some View {
        VStack(spacing: 8) {
            slashMenu
            if attachmentProcessingCount > 0 {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.t("chat.attach.processing", language))
                        .font(.caption)
                        .foregroundStyle(GlassTheme.readableSecondary)
                    Spacer()
                }
            }
            if !attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(attachments) { att in
                            AIAttachmentComposerView(
                                attachment: att, language: language,
                                onPreview: { previewAttachment = att },
                                onRemove: {
                                    attachmentParseTasks
                                        .removeValue(forKey: att.id)?
                                        .cancel()
                                    attachments.removeAll { $0.id == att.id }
                                    deletePendingStoredFiles(
                                        candidates: [att],
                                        retainedPending: attachments)
                                })
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            if voice.isRecording {
                HStack(spacing: 8) {
                    Image(systemName: "waveform")
                        .foregroundStyle(GlassTheme.statusRed)
                        .symbolEffect(.variableColor.iterative, isActive: true)
                    Text(L10n.t("chat.voice.dictating", language))
                        .font(.caption).foregroundStyle(GlassTheme.readableSecondary)
                    Spacer()
                }
            }
            HStack(spacing: 8) {
                TextField(L10n.t("chat.input.placeholder", language), text: $input, axis: .vertical)
                    .lineLimit(1...5)
                    .glassField()
                Button {
                    voice.toggle(currentInput: input) { input = $0 }
                } label: {
                    Image(systemName: voice.isRecording ? "mic.fill" : "mic")
                        .font(.title3)
                        .foregroundStyle(voice.isRecording ? GlassTheme.statusRed : Color.primary)
                        .scaleEffect(voice.isRecording ? 1.15 : 1)
                        .animation(voice.isRecording
                                   ? .easeInOut(duration: 0.6).repeatForever(autoreverses: true)
                                   : .default, value: voice.isRecording)
                }
                .accessibilityLabel(L10n.t(voice.isRecording ? "chat.voice.stop" : "chat.voice.start", language))
                if engine.isStreaming {
                    Button { engine.stop() } label: {
                        Image(systemName: "stop.circle.fill").font(.title2)
                    }
                    .accessibilityLabel(L10n.t("chat.stop", language))
                } else {
                    Button { submit() } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.title2)
                    }
                    .disabled(attachmentProcessingCount > 0
                              || (input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty))
                    .accessibilityLabel(L10n.t("chat.send", language))
                }
            }
            inputCapsuleRow
        }
        .padding(.horizontal, GlassTheme.pagePadding)
        .padding(.vertical, 10)
    }

    /// 输入栏下方胶囊行：始终保持一排。胶囊内文字与图标不截断、
    /// 不换行；一行放不下（长语言/长服务器名）时整行
    /// 等比缩小（字体、图标、内边距同比例）塞进可用宽度，
    /// 放得下时不放大、左对齐紧凑相邻。
    private var capsuleRowScale: CGFloat {
        guard capsuleRowNaturalSize.width > 0,
              capsuleRowAvailableWidth > 0 else { return 1 }
        return min(1, capsuleRowAvailableWidth / capsuleRowNaturalSize.width)
    }

    private var inputCapsuleRow: some View {
        GeometryReader { geo in
            let scale = capsuleRowNaturalSize.width > 0
                ? min(1, geo.size.width / capsuleRowNaturalSize.width) : 1
            HStack(spacing: 6) {
                attachMenuButton
                skillSlashButton
                planModeButton
                serverCapsuleButton
                tokenCapsuleButton
            }
            .font(.subheadline)
            .fixedSize(horizontal: true, vertical: false)
            .background(
                GeometryReader { inner in
                    Color.clear.preference(
                        key: CapsuleRowSizePreferenceKey.self,
                        value: inner.size)
                }
            )
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: geo.size.width,
                   height: capsuleRowNaturalSize.height > 0
                       ? capsuleRowNaturalSize.height * scale : 38,
                   alignment: .topLeading)
            .preference(key: CapsuleRowWidthPreferenceKey.self,
                        value: geo.size.width)
        }
        .frame(height: capsuleRowNaturalSize.height > 0
               ? capsuleRowNaturalSize.height * capsuleRowScale : 38)
        .onPreferenceChange(CapsuleRowSizePreferenceKey.self) { size in
            if size != capsuleRowNaturalSize {
                capsuleRowNaturalSize = size
            }
        }
        .onPreferenceChange(CapsuleRowWidthPreferenceKey.self) { width in
            if width != capsuleRowAvailableWidth {
                capsuleRowAvailableWidth = width
            }
        }
    }

    /// 待发附件被移除/拒绝/丢弃时清理其原文件：确认无现存会话、
    /// 当前会话消息与剩余待发仍引用同一路径才删（编辑回填共用
    /// 路径时原消息还在，不误删）。
    private func deletePendingStoredFiles(
        candidates: [AIAttachment], retainedPending: [AIAttachment]) {
        AIAttachmentFileStore.deleteUnreferencedStoredFiles(
            candidates: AIAttachmentFileStore.storedPaths(in: candidates),
            retainedConversations: ai.conversations + [engine.conversation],
            retainedAttachments: retainedPending)
    }

    private func discardPendingAttachments() {
        let candidates = attachments
        for att in candidates {
            attachmentParseTasks.removeValue(forKey: att.id)?
                .cancel()
        }
        attachments = []
        deletePendingStoredFiles(candidates: candidates,
                                 retainedPending: [])
    }

    /// 附件追加统一入口：数量/视觉图总量超限明确提示，不静默丢弃；
    /// 被拒附件刚复制的原文件立即清理，不留残留。
    @discardableResult
    private func appendAttachment(_ att: AIAttachment) -> Bool {
        guard AIAttachmentLimits.canAppend(existing: attachments, new: att) else {
            deletePendingStoredFiles(candidates: [att],
                                     retainedPending: attachments)
            attachmentError = L10n.cf("chat.attach.tooMany",
                                      AIAttachmentLimits.maxAttachmentsPerMessage)
            return false
        }
        attachments.append(att)
        return true
    }

    /// 选文件即占位上屏：附件卡立即显示解析中（note），
    /// 解析后台进行不阻塞发送首屏；解析完成原地更新待发
    /// 附件，失败在卡上明说原因。已发送的占位由引擎等
    /// 解析写回消息（任务已转移，这里观察者不重复处理）；
    /// 待发区移除/丢弃的占位，解析出的原文件无引用清理。
    private func startFileAttachmentParse(_ url: URL) {
        let placeholder = AIAttachmentParseLogic.placeholder(
            name: url.lastPathComponent,
            byteCount: AIAttachmentLoader.fileSize(at: url))
        guard appendAttachment(placeholder) else { return }
        let task = Task {
            try await AIAttachmentLoader.fileAttachmentAsync(url: url)
        }
        attachmentParseTasks[placeholder.id] = task
        Task { @MainActor in
            do {
                let parsed = try await task.value
                finishComposerParse(id: placeholder.id, parsed: parsed)
            } catch {
                finishComposerParse(id: placeholder.id, error: error)
            }
        }
    }

    private func finishComposerParse(id: UUID,
                                     parsed: AIAttachment) {
        // 任务已转移给引擎（已发送）时这里不处理，引擎写回消息
        guard attachmentParseTasks.removeValue(forKey: id) != nil
        else { return }
        guard let index = attachments.firstIndex(where: { $0.id == id })
        else {
            // 占位已被移除/丢弃：解析出的原文件无引用，清理
            deletePendingStoredFiles(candidates: [parsed],
                                     retainedPending: attachments)
            return
        }
        let others = attachments.filter { $0.id != id }
            .reduce(0) { $0 + $1.visualBase64Chars }
        attachments[index] = AIAttachmentParseLogic.completed(
            parsed, placeholderID: id,
            otherVisualBase64Chars: others)
    }

    private func finishComposerParse(id: UUID, error: Error) {
        guard attachmentParseTasks.removeValue(forKey: id) != nil
        else { return }
        guard let index = attachments.firstIndex(where: { $0.id == id })
        else { return }
        // 失败原因写回附件卡 note 明说，不弹窗打断、不假装已解析
        attachments[index] = AIAttachmentParseLogic.failed(
            placeholder: attachments[index],
            reason: error.localizedDescription)
    }

    private var attachMenuButton: some View {
        Menu {
            Button {
                filePicker.present { urls in
                    for url in urls {
                        startFileAttachmentParse(url)
                    }
                }
            } label: {
                Label(L10n.t("chat.attach.file", language), systemImage: "doc")
            }
            Button { showPhotoPicker = true } label: {
                Label(L10n.t("chat.attach.photo", language), systemImage: "photo")
            }
            Button { showVideoPicker = true } label: {
                Label(L10n.t("chat.attach.video", language), systemImage: "film")
            }
            Button {
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    showCamera = true
                } else {
                    cameraUnavailable = true
                }
            } label: {
                Label(L10n.t("chat.attach.camera", language), systemImage: "camera")
            }
            Divider()
            Button { showSentMessages = true } label: {
                Label(L10n.t("chat.sent", language), systemImage: "paperplane")
            }
        } label: {
            Image(systemName: "plus")
        }
        .buttonStyle(.glass)
        .accessibilityLabel(L10n.t("chat.attach.add", language))
    }

    private var skillSlashButton: some View {
        Button { showSkillPanel = true } label: {
            Text("/").font(.headline)
        }
        .buttonStyle(.glass)
        .accessibilityLabel(L10n.t("chat.skillsSlashA11y", language))
    }

    private var planModeButton: some View {
        Button {
            engine.planMode.toggle()
        } label: {
            Label(L10n.t("chat.plan", language), systemImage: "list.bullet.clipboard")
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(engine.planMode ? GlassTheme.onAccent : Color.primary)
        }
        .buttonStyle(.glass)
        .background(engine.planMode
                    ? RoundedRectangle(cornerRadius: 999).fill(GlassTheme.accent)
                    : RoundedRectangle(cornerRadius: 999).fill(Color.clear))
    }

    private var serverCapsuleButton: some View {
        Button { showServerPicker = true } label: {
            Label(selectedServer?.displayName ?? L10n.t("chat.selectServer", language),
                  systemImage: "server.rack")
                // 不截断不换行：整行等比缩小时随行一起缩小保完整
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.glass)
        .disabled(engine.isStreaming)
    }

    private var tokenCapsuleButton: some View {
        Button { showUsage = true } label: {
            Label(TokenUsage.format(engine.conversation.usage.totalTokens),
                  systemImage: "chart.bar")
                .font(.caption).monospacedDigit()
                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.glass)
        .accessibilityLabel(L10n.t("chat.usage.a11y", language))
    }

    private func newChat() {
        // 空会话不入库、不进 Open Chats；发第一条消息时才存。
        // 目标服务器继承当前选择（空状态页有明示，可在下方切换）。
        discardPendingAttachments()
        withoutAnimation { _ = sessions.newChat() }
        input = ""
        editingMessageID = nil
    }

    /// 回到 AI 首页：新建空聊天空状态，并清输入/附件、取消选服务器
    /// （与「新聊天」不同：新聊天继承目标服务器，回首页不继承）。
    /// 旧对话保留在历史与 Open Chats 里不删，后台流式不停（只切当前会话，
    /// 旧引擎留在会话管理器里继续生成）。已是空首页则无操作、不新建。
    private func goHome() {
        if AISwipeHomeLogic.isAlreadyHome(
            messageCount: engine.conversation.messages.count,
            inputIsEmpty: input.isEmpty,
            attachmentCount: attachments.count,
            hasSelectedServer: selectedServerID != nil,
            planMode: engine.planMode) {
            return
        }
        if engine.conversation.messages.isEmpty {
            // 当前就是空聊天（只是有输入/附件/选了服务器）：原地清干净，
            // 不再新建一个空会话
            input = ""
            discardPendingAttachments()
            editingMessageID = nil
            selectedServerID = nil
            engine.planMode = false
            resetScrollState()
            return
        }
        // 确保旧对话在 Open Chats 里能切回来（发过消息的本就已标记；
        // 只有本地命令消息的补标记一次，已入库才标，免得留悬空 id）
        if ai.conversations.contains(where: { $0.id == engine.conversation.id }) {
            ai.markOpen(engine.conversation.id)
        }
        discardPendingAttachments()
        withoutAnimation { _ = sessions.newChat() }
        input = ""
        editingMessageID = nil
        selectedServerID = nil
        resumeFollowBottom()
        isNearBottom = true
    }

    private func submit() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty else { return }
        // 无模型/生成中拒绝发送时不清空输入与附件、
        // 不转移解析任务：占位附件继续解析原地更新，
        // 不永久解析中无人接收（互审 P1）
        if engine.isStreaming || engine.isCompacting {
            engine.errorMessage = L10n.c("chat.generatingSwitchNote")
            return
        }
        if ai.activeProvider?.selectedModel.isEmpty != false,
           attachments.isEmpty,
           AISlashCommand.parse(text) == nil {
            engine.errorMessage = L10n.c("chat.noModel")
            return
        }
        if ai.activeProvider?.selectedModel.isEmpty != false,
           !attachments.isEmpty {
            engine.errorMessage = L10n.c("chat.noModel")
            return
        }
        // 发出新消息即恢复跟随并清闩锁，回复流式期间保持贴底
        resumeFollowBottom()
        input = ""
        if attachments.isEmpty, let command = AISlashCommand.parse(text) {
            editingMessageID = nil
            handleSlash(command, raw: text)
            return
        }
        let sending = attachments
        attachments = []
        // 仍在解析的占位附件任务转移给引擎：消息先上屏，
        // 引擎等解析完成写回附件后才组装发送请求
        var parseTasks: [UUID: Task<AIAttachment, Error>] = [:]
        for id in AIAttachmentParseLogic.pendingIDs(in: sending) {
            if let task = attachmentParseTasks.removeValue(forKey: id) {
                parseTasks[id] = task
            }
        }
        let replacing = editingMessageID.flatMap { id in
            engine.conversation.messages.contains { $0.id == id } ? id : nil
        }
        editingMessageID = nil
        engine.send(text: text.isEmpty ? L10n.t("chat.pleaseViewAttachment", language) : text,
                    attachments: sending, ai: ai, server: selectedServer,
                    replacingFrom: replacing,
                    attachmentParseTasks: parseTasks)
    }

    private func handleSlash(_ command: AISlashCommand, raw: String) {
        switch command {
        case .help:
            appendLocal(AISlashCommand.helpText)
        case .newChat:
            newChat()
        case .clear:
            engine.stop()
            let removedPaths = AIAttachmentFileStore.storedPaths(
                in: engine.conversation.messages.flatMap(\.attachments))
            engine.conversation.messages = []
            engine.conversation.usage = TokenUsage()
            engine.conversation.contextTokens = 0
            // /clear 等同新聊天：恢复正常聊天模式，不再拉 MCP
            engine.conversation.mcpToolModeEnabled = false
            engine.lastUsageMissing = false
            ai.upsertConversation(engine.conversation)
            appendLocal(L10n.t("chat.clear.done", language))
            AIAttachmentFileStore.deleteUnreferencedStoredFiles(
                candidates: removedPaths,
                retainedConversations: ai.conversations
                    + [engine.conversation],
                retainedAttachments: attachments)
            resetScrollState()
        case .compact:
            engine.compact(ai: ai, retainedAttachments: attachments)
        case .memory(let value):
            engine.conversation.memoryEnabled = value ?? !engine.conversation.memoryEnabled
            ai.upsertConversation(engine.conversation)
            appendLocal(AIMemoryLogic.description(enabled: engine.conversation.memoryEnabled))
        case .thinking(let effort):
            if let effort {
                ai.settings.reasoningEffort = effort
            } else {
                ai.settings.reasoningEffort = ai.settings.reasoningEffort == .off ? .high : .off
            }
            ai.saveSettings()
            appendLocal(ai.settings.reasoningEffort == .off
                ? L10n.t("chat.thinking.off", language)
                : L10n.tf("chat.thinking.on", language, ai.settings.reasoningEffort.title))
        case .plan(let value):
            engine.planMode = value ?? !engine.planMode
            appendLocal(L10n.t(engine.planMode ? "chat.plan.on" : "chat.plan.off", language))
        case .usage:
            let u = engine.conversation.usage
            var line = L10n.tf("chat.usage.line", language, TokenUsage.exact(u.totalTokens), TokenUsage.exact(u.inputTokens), TokenUsage.exact(u.cachedInputTokens), TokenUsage.exact(u.cacheCreationTokens), TokenUsage.exact(u.outputTokens), u.requestCount, TokenUsage.exact(engine.conversation.contextTokens))
            if engine.lastUsageMissing || u.requestCount == 0 {
                line += "\n" + L10n.t("chat.usage.missingNote", language)
            }
            let stats = ModelUsageStat.sortedForDisplay(ai.modelUsageStats)
            if !stats.isEmpty {
                let total = ai.totalModelUsage
                line += "\n" + L10n.tf("chat.usage.allLine", language,
                                       TokenUsage.exact(total.totalTokens),
                                       TokenUsage.exact(total.inputTokens),
                                       TokenUsage.exact(total.outputTokens),
                                       total.requestCount)
                for stat in stats {
                    line += "\n" + L10n.tf("chat.usage.modelLine", language,
                                           stat.providerName, stat.model,
                                           TokenUsage.exact(stat.usage.totalTokens),
                                           TokenUsage.exact(stat.usage.inputTokens),
                                           TokenUsage.exact(stat.usage.outputTokens),
                                           stat.usage.requestCount)
                }
            }
            appendLocal(line)
        case .model:
            showModelSettings = true
        case .server:
            showServerPicker = true
        case .skills:
            showSkills = true
        case .skill(let name, let rest):
            guard let skill = ai.skills.first(where: { $0.name.lowercased() == name.lowercased() }) else {
                appendLocal(L10n.tf("chat.skill.notFound", language, name))
                return
            }
            guard skill.isEnabled else {
                appendLocal(L10n.tf("chat.skill.disabled", language, skill.name))
                return
            }
            let question = rest.isEmpty ? L10n.tf("chat.skill.pleaseUse", language, skill.name) : rest
            engine.send(text: question, ai: ai, server: selectedServer,
                        extraSystem: "本次必须使用技能「\(skill.name)」：\(skill.instructions)",
                        invokesMCPSkill: AIMCPLogic.skillRequiresMCP(skill))
        case .unknown(let cmd):
            appendLocal(L10n.tf("chat.slash.unknown", language, cmd, AISlashCommand.helpText))
        case .invalid(let message):
            appendLocal(message)
        }
    }

    /// 本地命令提示：只展示、不进模型历史（isLocalOnly）。
    private func appendLocal(_ text: String) {
        engine.conversation.messages.append(
            AIMessage(role: .assistant, content: text, isLocalOnly: true))
        ai.upsertConversation(engine.conversation)
    }
}

// MARK: - 历史 / 目标服务器

struct AIHistoryView: View {
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    @EnvironmentObject private var ai: AIStore
    @EnvironmentObject private var serverStore: ServerStore
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var renameTarget: AIConversation?
    @State private var renameDraft = ""
    /// 折叠分类 ID 以逗号分隔保存（UUID 与 standalone 均不含逗号）。
    /// 直接用 AppStorage 驱动界面，避免本地 State 与持久化状态不一致。
    @AppStorage("aiHistoryCollapsedGroups.v3") private var collapsedGroupIDsRaw = ""
    var onPick: (AIConversation) -> Void
    var onDelete: (AIConversation) -> Void = { _ in }
    /// 重命名落库后同步内存引擎副本，参数为归一化后的标题
    var onRename: (AIConversation, String) -> Void = { _, _ in }
    /// 置顶落库后同步内存引擎副本
    var onPin: (AIConversation, Bool, Date?) -> Void = { _, _, _ in }

    private var collapsedGroupIDs: Set<String> {
        Set(collapsedGroupIDsRaw.split(separator: ",").map(String.init))
    }

    private func isCollapsed(_ group: AIHistoryGrouping.Group) -> Bool {
        // 搜索时自动展开，避免匹配结果被折叠藏住
        search.trimmingCharacters(in: .whitespaces).isEmpty
            && collapsedGroupIDs.contains(group.id)
    }

    private func setCollapsed(_ group: AIHistoryGrouping.Group, _ collapsed: Bool) {
        var next = collapsedGroupIDs
        if collapsed {
            next.insert(group.id)
        } else {
            next.remove(group.id)
        }
        collapsedGroupIDsRaw = next.sorted().joined(separator: ",")
    }

    private func togglePin(_ conversation: AIConversation) {
        let pinned = !conversation.isPinned
        guard ai.setConversationPinned(id: conversation.id, pinned: pinned) else { return }
        let pinnedAt = ai.conversations.first { $0.id == conversation.id }?.pinnedAt
        onPin(conversation, pinned, pinnedAt)
    }

    /// 现存服务器 id → 显示名（分组时现名优先于发送时的名字快照）
    private var currentServerNames: [UUID: String] {
        Dictionary(uniqueKeysWithValues: serverStore.servers.map { ($0.id, $0.displayName) })
    }

    /// 按目标服务器分组（搜索同时匹配服务器名/快照名/单独聊天）
    private var groups: [AIHistoryGrouping.Group] {
        AIHistoryGrouping.groups(conversations: ai.conversations,
                                 currentServerNames: currentServerNames,
                                 search: search)
    }

    var body: some View {
        NavigationStack {
            // 普通 VStack（不用 Lazy/DisclosureGroup）：懒加载容器里
            // 展开高度变化会让点击区域与画面错位，点上组误触下组。
            ScrollView {
                // 分组只算一次：此前 body 内多次读计算属性，
                // 每次都全量重分组+搜索匹配，sheet 转场首帧
                // 就重复跑数遍，长历史打开空屏/发黑。
                let historyGroups = groups
                VStack(spacing: GlassTheme.cardSpacing) {
                    if historyGroups.isEmpty {
                        GlassCard {
                            Text(L10n.t(ai.conversations.isEmpty ? "chat.history.empty" : "chat.history.noMatch", language))
                                .foregroundStyle(GlassTheme.readableSecondary)
                        }
                    }
                    ForEach(historyGroups) { group in
                        categoryCard(group)
                    }
                }
                .padding(.horizontal, GlassTheme.pagePadding)
                .padding(.vertical, GlassTheme.cardSpacing)
                // 折叠/展开只改布局，不做动画：多层玻璃在高度变化时
                // 若各自补间移动，会出现卡片重影与文字叠加。
                .transaction { transaction in
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
            .glassPage()
            .navigationTitle(L10n.t("chat.history", language))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: Text(L10n.t("chat.history.search", language)))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("chat.done", language)) { dismiss() }
                }
            }
            .aiConversationRenameAlert(target: $renameTarget, draft: $renameDraft,
                                       language: language) { conversation, raw in
                guard let title = AIConversationTitleLogic.normalizedCustomTitle(raw),
                      ai.renameConversation(id: conversation.id, title: title)
                else { return }
                onRename(conversation, title)
            }
        }
    }

    private func beginRename(_ conversation: AIConversation) {
        renameDraft = conversation.title
        renameTarget = conversation
    }

    /// 一个分类只用一张玻璃卡：标题长条在卡顶，聊天记录在同一卡内
    /// 以分隔线区分。行不再各自带玻璃层与阴影，避免展开/折叠时
    /// 多张玻璃卡高度变化、移动不同步而重影错位。
    private func categoryCard(_ group: AIHistoryGrouping.Group) -> some View {
        VStack(spacing: 0) {
            categoryHeader(group)
            if !isCollapsed(group) {
                Divider()
                    .padding(.horizontal, GlassTheme.cardPadding)
                ForEach(Array(group.conversations.enumerated()),
                        id: \.element.id) { index, conversation in
                    row(conversation, tag: group.tag)
                    if index < group.conversations.count - 1 {
                        Divider()
                            .padding(.horizontal, GlassTheme.cardPadding)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .themedGlassCard(cornerRadius: GlassTheme.cardRadius)
    }

    private func categoryHeader(_ group: AIHistoryGrouping.Group) -> some View {
        Button {
            guard search.trimmingCharacters(in: .whitespaces).isEmpty
            else { return }
            setCollapsed(group, !isCollapsed(group))
        } label: {
        HStack(spacing: 6) {
            Image(systemName: group.tag.isStandalone ? "bubble.left" : "server.rack")
                .font(.subheadline)
                .foregroundStyle(group.tag.isDeleted
                                 ? GlassTheme.readableSecondary : GlassTheme.accent)
            Text(group.title).font(.headline).lineLimit(1).truncationMode(.middle)
            Text("· \(group.conversations.count)")
                .font(.subheadline).foregroundStyle(GlassTheme.readableSecondary)
                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
            if group.conversations.contains(where: \.isPinned) {
                Image(systemName: "pin.fill")
                    .font(.caption)
                    .foregroundStyle(GlassTheme.accent)
            }
            Spacer()
            // 搜索时分类强制展开、点按不改状态，不显示折叠文案免误会失效
            if search.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(L10n.t(isCollapsed(group)
                            ? "chat.history.expand" : "chat.history.collapse",
                            language))
                    .font(.subheadline)
                    .foregroundStyle(GlassTheme.accent)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            Image(systemName: "chevron.down")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(GlassTheme.accent)
                .frame(width: 28, height: 44)
                .rotationEffect(.degrees(isCollapsed(group) ? -90 : 0))
        }
        .padding(.horizontal, GlassTheme.cardPadding)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(group.title)
        .accessibilityValue(L10n.t(isCollapsed(group)
                                   ? "chat.history.expand" : "chat.history.collapse",
                                   language))
    }

    private func row(_ conversation: AIConversation,
                     tag: AIHistoryGrouping.ServerTag) -> some View {
        // 行在分类整卡内，不再单独套玻璃卡；整行仍可点开聊天。
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(conversation.title).font(.headline).lineLimit(1)
                if !conversation.summary.isEmpty {
                    Text(conversation.summary)
                        .font(.footnote).foregroundStyle(GlassTheme.readableSecondary).lineLimit(2)
                }
                AIServerLabelChip(tag: tag)
                Text(L10n.tf("chat.history.meta", language, conversation.updatedAt.formatted(date: .abbreviated, time: .shortened), conversation.messages.count, TokenUsage.format(conversation.usage.totalTokens)))
                    .font(.caption).foregroundStyle(GlassTheme.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button { togglePin(conversation) } label: {
                Image(systemName: conversation.isPinned ? "pin.fill" : "pin")
                    .foregroundStyle(conversation.isPinned
                                     ? GlassTheme.accent
                                     : GlassTheme.readableSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.t(conversation.isPinned
                                       ? "chat.unpin" : "chat.pin", language))
            Button(role: .destructive) {
                onDelete(conversation)
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(GlassTheme.statusRed)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.t("common.delete", language))
        }
        .padding(.horizontal, GlassTheme.cardPadding)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {
            onPick(conversation)
            dismiss()
        }
        // 长按菜单置顶/重命名/删除（删除按钮仍在行内）
        .contextMenu {
            Button { togglePin(conversation) } label: {
                Label(L10n.t(conversation.isPinned ? "chat.unpin" : "chat.pin",
                             language),
                      systemImage: conversation.isPinned ? "pin.slash" : "pin")
            }
            Button { beginRename(conversation) } label: {
                Label(L10n.t("chat.rename", language), systemImage: "pencil")
            }
            Button(role: .destructive) {
                onDelete(conversation)
            } label: {
                Label(L10n.t("common.delete", language), systemImage: "trash")
            }
        }
        .accessibilityAction(named: Text(L10n.t(conversation.isPinned
                                                ? "chat.unpin" : "chat.pin",
                                                language))) {
            togglePin(conversation)
        }
        .accessibilityAction(named: Text(L10n.t("chat.rename", language))) {
            beginRename(conversation)
        }
    }
}

struct AIServerPickerView: View {
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    @EnvironmentObject private var serverStore: ServerStore
    @Environment(\.dismiss) private var dismiss
    @Binding var selectedServerID: UUID?
    @State private var search = ""

    private var filteredServers: [ServerProfile] {
        search.isEmpty ? serverStore.servers
            : serverStore.servers.filter {
                $0.displayName.localizedCaseInsensitiveContains(search)
                    || $0.host.localizedCaseInsensitiveContains(search)
            }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: GlassTheme.cardSpacing) {
                    GlassCard {
                        Label(L10n.t(selectedServerID == nil
                              ? "chat.picker.none" : "chat.picker.selected", language),
                              systemImage: "bubble.left.and.bubble.right")
                            .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                    }
                    Text(L10n.t("tab.servers", language)).font(.headline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(filteredServers) { server in
                        GlassCard {
                            HStack(spacing: 10) {
                                Image(systemName: "server.rack")
                                    .foregroundStyle(GlassTheme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(server.displayName).font(.headline)
                                        .lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text(verbatim: "\(server.username)@\(server.host):\(server.port)")
                                        .font(.caption).foregroundStyle(GlassTheme.readableSecondary)
                                        .lineLimit(1).truncationMode(.middle)
                                        .minimumScaleFactor(0.85)
                                }
                                Spacer()
                                Image(systemName: selectedServerID == server.id
                                      ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedServerID == server.id
                                                     ? GlassTheme.accent : GlassTheme.readableSecondary)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                selectedServerID = selectedServerID == server.id ? nil : server.id
                            }
                        }
                    }
                }
                .padding(.horizontal, GlassTheme.pagePadding)
                .padding(.vertical, GlassTheme.cardSpacing)
            }
            .glassPage()
            .navigationTitle(L10n.t("chat.targetServerTitle", language))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: Text(L10n.t("chat.picker.search", language)))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("chat.clear", language)) { selectedServerID = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("chat.done", language)) { dismiss() }
                }
            }
        }
    }
}


// MARK: - 命令确认弹窗（完整命令原文；破坏性命令标红 + 二次确认）

struct AIConfirmSheetView: View {
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    /// 命令区最大高（区内可滚）。
    private let commandMaxHeight: CGFloat = 320
    var pending: AIChatEngine.PendingCommand
    var onResolve: (Bool) -> Void
    /// 破坏性命令第一下「执行」只进入待确认态，第二下红色按钮才真执行，防误触。
    @State private var armed = false

    private var isDestructive: Bool { !pending.destructiveWarnings.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(pending.heading ?? L10n.tf(isDestructive
                                ? "chat.confirm.destructiveTitle" : "chat.confirm.title",
                                language, pending.serverName),
                  systemImage: isDestructive ? "exclamationmark.triangle.fill"
                                : (pending.isMCP ? "puzzlepiece.extension" : "terminal"))
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(isDestructive ? GlassTheme.statusRed : Color.primary)
            Text(pending.detail ?? L10n.tf("chat.confirm.detail", language, pending.toolName))
                .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
            if isDestructive {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(pending.destructiveWarnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.octagon.fill")
                            .font(.footnote.bold())
                            .foregroundStyle(GlassTheme.statusRed)
                    }
                    Text(L10n.t("chat.confirm.destructiveNote", language))
                        .font(.footnote)
                        .foregroundStyle(GlassTheme.statusRed)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(GlassTheme.statusRed.opacity(0.12)))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(GlassTheme.statusRed.opacity(0.55), lineWidth: 1))
            }
            ScrollView {
                AISelectableText(text: pending.command, font: AIFont.monoCallout(),
                                 color: UIColor.white.withAlphaComponent(0.92))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .frame(maxHeight: commandMaxHeight)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(red: 0.07, green: 0.07, blue: 0.12)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(isDestructive ? GlassTheme.statusRed.opacity(0.7) : Color.clear, lineWidth: 1.5))
            HStack(spacing: 8) {
                AICopyButton(text: pending.command, label: L10n.t(pending.isMCP ? "chat.confirm.copyParams" : "chat.confirm.copyCommand", language))
                Spacer()
            }
            AdaptiveButtonPair(spacing: 10) {
                Button(role: .cancel) {
                    onResolve(false)
                } label: {
                    Text(L10n.t("chat.confirm.reject", language))
                        .lineLimit(2).minimumScaleFactor(0.85)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.glass)
            } second: {
                if isDestructive && !armed {
                    Button {
                        armed = true
                    } label: {
                        Text(L10n.t("chat.confirm.understood", language))
                            .lineLimit(2).minimumScaleFactor(0.85)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    // 实色底保证白字对比：橙 5.02:1、红 6.47:1、深蓝 6.87:1
                    .buttonStyle(SolidCapsuleButtonStyle(fill: GlassTheme.solidOrange,
                                                         foreground: .white))
                } else {
                    Button(role: isDestructive ? .destructive : nil) {
                        onResolve(true)
                    } label: {
                        Text(L10n.t(isDestructive
                             ? (pending.isMCP ? "chat.confirm.againMCP" : "chat.confirm.againCommand")
                             : (pending.isMCP ? "chat.confirm.call" : "chat.confirm.execute"), language))
                            .lineLimit(2).minimumScaleFactor(0.85)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(SolidCapsuleButtonStyle(
                        fill: isDestructive ? GlassTheme.solidRed : GlassTheme.deployBlue,
                        foreground: .white))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(GlassTheme.pagePadding)
        .glassPage()
    }
}
