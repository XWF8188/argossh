package com.weibreeze.argossh.ui

import android.graphics.BitmapFactory
import android.net.Uri
import android.util.Base64
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.neverEqualPolicy
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.weibreeze.argossh.ai.AiException
import com.weibreeze.argossh.ai.AiSettings
import com.weibreeze.argossh.ai.ConfirmDecision
import com.weibreeze.argossh.ai.ConfirmPolicy
import com.weibreeze.argossh.ai.AiStore
import com.weibreeze.argossh.ai.Attachment
import com.weibreeze.argossh.ai.AttachmentExtractor
import com.weibreeze.argossh.ai.BottomLock
import com.weibreeze.argossh.ai.CommandPolicy
import com.weibreeze.argossh.ai.ChatMessage
import com.weibreeze.argossh.ai.ChatRole
import com.weibreeze.argossh.ai.Conversation
import com.weibreeze.argossh.ai.McpClient
import com.weibreeze.argossh.ai.OpenAiClient
import com.weibreeze.argossh.ai.PersonaPrompt
import com.weibreeze.argossh.ai.Redactor
import com.weibreeze.argossh.ai.messageSnapshots
import com.weibreeze.argossh.ai.SecretCollector
import com.weibreeze.argossh.ai.StopToken
import com.weibreeze.argossh.ai.ToolCall
import com.weibreeze.argossh.core.ServerProfile
import com.weibreeze.argossh.core.ServerStatus
import com.weibreeze.argossh.data.ArgoStore
import com.weibreeze.argossh.ssh.SshService
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

