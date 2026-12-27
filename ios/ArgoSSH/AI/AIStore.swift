import Foundation

/// AI 数据存储：服务商/设置/会话/技能存 UserDefaults JSON，API Key 只进 Keychain。
@MainActor
final class AIStore: ObservableObject {
    @Published var providers: [AIProviderConfig] = []
    @Published var activeProviderID: UUID?
    @Published var settings = AIChatSettings()
    @Published var conversations: [AIConversation] = []
    @Published var skills: [AISkill] = []
    @Published var sentMessages: [AISentMessage] = []
    @Published var openChatIDs: [UUID] = []   // Open Chats：后台打开的会话
    @Published var memories: [AIMemoryEntry] = []   // 长期记忆库（/memory）
    @Published var mcpServers: [AIMCPServerConfig] = []   // MCP 服务器（令牌只进 Keychain）

    private let defaults = UserDefaults.standard

    init() { load() }

    var activeProvider: AIProviderConfig? {
        providers.first { $0.id == activeProviderID } ?? providers.first
    }
    var enabledSkills: [AISkill] { skills.filter(\.isEnabled) }

    func apiKey(for provider: AIProviderConfig) -> String {
        KeychainStore.aiCredential(account: "apikey.\(provider.id.uuidString)") ?? ""
    }
    func setAPIKey(_ key: String, for provider: AIProviderConfig) {
        KeychainStore.saveAICredential(key, account: "apikey.\(provider.id.uuidString)")
    }
    var socks5Password: String {
        get { KeychainStore.aiCredential(account: "socks5.password") ?? "" }
        set { KeychainStore.saveAICredential(newValue, account: "socks5.password") }
    }

    /// activate=true（新增服务商时）保存后自动设为使用中，不用再去列表里点一次。
    func upsertProvider(_ provider: AIProviderConfig, activate: Bool = false) {
        var cleaned = provider
        cleaned.models = AIModelList.dedup(provider.models)
        if let i = providers.firstIndex(where: { $0.id == cleaned.id }) {
            providers[i] = cleaned
        } else {
            providers.append(cleaned)
        }
        if activate || activeProviderID == nil { activeProviderID = cleaned.id }
        save()
    }

    func deleteProvider(_ provider: AIProviderConfig) {
        providers.removeAll { $0.id == provider.id }
        KeychainStore.deleteAICredential(account: "apikey.\(provider.id.uuidString)")
        if activeProviderID == provider.id { activeProviderID = providers.first?.id }
        save()
    }

    func selectModel(providerID: UUID, model: String) {
        guard let i = providers.firstIndex(where: { $0.id == providerID }) else { return }
        providers[i].selectedModel = model
        if !providers[i].models.contains(model) { providers[i].models.append(model) }
        activeProviderID = providerID
        save()
    }

    func upsertConversation(_ conversation: AIConversation) {
        // 落盘前清空助手占位（工具轮次正文为空的残留气泡不进历史）
        var sanitized = conversation
        sanitized.removeEmptyAssistantPlaceholders()
        // 空会话 / 只有本地命令提示的会话不入库（新聊天没发消息不进历史，
        // /clear 后也从历史移除；引擎内存里仍保留，下一条消息会重新入库）
        if sanitized.messages.allSatisfy(\.isLocalOnly) {
            if conversations.contains(where: { $0.id == conversation.id }) {
                conversations.removeAll { $0.id == conversation.id }
                openChatIDs.removeAll { $0 == conversation.id }
                save()
            }
            return
        }
        var c = sanitized
        c.updatedAt = Date()
        if c.title == "新聊天", let first = c.messages.first(where: { $0.role == .user }) {
            c.title = String(first.content.prefix(24))
        }
        if let i = conversations.firstIndex(where: { $0.id == c.id }) {
            conversations[i] = c
        } else {
            conversations.insert(c, at: 0)
        }
        conversations.sort { $0.updatedAt > $1.updatedAt }
        save()
    }

    func deleteConversation(_ conversation: AIConversation) {
        conversations.removeAll { $0.id == conversation.id }
        openChatIDs.removeAll { $0 == conversation.id }
        save()
    }

    // MARK: - 已发送消息 / Open Chats

    func recordSent(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, sentMessages.first?.text != t else { return }
        sentMessages.insert(AISentMessage(text: t), at: 0)
        if sentMessages.count > 200 { sentMessages = Array(sentMessages.prefix(200)) }
        save()
    }

    func deleteSent(_ message: AISentMessage) {
        sentMessages.removeAll { $0.id == message.id }
        save()
    }

    func markOpen(_ conversationID: UUID) {
        if !openChatIDs.contains(conversationID) {
            openChatIDs.append(conversationID)
            save()
        }
    }

    func closeChat(_ conversationID: UUID) {
        openChatIDs.removeAll { $0 == conversationID }
        save()
    }

    var openConversations: [AIConversation] {
        openChatIDs.compactMap { id in conversations.first { $0.id == id } }
    }

