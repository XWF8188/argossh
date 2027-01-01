package com.weibreeze.argossh.ai

import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.atomic.AtomicBoolean

data class ToolCall(val id: String, val name: String, val argumentsJson: String)

open class AiException(message: String) : Exception(message)

/**
 * Optional chat parameters. Defaults are never sent: temperature
 * only when the user enabled it, reasoning_effort only after the
 * user explicitly picked a level, max_tokens only when capped.
 * Sending defaults breaks providers that reject unknown fields.
 */
object ChatRequestParams {
    fun apply(body: JSONObject, settings: AiSettings) {
        if (settings.temperatureEnabled) {
            body.put("temperature", settings.temperature)
        }
        if (settings.maxOutputTokens > 0) {
            body.put("max_tokens", settings.maxOutputTokens)
        }
        if (settings.reasoningEffortSet &&
            settings.reasoningEffort != "off") {
            body.put("reasoning_effort", settings.reasoningEffort)
        }
    }
}

/**
 * OpenAI-compatible chat completions with SSE streaming and tools.
 * The API key is only placed in the Authorization header, never logged.
 */
class OpenAiClient(
    private val provider: ProviderSettings,
    private val secrets: Collection<String> = emptyList(),
    private val stopToken: StopToken? = null,
    private val chatSettings: AiSettings = AiSettings()
) {
    private val cancelled = AtomicBoolean(false)
    fun isCancelled(): Boolean = cancelled.get() || stopToken?.stopped == true
    @Volatile private var connection: HttpURLConnection? = null

    fun cancel() {
        cancelled.set(true)
        runCatching { connection?.disconnect() }
    }

    /**
     * @param history JSON messages array already built (system + turns)
     * @param toolsJson JSON array string or null (Plan mode passes null:
     *        zero tool calls are possible)
     * @return tool calls requested by the model (empty for plain text)
     */
    fun streamChat(
        history: JSONArray,
        toolsJson: String?,
        onDelta: (String) -> Unit,
        onReasoning: (String) -> Unit = {}
    ): List<ToolCall> {
        // Never reset a stop pressed before/during startup.
        stopToken?.throwIfStopped("AI 请求开始前")
        if (cancelled.get()) throw AiException("已停止生成")
        val base = provider.baseUrl.trim().trimEnd('/')
        if (base.isEmpty() || provider.model.isBlank()) {
            throw AiException("请先在设置里填写 AI 服务商 Base URL 与模型")
        }
        // Same gate as MCP: public endpoints HTTPS only, so the API key
        // never travels over public cleartext.
        McpProtocol.urlAllowed(base, label = "AI 服务商")?.let { throw AiException(it) }
        val body = JSONObject()
            .put("model", provider.model)
            .put("messages", history)
            .put("stream", true)
        ChatRequestParams.apply(body, chatSettings)
        if (toolsJson != null) {
            body.put("tools", JSONArray(toolsJson))
            body.put("tool_choice", "auto")
        }
        val conn = URL("$base/chat/completions").openConnection() as HttpURLConnection
        connection = conn
        conn.requestMethod = "POST"
        conn.instanceFollowRedirects = false
        conn.connectTimeout = 20_000
        conn.readTimeout = 180_000
        conn.doOutput = true
        conn.setRequestProperty("Content-Type", "application/json")
        conn.setRequestProperty("Accept", "text/event-stream")
        if (provider.userAgent.isNotBlank()) {
            conn.setRequestProperty("User-Agent", provider.userAgent)
        }
        if (provider.apiKey.isNotBlank()) {
            conn.setRequestProperty("Authorization", "Bearer ${provider.apiKey}")
        }
        conn.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
        val code = conn.responseCode
        if (code !in 200..299) {
            val err = runCatching {
                (conn.errorStream ?: conn.inputStream).use {
                    String(LimitedReader.readLimited(it, 64 * 1024, "错误响应"),
                        Charsets.UTF_8)
                }
            }.getOrDefault("")
            throw AiException(
                "AI 服务返回 HTTP $code：${Redactor.redact(err, secrets).take(300)}")
        }
        val toolCalls = mutableMapOf<Int, Triple<String, String, StringBuilder>>()
        conn.inputStream.bufferedReader(Charsets.UTF_8).use { reader ->
            while (!isCancelled()) {
                val line = reader.readLine() ?: break
                if (!line.startsWith("data:")) continue
                val data = line.removePrefix("data:").trim()
                if (data == "[DONE]") break
                val json = runCatching { JSONObject(data) }.getOrNull() ?: continue
                val delta = json.optJSONArray("choices")?.optJSONObject(0)
                    ?.optJSONObject("delta") ?: continue
                delta.optString("reasoning_content").takeIf { it.isNotEmpty() }
                    ?.let(onReasoning)
                delta.optString("content").takeIf { it.isNotEmpty() }?.let(onDelta)
                val calls = delta.optJSONArray("tool_calls")
                if (calls != null) {
                    for (i in 0 until calls.length()) {
                        val c = calls.getJSONObject(i)
                        val index = c.optInt("index", i)
                        val fn = c.optJSONObject("function")
                        val existing = toolCalls[index]
                        val id = c.optString("id").ifEmpty { existing?.first ?: "call_$index" }
                        val name = fn?.optString("name")?.ifEmpty { null }
                            ?: existing?.second ?: ""
                        val args = existing?.third ?: StringBuilder()
                        args.append(fn?.optString("arguments") ?: "")
                        toolCalls[index] = Triple(id, name, args)
                    }
                }
            }
        }
        return toolCalls.values.filter { it.second.isNotEmpty() }
            .map { ToolCall(it.first, it.second, it.third.toString().ifBlank { "{}" }) }
    }
}