private data class ToolConfirm(
    val title: String,
    val message: String,
    val destructive: Boolean,
    val latch: CountDownLatch,
    val approved: AtomicBoolean,
    var secondStep: Boolean = false
)

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun AiChatScreen(
    store: ArgoStore,
    aiStore: AiStore,
    servers: List<ServerProfile>,
    settings: AiSettings,
    onSettingsChanged: (AiSettings) -> Unit,
    newSshService: () -> SshService,
    onNotice: (String) -> Unit,
    reloadTick: Int = 0
) {
    val context = LocalContext.current
    val executor = remember { Executors.newCachedThreadPool() }
    var loadError by remember { mutableStateOf<String?>(null) }
    // neverEqualPolicy: conversations/messages are mutated in place, so a
    // copied list compares equal to the old one and Compose would skip
    // recomposition (sent messages only appeared after reopening history).
    var conversations by remember {
        mutableStateOf(try {
            aiStore.loadConversations()
        } catch (error: Exception) {
            loadError = error.message
            mutableListOf()
        }, neverEqualPolicy())
    }
    var currentId by remember { mutableStateOf<String?>(null) }
    var showHistory by remember { mutableStateOf(conversations.isEmpty()) }
    var input by remember { mutableStateOf("") }
    var pendingAttachments by remember { mutableStateOf<List<Attachment>>(emptyList()) }
    var streaming by remember { mutableStateOf(false) }
    var streamTick by remember { mutableStateOf(0) }
    var selectedSkillId by remember { mutableStateOf<String?>(null) }
    var toolConfirm by remember { mutableStateOf<ToolConfirm?>(null) }
    var messageAction by remember { mutableStateOf<ChatMessage?>(null) }
    var confirmTruncate by remember { mutableStateOf<Pair<ChatMessage, Boolean>?>(null) }
    val clientRef = remember { AtomicReference<OpenAiClient?>(null) }
    val lock = remember { BottomLock() }
    val listState = rememberLazyListState()
    var skills by remember {
        mutableStateOf(try {
            aiStore.loadSkills()
        } catch (error: Exception) {
            if (loadError == null) loadError = error.message
            mutableListOf()
        })
    }
    // Stop-generation / concurrency control: generation invalidates stale
    // stream callbacks; refs let Stop release tool latch, SSH and MCP.
    val generation = remember { java.util.concurrent.atomic.AtomicInteger(0) }
    val confirmLatchRef = remember { AtomicReference<CountDownLatch?>(null) }
    val confirmApprovedRef = remember { AtomicReference<AtomicBoolean?>(null) }
    val activeSshRef = remember { AtomicReference<SshService?>(null) }
    val activeMcpRef = remember { AtomicReference<McpClient?>(null) }
    val stopRequested = remember { AtomicBoolean(false) }
    val stopTokenRef = remember { AtomicReference<StopToken?>(null) }

    /**
     * Every known secret, for outbound redaction on all channels.
     * Fail-closed: any decrypt/load failure throws and aborts sending,
     * never sends with an incomplete secret set.
     */
    fun collectSecrets(): List<String> {
        val sources = mutableListOf<Pair<String, () -> List<String>>>()
        sources += "AI 服务商 Key" to {
            aiStore.loadProviderBook().providers.map { it.apiKey }
        }
        sources += "MCP 令牌" to {
            aiStore.loadMcpServers().map { it.token }
        }
        servers.forEach { server ->
            sources += "服务器 ${server.displayName} 凭据" to {
                val cred = store.loadCredentials(server.id)
                listOf(cred.password, cred.privateKeyPassphrase, cred.privateKey) +
                    cred.privateKey.lines().filter { it.length >= 12 }
            }
            sources += "服务器 ${server.displayName} 预设" to {
                val preset = store.loadPreset(server)
                // All known node values, incl. agn/CF domains/WARP/name.
                // Server-generated Reality keys/shortIds are unknown to
                // the app and can only be masked by credential shape.
                listOf(preset.uuid, preset.subid, preset.agk, preset.agn,
                    preset.cfip, preset.cdnym, preset.warp, preset.name)
            }
        }
        return SecretCollector.collect(sources)
    }

    fun stopGeneration() {
        // Generation is not bumped here: the stream's finally block must
        // still run to clear `streaming`. Stale-callback protection comes
        // from the generation check against the next send.
        stopRequested.set(true)
        stopTokenRef.get()?.stop()
        clientRef.get()?.cancel()
        confirmApprovedRef.get()?.set(false)
        confirmLatchRef.get()?.countDown()
        toolConfirm = null
        activeSshRef.get()?.cancel()
        activeMcpRef.get()?.cancel()
    }

    // Backup restore: force-reload AI state so stale in-memory chats /
    // skills can never overwrite restored data on the next persist.
    LaunchedEffect(reloadTick) {
        if (reloadTick > 0) {
            generation.incrementAndGet()
            stopTokenRef.get()?.stop()
            stopRequested.set(true)
            clientRef.get()?.cancel()
            confirmApprovedRef.get()?.set(false)
            confirmLatchRef.get()?.countDown()
            toolConfirm = null
            activeSshRef.get()?.cancel()
            activeMcpRef.get()?.cancel()
            streaming = false
            selectedSkillId = null
            pendingAttachments = emptyList()
            currentId = null
            loadError = null
            conversations = try {
                aiStore.loadConversations()
            } catch (error: Exception) {
                loadError = error.message
                mutableListOf()
            }
            skills = try {
                aiStore.loadSkills()
            } catch (error: Exception) {
                if (loadError == null) loadError = error.message
                mutableListOf()
            }
            showHistory = conversations.isEmpty()
        }
    }

    val current = conversations.firstOrNull { it.id == currentId }
    // Resolved once, not decrypted per bubble per recomposition.
    val resolvedAiName = remember(settings.aiName) {
        settings.aiName.ifEmpty {
            runCatching { aiStore.loadPersona() }.getOrDefault(emptyList())
                .firstOrNull { it.key == "IDENTITY.md" }?.content
                ?.let { PersonaPrompt.nameFromMarkdown(it) }
                ?.ifEmpty { "AI" } ?: "AI"
        }
    }

    fun persist() {
        if (aiStore.isWriteBlocked(AiStore.KEY_CHATS)) {
            onNotice("聊天数据此前解密/解析失败，已禁止写回以免覆盖；请导入备份恢复")
            return
        }
        runCatching { aiStore.saveConversations(conversations) }
            .onFailure { onNotice(it.message ?: "聊天保存失败") }
    }

    fun newConversation(serverId: String?): Conversation {
        val conv = Conversation(
            id = UUID.randomUUID().toString(),
            title = "新聊天",
            serverId = serverId,
            memoryEnabled = settings.memoryDefaultOn
        )
        conversations = (listOf(conv) + conversations).toMutableList()
        currentId = conv.id
        selectedSkillId = null
        showHistory = false
        lock.onNewChat()
        persist()
        return conv
    }

    val attachmentPicker = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenMultipleDocuments()
    ) { uris: List<Uri> ->
        if (uris.isNotEmpty()) {
            executor.execute {
                var budget = AttachmentExtractor.MAX_TOTAL_BYTES -
                    pendingAttachments.sumOf {
                        maxOf(it.sourceBytes,
                            it.imageBase64.length * 3L / 4 + it.extractedText.length)
                    }
                val room = (AttachmentExtractor.MAX_COUNT - pendingAttachments.size)
                    .coerceAtLeast(0)
                val extracted = uris.take(room).mapNotNull { uri ->
                    runCatching {
                        AttachmentExtractor.extract(context, uri, maxBytes = budget)
                    }.onSuccess { att ->
                        budget -= att.sourceBytes
                    }.onFailure { e ->
                        android.os.Handler(android.os.Looper.getMainLooper()).post {
                            onNotice(e.message ?: "附件读取失败")
                        }
                    }.getOrNull()
                }
                if (uris.size > room) {
                    android.os.Handler(android.os.Looper.getMainLooper()).post {
                        onNotice("一次最多 ${AttachmentExtractor.MAX_COUNT} 个附件，其余已忽略")
                    }
                }
                android.os.Handler(android.os.Looper.getMainLooper()).post {
                    pendingAttachments = pendingAttachments + extracted
                }
            }
        }
    }

    // Bottom lock: only genuine user scroll changes following. At-bottom
    // is judged from layoutInfo (last item fully visible), so a fling
    // that lands on the bottom resumes following. Programmatic scrolls
    // are flagged and never feed back into the lock. IME open/close
    // re-sticks to the bottom when following, without changing the lock.
    val programmaticScroll = remember { AtomicBoolean(false) }
    LaunchedEffect(listState) {
        snapshotFlow {
            val info = listState.layoutInfo
            val lastVisible = info.visibleItemsInfo.lastOrNull()
            val atBottom = lastVisible != null &&
                lastVisible.index == info.totalItemsCount - 1 &&
                lastVisible.offset + lastVisible.size <=
                    info.viewportEndOffset + 48
            listState.isScrollInProgress to atBottom
        }.collect { (scrolling, atBottom) ->
            if (scrolling && !programmaticScroll.get()) {
                lock.onUserScroll(atBottom = atBottom)
            }
        }
    }
    val density = LocalDensity.current
    val imeInsets = WindowInsets.ime
    LaunchedEffect(listState) {
        snapshotFlow { imeInsets.getBottom(density) }.collect {
            lock.onImeChanged()
            val count = listState.layoutInfo.totalItemsCount
            if (count > 0 && lock.shouldScrollToBottom()) {
                programmaticScroll.set(true)
                try {
                    listState.scrollToItem(count - 1, Int.MAX_VALUE)
                } finally {
                    programmaticScroll.set(false)
                }
            }
        }
    }
    val messageCount = current?.messages?.size ?: 0
    // Render copies, re-taken whenever a message is appended/removed
    // (messageCount) or streaming mutates content in place (streamTick);
    // the live MutableList and plain-var fields are invisible to Compose.
    val visibleMessages = remember(currentId, streamTick, messageCount) {
        messageSnapshots(current?.messages ?: emptyList())
    }
    LaunchedEffect(messageCount, streamTick, currentId) {
        if (messageCount > 0 && lock.shouldScrollToBottom()) {
            programmaticScroll.set(true)
            try {
                // Welcome item exists only for an empty (new) conversation.
                listState.scrollToItem(messageCount - 1, Int.MAX_VALUE)
            } finally {
                programmaticScroll.set(false)
            }
        }
    }

    /**
     * @param autoAllowed whitelist read-only command; only then may the
     *        "confirm every command" off setting skip the dialog.
     *        Destructive always confirms twice. The latch times out as a
     *        rejection and Stop releases it immediately.
     */
    // Once-per-turn confirmation latch, reset on every send (iOS).
    val confirmedThisTurn = remember { AtomicBoolean(false) }

    fun confirmTool(
        title: String,
        message: String,
        destructive: Boolean,
        autoAllowed: Boolean = false,
        token: StopToken? = null
    ): Boolean {
        if (token?.stopped == true || stopRequested.get()) return false
        // MCP calls pass destructive=true (stricter than iOS, kept);
        // whitelisted read-only passes autoAllowed. Policy decides.
        val decision = ConfirmPolicy.decide(
            mode = settings.confirmModeEnum,
            isReadOnly = autoAllowed,
            isDestructive = destructive,
            alreadyConfirmedThisTurn = confirmedThisTurn.get())
        if (decision == ConfirmDecision.EXECUTE) return true
        val latch = CountDownLatch(1)
        val approved = AtomicBoolean(false)
        confirmLatchRef.set(latch)
        confirmApprovedRef.set(approved)
        android.os.Handler(android.os.Looper.getMainLooper()).post {
            toolConfirm = ToolConfirm(title, message, destructive, latch, approved)
        }
        val answered = latch.await(5, TimeUnit.MINUTES)
        confirmLatchRef.compareAndSet(latch, null)
        confirmApprovedRef.compareAndSet(approved, null)
        android.os.Handler(android.os.Looper.getMainLooper()).post {
            if (toolConfirm?.latch === latch) toolConfirm = null
        }
        // Stop pressed after confirming still prevents execution.
        val ok = answered && approved.get() && !stopRequested.get() &&
            token?.stopped != true
        if (ok && !destructive) confirmedThisTurn.set(true)
        return ok
    }

    fun executeTool(call: ToolCall, conv: Conversation, token: StopToken): String {
        val args = runCatching { JSONObject(call.argumentsJson) }.getOrDefault(JSONObject())
        if (token.stopped || stopRequested.get()) return "已停止生成，工具未执行"
        val secrets = collectSecrets()
        if (token.stopped) return "已停止生成，工具未执行"
        fun findServer(name: String) = servers.firstOrNull {
            it.id == name || it.displayName == name || it.host == name
        }
        return when {
            call.name == "ssh_execute" -> {
                val serverName = args.optString("server")
                val command = args.optString("command")
                // No fallback to the bound server: unknown target is an error.
                val server = findServer(serverName)
                    ?: return "未找到服务器：$serverName（可用：${
                        servers.joinToString("、") { it.displayName }})"
                store.interruptedTask()?.let { (taskServerId, title) ->
                    return "上次任务「$title」可能被中断，服务器端脚本生死不明。" +
                        "AI 并发部署已拦截：请先在服务器页查看节点确认并点「知道了」，再执行命令。"
                }
                val destructive = CommandPolicy.isDestructive(command)
                val ok = confirmTool(
                    if (destructive) "⚠ 破坏性命令二次确认" else "确认执行命令",
                    "目标：${server.username}@${server.host}:${server.port}\n命令：\n$command",
                    destructive,
                    autoAllowed = CommandPolicy.isReadOnlyWhitelisted(command),
                    token = token
                )
                if (!ok) return "用户拒绝执行该命令"
                if (token.stopped) return "已停止生成，命令未执行"
                val credentials = store.loadCredentials(server.id)
                val service = newSshService()
                activeSshRef.set(service)
                try {
                    val result = service.runCommand(server, credentials, command,
                        totalTimeoutMillis =
                            settings.effectiveCommandTimeoutSeconds * 1000L,
                        isStopped = { token.stopped })
                    "退出码 ${result.exitCode ?: "未知"}\n" +
                        Redactor.redact(result.output, secrets).take(8000)
                } finally {
                    activeSshRef.compareAndSet(service, null)
                }
            }
            call.name == "server_status" -> {
                val serverName = args.optString("server")
                val server = findServer(serverName)
                    ?: return "未找到服务器：$serverName（可用：${
                        servers.joinToString("、") { it.displayName }}）。" +
                        "不会回退到绑定服务器，请指定确切服务器。"
                val credentials = store.loadCredentials(server.id)
                val service = newSshService()
                activeSshRef.set(service)
                try {
                    if (token.stopped) return "已停止生成，状态探测未执行"
                    val result = service.runCommand(
                        server, credentials, ServerStatus.probeCommand,
                        connectTimeoutMillis = 10_000, totalTimeoutMillis = 30_000,
                        isStopped = { token.stopped })
                    if (result.exitCode != 0) return "状态探测失败，退出码 ${result.exitCode}"
                    val st = ServerStatus.parse(result.output)
                    "系统 ${st.osName}，CPU ${st.cpuPercent}%，内存 " +
                        "${st.memUsedKb / 1024}/${st.memTotalKb / 1024} MB，运行 ${st.uptimeText}"
                } finally {
                    activeSshRef.compareAndSet(service, null)
                }
            }
            call.name.startsWith("mcp__") -> {
                // MCP only runs when a skill triggered it in this
                // conversation, and the locking skill is still enabled.
                val lockedId = conv.mcpLockedSkillId
                    ?: return "MCP 未触发：需先在本会话调用技能"
                val freshSkills = try {
                    aiStore.loadSkills()
                } catch (error: Exception) {
                    return "技能数据读取失败，MCP 调用已中止：${error.message}"
                }
                if (freshSkills.none { it.id == lockedId && it.enabled }) {
                    conv.mcpLockedSkillId = null
                    return "锁定 MCP 的技能已停用或删除，MCP 已解锁并拒绝本次调用"
                }
                val parts = call.name.split("__", limit = 3)
                val mcpServers = aiStore.loadMcpServers().filter { it.enabled }
                val server = mcpServers.firstOrNull { it.id.startsWith(parts.getOrNull(1) ?: "") }
                    ?: return "MCP 服务器不存在或已停用"
                val tool = parts.getOrNull(2) ?: return "MCP 工具名无效"
                val shownArgs = Redactor.redact(args.toString(2), secrets)
                val ok = confirmTool(
                    "确认 MCP 工具调用",
                    "服务器：${server.name}（${server.url}）\n工具：$tool\n" +
                        "参数（全量展示，已知密钥值打码）：\n$shownArgs\n" +
                        "不采信工具自报的只读属性，按可能有副作用处理。",
                    destructive = true,
                    token = token
                )
                if (!ok) return "用户拒绝 MCP 调用"
                if (token.stopped) return "已停止生成，MCP 未调用"
                val client = McpClient(server, secrets, token)
                activeMcpRef.set(client)
                try {
                    client.initialize()
                    Redactor.redact(client.callTool(tool, args.toString()), secrets)
                        .take(8000)
                } finally {
                    activeMcpRef.compareAndSet(client, null)
                }
            }
            else -> "未知工具：${call.name}"
        }
    }

    fun send() {
        val text = input.trim()
        if (text.isEmpty() && pendingAttachments.isEmpty()) return
        if (streaming) return
        if (aiStore.isWriteBlocked(AiStore.KEY_CHATS)) {
            onNotice("聊天数据此前解密/解析失败，已禁止发送与写回以免覆盖；请导入备份恢复")
            return
        }
        val provider = runCatching { aiStore.loadProvider() }.getOrElse {
            onNotice(it.message ?: "服务商配置读取失败"); return
        }
        if (provider.model.isBlank()) {
            onNotice("请先在设置里添加 AI 服务商并选择模型"); return
        }
        val activeProtocol = runCatching {
            aiStore.loadProviderBook().active()?.protocolKind
        }.getOrNull()
        if (activeProtocol != null && activeProtocol != "openAIChat") {
            onNotice("当前服务商协议（$activeProtocol）尚未接入发送，" +
                "请切换到 OpenAI Chat Completions 服务商")
            return
        }
        val plan = settings.planMode
        // Fresh skill state; Plan mode never locks MCP (zero tool calls).
        // Load failure aborts before anything is appended or sent.
        val freshSkills = try {
            aiStore.loadSkills()
        } catch (error: Exception) {
            onNotice(error.message ?: "技能数据读取失败，已中止发送")
            return
        }
        val skill = freshSkills.firstOrNull { it.id == selectedSkillId && it.enabled }
        // No open conversation: create one and send into it in the same
        // tap instead of silently swallowing the prompt.
        val conv = current ?: newConversation(null)
        if (skill != null && !plan) conv.mcpLockedSkillId = skill.id
        val userMessage = ChatMessage(
            id = UUID.randomUUID().toString(), role = ChatRole.USER,
            content = text, attachments = pendingAttachments)
        conv.messages += userMessage
        if (conv.title == "新聊天" && text.isNotEmpty()) conv.title = text.take(24)
        conv.updatedAt = System.currentTimeMillis()
        input = ""
        pendingAttachments = emptyList()
        val assistant = ChatMessage(
            id = UUID.randomUUID().toString(), role = ChatRole.ASSISTANT, content = "")
        conv.messages += assistant
        conversations = conversations.toMutableList()
        // Force the render snapshot + bottom-lock effect to re-take now,
        // so the user bubble is on screen before the first delta.
        streamTick++
        streaming = true
        lock.onStreamStart()
        persist()

        stopRequested.set(false)
        confirmedThisTurn.set(false)
        val token = StopToken()
        stopTokenRef.set(token)
        val myGeneration = generation.incrementAndGet()

        executor.execute {
            var secrets: List<String> = emptyList()
            var client: OpenAiClient? = null
            val main = android.os.Handler(android.os.Looper.getMainLooper())
            try {
                token.throwIfStopped("发送前")
                secrets = collectSecrets()
                client = OpenAiClient(provider, secrets, token, settings)
                clientRef.set(client)
                // Decrypt/parse failure propagates: never send with a
                // silently emptied persona/memory.
                val persona = aiStore.loadPersona()
                val memory = aiStore.loadMemory()
                val system = Redactor.redact(
                    settings.systemPrompt.trim() + "\n" +
                        PersonaPrompt.build(persona, memory, conv.memoryEnabled, skill),
                    secrets) +
                    (if (settings.replyLanguage != "自动")
                        "\n请用${settings.replyLanguage}回复。\n" else "") +
                    (if (plan) "\n当前为 Plan 模式：只给计划，不调用任何工具、不执行命令。\n" else "") +
                    "\n可用服务器（仅名称与地址，无凭据）：" +
                    servers.joinToString("；") { "${it.displayName} ${it.username}@${it.host}:${it.port}" }
                val history = JSONArray()
                history.put(JSONObject().put("role", "system").put("content", system))
                val historyMessages = conv.messages.dropLast(1)
                val lastUserId = historyMessages.lastOrNull { it.role == ChatRole.USER }?.id
                historyMessages.forEach { msg ->
                    when (msg.role) {
                        ChatRole.USER -> {
                            val parts = JSONArray()
                            val sb = StringBuilder(Redactor.redact(msg.content, secrets))
                            msg.attachments.forEach { att ->
                                sb.append("\n[附件 ${Redactor.redact(att.name, secrets)} " +
                                    "${Redactor.redact(att.note, secrets)}]")
                                if (att.extractedText.isNotEmpty()) {
                                    sb.append("\n")
                                        .append(Redactor.redact(att.extractedText, secrets))
                                }
                                if (att.imageBase64.isNotEmpty() && msg.id != lastUserId) {
                                    sb.append("\n[图片附件已在该轮发送，本轮不重发 base64]")
                                }
                            }
                            parts.put(JSONObject().put("type", "text").put("text", sb.toString()))
                            // Image base64 is sent only with the latest user
                            // message, never resent every round.
                            val images = if (msg.id == lastUserId) {
                                msg.attachments.filter { it.imageBase64.isNotEmpty() }
                            } else emptyList()
                            images.forEach { att ->
                                parts.put(JSONObject().put("type", "image_url")
                                    .put("image_url", JSONObject()
                                        .put("url", "data:image/jpeg;base64,${att.imageBase64}")))
                            }
                            history.put(JSONObject().put("role", "user").put("content", parts))
                        }
                        ChatRole.ASSISTANT -> if (msg.content.isNotEmpty()) {
                            history.put(JSONObject().put("role", "assistant")
                                .put("content", Redactor.redact(msg.content, secrets)))
                        }
                        else -> Unit
                    }
                }
                var toolsJson: String? = null
                if (!plan) {
                    val tools = JSONArray(SSH_TOOLS_JSON)
                    val lockedSkillId = conv.mcpLockedSkillId
                    if (lockedSkillId != null &&
                        freshSkills.any { it.id == lockedSkillId && it.enabled }) {
                        aiStore.loadMcpServers().filter { it.enabled }.forEach { mcp ->
                            token.throwIfStopped("MCP 加载前")
                            runCatching {
                                val c = McpClient(mcp, secrets, token)
                                activeMcpRef.set(c)
                                c.initialize()
                                token.throwIfStopped("MCP 工具清单加载")
                                val mcpTools = JSONArray(c.listToolsOpenAiJson())
                                for (i in 0 until mcpTools.length()) tools.put(mcpTools.get(i))
                            }.onFailure { e ->
                                main.post {
                                    onNotice("MCP ${mcp.name} 连接失败：" +
                                        Redactor.redact(e.message ?: "", secrets))
                                }
                            }
                            activeMcpRef.set(null)
                        }
                    }
                    toolsJson = tools.toString()
                }
                var rounds = 0
                while (rounds < settings.effectiveMaxToolRounds &&
                    !stopRequested.get() && !token.stopped &&
                    generation.get() == myGeneration) {
                    rounds++
                    val calls = client!!.streamChat(history, toolsJson,
                        onDelta = { delta ->
                            main.post {
                                if (generation.get() == myGeneration) {
                                    assistant.content += delta
                                    streamTick++
                                }
                            }
                        },
                        onReasoning = { reasoning ->
                            main.post {
                                if (assistant.processNote.isEmpty()) {
                                    assistant.processNote = "思考中…"
                                }
                                streamTick++
                            }
                        })
                    if (calls.isEmpty() || plan || stopRequested.get() || token.stopped) break
                    val assistantToolMsg = JSONObject()
                        .put("role", "assistant")
                        .put("content", Redactor.redact(assistant.content, secrets))
                    val callArray = JSONArray()
                    calls.forEach { call ->
                        callArray.put(JSONObject().put("id", call.id)
                            .put("type", "function")
                            .put("function", JSONObject().put("name", call.name)
                                .put("arguments",
                                    Redactor.redact(call.argumentsJson, secrets))))
                    }
                    assistantToolMsg.put("tool_calls", callArray)
                    history.put(assistantToolMsg)
                    calls.forEach { call ->
                        main.post {
                            assistant.processNote =
                                (assistant.processNote + "\n工具：${call.name}").trim()
                            streamTick++
                        }
                        val result = runCatching { executeTool(call, conv, token) }
                            .getOrElse {
                                "工具执行失败：" +
                                    Redactor.redact(it.message ?: "", secrets)
                            }
                        history.put(JSONObject().put("role", "tool")
                            .put("tool_call_id", call.id).put("content", result))
                    }
                    assistant.content = ""
                }
                if (assistant.content.isEmpty() && client?.isCancelled() != true &&
                    !stopRequested.get() && !token.stopped) {
                    assistant.content = "（模型无文本输出；若模型不支持工具调用，请换支持 tools 的模型或开 Plan 模式）"
                }
            } catch (error: Throwable) {
                main.post {
                    if (generation.get() == myGeneration) {
                        if (client?.isCancelled() != true && !stopRequested.get() &&
                            !token.stopped) {
                            assistant.content += "\n[错误] " +
                                Redactor.redact(error.message ?: "请求失败", secrets)
                        } else if (assistant.content.isEmpty()) {
                            assistant.content = "（已停止生成）"
                        }
                    }
                }
            } finally {
                main.post {
                    if (generation.get() == myGeneration) {
                        streaming = false
                        lock.onStreamEnd()
                        streamTick++
                        conversations = conversations.toMutableList()
                        persist()
                    }
                }
            }
        }
    }

    Column(modifier = Modifier.fillMaxSize()) {
        loadError?.let { error ->
            Text(
                "⚠ $error",
                color = MaterialTheme.colorScheme.error,
                fontSize = 13.sp,
                modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp)
            )
        }
        GlassBar(
            Modifier.fillMaxWidth()
                .padding(horizontal = GlassTokens.pagePadding, vertical = 6.dp)
        ) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            TextButton(onClick = { showHistory = !showHistory }) {
                Text(if (showHistory) "收起历史" else "历史")
            }
            Text(
                current?.title ?: "AI 聊天",
                fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f),
                maxLines = 1
            )
            FilterChip(
                selected = settings.planMode,
                onClick = {
                    val next = settings.copy(planMode = !settings.planMode)
                    onSettingsChanged(next)
                    runCatching { aiStore.saveSettings(next) }
                },
                label = { Text("Plan") }
            )
            Spacer(Modifier.width(6.dp))
            OutlinedButton(onClick = { newConversation(current?.serverId) }) { Text("新聊天") }
        }
        }

        if (showHistory) {
            HistoryList(
                conversations = conversations,
                servers = servers,
                currentId = currentId,
                protectChats = settings.protectChats,
                onOpen = { conv ->
                    currentId = conv.id
                    selectedSkillId = null
                    showHistory = false
                    lock.onOpenConversation()
                    streamTick++
                },
                onNew = { serverId -> newConversation(serverId) },
                onPin = { conv ->
                    conv.pinned = !conv.pinned
                    conversations = conversations.toMutableList(); persist()
                },
                onDelete = { conv ->
                    conversations = conversations.filter { it.id != conv.id }.toMutableList()
                    if (currentId == conv.id) currentId = null
                    persist()
                }
            )
            HorizontalDivider()
        }

        if (current == null) {
            Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    Text("选择历史聊天，或新建聊天", color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Spacer(Modifier.height(10.dp))
                    Button(onClick = { newConversation(null) }) { Text("新建单独聊天") }
                }
            }
        } else {
            LazyColumn(
                state = listState,
                modifier = Modifier.weight(1f).fillMaxWidth().padding(horizontal = GlassTokens.pagePadding),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                if (visibleMessages.isEmpty()) item(key = "welcome") {
                    Column(
                        Modifier.fillMaxWidth()
                            .glassSurface(GlassTokens.cardShape, GlassLevel.CARD)
                            .padding(GlassTokens.cardPadding)
                    ) {
                        Text("你好，我是 ArgoSSH AI 助手", fontWeight = FontWeight.Bold)
                        Text(
                            "可以问服务器与部署问题、发附件让我识别；" +
                                "执行命令前会先确认，破坏性命令二次确认。" +
                                "已知密钥与凭据形态出站前脱敏；" +
                                "截图内容无法全筛，含密钥/密码的敏感截图请勿发送。",
                            fontSize = 13.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                items(visibleMessages, key = { it.id }) { msg ->
                    MessageBubble(
                        msg = msg,
                        aiName = resolvedAiName,
                        userName = settings.userName.ifEmpty { "我" },
                        aiAvatar = settings.aiAvatarBase64,
                        userAvatar = settings.userAvatarBase64,
                        onLongPress = { messageAction = msg }
                    )
                }
            }
        }

        if (pendingAttachments.isNotEmpty()) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                pendingAttachments.forEach { att ->
                    FilterChip(selected = true, onClick = {
                        pendingAttachments = pendingAttachments - att
                    }, label = { Text("📎 ${att.name} ✕", maxLines = 1) })
                }
            }
        }
        if (skills.any { it.enabled }) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 2.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                Text("技能", fontSize = 13.sp, modifier = Modifier.padding(top = 8.dp))
                skills.filter { it.enabled }.forEach { skill ->
                    FilterChip(
                        selected = selectedSkillId == skill.id,
                        onClick = {
                            selectedSkillId = if (selectedSkillId == skill.id) null else skill.id
                        },
                        label = { Text(skill.name, maxLines = 1) }
                    )
                }
            }
        }
        current?.mcpLockedSkillId?.let { lockedId ->
            val lockedName = skills.firstOrNull { it.id == lockedId }?.name ?: lockedId
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 2.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                FilterChip(
                    selected = true,
                    onClick = {
                        current.mcpLockedSkillId = null
                        conversations = conversations.toMutableList()
                        persist()
                        onNotice("MCP 已解锁，本会话不再调用 MCP 工具")
                    },
                    label = { Text("MCP 已锁定（技能：$lockedName）· 点击解锁", maxLines = 1) }
                )
            }
        }
        GlassBar(
            Modifier.fillMaxWidth()
                .padding(horizontal = GlassTokens.pagePadding, vertical = 8.dp)
        ) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(8.dp),
            verticalAlignment = Alignment.Bottom
        ) {
            OutlinedButton(onClick = {
                attachmentPicker.launch(arrayOf("*/*"))
            }) { Text("附件") }
            Spacer(Modifier.width(8.dp))
            OutlinedTextField(
                value = input,
                onValueChange = { input = it },
                modifier = Modifier.weight(1f).heightIn(max = 140.dp),
                placeholder = { Text("输入消息…") },
                enabled = !streaming
            )
            Spacer(Modifier.width(8.dp))
            if (streaming) {
                Button(onClick = { stopGeneration() }) { Text("停止") }
            } else {
                Button(onClick = { send() }, enabled = current != null) { Text("发送") }
            }
        }
        }
    }

    toolConfirm?.let { confirm ->
        AlertDialog(
            onDismissRequest = {
                confirm.approved.set(false); confirm.latch.countDown(); toolConfirm = null
            },
            title = {
                Text(
                    confirm.title,
                    color = if (confirm.destructive) MaterialTheme.colorScheme.error
                    else MaterialTheme.colorScheme.onSurface
                )
            },
            text = {
                Column(Modifier.verticalScroll(rememberScrollState())) {
                    Text(confirm.message, fontFamily = FontFamily.Monospace, fontSize = 13.sp)
                    if (confirm.destructive && !confirm.secondStep) {
                        Spacer(Modifier.height(8.dp))
                        Text("此操作可能不可恢复，需要二次确认。",
                            color = MaterialTheme.colorScheme.error)
                    }
                }
            },
            confirmButton = {
                Button(onClick = {
                    if (confirm.destructive && !confirm.secondStep) {
                        toolConfirm = confirm.copy(secondStep = true)
                    } else {
                        confirm.approved.set(true); confirm.latch.countDown()
                        toolConfirm = null
                    }
                }) { Text(if (confirm.destructive && !confirm.secondStep) "我已知风险" else "确认执行") }
            },
            dismissButton = {
                TextButton(onClick = {
                    confirm.approved.set(false); confirm.latch.countDown(); toolConfirm = null
                }) { Text("拒绝") }
            }
        )
    }

    messageAction?.let { msg ->
        AlertDialog(
            onDismissRequest = { messageAction = null },
            title = { Text("消息操作") },
            text = { Text("复制、编辑或重试这条消息。编辑/重试会删除它之后的消息。") },
            confirmButton = {
                Column {
                    TextButton(onClick = {
                        copySensitive(context, "argossh-message", msg.content)
                        onNotice("已复制"); messageAction = null
                    }) { Text("复制") }
                    if (msg.role == ChatRole.USER) {
                        TextButton(onClick = {
                            confirmTruncate = msg to false; messageAction = null
                        }) { Text("编辑并重发") }
                        TextButton(onClick = {
                            confirmTruncate = msg to true; messageAction = null
                        }) { Text("重试") }
                    }
                }
            },
            dismissButton = {
                TextButton(onClick = { messageAction = null }) { Text("取消") }
            }
        )
    }

    confirmTruncate?.let { (msg, retry) ->
        val conv = current
        AlertDialog(
            onDismissRequest = { confirmTruncate = null },
            title = { Text(if (retry) "确认重试" else "确认编辑") },
            text = {
                Text("将删除这条消息之后的所有消息" +
                    (if (retry) "并重新发送。" else "，内容填回输入框。") +
                    "已执行过的服务器命令不会被撤销。")
            },
            confirmButton = {
                Button(onClick = {
                    if (streaming) {
                        onNotice("正在生成，先停止再编辑/重试")
                        confirmTruncate = null
                    } else if (conv != null) {
                        val index = conv.messages.indexOf(msg)
                        if (index >= 0) {
                            if (retry) {
                                input = msg.content
                                pendingAttachments = msg.attachments
                                conv.messages.subList(index, conv.messages.size).clear()
                            } else {
                                input = msg.content
                                pendingAttachments = msg.attachments
                                conv.messages.subList(index, conv.messages.size).clear()
                            }
                            conversations = conversations.toMutableList()
                            persist()
                            confirmTruncate = null
                            if (retry) send()
                        }
                    }
                }) { Text("确认") }
            },
            dismissButton = {
                TextButton(onClick = { confirmTruncate = null }) { Text("取消") }
            }
        )
    }
}

