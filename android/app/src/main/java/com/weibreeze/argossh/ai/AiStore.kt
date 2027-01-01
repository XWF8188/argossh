package com.weibreeze.argossh.ai

import com.weibreeze.argossh.data.ArgoStore
import com.weibreeze.argossh.data.StoreException
import org.json.JSONArray
import org.json.JSONObject

/** All AI data (provider key, chats, persona, memory, skills, MCP tokens)
 *  is stored through the Keystore-encrypted store. Keys never enter logs. */
class AiStore(private val store: ArgoStore) {

    /**
     * Load one slot. Decrypt or parse failure is fatal for that slot: it is
     * marked write-blocked and the error propagates, so callers can never
     * fall back to an empty default and later overwrite the stored data.
     */
    private inline fun <T> load(key: String, block: () -> T): T = try {
        block()
    } catch (error: StoreException) {
        throw error
    } catch (error: Exception) {
        store.markEncryptedLoadFailed(key)
        throw StoreException(
            "本地数据（$key）解析失败，已停止加载并禁止写回，原数据保留未覆盖：${error.message}",
            error)
    }

    fun isWriteBlocked(key: String): Boolean = store.isEncryptedWriteBlocked(key)

    /**
     * Provider book (multi-provider, iOS-aligned). First load after
     * upgrade migrates the legacy single-provider slot into the list
     * and persists the book; the legacy slot is kept untouched so a
     * downgrade still sees the old config. Keys stay Keystore-encrypted.
     */
    fun loadProviderBook(): ProviderBook = load(KEY_PROVIDERS) {
        store.getEncrypted(KEY_PROVIDERS)?.let {
            val book = ProviderBookCodec.decode(it)
            // An empty book means the user deleted every provider:
            // clear any stale legacy slot so its key cannot revive
            // via downgrade or export.
            if (book.providers.isEmpty()) store.removeEncrypted(KEY_PROVIDER)
            return book
        }
        val legacyRaw = store.getEncrypted(KEY_PROVIDER)
            ?: return ProviderBook()
        val o = JSONObject(legacyRaw)
        val legacy = ProviderSettings(
            o.optString("baseUrl"), o.optString("model"), o.optString("apiKey"))
        val book = ProviderBookCodec.migrateLegacy(legacy)
        store.putEncrypted(KEY_PROVIDERS, ProviderBookCodec.encode(book))
        return book
    }

    fun saveProviderBook(book: ProviderBook) {
        store.putEncrypted(KEY_PROVIDERS, ProviderBookCodec.encode(book))
        // Keep the legacy slot mirroring the active provider so older
        // builds / old backups still find a usable single config.
        val active = book.active()
        if (active == null) {
            // Deleted every provider: the legacy mirror must go too,
            // otherwise the deleted key revives on downgrade/export.
            store.removeEncrypted(KEY_PROVIDER)
        } else {
            store.putEncrypted(KEY_PROVIDER, JSONObject()
                .put("baseUrl", active.baseUrl)
                .put("model", active.selectedModel)
                .put("apiKey", active.apiKey).toString())
        }
    }

    /** Active provider as legacy settings (chat sending path). */
    fun loadProvider(): ProviderSettings {
        val book = loadProviderBook()
        val active = book.active() ?: return ProviderSettings()
        return active.toLegacySettings(loadSettings())
    }

    fun saveProvider(p: ProviderSettings) {
        val book = loadProviderBook()
        val active = book.active()
        if (active == null) {
            saveProviderBook(ProviderBookCodec.migrateLegacy(p))
        } else {
            saveProviderBook(book.upsert(active.copy(
                baseUrl = p.baseUrl, selectedModel = p.model,
                models = ModelList.merged(active.models,
                    listOf(p.model).filter { it.isNotBlank() }),
                apiKey = p.apiKey), activate = true))
        }
    }

    /** Per-model test results, keyed "providerId|model" (iOS red/green). */
    fun loadModelTestResults(): Map<String, Boolean> = load(KEY_MODEL_TESTS) {
        val raw = store.getEncrypted(KEY_MODEL_TESTS) ?: return emptyMap()
        val o = JSONObject(raw)
        val out = mutableMapOf<String, Boolean>()
        o.keys().forEach { out[it] = o.optBoolean(it) }
        return out
    }

    fun saveModelTestResult(provider: AiProvider, model: String, ok: Boolean) {
        val next = loadModelTestResults() +
            (ModelTestKey.of(provider, model) to ok)
        val o = JSONObject()
        next.forEach { (k, v) -> o.put(k, v) }
        store.putEncrypted(KEY_MODEL_TESTS, o.toString())
    }