    /// 保存技能：重名/空字段拒绝落库，返回错误文案（nil=已保存）。
    @discardableResult
    func upsertSkill(_ skill: AISkill) -> String? {
        if let error = AISkill.validationError(
            name: skill.name, description: skill.description,
            instructions: skill.instructions, existing: skills,
            excludingID: skill.id) {
            return error
        }
        var cleaned = skill
        cleaned.name = skill.name.trimmingCharacters(in: .whitespaces)
        if let i = skills.firstIndex(where: { $0.id == cleaned.id }) {
            skills[i] = cleaned
        } else {
            skills.append(cleaned)
        }
        save()
        return nil
    }

    /// create_skill 工具落库：同名自建技能更新，内置技能不许覆盖，重名校验同上。
    /// 返回给模型看的结果文案。
    func createSkillFromTool(name: String, description: String,
                             instructions: String, knownSecrets: [String] = []) -> String {
        let cleanName = name.trimmingCharacters(in: .whitespaces)
        let cleanDesc = AISecretRedactor.redacted(description, knownSecrets: knownSecrets)
        let cleanInstr = AISecretRedactor.redacted(instructions, knownSecrets: knownSecrets)
        if let existing = skills.first(where: { $0.name.lowercased() == cleanName.lowercased() }) {
            if existing.isBuiltIn {
                return "「\(cleanName)」是内置技能，不能覆盖，换个名称。"
            }
            var updated = existing
            updated.description = cleanDesc
            updated.instructions = cleanInstr
            updated.isEnabled = true
            if let error = upsertSkill(updated) { return "技能没有保存：\(error)" }
            return "已更新技能「\(cleanName)」并启用，可在「技能」页查看。"
        }
        let skill = AISkill(name: cleanName, description: cleanDesc,
                            instructions: cleanInstr, isBuiltIn: false, isEnabled: true)
        if let error = upsertSkill(skill) { return "技能没有保存：\(error)" }
        return "已创建技能「\(cleanName)」并启用，可在「技能」页查看，聊天里用 /skill \(cleanName) 调用。"
    }

    func deleteSkill(_ skill: AISkill) {
        guard !skill.isBuiltIn else { return }
        skills.removeAll { $0.id == skill.id }
        save()
    }

    func saveSettings() { save() }

    // MARK: - MCP 服务器

    var enabledMCPServers: [AIMCPServerConfig] { mcpServers.filter(\.isEnabled) }

    func mcpToken(for server: AIMCPServerConfig) -> String {
        KeychainStore.mcpToken(for: server.id) ?? ""
    }
    func setMCPToken(_ token: String, for server: AIMCPServerConfig) {
        KeychainStore.saveMCPToken(token, for: server.id)
    }

    /// 保存 MCP 服务器：名称重名/地址不合法拒绝落库，返回错误文案（nil=已保存）。
    @discardableResult
    func upsertMCPServer(_ server: AIMCPServerConfig) -> String? {
        var cleaned = server
        cleaned.name = server.name.trimmingCharacters(in: .whitespaces)
        cleaned.url = server.url.trimmingCharacters(in: .whitespaces)
        if let error = AIMCPValidation.error(name: cleaned.name, url: cleaned.url,
                                             existing: mcpServers, excludingID: cleaned.id) {
            return error
        }
        if let i = mcpServers.firstIndex(where: { $0.id == cleaned.id }) {
            mcpServers[i] = cleaned
        } else {
            mcpServers.append(cleaned)
        }
        save()
        return nil
    }

    func deleteMCPServer(_ server: AIMCPServerConfig) {
        mcpServers.removeAll { $0.id == server.id }
        KeychainStore.deleteMCPToken(for: server.id)
        save()
    }

    func setMCPServerEnabled(_ server: AIMCPServerConfig, enabled: Bool) {
        guard let i = mcpServers.firstIndex(where: { $0.id == server.id }) else { return }
        mcpServers[i].isEnabled = enabled
        save()
    }

    /// 测试连接：真 initialize + tools/list，返回工具列表；失败抛明说原因的错误。
    /// 用传入的配置与令牌（编辑页未保存的值也能测），不落库。
    func testMCPServer(_ server: AIMCPServerConfig, token: String) async throws -> [AIMCPTool] {
        let client = AIMCPClient(server: server, token: token, timeoutSeconds: 20)
        do {
            return try await client.listTools()
        } catch {
            throw AIMCPError(message: AISecretRedactor.redacted(
                error.localizedDescription, knownSecrets: [token]))
        }
    }