/** Remote MCP over Streamable HTTP JSON-RPC. */
class McpClient(
    private val server: McpServer,
    private val secrets: Collection<String> = emptyList(),
    private val stopToken: StopToken? = null
) {
    private var nextId = 1
    private var sessionId: String? = null
    @Volatile private var connection: HttpURLConnection? = null
    @Volatile var cancelled: Boolean = false
        private set

    /** Stop-generation path: abort any in-flight MCP request. */
    fun cancel() {
        cancelled = true
        runCatching { connection?.disconnect() }
    }

    private fun post(payload: String): JSONObject {
        McpProtocol.urlAllowed(server.url)?.let { throw AiException(it) }
        if (cancelled) throw AiException("MCP 调用已停止")
        stopToken?.throwIfStopped("MCP 调用前")
        val conn = URL(server.url.trim()).openConnection() as HttpURLConnection
        connection = conn
        conn.requestMethod = "POST"
        conn.instanceFollowRedirects = false
        conn.connectTimeout = 15_000
        conn.readTimeout = 60_000
        conn.doOutput = true
        conn.setRequestProperty("Content-Type", "application/json")
        conn.setRequestProperty("Accept", "application/json, text/event-stream")
        if (server.token.isNotBlank()) {
            conn.setRequestProperty("Authorization", "Bearer ${server.token}")
        }
        sessionId?.let { conn.setRequestProperty("Mcp-Session-Id", it) }
        conn.outputStream.use { it.write(payload.toByteArray(Charsets.UTF_8)) }
        val code = conn.responseCode
        conn.getHeaderField("Mcp-Session-Id")?.let { sessionId = it }
        val text = runCatching {
            (if (code in 200..299) conn.inputStream else conn.errorStream)?.use {
                String(LimitedReader.readLimited(it, 2L * 1024 * 1024, "MCP 响应"),
                    Charsets.UTF_8)
            } ?: ""
        }.getOrDefault("")
        if (code !in 200..299) {
            throw AiException(
                "MCP HTTP $code：${Redactor.redact(text, secrets).take(300)}")
        }
        stopToken?.throwIfStopped("MCP 响应后")
        if (cancelled) throw AiException("MCP 调用已停止")
        // Streamable HTTP may answer as SSE; take the last data: payload.
        val jsonText = text.lineSequence()
            .filter { it.startsWith("data:") }
            .map { it.removePrefix("data:").trim() }
            .lastOrNull { it.isNotEmpty() } ?: text
        return JSONObject(jsonText)
    }

    fun initialize() {
        val res = post(McpProtocol.request(nextId++, "initialize", McpProtocol.initializeParams()))
        res.optJSONObject("error")?.let {
            throw AiException("MCP initialize 失败：${it.optString("message")}")
        }
        runCatching {
            post("""{"jsonrpc":"2.0","method":"notifications/initialized"}""")
        }
    }

    /** Returns tool definitions as OpenAI tools JSON array string. */
    fun listToolsOpenAiJson(): String {
        val res = post(McpProtocol.request(nextId++, "tools/list", "{}"))
        val tools = res.optJSONObject("result")?.optJSONArray("tools") ?: JSONArray()
        val out = JSONArray()
        for (i in 0 until tools.length()) {
            val t = tools.getJSONObject(i)
            out.put(JSONObject()
                .put("type", "function")
                .put("function", JSONObject()
                    .put("name", "mcp__${server.id.take(8)}__${t.optString("name")}")
                    .put("description", "[MCP ${server.name}] ${t.optString("description")}")
                    .put("parameters", t.optJSONObject("inputSchema")
                        ?: JSONObject().put("type", "object"))))
        }
        return out.toString()
    }

    fun callTool(tool: String, argumentsJson: String): String {
        val res = post(McpProtocol.request(
            nextId++, "tools/call", McpProtocol.callParams(tool, argumentsJson)))
        res.optJSONObject("error")?.let {
            throw AiException("MCP 工具失败：${it.optString("message")}")
        }
        val content = res.optJSONObject("result")?.optJSONArray("content") ?: JSONArray()
        val sb = StringBuilder()
        for (i in 0 until content.length()) {
            val item = content.getJSONObject(i)
            if (item.optString("type") == "text") sb.append(item.optString("text")).append("\n")
        }
        return sb.toString().ifBlank { res.optJSONObject("result")?.toString() ?: "" }
    }
}