    fun loadSettings(): AiSettings = load(KEY_SETTINGS) {
        val raw = store.getEncrypted(KEY_SETTINGS) ?: return AiSettings()
        val o = JSONObject(raw)
        return AiSettings(
            appearance = o.optString("appearance", "system"),
            planMode = o.optBoolean("planMode"),
            memoryDefaultOn = o.optBoolean("memoryDefaultOn", true),
            protectMemory = o.optBoolean("protectMemory"),
            protectSkills = o.optBoolean("protectSkills"),
            protectPersona = o.optBoolean("protectPersona"),
            protectMcp = o.optBoolean("protectMcp"),
            protectChats = o.optBoolean("protectChats"),
            aiName = o.optString("aiName"), userName = o.optString("userName"),
            aiAvatarBase64 = o.optString("aiAvatar"), userAvatarBase64 = o.optString("userAvatar"),
            confirmEveryCommand = o.optBoolean("confirmEveryCommand", true),
            systemPrompt = o.optString("systemPrompt",
                AiSettings.DEFAULT_SYSTEM_PROMPT),
            temperatureEnabled = o.optBoolean("temperatureEnabled", false),
            temperature = o.optDouble("temperature", 0.8).coerceIn(0.0, 1.0),
            maxOutputTokens = o.optInt("maxOutputTokens", 0)
                .takeIf { it in AiSettings.MAX_OUTPUT_OPTIONS } ?: 0,
            reasoningEffort = o.optString("reasoningEffort", "off")
                .takeIf { it in setOf("off", "low", "medium", "high") } ?: "off",
            reasoningEffortSet = o.optBoolean("reasoningEffortSet", false),
            replyLanguage = o.optString("replyLanguage", "自动")
                .takeIf { it in AiSettings.LANGUAGE_OPTIONS } ?: "自动",
            // Legacy confirmEveryCommand migrates without downgrade:
            // true -> EVERY_TIME, false -> DESTRUCTIVE_ONLY.
            confirmMode = if (o.has("confirmMode")) {
                ConfirmMode.fromName(o.optString("confirmMode")).name
            } else ConfirmMode.migrateLegacy(
                o.optBoolean("confirmEveryCommand", true)).name,
            commandTimeoutSeconds = o.optInt("commandTimeoutSeconds", 180)
                .coerceIn(5, 3600),
            maxToolRounds = o.optInt("maxToolRounds", 50).coerceIn(1, 500),
            userAgentMode = o.optString("userAgentMode", "默认"),
            customUserAgent = o.optString("customUserAgent"),
            protectProviders = o.optBoolean("protectProviders")
        )
    }

    fun saveSettings(s: AiSettings) {
        store.putEncrypted(KEY_SETTINGS, JSONObject()
            .put("appearance", s.appearance).put("planMode", s.planMode)
            .put("memoryDefaultOn", s.memoryDefaultOn)
            .put("protectMemory", s.protectMemory).put("protectSkills", s.protectSkills)
            .put("protectPersona", s.protectPersona).put("protectMcp", s.protectMcp)
            .put("protectChats", s.protectChats)
            .put("aiName", s.aiName).put("userName", s.userName)
            .put("aiAvatar", s.aiAvatarBase64).put("userAvatar", s.userAvatarBase64)
            .put("confirmEveryCommand",
                s.confirmModeEnum != ConfirmMode.DESTRUCTIVE_ONLY)
            .put("systemPrompt", s.systemPrompt)
            .put("temperatureEnabled", s.temperatureEnabled)
            .put("temperature", s.temperature)
            .put("maxOutputTokens", s.maxOutputTokens)
            .put("reasoningEffort", s.reasoningEffort)
            .put("reasoningEffortSet", s.reasoningEffortSet)
            .put("replyLanguage", s.replyLanguage)
            .put("confirmMode", s.confirmMode)
            .put("commandTimeoutSeconds", s.commandTimeoutSeconds)
            .put("maxToolRounds", s.maxToolRounds)
            .put("userAgentMode", s.userAgentMode)
            .put("customUserAgent", s.customUserAgent)
            .put("protectProviders", s.protectProviders).toString())
    }

    fun loadConversations(): MutableList<Conversation> = load(KEY_CHATS) {
        val raw = store.getEncrypted(KEY_CHATS) ?: return mutableListOf()
        val arr = JSONArray(raw)
        return MutableList(arr.length()) { i ->
            val o = arr.getJSONObject(i)
            val msgs = o.optJSONArray("messages") ?: JSONArray()
            Conversation(
                id = o.getString("id"), title = o.optString("title", "新聊天"),
                serverId = o.optString("serverId").ifEmpty { null },
                pinned = o.optBoolean("pinned"),
                messages = MutableList(msgs.length()) { j ->
                    val m = msgs.getJSONObject(j)
                    val atts = m.optJSONArray("attachments") ?: JSONArray()
                    ChatMessage(
                        id = m.getString("id"),
                        role = runCatching { ChatRole.valueOf(m.getString("role")) }
                            .getOrDefault(ChatRole.USER),
                        content = m.optString("content"),
                        attachments = List(atts.length()) { k ->
                            val a = atts.getJSONObject(k)
                            Attachment(a.optString("name"), a.optString("mime"),
                                a.optString("kind"), a.optString("text"),
                                a.optString("image"), a.optString("note"))
                        },
                        processNote = m.optString("process"),
                        createdAt = m.optLong("at", System.currentTimeMillis())
                    )
                },
                memoryEnabled = o.optBoolean("memoryOn", true),
                mcpLockedSkillId = o.optString("mcpSkill").ifEmpty { null },
                updatedAt = o.optLong("updatedAt", System.currentTimeMillis())
            )
        }
    }

