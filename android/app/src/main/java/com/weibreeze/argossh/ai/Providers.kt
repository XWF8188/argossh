package com.weibreeze.argossh.ai

import org.json.JSONArray
import org.json.JSONObject
import java.net.URI
import java.security.MessageDigest
import java.util.UUID

/**
 * Multi-provider book, aligned with iOS AIProviderConfig/AIStore:
 * a list of providers plus the active one; tapping a model activates
 * its provider. Each provider owns its API key (Keystore-encrypted at
 * rest via AiStore), user agent and model list. Protocol kind is
 * reserved for the later Responses/Anthropic batch; sending is still
 * OpenAI Chat Completions only, and non-chat protocols are refused
 * with a plain message instead of silently using the wrong endpoint.
 */
enum class ProviderKind(
    val title: String,
    val defaultBaseUrl: String,
    val defaultModels: List<String>,
    val defaultProtocol: String = "openAIChat"
) {
    OPENAI_OAUTH("OpenAI (OAuth)", "https://api.openai.com/v1",
        listOf("gpt-4o", "gpt-4o-mini")),
    OPENAI("OpenAI", "https://api.openai.com/v1",
        listOf("gpt-4o", "gpt-4o-mini")),
    DEEPSEEK("DeepSeek", "https://api.deepseek.com/v1",
        listOf("deepseek-chat", "deepseek-reasoner")),
    OPENROUTER("OpenRouter", "https://openrouter.ai/api/v1",
        listOf("openai/gpt-4o-mini")),
    SILICONFLOW("SiliconFlow", "https://api.siliconflow.cn/v1",
        listOf("deepseek-ai/DeepSeek-V3")),
    ANTHROPIC("Anthropic", "https://api.anthropic.com/v1",
        listOf("claude-sonnet-4-5", "claude-haiku-4-5"), "anthropicMessages"),
    ZHIPU("Zhipu GLM", "https://open.bigmodel.cn/api/paas/v4",
        listOf("glm-4-plus", "glm-4-flash")),
    CUSTOM("自定义", "https://", emptyList());

    val isOAuth: Boolean get() = this == OPENAI_OAUTH

    companion object {
        fun fromName(name: String): ProviderKind =
            entries.firstOrNull { it.name == name } ?: CUSTOM
    }
}

data class AiProvider(
    var id: String = UUID.randomUUID().toString(),
    var kind: ProviderKind = ProviderKind.CUSTOM,
    var name: String = "",
    var baseUrl: String = "",
    var models: List<String> = emptyList(),
    var selectedModel: String = "",
    var protocolKind: String = "openAIChat",
    var customUserAgent: String = "",
    var apiKey: String = ""
) {
    override fun toString(): String =
        "AiProvider(name=$name, baseUrl=$baseUrl, model=$selectedModel, " +
            "apiKey=${if (apiKey.isEmpty()) "" else "***"})"

    fun endpoint(path: String): String =
        baseUrl.trim().trimEnd('/') + "/" + path

    /** Only chat-protocol providers can become the active sender;
     *  Anthropic etc. may be saved but never activated into a dead
     *  route before their protocol batch lands. */
    val canActivate: Boolean get() = protocolKind == "openAIChat" && !kind.isOAuth

    val chatEndpointPreview: String get() = endpoint("chat/completions")
    val modelsEndpointPreview: String get() = endpoint("models")

    /** Provider UA > global custom UA > app default (iOS order). */
    fun effectiveUserAgent(settings: AiSettings): String {
        val own = customUserAgent.trim()
        if (own.isNotEmpty()) return own
        if (settings.userAgentMode == "自定义") {
            val global = settings.customUserAgent.trim()
            if (global.isNotEmpty()) return global
        }
        return "ArgoSSH/1.0.16 (Android)"
    }

    fun toLegacySettings(settings: AiSettings): ProviderSettings =
        ProviderSettings(baseUrl, selectedModel, apiKey, effectiveUserAgent(settings))

    companion object {
        fun preset(kind: ProviderKind): AiProvider = AiProvider(
            kind = kind, name = kind.title, baseUrl = kind.defaultBaseUrl,
            models = kind.defaultModels,
            selectedModel = kind.defaultModels.firstOrNull() ?: "",
            protocolKind = kind.defaultProtocol)
    }
}