    /// 一轮对话开始前拉全部启用 MCP 服务器的工具（并行，单台超时 20 秒）。
    /// 拉不到的服务器明说失败原因并跳过，不静默装作没有工具。
    func fetchMCPTools() async -> (resolved: [AIMCPResolvedTool], failures: [String]) {
        let servers = enabledMCPServers
        guard !servers.isEmpty else { return ([], []) }
        let results = await withTaskGroup(
            of: (Int, [AIMCPTool]?, String?).self
        ) { group in
            for (index, server) in servers.enumerated() {
                let token = mcpToken(for: server)
                group.addTask {
                    let client = AIMCPClient(server: server, token: token, timeoutSeconds: 20)
                    do {
                        return (index, try await client.listTools(), nil)
                    } catch {
                        let reason = AISecretRedactor.redacted(
                            error.localizedDescription, knownSecrets: [token])
                        return (index, nil, "「\(server.name)」：\(reason)")
                    }
                }
            }
            var collected: [(Int, [AIMCPTool]?, String?)] = []
            for await item in group { collected.append(item) }
            return collected.sorted { $0.0 < $1.0 }
        }
        var entries: [(server: AIMCPServerConfig, tool: AIMCPTool)] = []
        var failures: [String] = []
        for (index, tools, failure) in results {
            if let tools {
                entries += tools.map { (server: servers[index], tool: $0) }
            }
            if let failure { failures.append(failure) }
        }
        return (AIMCPToolNaming.resolve(entries), failures)
    }

    // MARK: - 长期记忆库

    /// AI 通过 save_memory 写入：先脱敏再存，凭据不进记忆库；去重、上限 200 条。
    @discardableResult
    func addMemory(_ content: String, knownSecrets: [String] = []) -> Bool {
        let cleaned = AISecretRedactor.redacted(content, knownSecrets: knownSecrets)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return false }
        guard !memories.contains(where: { $0.content == cleaned }) else { return true }
        memories.insert(AIMemoryEntry(content: cleaned), at: 0)
        if memories.count > 200 { memories = Array(memories.prefix(200)) }
        save()
        return true
    }

    func deleteMemory(_ entry: AIMemoryEntry) {
        memories.removeAll { $0.id == entry.id }
        save()
    }

    // MARK: - 持久化

    private func load() {
        if let data = defaults.data(forKey: "ai.providers.v1"),
           let decoded = try? JSONDecoder().decode([AIProviderConfig].self, from: data) {
            providers = decoded
        }
        if let raw = defaults.string(forKey: "ai.activeProviderID") {
            activeProviderID = UUID(uuidString: raw)
        }
        if let data = defaults.data(forKey: "ai.settings.v1"),
           let decoded = try? JSONDecoder().decode(AIChatSettings.self, from: data) {
            settings = decoded
        }
        if let data = defaults.data(forKey: "ai.conversations.v1"),
           let decoded = try? JSONDecoder().decode([AIConversation].self, from: data) {
            // 加载时过滤历史空助手占位；清完只剩本地提示/空的会话不进历史列表
            conversations = decoded.compactMap { conversation in
                var c = conversation
                c.removeEmptyAssistantPlaceholders()
                return c.messages.allSatisfy(\.isLocalOnly) ? nil : c
            }
        }
        if let data = defaults.data(forKey: "ai.skills.v1"),
           let decoded = try? JSONDecoder().decode([AISkill].self, from: data), !decoded.isEmpty {
            skills = decoded
            if let i = skills.firstIndex(where: { $0.name == AISkill.skillCreator.name }) {
                var refreshed = AISkill.skillCreator
                refreshed.id = skills[i].id
                refreshed.isEnabled = skills[i].isEnabled
                skills[i] = refreshed
            } else {
                skills.insert(.skillCreator, at: 0)
            }
        } else {
            skills = [.skillCreator]
        }
        if let data = defaults.data(forKey: "ai.sentMessages.v1"),
           let decoded = try? JSONDecoder().decode([AISentMessage].self, from: data) {
            sentMessages = decoded
        }
        if let data = defaults.data(forKey: "ai.memories.v1"),
           let decoded = try? JSONDecoder().decode([AIMemoryEntry].self, from: data) {
            memories = decoded
        }
        if let data = defaults.data(forKey: "ai.mcpServers.v1"),
           let decoded = try? JSONDecoder().decode([AIMCPServerConfig].self, from: data) {
            mcpServers = decoded
        }
        if let data = defaults.data(forKey: "ai.openChatIDs.v1"),
           let decoded = try? JSONDecoder().decode([UUID].self, from: data) {
            openChatIDs = decoded
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(providers) {
            defaults.set(data, forKey: "ai.providers.v1")
        }
        defaults.set(activeProviderID?.uuidString, forKey: "ai.activeProviderID")
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: "ai.settings.v1")
        }
        if let data = try? JSONEncoder().encode(conversations) {
            defaults.set(data, forKey: "ai.conversations.v1")
        }
        if let data = try? JSONEncoder().encode(skills) {
            defaults.set(data, forKey: "ai.skills.v1")
        }
        if let data = try? JSONEncoder().encode(sentMessages) {
            defaults.set(data, forKey: "ai.sentMessages.v1")
        }
        if let data = try? JSONEncoder().encode(memories) {
            defaults.set(data, forKey: "ai.memories.v1")
        }
        if let data = try? JSONEncoder().encode(mcpServers) {
            defaults.set(data, forKey: "ai.mcpServers.v1")
        }
        if let data = try? JSONEncoder().encode(openChatIDs) {
            defaults.set(data, forKey: "ai.openChatIDs.v1")
        }
    }
}