@Composable
private fun HistoryList(
    conversations: List<Conversation>,
    servers: List<ServerProfile>,
    currentId: String?,
    protectChats: Boolean,
    onOpen: (Conversation) -> Unit,
    onNew: (String?) -> Unit,
    onPin: (Conversation) -> Unit,
    onDelete: (Conversation) -> Unit
) {
    var collapsed by remember { mutableStateOf<Set<String>>(emptySet()) }
    val groups = remember(conversations, servers) {
        val map = linkedMapOf<String?, MutableList<Conversation>>()
        conversations.sortedWith(
            compareByDescending<Conversation> { it.pinned }
                .thenByDescending { it.updatedAt }
        ).forEach { map.getOrPut(it.serverId) { mutableListOf() } += it }
        map
    }
    LazyColumn(Modifier.fillMaxWidth().heightIn(max = 320.dp).padding(horizontal = GlassTokens.pagePadding), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        item {
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                OutlinedButton(onClick = { onNew(null) }) { Text("＋单独聊天") }
                servers.forEach { server ->
                    OutlinedButton(onClick = { onNew(server.id) }) {
                        Text("＋${server.displayName}", maxLines = 1)
                    }
                }
            }
        }
        groups.forEach { (serverId, list) ->
            val title = if (serverId == null) "单独聊天"
            else servers.firstOrNull { it.id == serverId }?.displayName ?: "已删除服务器"
            item(key = "group-$serverId") {
                TextButton(onClick = {
                    collapsed = if (title in collapsed) collapsed - title else collapsed + title
                }) {
                    Text("${if (title in collapsed) "▶" else "▼"} $title（${list.size}）",
                        fontWeight = FontWeight.Bold)
                }
            }
            if (title !in collapsed) {
                items(list, key = { it.id }) { conv ->
                    Row(
                        Modifier.fillMaxWidth()
                            .glassSurface(GlassTokens.insetShape, GlassLevel.INSET)
                            .padding(horizontal = 12.dp, vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            (if (conv.pinned) "📌 " else "") + conv.title,
                            modifier = Modifier.weight(1f),
                            maxLines = 1,
                            color = if (conv.id == currentId)
                                MaterialTheme.colorScheme.primary
                            else MaterialTheme.colorScheme.onSurface
                        )
                        TextButton(onClick = { onOpen(conv) }) { Text("打开") }
                        TextButton(onClick = { onPin(conv) }) {
                            Text(if (conv.pinned) "取消置顶" else "置顶")
                        }
                        TextButton(
                            onClick = { onDelete(conv) },
                            enabled = !protectChats
                        ) { Text("删除") }
                    }
                }
            }
        }
    }
    if (protectChats) {
        Text("聊天删除保护已开启，删除按钮已禁用（设置里可关）。",
            fontSize = 12.sp, modifier = Modifier.padding(horizontal = 12.dp))
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun MessageBubble(
    msg: ChatMessage,
    aiName: String,
    userName: String,
    aiAvatar: String,
    userAvatar: String,
    onLongPress: () -> Unit
) {
    val isUser = msg.role == ChatRole.USER
    var processExpanded by remember(msg.id) { mutableStateOf(false) }
    Row(
        Modifier.fillMaxWidth(),
        horizontalArrangement = if (isUser) Arrangement.End else Arrangement.Start
    ) {
        if (!isUser) Avatar(aiAvatar, aiName)
        Column(
            Modifier.widthIn(max = 560.dp)
                .padding(horizontal = 6.dp)
                .glassSurface(
                    GlassTokens.bubbleShape,
                    GlassLevel.CARD,
                    tint = if (isUser) {
                        MaterialTheme.colorScheme.primaryContainer
                    } else {
                        MaterialTheme.colorScheme.surface
                    }
                )
                .combinedClickable(onClick = {}, onLongClick = onLongPress)
                .padding(horizontal = 14.dp, vertical = 11.dp)
        ) {
            Text(if (isUser) userName else aiName,
                fontSize = 12.sp, color = MaterialTheme.colorScheme.primary,
                fontWeight = FontWeight.Bold)
            msg.attachments.forEach { att ->
                if (att.imageBase64.isNotEmpty()) {
                    val bitmap = remember(att.imageBase64) {
                        runCatching {
                            val bytes = Base64.decode(att.imageBase64, Base64.DEFAULT)
                            BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
                        }.getOrNull()
                    }
                    if (bitmap != null) {
                        Image(bitmap.asImageBitmap(), contentDescription = att.name,
                            modifier = Modifier.fillMaxWidth().heightIn(max = 260.dp)
                                .clip(RoundedCornerShape(10.dp)),
                            contentScale = ContentScale.FillWidth)
                    }
                }
                Text("📎 ${att.name} · ${att.note}", fontSize = 12.sp)
            }
            if (msg.processNote.isNotEmpty()) {
                TextButton(onClick = { processExpanded = !processExpanded }) {
                    Text(if (processExpanded) "▼ 过程" else "▶ 过程（思考/工具）", fontSize = 12.sp)
                }
                if (processExpanded) {
                    Text(msg.processNote, fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            if (msg.content.isNotEmpty()) {
                MarkdownText(msg.content)
            } else if (!isUser) {
                Text("思考中…", color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        if (isUser) Avatar(userAvatar, userName)
    }
}

@Composable
private fun Avatar(base64: String, name: String) {
    val bitmap = remember(base64) {
        if (base64.isEmpty()) null else runCatching {
            val bytes = Base64.decode(base64, Base64.DEFAULT)
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
        }.getOrNull()
    }
    if (bitmap != null) {
        Image(bitmap.asImageBitmap(), contentDescription = name,
            modifier = Modifier.size(34.dp).clip(CircleShape),
            contentScale = ContentScale.Crop)
    } else {
        Box(
            Modifier.size(34.dp).clip(CircleShape)
                .background(MaterialTheme.colorScheme.primary.copy(alpha = 0.2f)),
            contentAlignment = Alignment.Center
        ) {
            Text(name.take(1).ifEmpty { "?" }, fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.primary)
        }
    }
}

/** Basic Markdown: headings, lists, code fences, inline code/bold/links. */
@Composable
private fun MarkdownText(text: String) {
    // Pre-split into (isCode, block) segments so rendering stays simple.
    val segments = remember(text) {
        val out = mutableListOf<Pair<Boolean, String>>()
        var inCode = false
        val buf = StringBuilder()
        fun flush() {
            if (buf.isNotEmpty()) {
                out += inCode to buf.toString()
                buf.setLength(0)
            }
        }
        text.lines().forEach { line ->
            if (line.trimStart().startsWith("```")) {
                flush()
                inCode = !inCode
            } else {
                buf.append(line).append("\n")
            }
        }
        flush()
        out
    }
    Column {
        segments.forEach { (isCode, block) ->
            if (isCode) {
                Text(block.trimEnd(),
                    fontFamily = FontFamily.Monospace, fontSize = 13.sp,
                    modifier = Modifier.fillMaxWidth()
                        .glassSurface(GlassTokens.insetShape, GlassLevel.INSET)
                        .padding(10.dp))
            } else {
                block.lines().forEach { line ->
                    when {
                        line.startsWith("# ") -> Text(inlineMarkdown(line.drop(2)),
                            fontSize = 19.sp, fontWeight = FontWeight.Bold)
                        line.startsWith("## ") -> Text(inlineMarkdown(line.drop(3)),
                            fontSize = 17.sp, fontWeight = FontWeight.Bold)
                        line.startsWith("### ") -> Text(inlineMarkdown(line.drop(4)),
                            fontSize = 15.sp, fontWeight = FontWeight.Bold)
                        line.trimStart().startsWith("- ") ||
                            line.trimStart().startsWith("* ") ->
                            Text(buildAnnotatedString {
                                append("•  ")
                                append(inlineMarkdown(line.trimStart().drop(2)))
                            })
                        Regex("^\\s*\\d+[.、]\\s+").containsMatchIn(line) ->
                            Text(inlineMarkdown(line.trim()))
                        line.isBlank() -> Spacer(Modifier.height(4.dp))
                        else -> Text(inlineMarkdown(line))
                    }
                }
            }
        }
    }
}

private fun inlineMarkdown(text: String): AnnotatedString = buildAnnotatedString {
    var rest = text
    val pattern = Regex("(\\*\\*[^*]+\\*\\*|`[^`]+`|\\[[^]]+]\\([^)]+\\))")
    while (rest.isNotEmpty()) {
        val match = pattern.find(rest)
        if (match == null) { append(rest); break }
        append(rest.substring(0, match.range.first))
        val token = match.value
        when {
            token.startsWith("**") -> withStyle(SpanStyle(fontWeight = FontWeight.Bold)) {
                append(token.drop(2).dropLast(2))
            }
            token.startsWith("`") -> withStyle(
                SpanStyle(fontFamily = FontFamily.Monospace,
                    background = Color.Black.copy(alpha = 0.08f))) {
                append(token.drop(1).dropLast(1))
            }
            else -> {
                val label = token.substringAfter('[').substringBefore(']')
                withStyle(SpanStyle(textDecoration = TextDecoration.Underline)) {
                    append(label)
                }
            }
        }
        rest = rest.substring(match.range.last + 1)
    }
}

private const val SSH_TOOLS_JSON = """[
 {"type":"function","function":{"name":"ssh_execute",
  "description":"在指定服务器上执行 SSH 命令。执行前用户会看到完整命令与目标并确认。",
  "parameters":{"type":"object","properties":{
    "server":{"type":"string","description":"服务器名称或地址"},
    "command":{"type":"string","description":"要执行的完整命令"}},
   "required":["server","command"]}}},
 {"type":"function","function":{"name":"server_status",
  "description":"查看指定服务器状态（系统/CPU/内存/运行时间），只读探测。",
  "parameters":{"type":"object","properties":{
    "server":{"type":"string","description":"服务器名称或地址"}},
   "required":["server"]}}}
]"""