data class ProviderBook(
    var providers: List<AiProvider> = emptyList(),
    var activeProviderId: String? = null
) {
    fun active(): AiProvider? =
        providers.firstOrNull { it.id == activeProviderId } ?: providers.firstOrNull()

    /** Tapping a model selects it and activates its provider (iOS). */
    fun selectModel(providerId: String, model: String): ProviderBook {
        val next = providers.map {
            if (it.id == providerId) it.copy(selectedModel = model) else it
        }
        return ProviderBook(next, providerId)
    }

    fun upsert(provider: AiProvider, activate: Boolean): ProviderBook {
        val next = if (providers.any { it.id == provider.id }) {
            providers.map { if (it.id == provider.id) provider else it }
        } else providers + provider
        return ProviderBook(next, if (activate) provider.id else activeProviderId)
    }

    fun delete(providerId: String): ProviderBook {
        val next = providers.filter { it.id != providerId }
        val active = if (activeProviderId == providerId) next.firstOrNull()?.id
        else activeProviderId
        return ProviderBook(next, active)
    }
}

object ModelList {
    /** Trim, drop empties, dedup preserving order (iOS AIModelList). */
    fun dedup(models: List<String>): List<String> =
        models.map { it.trim() }.filter { it.isNotEmpty() }.distinct()

    /** Sync merge: fetched first, manual models not fetched are kept. */
    fun merged(existing: List<String>, fetched: List<String>): List<String> {
        val fetchedClean = dedup(fetched)
        val manual = dedup(existing).filter { it !in fetchedClean }
        return fetchedClean + manual
    }

    /** Parse an OpenAI-compatible GET /models body into sorted ids. */
    fun parseFetched(jsonText: String): List<String> {
        val data = JSONObject(jsonText).optJSONArray("data")
            ?: throw AiException("模型列表格式不对：响应里没有 data 数组，可手动添加模型")
        val ids = mutableListOf<String>()
        for (i in 0 until data.length()) {
            data.optJSONObject(i)?.optString("id")?.takeIf { it.isNotBlank() }
                ?.let { ids += it }
        }
        return dedup(ids.sorted())
    }
}

/** Save-time validation (iOS AIProviderValidation). Null = saveable. */
object ProviderValidation {
    const val MAX_MODELS = 1000
    const val MAX_MODEL_NAME = 256

    fun error(provider: AiProvider): String? {
        if (provider.kind.isOAuth) return "OpenAI (OAuth) 尚未接入，请用 OpenAI 服务商填 API Key"
        if (provider.name.isBlank()) return "请填写服务商名称"
        val url = provider.baseUrl.trim()
        val uri = runCatching { URI(url) }.getOrNull()
        val scheme = uri?.scheme?.lowercase()
        if (uri == null || scheme !in setOf("http", "https") ||
            uri.host.isNullOrEmpty()) {
            return "Base URL 无效：需 http/https 地址，例如 https://api.openai.com/v1"
        }
        if (uri.userInfo != null || uri.rawQuery != null ||
            uri.rawFragment != null) {
            return "Base URL 不能带账号、查询参数或片段，请只填接口地址"
        }
        // Same gate as sending: public endpoints HTTPS only.
        McpProtocol.urlAllowed(url, label = "AI 服务商")?.let { return it }
        if (provider.customUserAgent.any { it == '\r' || it == '\n' }) {
            return "单独 User Agent 不能含换行"
        }
        val cleaned = ModelList.dedup(provider.models)
        if (cleaned.isEmpty()) return "请至少添加一个模型（可同步模型或手动添加）"
        if (provider.selectedModel.isBlank()) return "请选择一个模型"
        if (provider.selectedModel !in cleaned) {
            return "已选模型 ${provider.selectedModel} 不在模型列表里"
        }
        if (cleaned.size > MAX_MODELS) return "模型数量超过上限 $MAX_MODELS 个"
        if (cleaned.any { it.length > MAX_MODEL_NAME }) {
            return "模型名过长（上限 $MAX_MODEL_NAME 字符）"
        }
        return null
    }
}