    fun saveConversations(list: List<Conversation>) {
        val arr = JSONArray()
        list.forEach { c ->
            val msgs = JSONArray()
            c.messages.forEach { m ->
                val atts = JSONArray()
                m.attachments.forEach { a ->
                    atts.put(JSONObject().put("name", a.name).put("mime", a.mime)
                        .put("kind", a.kind).put("text", a.extractedText)
                        .put("image", a.imageBase64).put("note", a.note))
                }
                msgs.put(JSONObject().put("id", m.id).put("role", m.role.name)
                    .put("content", m.content).put("attachments", atts)
                    .put("process", m.processNote).put("at", m.createdAt))
            }
            arr.put(JSONObject().put("id", c.id).put("title", c.title)
                .put("serverId", c.serverId ?: "").put("pinned", c.pinned)
                .put("messages", msgs).put("memoryOn", c.memoryEnabled)
                .put("mcpSkill", c.mcpLockedSkillId ?: "").put("updatedAt", c.updatedAt))
        }
        store.putEncrypted(KEY_CHATS, arr.toString())
    }

    fun loadPersona(): List<PersonaDoc> = load(KEY_PERSONA) {
        val raw = store.getEncrypted(KEY_PERSONA)
        val defaults = listOf("IDENTITY.md", "SOUL.md", "USER.md", "AGENTS.md")
        if (raw == null) return defaults.map { PersonaDoc(it) }
        val o = JSONObject(raw)
        return defaults.map { key ->
            val d = o.optJSONObject(key)
            PersonaDoc(key, d?.optString("content") ?: "", d?.optBoolean("enabled", true) ?: true)
        }
    }

    fun savePersona(docs: List<PersonaDoc>) {
        val o = JSONObject()
        docs.forEach { o.put(it.key, JSONObject().put("content", it.content).put("enabled", it.enabled)) }
        store.putEncrypted(KEY_PERSONA, o.toString())
    }

    fun loadMemory(): MutableList<MemoryEntry> = load(KEY_MEMORY) {
        val raw = store.getEncrypted(KEY_MEMORY) ?: return mutableListOf()
        val arr = JSONArray(raw)
        return MutableList(arr.length()) { i ->
            val o = arr.getJSONObject(i)
            MemoryEntry(o.getString("id"), o.optString("title"), o.optString("content"))
        }
    }

    fun saveMemory(list: List<MemoryEntry>) {
        val arr = JSONArray()
        list.forEach { arr.put(JSONObject().put("id", it.id).put("title", it.title).put("content", it.content)) }
        store.putEncrypted(KEY_MEMORY, arr.toString())
    }

    fun loadSkills(): MutableList<Skill> = load(KEY_SKILLS) {
        val raw = store.getEncrypted(KEY_SKILLS) ?: return mutableListOf()
        val arr = JSONArray(raw)
        return MutableList(arr.length()) { i ->
            val o = arr.getJSONObject(i)
            Skill(o.getString("id"), o.optString("name"), o.optString("content"), o.optBoolean("enabled", true))
        }
    }

    fun saveSkills(list: List<Skill>) {
        val arr = JSONArray()
        list.forEach { arr.put(JSONObject().put("id", it.id).put("name", it.name)
            .put("content", it.content).put("enabled", it.enabled)) }
        store.putEncrypted(KEY_SKILLS, arr.toString())
    }

    fun loadMcpServers(): MutableList<McpServer> = load(KEY_MCP) {
        val raw = store.getEncrypted(KEY_MCP) ?: return mutableListOf()
        val arr = JSONArray(raw)
        return MutableList(arr.length()) { i ->
            val o = arr.getJSONObject(i)
            McpServer(o.getString("id"), o.optString("name"), o.optString("url"),
                o.optString("token"), o.optBoolean("enabled", true))
        }
    }

    fun saveMcpServers(list: List<McpServer>) {
        val arr = JSONArray()
        list.forEach { arr.put(JSONObject().put("id", it.id).put("name", it.name)
            .put("url", it.url).put("token", it.token).put("enabled", it.enabled)) }
        store.putEncrypted(KEY_MCP, arr.toString())
    }

    companion object {
        const val KEY_PROVIDER = "ai.provider.v1"
        const val KEY_PROVIDERS = "ai.providers.v1"
        const val KEY_MODEL_TESTS = "ai.modelTests.v1"
        const val KEY_SETTINGS = "ai.settings.v1"
        const val KEY_CHATS = "ai.chats.v1"
        const val KEY_PERSONA = "ai.persona.v1"
        const val KEY_MEMORY = "ai.memory.v1"
        const val KEY_SKILLS = "ai.skills.v1"
        const val KEY_MCP = "ai.mcp.v1"
    }
}