/**
 * Provider model sync + per-model connection test (iOS AIClient
 * fetchModels/testModel). Keys only in the Authorization header,
 * errors redacted, redirects never followed with credentials.
 */
object ProviderClient {
    private fun open(provider: AiProvider, settings: AiSettings, path: String,
                     method: String): HttpURLConnection {
        if (provider.kind.isOAuth) {
            throw AiException("OpenAI (OAuth) 尚未接入，请用 OpenAI 服务商填 API Key")
        }
        if (provider.protocolKind != "openAIChat") {
            throw AiException("该服务商协议（${provider.protocolKind}）尚未接入，" +
                "本批只支持 OpenAI Chat Completions")
        }
        val base = provider.baseUrl.trim().trimEnd('/')
        if (base.isEmpty()) throw AiException("请先填写 Base URL")
        McpProtocol.urlAllowed(base, label = "AI 服务商")?.let { throw AiException(it) }
        val conn = URL("$base/$path").openConnection() as HttpURLConnection
        conn.requestMethod = method
        conn.instanceFollowRedirects = false
        conn.connectTimeout = 15_000
        conn.readTimeout = 30_000
        conn.setRequestProperty("Content-Type", "application/json")
        conn.setRequestProperty("User-Agent", provider.effectiveUserAgent(settings))
        if (provider.apiKey.isNotBlank()) {
            conn.setRequestProperty("Authorization", "Bearer ${provider.apiKey}")
        }
        return conn
    }

    private fun readChecked(conn: HttpURLConnection, secrets: Collection<String>): String {
        val code = conn.responseCode
        val text = runCatching {
            (if (code in 200..299) conn.inputStream else conn.errorStream)?.use {
                String(LimitedReader.readLimited(it, 1024 * 1024, "服务商响应"),
                    Charsets.UTF_8)
            } ?: ""
        }.getOrDefault("")
        if (code !in 200..299) {
            throw AiException("AI 服务返回 HTTP $code：" +
                Redactor.redact(text, secrets).take(300))
        }
        return text
    }

    /** GET {base}/models -> sorted deduped model ids. */
    fun fetchModels(provider: AiProvider, settings: AiSettings): List<String> {
        val conn = open(provider, settings, "models", "GET")
        return ModelList.parseFetched(readChecked(conn, listOf(provider.apiKey)))
    }

    /** Minimal chat probe for one model (max_tokens=1, "ping"). */
    fun testModel(provider: AiProvider, settings: AiSettings, model: String) {
        val conn = open(provider, settings, "chat/completions", "POST")
        conn.doOutput = true
        val body = JSONObject()
            .put("model", model)
            .put("max_tokens", 1)
            .put("messages", JSONArray().put(
                JSONObject().put("role", "user").put("content", "ping")))
        conn.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
        readChecked(conn, listOf(provider.apiKey))
    }
}