/** JSON codec for the provider book slot (ai.providers.v1). */
object ProviderBookCodec {
    fun encode(book: ProviderBook): String {
        val arr = JSONArray()
        book.providers.forEach { p ->
            arr.put(JSONObject()
                .put("id", p.id).put("kind", p.kind.name).put("name", p.name)
                .put("baseUrl", p.baseUrl)
                .put("models", JSONArray(p.models))
                .put("selectedModel", p.selectedModel)
                .put("protocolKind", p.protocolKind)
                .put("customUserAgent", p.customUserAgent)
                .put("apiKey", p.apiKey))
        }
        return JSONObject()
            .put("providers", arr)
            .put("activeProviderId", book.activeProviderId ?: "")
            .toString()
    }

    fun decode(raw: String): ProviderBook {
        val root = JSONObject(raw)
        val arr = root.optJSONArray("providers") ?: JSONArray()
        val providers = List(arr.length()) { i ->
            val o = arr.getJSONObject(i)
            val modelsArr = o.optJSONArray("models") ?: JSONArray()
            AiProvider(
                id = o.optString("id").ifEmpty { UUID.randomUUID().toString() },
                kind = ProviderKind.fromName(o.optString("kind")),
                name = o.optString("name"),
                baseUrl = o.optString("baseUrl"),
                models = ModelList.dedup(
                    List(modelsArr.length()) { modelsArr.optString(it) }),
                selectedModel = o.optString("selectedModel"),
                protocolKind = o.optString("protocolKind", "openAIChat"),
                customUserAgent = o.optString("customUserAgent"),
                apiKey = o.optString("apiKey"))
        }
        val active = root.optString("activeProviderId").ifEmpty { null }
        return ProviderBook(providers,
            if (providers.any { it.id == active }) active
            else providers.firstOrNull()?.id)
    }

    /**
     * Migrate the legacy single-provider slot. Nothing is dropped:
     * base URL, model and key carry over; the preset kind is matched
     * by base URL when possible, otherwise 自定义.
     */
    fun migrateLegacy(legacy: ProviderSettings): ProviderBook {
        val base = legacy.baseUrl.trim().trimEnd('/')
        val kind = ProviderKind.entries.firstOrNull {
            !it.isOAuth && it != ProviderKind.CUSTOM &&
                it.defaultBaseUrl.trimEnd('/') == base
        } ?: ProviderKind.CUSTOM
        val model = legacy.model.trim()
        val provider = AiProvider(
            kind = kind,
            name = if (kind == ProviderKind.CUSTOM) "自定义" else kind.title,
            baseUrl = legacy.baseUrl,
            models = if (model.isEmpty()) kind.defaultModels else listOf(model),
            selectedModel = model.ifEmpty { kind.defaultModels.firstOrNull() ?: "" },
            protocolKind = kind.defaultProtocol,
            apiKey = legacy.apiKey)
        return ProviderBook(listOf(provider), provider.id)
    }
}

/** Whole-book structural validation for backup import. Null = valid. */
object ProviderBookValidation {
    fun error(book: ProviderBook): String? {
        val ids = book.providers.map { it.id }
        if (ids.any { it.isBlank() }) return "备份校验失败：providers 含空 id"
        if (ids.distinct().size != ids.size) {
            return "备份校验失败：providers id 重复"
        }
        for (p in book.providers) {
            if (p.models.size > ProviderValidation.MAX_MODELS) {
                return "备份校验失败：服务商 ${p.name} 模型数量超过上限"
            }
            if (p.models.any { it.length > ProviderValidation.MAX_MODEL_NAME }) {
                return "备份校验失败：服务商 ${p.name} 模型名过长"
            }
            if (p.selectedModel.isNotBlank() &&
                p.selectedModel !in p.models) {
                return "备份校验失败：服务商 ${p.name} 已选模型不在模型列表里"
            }
        }
        return null
    }
}

/**
 * Per-model test result key, bound to endpoint + key fingerprint:
 * editing the base URL or API key invalidates the red/green dot
 * instead of carrying a stale result to a different endpoint.
 */
object ModelTestKey {
    fun of(provider: AiProvider, model: String): String {
        val material = provider.baseUrl.trim().trimEnd('/') + "\n" +
            provider.apiKey
        val digest = MessageDigest.getInstance("SHA-256")
            .digest(material.toByteArray(Charsets.UTF_8))
        val fp = digest.take(8).joinToString("") { "%02x".format(it) }
        return "${provider.id}|$model|$fp"
    }
}

/**
 * Local API-key retention on backup import is bound to the endpoint:
 * a preserved local key is only kept when the incoming provider
 * points at the same base URL, never sent to a changed endpoint.
 */
object ProviderKeyRetention {
    fun sameEndpoint(a: String, b: String): Boolean =
        a.trim().trimEnd('/') == b.trim().trimEnd('/')

    fun mayPreserveLocalKey(
        existingBaseUrl: String?,
        incomingBaseUrl: String,
        localKey: String
    ): Boolean = localKey.isNotEmpty() && existingBaseUrl != null &&
        sameEndpoint(existingBaseUrl, incomingBaseUrl)
}

/** Command confirmation tiers (iOS AICommandConfirmMode). */
enum class ConfirmMode(val title: String, val detail: String) {
    EVERY_TIME("每次确认", "每条普通命令都弹窗确认"),
    ONCE_PER_TURN("每轮一次（默认）", "每轮对话首条普通命令确认后，本轮其余普通命令自动执行"),
    DESTRUCTIVE_ONLY("仅破坏性确认", "普通命令自动执行，破坏性命令仍标红二次确认");

    companion object {
        fun fromName(name: String): ConfirmMode =
            entries.firstOrNull { it.name == name } ?: ONCE_PER_TURN

        /**
         * Legacy confirmEveryCommand migration without downgrade:
         * true meant every command confirmed, so it becomes
         * EVERY_TIME (not the once-per-turn default); false meant
         * destructive-only and stays that way.
         */
        fun migrateLegacy(confirmEveryCommand: Boolean): ConfirmMode =
            if (confirmEveryCommand) EVERY_TIME else DESTRUCTIVE_ONLY
    }
}

enum class ConfirmDecision { EXECUTE, CONFIRM, CONFIRM_DESTRUCTIVE }

/** Pure confirm policy (iOS AIConfirmPolicy). Destructive always
 *  double-confirms; whitelisted read-only never confirms. */
object ConfirmPolicy {
    fun decide(
        mode: ConfirmMode,
        isReadOnly: Boolean,
        isDestructive: Boolean,
        alreadyConfirmedThisTurn: Boolean
    ): ConfirmDecision {
        if (isDestructive) return ConfirmDecision.CONFIRM_DESTRUCTIVE
        if (isReadOnly) return ConfirmDecision.EXECUTE
        return when (mode) {
            ConfirmMode.EVERY_TIME -> ConfirmDecision.CONFIRM
            ConfirmMode.ONCE_PER_TURN ->
                if (alreadyConfirmedThisTurn) ConfirmDecision.EXECUTE
                else ConfirmDecision.CONFIRM
            ConfirmMode.DESTRUCTIVE_ONLY -> ConfirmDecision.EXECUTE
        }
    }
}
