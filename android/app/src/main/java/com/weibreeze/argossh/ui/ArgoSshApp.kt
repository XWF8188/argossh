package com.weibreeze.argossh.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.PersistableBundle
import android.os.Looper
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Shapes
import androidx.compose.material3.Surface
import androidx.compose.material3.Typography
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.key
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.weibreeze.argossh.core.CommandBuilder
import com.weibreeze.argossh.core.CommandParser
import com.weibreeze.argossh.core.DeployConfig
import com.weibreeze.argossh.core.DeployInterlocks
import com.weibreeze.argossh.core.LinkExtractor
import com.weibreeze.argossh.core.LatencyResult
import com.weibreeze.argossh.core.ProtocolCatalog
import com.weibreeze.argossh.core.ServerProfile
import com.weibreeze.argossh.core.TcpLatency
import com.weibreeze.argossh.ai.AiSettings
import com.weibreeze.argossh.ai.AiStore
import com.weibreeze.argossh.core.ServerStatus
import com.weibreeze.argossh.core.SshAuthPriority
import com.weibreeze.argossh.core.SshCredentials
import com.weibreeze.argossh.data.ArgoStore
import com.weibreeze.argossh.data.StoreException
import com.weibreeze.argossh.ssh.HostKeyPrompt
import com.weibreeze.argossh.ssh.SshFailure
import com.weibreeze.argossh.ssh.SshRunResult
import com.weibreeze.argossh.ssh.SshService
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

// Screenshot system blue (#007AFF family), matching the iOS blue UI.
// Light mode uses a deeper blue for small-text contrast, dark mode the
// brighter iOS dark blue.
private val Accent = Color(0xFF0066D6)
private val AccentDark = Color(0xFF409CFF)
private val Accent2 = Color(0xFF00A3FF)

// Background stays as originally designed (purple/blue glow); only the
// former purple text, links, selection and button fills turned blue.
private val BackgroundGlow = Color(0xFF7C4DFF)
private val BackgroundGlow2 = Color(0xFF00B0FF)

private enum class Screen { SERVERS, DEPLOY, EDIT, AI, SETTINGS, TERMINAL }

private data class PendingConfirm(
    val title: String,
    val message: String,
    val confirmLabel: String,
    val destructive: Boolean = false,
    val action: () -> Unit
)

private data class WarpChoice(val value: String, val label: String)

private val WarpChoices = listOf(
    WarpChoice("", "不套 WARP（服务器本地 IP 出站）"),
    WarpChoice("s", "Sing-box 套 WARP IPv4+IPv6，Xray 本地 IP"),
    WarpChoice("s4", "Sing-box 套 WARP IPv4，Xray 本地 IP"),
    WarpChoice("s6", "Sing-box 套 WARP IPv6，Xray 本地 IP"),
    WarpChoice("x", "Sing-box 本地 IP，Xray 套 WARP IPv4+IPv6"),
    WarpChoice("x4", "Sing-box 本地 IP，Xray 套 WARP IPv4"),
    WarpChoice("x6", "Sing-box 本地 IP，Xray 套 WARP IPv6"),
    WarpChoice("s4x4", "Sing-box + Xray 同时套 WARP IPv4"),
    WarpChoice("s4x6", "Sing-box 套 WARP IPv4，Xray 套 WARP IPv6"),
    WarpChoice("s6x4", "Sing-box 套 WARP IPv6，Xray 套 WARP IPv4"),
    WarpChoice("s6x6", "Sing-box + Xray 同时套 WARP IPv6"),
    WarpChoice("sx4", "Sing-box 套 WARP IPv4+IPv6，Xray 套 WARP IPv4"),
    WarpChoice("sx6", "Sing-box 套 WARP IPv4+IPv6，Xray 套 WARP IPv6"),
    WarpChoice("s4x", "Sing-box 套 WARP IPv4，Xray 套 WARP IPv4+IPv6"),
    WarpChoice("s6x", "Sing-box 套 WARP IPv6，Xray 套 WARP IPv4+IPv6"),
    WarpChoice("sx", "Sing-box + Xray 同时套 WARP IPv4+IPv6")
)

/** Copy with the Android 13+ sensitive flag so the system clipboard preview
 *  does not show node links / tokens. */
internal fun copySensitive(context: Context, label: String, text: String) {
    val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
    val clip = ClipData.newPlainText(label, text)
    if (Build.VERSION.SDK_INT >= 33) {
        clip.description.extras = PersistableBundle().apply {
            putBoolean("android.content.extra.IS_SENSITIVE", true)
        }
    }
    clipboard.setPrimaryClip(clip)
}

@Composable
fun ArgoSshApp() {
    val context = LocalContext.current
    val store = remember { ArgoStore(context) }
    val aiStore = remember { AiStore(store) }
    var settingsLoadError by remember { mutableStateOf<String?>(null) }
    var settings by remember {
        mutableStateOf(try {
            aiStore.loadSettings()
        } catch (error: Exception) {
            // Surface it and rely on the store write guard: defaults are
            // shown but never written back over the stored settings.
            settingsLoadError = error.message
            AiSettings()
        })
    }
    val systemDark = isSystemInDarkTheme()
    val dark = when (settings.appearance) {
        "dark" -> true
        "light" -> false
        else -> systemDark
    }
    // Liquid glass: translucent surface tiers over the glow background,
    // blue accents and background glow unchanged.
    val scheme = if (dark) {
        darkColorScheme(
            primary = AccentDark, secondary = Accent2,
            background = Color(0xFF101018),
            surface = Color(0xFF23232E),
            surfaceVariant = Color(0xFF2C2C38),
            surfaceContainer = Color(0xFF262633),
            surfaceContainerHigh = Color(0xFF2E2E3C),
            surfaceContainerHighest = Color(0xFF363646),
            outline = Color.White.copy(alpha = 0.28f),
            outlineVariant = Color.White.copy(alpha = 0.16f),
            primaryContainer = AccentDark.copy(alpha = 0.22f),
            secondaryContainer = Accent2.copy(alpha = 0.18f)
        )
    } else {
        lightColorScheme(
            primary = Accent, secondary = Accent2,
            background = Color(0xFFF2F2F7),
            surface = Color(0xFFFFFFFF),
            surfaceVariant = Color(0xFFE9E9F2),
            surfaceContainer = Color(0xFFF7F7FC),
            surfaceContainerHigh = Color(0xFFFFFFFF),
            surfaceContainerHighest = Color(0xFFFFFFFF),
            outline = Color.Black.copy(alpha = 0.22f),
            outlineVariant = Color.Black.copy(alpha = 0.12f),
            primaryContainer = Accent.copy(alpha = 0.14f),
            secondaryContainer = Accent2.copy(alpha = 0.12f)
        )
    }
    MaterialTheme(
        colorScheme = scheme,
        shapes = Shapes(
            extraSmall = RoundedCornerShape(10.dp),
            small = RoundedCornerShape(14.dp),
            medium = RoundedCornerShape(16.dp),
            large = RoundedCornerShape(22.dp),
            extraLarge = RoundedCornerShape(28.dp)
        ),
        typography = Typography(
            headlineMedium = TextStyle(fontSize = 26.sp, fontWeight = FontWeight.Bold),
            titleLarge = TextStyle(fontSize = 20.sp, fontWeight = FontWeight.Bold),
            titleMedium = TextStyle(fontSize = 17.sp, fontWeight = FontWeight.SemiBold),
            bodyLarge = TextStyle(fontSize = 16.sp, lineHeight = 23.sp),
            bodyMedium = TextStyle(fontSize = 14.sp, lineHeight = 20.sp),
            bodySmall = TextStyle(fontSize = 12.sp, lineHeight = 17.sp),
            labelLarge = TextStyle(fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
        )
    ) {
        Surface(modifier = Modifier.fillMaxSize()) {
            Column(Modifier.fillMaxSize()) {
                settingsLoadError?.let { error ->
                    Text(
                        "⚠ $error",
                        color = MaterialTheme.colorScheme.error,
                        modifier = Modifier.fillMaxWidth()
                            .padding(horizontal = 16.dp, vertical = 6.dp))
                }
                ArgoSshRoot(store, aiStore, settings) { settings = it }
            }
        }
    }
}

@Composable
private fun ArgoSshRoot(
    store: ArgoStore,
    aiStore: AiStore,
    settings: AiSettings,
    onSettingsChanged: (AiSettings) -> Unit
) {
    var terminalPrefill by remember { mutableStateOf<String?>(null) }
    // Terminal is a bottom-tab entry of its own; only the deploy-page
    // entry returns to deploy, the tab entry returns to hosts.
    var terminalFromDeploy by remember { mutableStateOf(false) }
    val mainHandler = remember { Handler(Looper.getMainLooper()) }
    val executor = remember { Executors.newFixedThreadPool(2) }
    // Probes run one at a time so host-key prompts can never pile up.
    val probeExecutor = remember { Executors.newSingleThreadExecutor() }

    var servers by remember { mutableStateOf(store.loadServers()) }
    var screen by remember { mutableStateOf(Screen.SERVERS) }
    var aiOpened by remember { mutableStateOf(false) }
    var dataReloadTick by remember { mutableStateOf(0) }
    LaunchedEffect(screen) { if (screen == Screen.AI) aiOpened = true }
    var selectedId by remember { mutableStateOf<String?>(null) }
    var editingId by remember { mutableStateOf<String?>(null) }
    var notice by remember { mutableStateOf("") }

    val statuses = remember { mutableStateMapOf<String, ServerStatus>() }
    val latencies = remember { mutableStateMapOf<String, LatencyResult>() }
    val statusErrors = remember { mutableStateMapOf<String, String>() }
    val probing = remember { mutableStateMapOf<String, Boolean>() }

    // ---- execution state (deploy / maintenance) ----
    var runningTitle by remember { mutableStateOf<String?>(null) }
    var runningServerId by remember { mutableStateOf<String?>(null) }
    var logServerId by remember { mutableStateOf<String?>(null) }
    var interrupted by remember { mutableStateOf(store.interruptedTask()) }
    var logText by remember { mutableStateOf("") }
    var links by remember { mutableStateOf<List<String>>(emptyList()) }
    var pendingConfirm by remember { mutableStateOf<PendingConfirm?>(null) }
    val activeService = remember { arrayOfNulls<SshService>(1) }

    // ---- host key prompt ----
    // Each request gets its own latch/decision and prompts are serialized
    // behind a lock, so approving one server can never release another
    // server's connection with an unseen fingerprint.
    var hostKeyPrompt by remember { mutableStateOf<HostKeyPrompt?>(null) }
    val hostKeyLock = remember { Any() }
    val currentHostKeyLatch = remember { AtomicReference<CountDownLatch?>(null) }
    val currentHostKeyApproved = remember { AtomicReference<AtomicBoolean?>(null) }

    fun resolveHostKey(approved: Boolean) {
        currentHostKeyApproved.get()?.set(approved)
        hostKeyPrompt = null
        currentHostKeyLatch.get()?.countDown()
    }

    fun newSshService(): SshService = SshService(store) { prompt ->
        synchronized(hostKeyLock) {
            val latch = CountDownLatch(1)
            val approved = AtomicBoolean(false)
            currentHostKeyLatch.set(latch)
            currentHostKeyApproved.set(approved)
            mainHandler.post { hostKeyPrompt = prompt }
            // Wait for the user; a timeout counts as rejection, never trust.
            val answered = latch.await(5, TimeUnit.MINUTES)
            currentHostKeyLatch.set(null)
            currentHostKeyApproved.set(null)
            answered && approved.get()
        }
    }

    val pendingLog = remember { StringBuilder() }
    val logFlushScheduled = remember { AtomicBoolean(false) }
    fun appendLog(chunk: String) {
        synchronized(pendingLog) { pendingLog.append(chunk) }
        if (logFlushScheduled.compareAndSet(false, true)) {
            mainHandler.postDelayed({
                logFlushScheduled.set(false)
                val flushed = synchronized(pendingLog) {
                    val text = pendingLog.toString()
                    pendingLog.setLength(0)
                    text
                }
                if (flushed.isNotEmpty()) {
                    val next = logText + flushed
                    logText = if (next.length > 300_000) {
                        "…（日志过长，前段已截断）\n" + next.takeLast(300_000)
                    } else {
                        next
                    }
                }
            }, 200)
        }
    }

    fun probe(server: ServerProfile) {
        if (probing[server.id] == true) return
        if (runningServerId == server.id) return
        val credentials = try {
            store.loadCredentials(server.id)
        } catch (error: StoreException) {
            statusErrors[server.id] = error.message ?: "凭据解密失败"
            return
        }
        if (!credentials.hasPassword && !credentials.hasPrivateKey) {
            statusErrors[server.id] = "尚未保存 SSH 密码或私钥"
            return
        }
        probing[server.id] = true
        probeExecutor.execute {
            // Real TCP connect timing for the card latency slot, before
            // SSH. The probe command sleeps 1s for CPU sampling, so its
            // elapsed time must never stand in for latency. A failed
            // connect means SSH to the same host:port cannot succeed
            // either, so report and stop instead of waiting twice.
            val latency = TcpLatency.measure(server.host, server.port)
            mainHandler.post { latencies[server.id] = latency }
            if (latency !is LatencyResult.Measured) {
                mainHandler.post {
                    statusErrors[server.id] = when (latency) {
                        LatencyResult.Timeout ->
                            "连接 ${server.host}:${server.port} 超时，服务器离线或端口未开放"
                        else ->
                            "无法连接 ${server.host}:${server.port}，服务器离线或端口未开放"
                    }
                    probing[server.id] = false
                }
                return@execute
            }
            val service = newSshService()
            try {
                val result = service.runCommand(
                    server, credentials, ServerStatus.probeCommand,
                    connectTimeoutMillis = 10_000,
                    totalTimeoutMillis = 30_000
                )
                val status = ServerStatus.parse(result.output)
                mainHandler.post {
                    if (result.exitCode != 0 || status.memTotalKb <= 0) {
                        statusErrors[server.id] =
                            "状态探测失败（退出码 ${result.exitCode ?: "未知"}）"
                    } else {
                        statuses[server.id] = status
                        statusErrors.remove(server.id)
                    }
                }
            } catch (error: Throwable) {
                mainHandler.post {
                    statusErrors[server.id] =
                        (error as? SshFailure)?.message ?: "状态探测失败"
                }
            } finally {
                mainHandler.post { probing[server.id] = false }
            }
        }
    }

    fun runRemote(
        server: ServerProfile,
        title: String,
        command: String,
        onSuccess: ((SshRunResult) -> Unit)? = null
    ) {
        if (runningTitle != null) {
            notice = "已有任务在执行，请先等待或断开"
            return
        }
        val credentials = try {
            store.loadCredentials(server.id)
        } catch (error: StoreException) {
            notice = error.message ?: "凭据解密失败"
            return
        }
        runningTitle = title
        runningServerId = server.id
        logServerId = server.id
        logText = ""
        links = emptyList()
        notice = ""
        runCatching { store.markTaskStarted(server.id, title) }
        val service = newSshService()
        activeService[0] = service
        executor.execute {
            try {
                val result = service.runCommand(server, credentials, command) { chunk ->
                    appendLog(chunk)
                }
                mainHandler.post {
                    runningTitle = null
                    runningServerId = null
                    activeService[0] = null
                    runCatching { store.clearTaskMarker() }
                    links = LinkExtractor.extract(result.output)
                    notice = when {
                        result.cancelled -> "$title 已断开，服务器端脚本可能仍在运行"
                        result.exitCode == 0 -> "$title 完成"
                        result.exitCode == null ->
                            "$title 已结束但未收到退出码，结果不确定，请查看节点确认"
                        else -> "$title 结束，退出码 ${result.exitCode}"
                    }
                    if (!result.cancelled && result.exitCode == 0 &&
                        servers.any { it.id == server.id }
                    ) {
                        onSuccess?.invoke(result)
                    }
                }
            } catch (error: Throwable) {
                mainHandler.post {
                    runningTitle = null
                    runningServerId = null
                    activeService[0] = null
                    runCatching { store.clearTaskMarker() }
                    notice = (error as? SshFailure)?.message ?: "$title 失败"
                    appendLog("\n[错误] ${notice}\n")
                }
            }
        }
    }

    BackHandler(enabled = screen in listOf(Screen.DEPLOY, Screen.EDIT, Screen.TERMINAL)) {
        screen = if (screen == Screen.TERMINAL && terminalFromDeploy) {
            Screen.DEPLOY
        } else {
            Screen.SERVERS
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
    ) {
        // Original purple/blue glow, softened into two orbs so the
        // translucent glass cards have something to frost over.
        Box(
            Modifier.size(420.dp).offset(x = (-140).dp, y = (-160).dp)
                .clip(CircleShape)
                .background(
                    Brush.radialGradient(
                        listOf(BackgroundGlow.copy(alpha = 0.34f), Color.Transparent)
                    )
                )
        )
        Box(
            Modifier.size(460.dp).offset(x = 160.dp, y = 420.dp)
                .clip(CircleShape)
                .background(
                    Brush.radialGradient(
                        listOf(BackgroundGlow2.copy(alpha = 0.28f), Color.Transparent)
                    )
                )
        )
        Column(
            modifier = Modifier
                .fillMaxSize()
                .statusBarsPadding()
                .navigationBarsPadding()
                .imePadding()
        ) {
            Header(
                title = when (screen) {
                    Screen.SERVERS -> "服务器"
                    Screen.DEPLOY ->
                        servers.firstOrNull { it.id == selectedId }?.displayName ?: "部署"
                    Screen.EDIT -> if (editingId == null) "添加服务器" else "编辑服务器"
                    Screen.AI -> "会话"
                    Screen.SETTINGS -> "设置"
                    Screen.TERMINAL -> "终端"
                },
                subtitle = when (screen) {
                    Screen.SERVERS -> "Android v1.0.16 · 全量复刻 iOS"
                    Screen.DEPLOY -> "协议部署 · 预设按服务器隔离"
                    Screen.EDIT -> "凭据加密保存在本机"
                    Screen.AI -> "流式输出 · 锁底跟随 · 附件真实识别"
                    Screen.SETTINGS -> "服务商 · 人格 · 记忆 · 技能/MCP · 备份"
                    Screen.TERMINAL -> "SSH 交互终端"
                },
                showBack = screen in listOf(Screen.DEPLOY, Screen.EDIT) ||
                    (screen == Screen.TERMINAL && terminalFromDeploy),
                onBack = {
                    screen = if (screen == Screen.TERMINAL && terminalFromDeploy) {
                        Screen.DEPLOY
                    } else {
                        Screen.SERVERS
                    }
                }
            )
            if (notice.isNotEmpty()) {
                Box(
                    Modifier.fillMaxWidth()
                        .padding(horizontal = GlassTokens.pagePadding, vertical = 4.dp)
                        .glassSurface(GlassTokens.insetShape, GlassLevel.INSET)
                        .padding(horizontal = 14.dp, vertical = 9.dp)
                ) {
                    Text(notice, color = MaterialTheme.colorScheme.primary,
                        style = MaterialTheme.typography.bodyMedium)
                }
            }
            store.lastLoadError?.let { loadError ->
                Box(
                    Modifier.fillMaxWidth()
                        .padding(horizontal = GlassTokens.pagePadding, vertical = 4.dp)
                        .glassSurface(GlassTokens.insetShape, GlassLevel.INSET)
                        .padding(horizontal = 14.dp, vertical = 9.dp)
                ) {
                    Text(loadError, color = MaterialTheme.colorScheme.error,
                        style = MaterialTheme.typography.bodyMedium)
                }
            }
            interrupted?.let { (serverId, title) ->
                if (runningTitle == null) {
                    SectionCard("上次任务可能被中断") {
                        val name = servers.firstOrNull { it.id == serverId }
                            ?.displayName ?: "已删除的服务器"
                        Text(
                            "「$name」的「$title」在 App 被关闭/杀掉前未确认完成，" +
                                "服务器端脚本生死不明。重复部署前请先查看节点确认。"
                        )
                        Spacer(Modifier.height(8.dp))
                        OutlinedButton(onClick = {
                            runCatching { store.clearTaskMarker() }
                            interrupted = null
                        }) { Text("知道了") }
                    }
                }
            }
            // Main content takes the remaining height so the bottom
            // three-tab row stays visible; a fillMaxSize child (server
            // list, settings, deploy) must not push it off screen.
            // On the AI tab the kept-mounted AiChatScreen box below
            // owns the weight instead, so this box collapses to zero.
            Box(
                if (screen == Screen.AI) {
                    Modifier.height(0.dp).fillMaxWidth()
                } else {
                    Modifier.weight(1f).fillMaxWidth()
                }
            ) {
            when (screen) {
                Screen.SERVERS -> ServerList(
                    servers = servers,
                    statuses = statuses,
                    latencies = latencies,
                    errors = statusErrors,
                    probing = probing,
                    onAdd = {
                        editingId = null
                        screen = Screen.EDIT
                    },
                    onOpen = { server ->
                        selectedId = server.id
                        screen = Screen.DEPLOY
                    },
                    onEdit = { server ->
                        editingId = server.id
                        screen = Screen.EDIT
                    },
                    onProbe = { probe(it) },
                    onProbeAll = { servers.forEach { probe(it) } }
                )
                Screen.EDIT -> {
                    val existing = servers.firstOrNull { it.id == editingId }
                    key(editingId ?: "new") {
                    ServerEditor(
                        existing = existing,
                        initialCredentials = existing?.let {
                            runCatching { store.loadCredentials(it.id) }
                                .getOrElse { error ->
                                    notice = error.message ?: "凭据解密失败"
                                    SshCredentials()
                                }
                        } ?: SshCredentials(),
                        onCancel = { screen = Screen.SERVERS },
                        onSave = { profile, credentials ->
                            fun doSave() {
                                val next = if (existing == null) {
                                    servers + profile
                                } else {
                                    servers.map {
                                        if (it.id == profile.id) profile else it
                                    }
                                }
                                try {
                                    store.saveServersAndCredentials(
                                        next, profile.id, credentials
                                    )
                                    servers = next
                                    notice = "服务器已保存"
                                    screen = Screen.SERVERS
                                    probe(profile)
                                } catch (error: StoreException) {
                                    notice = error.message ?: "保存失败"
                                }
                            }
                            val identityChanged = existing != null &&
                                (existing.host != profile.host ||
                                    existing.port != profile.port ||
                                    existing.username != profile.username)
                            if (identityChanged) {
                                pendingConfirm = PendingConfirm(
                                    title = "服务器身份已变更",
                                    message = "地址/端口/用户名已修改。原凭据与部署预设" +
                                        "（含 UUID、订阅密码、Argo Token）会沿用到新主机，" +
                                        "主机指纹将重新确认。确定保存？",
                                    confirmLabel = "确定保存"
                                ) { doSave() }
                            } else {
                                doSave()
                            }
                        },
                        onDelete = existing?.let { target ->
                            {
                                if (runningServerId == target.id) {
                                    notice = "该服务器正在执行任务，先断开或等它结束再删除"
                                } else pendingConfirm = PendingConfirm(
                                    title = "删除服务器",
                                    message = "删除「${target.displayName}」及其本机凭据和部署预设？服务器上的节点不受影响。",
                                    confirmLabel = "删除",
                                    destructive = true
                                ) {
                                    servers = servers.filter { it.id != target.id }
                                    runCatching {
                                        store.saveServers(servers)
                                        store.deleteCredentials(target.id)
                                        store.deletePreset(target)
                                    }
                                    if (servers.none {
                                            it.host == target.host && it.port == target.port
                                        }
                                    ) {
                                        store.forgetHostKey(target.host, target.port)
                                    }
                                    statuses.remove(target.id)
                                    latencies.remove(target.id)
                                    statusErrors.remove(target.id)
                                    notice = "服务器已删除"
                                    screen = Screen.SERVERS
                                }
                            }
                        },
                        onForgetHostKey = existing?.let { target ->
                            {
                                pendingConfirm = PendingConfirm(
                                    title = "重新信任主机密钥",
                                    message = "清除已记录的主机指纹？下次连接会重新弹出首次信任确认。",
                                    confirmLabel = "清除指纹"
                                ) {
                                    store.forgetHostKey(target.host, target.port)
                                    notice = "主机指纹已清除，下次连接重新确认"
                                }
                            }
                        }
                    )
                    }
                }
                Screen.DEPLOY -> {
                    val server = servers.firstOrNull { it.id == selectedId }
                    if (server == null) {
                        Text("服务器不存在", modifier = Modifier.padding(16.dp))
                    } else {
                        key(server.id) {
                        DeployScreen(
                            server = server,
                            store = store,
                            status = statuses[server.id],
                            statusError = statusErrors[server.id],
                            probing = probing[server.id] == true,
                            onProbe = { probe(server) },
                            runningTitle = runningTitle,
                            logText = if (logServerId == server.id) logText else "",
                            links = if (logServerId == server.id) links else emptyList(),
                            onCancelRun = {
                                resolveHostKey(false)
                                activeService[0]?.cancel()
                            },
                            onConfirm = { pendingConfirm = it },
                            onRun = { title, command, onSuccess ->
                                runRemote(server, title, command, onSuccess)
                            },
                            onNotice = { notice = it },
                            onOpenTerminal = { prefill ->
                                terminalPrefill = prefill
                                terminalFromDeploy = true
                                screen = Screen.TERMINAL
                            }
                        )
                        }
                    }
                }
                // AI screen is kept mounted below (zero height when
                // hidden) so switching tabs never destroys streaming
                // state or orphans a tool-confirmation latch.
                Screen.AI -> Unit
                Screen.SETTINGS -> SettingsScreen(
                    store = store,
                    aiStore = aiStore,
                    servers = servers,
                    settings = settings,
                    onSettingsChanged = onSettingsChanged,
                    onNotice = { notice = it },
                    onDataRestored = {
                        servers = store.loadServers()
                        runCatching { aiStore.loadSettings() }
                            .onSuccess { onSettingsChanged(it) }
                        // Force AI chat + settings screens to reload from
                        // the store; stale in-memory state must not
                        // overwrite restored data on the next persist.
                        dataReloadTick++
                        notice = "备份已导入，数据已刷新"
                    },
                    reloadTick = dataReloadTick
                )
                Screen.TERMINAL -> {
                    val server = servers.firstOrNull { it.id == selectedId }
                    if (server == null) {
                        Column(
                            Modifier.fillMaxSize()
                                .verticalScroll(rememberScrollState())
                        ) {
                            SectionCard("选择服务器打开终端") {
                                if (servers.isEmpty()) {
                                    Text(
                                        "还没有服务器。先到「服务器」添加一台，" +
                                            "再回来打开终端。",
                                        color = MaterialTheme.colorScheme
                                            .onSurfaceVariant
                                    )
                                    Spacer(Modifier.height(10.dp))
                                    Button(onClick = { screen = Screen.SERVERS }) {
                                        Text("去添加服务器")
                                    }
                                } else {
                                    servers.forEach { candidate ->
                                        Row(
                                            Modifier.fillMaxWidth()
                                                .padding(vertical = 4.dp)
                                                .glassSurface(
                                                    GlassTokens.insetShape,
                                                    GlassLevel.INSET
                                                )
                                                .clickable {
                                                    selectedId = candidate.id
                                                    terminalPrefill = null
                                                }
                                                .padding(
                                                    horizontal = 14.dp,
                                                    vertical = 12.dp
                                                ),
                                            verticalAlignment =
                                                Alignment.CenterVertically
                                        ) {
                                            Column(Modifier.weight(1f)) {
                                                Text(
                                                    candidate.displayName,
                                                    style = MaterialTheme
                                                        .typography.titleMedium
                                                )
                                                Text(
                                                    "${candidate.username}@" +
                                                        "${candidate.host}:" +
                                                        "${candidate.port}",
                                                    style = MaterialTheme
                                                        .typography.bodySmall,
                                                    color = MaterialTheme
                                                        .colorScheme
                                                        .onSurfaceVariant
                                                )
                                            }
                                            Text(
                                                "打开 ›",
                                                color = MaterialTheme
                                                    .colorScheme.primary,
                                                style = MaterialTheme
                                                    .typography.labelLarge
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    } else {
                        key(server.id + (terminalPrefill ?: "")) {
                            TerminalScreen(
                                server = server,
                                store = store,
                                newSshService = { newSshService() },
                                prefillCommand = terminalPrefill,
                                onBack = {
                                    screen = if (terminalFromDeploy) {
                                        Screen.DEPLOY
                                    } else {
                                        Screen.SERVERS
                                    }
                                },
                                onNotice = { notice = it }
                            )
                        }
                    }
                }
            }
            }
            if (aiOpened) {
                Box(
                    if (screen == Screen.AI) {
                        Modifier.weight(1f).fillMaxWidth()
                    } else {
                        Modifier.height(0.dp).fillMaxWidth()
                    }
                ) {
                    AiChatScreen(
                        store = store,
                        aiStore = aiStore,
                        servers = servers,
                        settings = settings,
                        onSettingsChanged = onSettingsChanged,
                        newSshService = { newSshService() },
                        onNotice = { notice = it },
                        reloadTick = dataReloadTick
                    )
                }
            }
            // Bottom four entries in a floating glass bar:
            // terminal / servers / sessions / settings.
            if (screen in listOf(
                    Screen.TERMINAL, Screen.SERVERS, Screen.AI, Screen.SETTINGS
                )
            ) {
                GlassBar(
                    Modifier.fillMaxWidth()
                        .padding(horizontal = GlassTokens.pagePadding, vertical = 10.dp)
                ) {
                    Row(
                        Modifier.fillMaxWidth().padding(5.dp),
                        horizontalArrangement = Arrangement.spacedBy(5.dp)
                    ) {
                        listOf(
                            Screen.TERMINAL to "⌨ 终端",
                            Screen.SERVERS to "🖥 服务器",
                            Screen.AI to "💬 会话",
                            Screen.SETTINGS to "⚙ 设置"
                        ).forEach { (tab, label) ->
                            val selected = screen == tab
                            Box(
                                Modifier.weight(1f)
                                    .clip(GlassTokens.pillShape)
                                    .background(
                                        if (selected) {
                                            MaterialTheme.colorScheme.primary
                                                .copy(alpha = 0.18f)
                                        } else {
                                            Color.Transparent
                                        }
                                    )
                                    .clickable {
                                        if (tab == Screen.TERMINAL) {
                                            terminalFromDeploy = false
                                            terminalPrefill = null
                                        }
                                        screen = tab
                                    }
                                    .padding(vertical = 10.dp),
                                contentAlignment = Alignment.Center
                            ) {
                                Text(
                                    label,
                                    style = MaterialTheme.typography.labelLarge,
                                    color = if (selected) {
                                        MaterialTheme.colorScheme.primary
                                    } else {
                                        MaterialTheme.colorScheme.onSurfaceVariant
                                    }
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    pendingConfirm?.let { pending ->
        AlertDialog(
            onDismissRequest = { pendingConfirm = null },
            title = { Text(pending.title) },
            text = { Text(pending.message) },
            confirmButton = {
                TextButton(onClick = {
                    pendingConfirm = null
                    pending.action()
                }) {
                    Text(
                        pending.confirmLabel,
                        color = if (pending.destructive) {
                            MaterialTheme.colorScheme.error
                        } else {
                            MaterialTheme.colorScheme.primary
                        }
                    )
                }
            },
            dismissButton = {
                TextButton(onClick = { pendingConfirm = null }) { Text("取消") }
            }
        )
    }

    hostKeyPrompt?.let { prompt ->
        AlertDialog(
            onDismissRequest = { resolveHostKey(false) },
            title = {
                Text(if (prompt.changed) "主机密钥已变化" else "首次连接确认")
            },
            text = {
                Column {
                    Text(
                        if (prompt.changed) {
                            "服务器主机密钥与已记录指纹不一致。可能是重装系统或密钥轮换，也可能是中间人攻击。确认无误后再信任新指纹。"
                        } else {
                            "请核对服务器主机指纹，确认无误后信任并保存。"
                        }
                    )
                    Spacer(Modifier.height(8.dp))
                    Text("${prompt.host}:${prompt.port} · ${prompt.algorithm}")
                    if (prompt.changed && prompt.knownFingerprint != null) {
                        Text("已记录指纹：", fontSize = 13.sp)
                        SelectionContainer {
                            Text(
                                prompt.knownFingerprint,
                                fontFamily = FontFamily.Monospace,
                                fontSize = 13.sp
                            )
                        }
                        Text("新指纹：", fontSize = 13.sp)
                    }
                    SelectionContainer {
                        Text(
                            prompt.fingerprint,
                            fontFamily = FontFamily.Monospace,
                            fontSize = 13.sp
                        )
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = { resolveHostKey(true) }) {
                    Text(if (prompt.changed) "信任新指纹" else "信任并连接")
                }
            },
            dismissButton = {
                TextButton(onClick = { resolveHostKey(false) }) { Text("拒绝") }
            }
        )
    }

    LaunchedEffect(Unit) {
        servers.forEach { probe(it) }
    }
}

@Composable
private fun Header(title: String, subtitle: String, showBack: Boolean, onBack: () -> Unit) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = GlassTokens.pagePadding, vertical = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        if (showBack) {
            Box(
                Modifier.glassSurface(GlassTokens.pillShape, GlassLevel.INSET)
                    .clickable { onBack() }
                    .padding(horizontal = 14.dp, vertical = 8.dp)
            ) {
                Text(
                    "‹ 返回",
                    color = MaterialTheme.colorScheme.primary,
                    style = MaterialTheme.typography.labelLarge
                )
            }
        }
        Column {
            Text(title, style = MaterialTheme.typography.headlineMedium)
            Text(
                subtitle,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                style = MaterialTheme.typography.bodySmall
            )
        }
    }
}

@Composable
private fun SectionCard(title: String, content: @Composable () -> Unit) {
    GlassCard(
        modifier = Modifier.padding(
            horizontal = GlassTokens.pagePadding,
            vertical = GlassTokens.cardGap / 2
        )
    ) {
        Text(title, style = MaterialTheme.typography.titleMedium)
        Spacer(Modifier.height(GlassTokens.rowGap))
        content()
    }
}

@Composable
private fun ServerList(
    servers: List<ServerProfile>,
    statuses: Map<String, ServerStatus>,
    latencies: Map<String, LatencyResult>,
    errors: Map<String, String>,
    probing: Map<String, Boolean>,
    onAdd: () -> Unit,
    onOpen: (ServerProfile) -> Unit,
    onEdit: (ServerProfile) -> Unit,
    onProbe: (ServerProfile) -> Unit,
    onProbeAll: () -> Unit
) {
    LazyColumn(modifier = Modifier.fillMaxSize()) {
        item {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 6.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Button(onClick = onAdd, modifier = Modifier.weight(1f)) {
                    Text("添加服务器")
                }
                OutlinedButton(
                    onClick = onProbeAll,
                    enabled = servers.isNotEmpty(),
                    modifier = Modifier.weight(1f)
                ) { Text("刷新全部状态") }
            }
        }
        if (servers.isEmpty()) {
            item {
                SectionCard("还没有服务器") {
                    Text("添加一台 VPS 后，即可查看状态、选择协议并一键部署。SSH 密码和私钥只加密保存在本机。")
                }
            }
        }
        items(servers, key = { it.id }) { server ->
            ServerCard(
                server = server,
                status = statuses[server.id],
                latency = latencies[server.id],
                error = errors[server.id],
                probing = probing[server.id] == true,
                onOpen = { onOpen(server) },
                onEdit = { onEdit(server) },
                onProbe = { onProbe(server) }
            )
        }
        item { Spacer(Modifier.height(24.dp)) }
    }
}

/**
 * Server list card (Wentao 2027-01-01 layout): left column name over
 * address, right column status dot + label over latency, both columns
 * top-aligned so long names/addresses ellipsize instead of squeezing
 * the status column. Whole card opens deploy, long-press edits; the
 * action row keeps the explicit entries. Latency is a real TCP
 * connect timing measured during the status probe (see TcpLatency);
 * before the first probe, and on timeout/failure, the slot shows a
 * fixed placeholder so the card height never jumps.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ServerCard(
    server: ServerProfile,
    status: ServerStatus?,
    latency: LatencyResult?,
    error: String?,
    probing: Boolean,
    onOpen: () -> Unit,
    onEdit: () -> Unit,
    onProbe: () -> Unit
) {
    val (dotColor, statusText) = when {
        probing -> Color(0xFFF2C94C) to "探测中"
        status != null -> Color(0xFF34C759) to "在线"
        error != null -> MaterialTheme.colorScheme.error to "离线"
        else -> MaterialTheme.colorScheme.onSurfaceVariant to "未探测"
    }
    GlassCard(
        modifier = Modifier
            .padding(
                horizontal = GlassTokens.pagePadding,
                vertical = GlassTokens.cardGap / 2
            )
            .combinedClickable(onClick = onOpen, onLongClick = onEdit)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            verticalAlignment = Alignment.Top
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    server.displayName,
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
                Spacer(Modifier.height(3.dp))
                Text(
                    "${server.username}@${server.host}:${server.port}",
                    style = MaterialTheme.typography.bodySmall,
                    fontFamily = FontFamily.Monospace,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
            Column(
                modifier = Modifier.width(76.dp),
                horizontalAlignment = Alignment.End
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    Box(
                        Modifier
                            .size(10.dp)
                            .clip(CircleShape)
                            .background(dotColor)
                    )
                    Text(
                        statusText,
                        style = MaterialTheme.typography.labelLarge,
                        maxLines = 1
                    )
                }
                Spacer(Modifier.height(3.dp))
                Text(
                    latency?.cardText ?: "延迟 — ms",
                    style = MaterialTheme.typography.bodySmall,
                    fontFamily = FontFamily.Monospace,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    textAlign = TextAlign.End,
                    maxLines = 1
                )
            }
        }
        Spacer(Modifier.height(GlassTokens.rowGap))
        when {
            probing -> Row(verticalAlignment = Alignment.CenterVertically) {
                CircularProgressIndicator(modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(8.dp))
                Text("正在探测状态…")
            }
            status != null -> StatusSummary(status)
            error != null -> Text(error, color = MaterialTheme.colorScheme.error)
            else -> Text(
                "尚未探测",
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
        Spacer(Modifier.height(10.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button(onClick = onOpen) { Text("部署") }
            OutlinedButton(onClick = onProbe) { Text("刷新") }
            OutlinedButton(onClick = onEdit) { Text("编辑") }
        }
    }
}

@Composable
private fun StatusSummary(status: ServerStatus) {
    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
        if (status.osName.isNotEmpty()) Text(status.osName)
        Text(
            "运行 ${status.uptimeText} · 负载 %.2f / %.2f / %.2f".format(
                status.load1, status.load5, status.load15
            )
        )
        Text(
            "CPU %.0f%%（%d 核） · 内存 %s / %s（%.0f%%）".format(
                status.cpuPercent,
                status.cores,
                ServerStatus.formatKb(status.memUsedKb),
                ServerStatus.formatKb(status.memTotalKb),
                status.memPercent
            )
        )
        Text(
            "硬盘 %s / %s（%.0f%%）".format(
                ServerStatus.formatKb(status.diskUsedKb),
                ServerStatus.formatKb(status.diskTotalKb),
                status.diskPercent
            )
        )
        Text(
            "网络 ↓%s/s ↑%s/s · 累计 ↓%s ↑%s".format(
                ServerStatus.formatBytes(status.netRxBytesPerSec),
                ServerStatus.formatBytes(status.netTxBytesPerSec),
                ServerStatus.formatBytes(status.netRxTotalBytes.toDouble()),
                ServerStatus.formatBytes(status.netTxTotalBytes.toDouble())
            )
        )
    }
}

@Composable
private fun LabeledField(
    label: String,
    value: String,
    onValueChange: (String) -> Unit,
    modifier: Modifier = Modifier,
    placeholder: String = "",
    enabled: Boolean = true,
    singleLine: Boolean = true,
    keyboardType: KeyboardType = KeyboardType.Text,
    password: Boolean = false,
    minLines: Int = 1
) {
    var visible by remember { mutableStateOf(false) }
    Column(modifier = modifier) {
        Text(label, fontSize = 13.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
        OutlinedTextField(
            value = value,
            onValueChange = onValueChange,
            modifier = Modifier.fillMaxWidth(),
            placeholder = { if (placeholder.isNotEmpty()) Text(placeholder) },
            enabled = enabled,
            singleLine = singleLine,
            minLines = minLines,
            keyboardOptions = KeyboardOptions(
                keyboardType = if (password) KeyboardType.Password else keyboardType
            ),
            visualTransformation = if (password && !visible) {
                PasswordVisualTransformation()
            } else {
                VisualTransformation.None
            },
            trailingIcon = if (password) {
                {
                    TextButton(onClick = { visible = !visible }) {
                        Text(if (visible) "隐藏" else "显示")
                    }
                }
            } else {
                null
            }
        )
    }
}

@Composable
private fun ServerEditor(
    existing: ServerProfile?,
    initialCredentials: SshCredentials,
    onCancel: () -> Unit,
    onSave: (ServerProfile, SshCredentials) -> Unit,
    onDelete: (() -> Unit)?,
    onForgetHostKey: (() -> Unit)?
) {
    var name by remember { mutableStateOf(existing?.name ?: "") }
    var host by remember { mutableStateOf(existing?.host ?: "") }
    var port by remember { mutableStateOf((existing?.port ?: 22).toString()) }
    var username by remember { mutableStateOf(existing?.username ?: "root") }
    var priority by remember {
        mutableStateOf(existing?.authPriority ?: SshAuthPriority.PRIVATE_KEY_FIRST)
    }
    var password by remember { mutableStateOf(initialCredentials.password) }
    var privateKey by remember { mutableStateOf(initialCredentials.privateKey) }
    var passphrase by remember { mutableStateOf(initialCredentials.privateKeyPassphrase) }
    var error by remember { mutableStateOf("") }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
    ) {
        SectionCard("服务器") {
            LabeledField("名称（可选）", name, { name = it }, placeholder = "如：荷兰 VPS")
            Spacer(Modifier.height(10.dp))
            LabeledField("地址 / 域名", host, { host = it }, placeholder = "1.2.3.4 或 example.com")
            Spacer(Modifier.height(10.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                LabeledField(
                    "SSH 端口", port, { port = it.filter(Char::isDigit) },
                    modifier = Modifier.weight(1f),
                    keyboardType = KeyboardType.Number
                )
                LabeledField(
                    "用户名", username, { username = it },
                    modifier = Modifier.weight(1f)
                )
            }
        }
        SectionCard("登录方式") {
            Text("优先顺序（失败自动回退到另一种）", fontSize = 13.sp)
            Row(verticalAlignment = Alignment.CenterVertically) {
                RadioButton(
                    selected = priority == SshAuthPriority.PRIVATE_KEY_FIRST,
                    onClick = { priority = SshAuthPriority.PRIVATE_KEY_FIRST }
                )
                Text("私钥优先")
                Spacer(Modifier.width(16.dp))
                RadioButton(
                    selected = priority == SshAuthPriority.PASSWORD_FIRST,
                    onClick = { priority = SshAuthPriority.PASSWORD_FIRST }
                )
                Text("密码优先")
            }
            Spacer(Modifier.height(8.dp))
            LabeledField("SSH 密码", password, { password = it }, password = true)
            Spacer(Modifier.height(10.dp))
            LabeledField(
                "私钥（OpenSSH / PEM 全文，可选）", privateKey, { privateKey = it },
                placeholder = "-----BEGIN OPENSSH PRIVATE KEY-----",
                singleLine = false, minLines = 4, password = true
            )
            Spacer(Modifier.height(10.dp))
            LabeledField("私钥口令（可选）", passphrase, { passphrase = it }, password = true)
            Spacer(Modifier.height(8.dp))
            Text(
                "密码、私钥与口令经 Android Keystore 加密后保存在本机，不进入日志。",
                fontSize = 13.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
        if (error.isNotEmpty()) {
            Text(
                error,
                color = MaterialTheme.colorScheme.error,
                modifier = Modifier.padding(horizontal = 16.dp)
            )
        }
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(16.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            OutlinedButton(onClick = onCancel, modifier = Modifier.weight(1f)) {
                Text("取消")
            }
            Button(
                modifier = Modifier.weight(1f),
                onClick = {
                    val profile = ServerProfile(
                        id = existing?.id ?: UUID.randomUUID().toString(),
                        name = name.trim(),
                        host = host.trim(),
                        port = port.toIntOrNull() ?: 0,
                        username = username.trim(),
                        authPriority = priority
                    )
                    val credentials = SshCredentials(password, privateKey, passphrase)
                    error = profile.validationError()
                        ?: if (!credentials.hasPassword && !credentials.hasPrivateKey) {
                            "至少填写 SSH 密码或私钥"
                        } else {
                            ""
                        }
                    if (error.isEmpty()) onSave(profile, credentials)
                }
            ) { Text("保存") }
        }
        if (onForgetHostKey != null || onDelete != null) {
            SectionCard("危险区") {
                if (onForgetHostKey != null) {
                    OutlinedButton(onClick = onForgetHostKey) { Text("清除主机指纹") }
                    Spacer(Modifier.height(8.dp))
                }
                if (onDelete != null) {
                    Button(onClick = onDelete) { Text("删除服务器") }
                }
            }
        }
        Spacer(Modifier.height(24.dp))
    }
}

@Composable
private fun DeployScreen(
    server: ServerProfile,
    store: ArgoStore,
    status: ServerStatus?,
    statusError: String?,
    probing: Boolean,
    onProbe: () -> Unit,
    runningTitle: String?,
    logText: String,
    links: List<String>,
    onCancelRun: () -> Unit,
    onConfirm: (PendingConfirm) -> Unit,
    onRun: (String, String, ((SshRunResult) -> Unit)?) -> Unit,
    onNotice: (String) -> Unit,
    onOpenTerminal: (String?) -> Unit = {}
) {
    val context = LocalContext.current
    // Preset is loaded for this server only; saving is guarded by loadedFor so
    // switching servers can never write one server's preset over another's.
    var config by remember { mutableStateOf(DeployConfig()) }
    var loadedFor by remember { mutableStateOf<String?>(null) }
    var repMode by remember { mutableStateOf(false) }
    var commandDraft by remember { mutableStateOf("") }
    var lastGenerated by remember { mutableStateOf("") }
    var parseMessage by remember { mutableStateOf("") }
    var showWarpPicker by remember { mutableStateOf(false) }
    var showArgoPicker by remember { mutableStateOf(false) }

    fun generated(cfg: DeployConfig, rep: Boolean): String =
        CommandBuilder.deployCommand(cfg) + if (rep) " rep" else ""

    fun applyConfig(next: DeployConfig) {
        val normalized = DeployInterlocks.normalized(next)
        config = normalized
        if (loadedFor == server.id) {
            try {
                store.savePreset(server, normalized)
            } catch (error: StoreException) {
                onNotice(error.message ?: "预设保存失败")
            }
        }
        if (commandDraft == lastGenerated || commandDraft.isEmpty()) {
            val text = generated(normalized, repMode)
            commandDraft = text
            lastGenerated = text
        }
    }

    fun update(transform: (DeployConfig) -> DeployConfig) {
        applyConfig(transform(config.deepCopy()))
    }

    LaunchedEffect(server.id) {
        val preset = try {
            store.loadPreset(server)
        } catch (error: StoreException) {
            parseMessage = error.message ?: "部署预设解密失败"
            onNotice(parseMessage)
            return@LaunchedEffect
        }
        config = preset
        loadedFor = server.id
        // Write the normalized preset back on first load so a legacy
        // multi-open / mismatched / unlinked preset is unified in
        // storage too, not just in memory.
        try {
            store.savePreset(server, preset)
        } catch (error: StoreException) {
            onNotice(error.message ?: "预设保存失败")
        }
        repMode = false
        val text = generated(preset, false)
        commandDraft = text
        lastGenerated = text
        parseMessage = ""
    }

    val problems = CommandBuilder.validate(config)
    val manuallyEdited = commandDraft != lastGenerated
    val running = runningTitle != null

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
    ) {
        SectionCard("服务器状态") {
            Text(
                "${server.username}@${server.host}:${server.port}",
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            Spacer(Modifier.height(6.dp))
            when {
                probing -> Row(verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(8.dp))
                    Text("正在探测状态…")
                }
                status != null -> StatusSummary(status)
                statusError != null -> Text(
                    statusError, color = MaterialTheme.colorScheme.error
                )
                else -> Text("尚未探测")
            }
            Spacer(Modifier.height(8.dp))
            OutlinedButton(onClick = onProbe, enabled = !probing) { Text("刷新状态") }
        }

        SectionCard("协议（端口留空为随机）") {
            listOf("Xray", "Sing-box").forEach { group ->
                Column(
                    Modifier.fillMaxWidth()
                        .glassSurface(GlassTokens.insetShape, GlassLevel.INSET)
                        .padding(horizontal = 12.dp, vertical = 10.dp)
                ) {
                Text(group, style = MaterialTheme.typography.labelLarge,
                    color = MaterialTheme.colorScheme.primary)
                ProtocolCatalog.all.filter { it.group == group }.forEach { option ->
                    val state = config.state(option.variable)
                    val naiveBlocked = option.variable == "nvpt" && !config.alns
                    // Argo trio mutex (iOS parity): one on locks the other
                    // two rows grey; switching happens via the Argo
                    // selector below, which moves the switch and turns
                    // the other two off.
                    val argoLocked = DeployInterlocks.lockedByOtherArgo(
                        config, option.variable
                    )
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(vertical = 5.dp)
                            .alpha(if (argoLocked || naiveBlocked) 0.45f else 1f),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(option.title)
                            if (naiveBlocked) {
                                Text(
                                    "需先开启域名 IP 证书（alns）",
                                    fontSize = 12.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                            if (argoLocked) {
                                Text(
                                    "与已开启的 Argo 协议互斥",
                                    fontSize = 12.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                        }
                        OutlinedTextField(
                            value = state.port,
                            onValueChange = { value ->
                                val digits = value.filter(Char::isDigit).take(5)
                                update { cfg ->
                                    cfg.setState(
                                        option.variable,
                                        cfg.state(option.variable).copy(port = digits)
                                    )
                                    cfg
                                }
                            },
                            modifier = Modifier.width(104.dp),
                            placeholder = { Text("随机") },
                            enabled = state.enabled,
                            singleLine = true,
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number)
                        )
                        Spacer(Modifier.width(8.dp))
                        Switch(
                            checked = state.enabled,
                            enabled = !argoLocked && (!naiveBlocked || state.enabled),
                            onCheckedChange = { enabled ->
                                applyConfig(
                                    DeployInterlocks.setProtocol(config, option.variable, enabled)
                                )
                            }
                        )
                    }
                }
                }
                Spacer(Modifier.height(10.dp))
            }
        }

        SectionCard("全局参数") {
            Row(
                verticalAlignment = Alignment.Bottom,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                LabeledField(
                    "UUID（留空随机）", config.uuid,
                    { value -> update { it.uuid = value; it } },
                    modifier = Modifier.weight(1f)
                )
                OutlinedButton(onClick = {
                    update { it.uuid = UUID.randomUUID().toString(); it }
                }) { Text("生成") }
            }
            Spacer(Modifier.height(10.dp))
            LabeledField(
                "Reality 域名（reym）", config.reym,
                { value -> update { it.reym = value; it } },
                enabled = listOf("vlpt", "xhpt", "arpt").any { config.state(it).enabled }
            )
            Spacer(Modifier.height(10.dp))
            LabeledField(
                "节点名称前缀（name，留空用协议名）", config.name,
                { value -> update { it.name = value; it } }
            )
            Spacer(Modifier.height(10.dp))
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("WARP 出站", fontSize = 13.sp, modifier = Modifier.weight(1f))
                OutlinedButton(onClick = { showWarpPicker = true }) {
                    // Short name only on the right; full text stays in the menu.
                    Text(
                        when (config.warp) {
                            "" -> "不套 WARP"
                            else -> "WARP ${config.warp}"
                        }
                    )
                }
            }
            Spacer(Modifier.height(10.dp))
            Text("命令类型", fontSize = 13.sp)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilterChip(
                    selected = config.commandType != "wget",
                    onClick = { update { it.commandType = "curl"; it } },
                    label = { Text("curl") }
                )
                FilterChip(
                    selected = config.commandType == "wget",
                    onClick = { update { it.commandType = "wget"; it } },
                    label = { Text("wget") }
                )
            }
        }

        SectionCard("订阅") {
            ToggleRow("开启订阅链接", config.subEnabled) { enabled ->
                update { it.subEnabled = enabled; it }
            }
            if (config.subEnabled) {
                Spacer(Modifier.height(8.dp))
                LabeledField(
                    "订阅密码（subid，留空用 UUID 路径）", config.subid,
                    { value -> update { it.subid = value; it } },
                    password = true
                )
                Spacer(Modifier.height(10.dp))
                LabeledField(
                    "订阅端口（subpt，留空随机）", config.subpt,
                    { value ->
                        update { it.subpt = value.filter(Char::isDigit).take(5); it }
                    },
                    keyboardType = KeyboardType.Number
                )
            }
        }

        SectionCard("Argo 隧道") {
            Text(
                "双向联动且互斥：VLESS-WS-enc / VMess-WS / VLESS-XHTTP-enc " +
                    "三个协议同时只能开一个，切换时另外两个自动关闭。" +
                    "开启任一协议即走 Argo 隧道，不能只开协议不走隧道；" +
                    "选「不开」需先关闭协议开关。" +
                    "固定隧道域名与 Token 会保留，选回时恢复。",
                fontSize = 13.sp
            )
            Spacer(Modifier.height(6.dp))
            // Dropdown single-select (WARP row style): full protocol name
            // on the right, never the vwpt/vmpt/vxpt abbreviation.
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("Argo 隧道协议", fontSize = 13.sp, modifier = Modifier.weight(1f))
                OutlinedButton(onClick = { showArgoPicker = true }) {
                    Text(argoModeLabel(config.argoMode) + " ▾")
                }
            }
            if (config.argoMode.isNotEmpty()) {
                Spacer(Modifier.height(8.dp))
                ToggleRow("UDP（QUIC）模式（agqc）", config.agqcUdp) { enabled ->
                    update { it.agqcUdp = enabled; it }
                }
                Spacer(Modifier.height(8.dp))
                LabeledField(
                    "固定隧道域名（agn，留空为临时隧道）", config.agn,
                    { value -> update { it.agn = value; it } }
                )
                Spacer(Modifier.height(10.dp))
                LabeledField(
                    "固定隧道 Token（agk）", config.agk,
                    { value -> update { it.agk = value; it } },
                    password = true
                )
            }
        }

        SectionCard("高级选项") {
            LabeledField(
                "CDN 优选（cfip，留空默认）", config.cfip,
                { value -> update { it.cfip = value; it } },
                enabled = listOf("vmpt", "xcpt", "vwpt", "vxpt")
                    .any { config.state(it).enabled }
            )
            Spacer(Modifier.height(10.dp))
            LabeledField(
                "Cloudflare 解析域名（cdnym）", config.cdnym,
                { value -> update { it.cdnym = value; it } },
                enabled = listOf("vmpt", "vwpt", "vxpt")
                    .any { config.state(it).enabled }
            )
            Spacer(Modifier.height(8.dp))
            ToggleRow("域名 IP 证书 TLS（alns，Naiveproxy 必需）", config.alns) { enabled ->
                applyConfig(DeployInterlocks.setAlns(config, enabled))
            }
            Spacer(Modifier.height(6.dp))
            Text("进终端填入命令，按「发送」执行；成功后打开域名 IP 证书（alns）部署。",
                fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(onClick = {
                    val command =
                        "bash <(curl -Ls https://raw.githubusercontent.com/yonggekkk/acme-yg/main/acme.sh)"
                    onConfirm(
                        PendingConfirm(
                            title = "申请域名/IP 证书",
                            message = "服务器：${server.username}@${server.host}:${server.port}\n" +
                                "完整命令：\n$command\n" +
                                "风险：需要 root 权限与 80 端口可达；NAT 机型端口映射" +
                                "不通时申请会失败。确认后进终端只填入命令，按「发送」才执行。",
                            confirmLabel = "进终端填入"
                        ) { onOpenTerminal(command) }
                    )
                }) { Text("申请域名/IP 证书") }
                OutlinedButton(onClick = { onOpenTerminal(null) }) { Text("打开终端") }
            }
            Spacer(Modifier.height(8.dp))
            LabeledField(
                "HY2 端口跳跃（hyjpt，如 20000:30000）", config.hyjpt,
                { value -> update { it.hyjpt = value; it } },
                enabled = config.state("hypt").enabled
            )
            Spacer(Modifier.height(10.dp))
            Text("双栈 IP 导出（ippz）", fontSize = 13.sp)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                listOf("" to "自动", "4" to "IPv4", "6" to "IPv6").forEach { (value, label) ->
                    FilterChip(
                        selected = config.ippz == value,
                        onClick = { update { it.ippz = value; it } },
                        label = { Text(label) }
                    )
                }
            }
            Spacer(Modifier.height(8.dp))
            ToggleRow("开放所有端口（oap，清防火墙）", config.oap) { enabled ->
                update { it.oap = enabled; it }
            }
            if (config.oap) {
                Text(
                    "警告：开放所有端口（oap）会清空服务器防火墙规则。只在端口连不上时开一次，开完记得关掉。",
                    color = MaterialTheme.colorScheme.error,
                    fontSize = 13.sp
                )
            }
        }

        SectionCard("命令预览") {
            if (problems.isNotEmpty()) {
                problems.forEach { problem ->
                    Text("• $problem", color = MaterialTheme.colorScheme.error)
                }
                Spacer(Modifier.height(8.dp))
            }
            OutlinedTextField(
                value = commandDraft,
                onValueChange = { commandDraft = it },
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 110.dp),
                textStyle = MaterialTheme.typography.bodySmall.copy(
                    fontFamily = FontFamily.Monospace
                )
            )
            if (manuallyEdited) {
                Text(
                    "命令已手动编辑，参数变更不会覆盖；点「重新生成」恢复，或「解析命令」同步到上方选项。",
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            if (parseMessage.isNotEmpty()) {
                Text(parseMessage, fontSize = 13.sp)
            }
            Spacer(Modifier.height(8.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(onClick = {
                    copySensitive(context, "argossh-command", commandDraft)
                    onNotice("命令已复制")
                }) { Text("复制") }
                OutlinedButton(onClick = {
                    val text = generated(config, repMode)
                    commandDraft = text
                    lastGenerated = text
                    parseMessage = ""
                }) { Text("重新生成") }
                OutlinedButton(onClick = {
                    val result = CommandParser.parse(commandDraft)
                    if (result == null) {
                        parseMessage = "未识别到部署变量，请粘贴完整的 argosbx 命令"
                    } else {
                        repMode = commandDraft.trim().endsWith(" rep")
                        applyConfig(result.config)
                        val text = generated(result.config, repMode)
                        commandDraft = text
                        lastGenerated = text
                        parseMessage = "已解析 ${result.recognized} 个变量" +
                            if (result.notes.isNotEmpty()) {
                                "。" + result.notes.joinToString("")
                            } else {
                                ""
                            }
                    }
                }) { Text("解析命令") }
            }
            Spacer(Modifier.height(10.dp))
            ToggleRow("调整并应用（rep，命令末尾加 rep）", repMode) { enabled ->
                repMode = enabled
                if (!manuallyEdited) {
                    val text = generated(config, enabled)
                    commandDraft = text
                    lastGenerated = text
                } else {
                    val trimmed = commandDraft.trim()
                    commandDraft = if (enabled && !trimmed.endsWith(" rep")) {
                        "$trimmed rep"
                    } else if (!enabled && trimmed.endsWith(" rep")) {
                        trimmed.removeSuffix(" rep")
                    } else {
                        commandDraft
                    }
                }
            }
            Spacer(Modifier.height(8.dp))
            Button(
                modifier = Modifier.fillMaxWidth(),
                enabled = !running && commandDraft.isNotBlank() &&
                    (manuallyEdited || problems.isEmpty()),
                onClick = {
                    val title = if (repMode) "调整并应用" else "一键部署"
                    val actual = commandDraft.trim()
                    if (!actual.contains("argosbx.sh")) {
                        onNotice("命令不含 argosbx.sh，已阻止执行")
                    } else onConfirm(
                        PendingConfirm(
                            title = "确认$title",
                            message = "目标：${server.username}@${server.host}:${server.port}" +
                                "（${server.displayName}）\n" +
                                if (manuallyEdited) {
                                    "命令已手动编辑，将按下面实际命令执行：\n$actual\n"
                                } else {
                                    "已选协议：" + config.enabledVariables.joinToString("、") {
                                        ProtocolCatalog.title(it)
                                    } + "\n实际命令：\n$actual\n"
                                } +
                                "执行中可断开，但服务器端脚本可能继续运行。",
                            confirmLabel = "开始$title"
                        ) {
                            onRun(title, actual, null)
                        }
                    )
                }
            ) { Text(if (repMode) "调整并应用（rep）" else "一键部署") }
        }

        SectionCard("维护") {
            val actions = listOf(
                Triple("查看节点", "list", false),
                Triple("重启服务", "res", true),
                Triple("更新 Xray", "upx", true),
                Triple("更新 Sing-box", "ups", true),
                Triple("更新 Argo", "upa", true)
            )
            actions.chunked(2).forEach { row ->
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.padding(vertical = 3.dp)
                ) {
                    row.forEach { (label, subcommand, needsConfirm) ->
                        OutlinedButton(
                            modifier = Modifier.weight(1f),
                            enabled = !running,
                            onClick = {
                                val command = CommandBuilder.maintenanceCommand(
                                    subcommand, config
                                )
                                val onSuccess: ((SshRunResult) -> Unit)? =
                                    if (subcommand == "list") {
                                        { result ->
                                            val recovered =
                                                CommandParser.extractRecoveredCommand(
                                                    result.output
                                                )
                                            if (recovered != null) {
                                                CommandParser.parse(recovered)?.let { parsed ->
                                                    onConfirm(
                                                        PendingConfirm(
                                                            title = "恢复上次部署命令",
                                                            message = "服务器上次完整命令与当前预设可能不同。" +
                                                                "用它覆盖当前协议选项和预设？",
                                                            confirmLabel = "覆盖并恢复"
                                                        ) {
                                                            val restored = parsed.config
                                                            restored.commandType =
                                                                config.commandType
                                                            repMode = recovered.trim()
                                                                .endsWith(" rep")
                                                            applyConfig(restored)
                                                            commandDraft = recovered
                                                            lastGenerated = recovered
                                                            parseMessage =
                                                                "已恢复该服务器上次的完整部署命令"
                                                        }
                                                    )
                                                }
                                            }
                                        }
                                    } else {
                                        null
                                    }
                                if (needsConfirm) {
                                    onConfirm(
                                        PendingConfirm(
                                            title = "确认$label",
                                            message = "将在「${server.displayName}」上执行「$label」。",
                                            confirmLabel = label
                                        ) { onRun(label, command, onSuccess) }
                                    )
                                } else {
                                    onRun(label, command, onSuccess)
                                }
                            }
                        ) { Text(label) }
                    }
                    if (row.size == 1) Spacer(Modifier.weight(1f))
                }
            }
            Spacer(Modifier.height(6.dp))
            Button(
                modifier = Modifier.fillMaxWidth(),
                enabled = !running,
                onClick = {
                    onConfirm(
                        PendingConfirm(
                            title = "确认卸载",
                            message = "将在「${server.displayName}」上卸载 argosbx 全部节点与内核，此操作不可恢复。",
                            confirmLabel = "卸载",
                            destructive = true
                        ) {
                            onRun(
                                "卸载",
                                CommandBuilder.maintenanceCommand("del", config),
                                null
                            )
                        }
                    )
                }
            ) { Text("卸载全部节点") }
        }

        if (running || logText.isNotEmpty() || links.isNotEmpty()) {
            SectionCard(runningTitle?.let { "正在执行：$it" } ?: "执行日志") {
                if (running) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        CircularProgressIndicator(modifier = Modifier.size(18.dp))
                        Spacer(Modifier.width(8.dp))
                        Text("日志实时输出中…")
                        Spacer(Modifier.weight(1f))
                        OutlinedButton(onClick = onCancelRun) { Text("断开") }
                    }
                    Spacer(Modifier.height(8.dp))
                }
                if (logText.isNotEmpty()) {
                    val logScroll = rememberScrollState()
                    LaunchedEffect(logText) {
                        logScroll.scrollTo(logScroll.maxValue)
                    }
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(max = 320.dp)
                            .background(
                                MaterialTheme.colorScheme.surfaceVariant,
                                RoundedCornerShape(12.dp)
                            )
                            .verticalScroll(logScroll)
                            .padding(10.dp)
                    ) {
                        SelectionContainer {
                            Text(
                                logText,
                                fontFamily = FontFamily.Monospace,
                                fontSize = 12.sp
                            )
                        }
                    }
                    Spacer(Modifier.height(8.dp))
                    OutlinedButton(onClick = {
                        copySensitive(context, "argossh-log", logText)
                        onNotice("日志已复制")
                    }) { Text("复制日志") }
                }
                if (links.isNotEmpty()) {
                    Spacer(Modifier.height(10.dp))
                    HorizontalDivider()
                    Spacer(Modifier.height(8.dp))
                    Text("节点 / 订阅链接（${links.size}）", fontWeight = FontWeight.Bold)
                    links.forEach { link ->
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(vertical = 4.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            SelectionContainer(modifier = Modifier.weight(1f)) {
                                Text(
                                    link,
                                    fontFamily = FontFamily.Monospace,
                                    fontSize = 12.sp
                                )
                            }
                            TextButton(onClick = {
                                copySensitive(context, "argossh-link", link)
                                onNotice("链接已复制")
                            }) { Text("复制") }
                        }
                    }
                    OutlinedButton(onClick = {
                        copySensitive(context, "argossh-links", links.joinToString("\n"))
                        onNotice("全部链接已复制")
                    }) { Text("复制全部链接") }
                }
            }
        }
        Spacer(Modifier.height(24.dp))
    }

    if (showWarpPicker) {
        AlertDialog(
            onDismissRequest = { showWarpPicker = false },
            title = { Text("WARP 出站") },
            text = {
                LazyColumn(modifier = Modifier.heightIn(max = 420.dp)) {
                    items(WarpChoices) { choice ->
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable {
                                    update { it.warp = choice.value; it }
                                    showWarpPicker = false
                                }
                                .padding(vertical = 6.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            RadioButton(
                                selected = config.warp == choice.value,
                                onClick = {
                                    update { it.warp = choice.value; it }
                                    showWarpPicker = false
                                }
                            )
                            Text(choice.label)
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = { showWarpPicker = false }) { Text("关闭") }
            }
        )
    }
    if (showArgoPicker) {
        AlertDialog(
            onDismissRequest = { showArgoPicker = false },
            title = { Text("Argo 隧道协议") },
            text = {
                Column {
                    (listOf("") + DeployInterlocks.argoVariables).forEach { mode ->
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable {
                                    applyConfig(
                                        DeployInterlocks.setArgoMode(config, mode)
                                    )
                                    showArgoPicker = false
                                }
                                .padding(vertical = 6.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            RadioButton(
                                selected = config.argoMode == mode,
                                onClick = {
                                    applyConfig(
                                        DeployInterlocks.setArgoMode(config, mode)
                                    )
                                    showArgoPicker = false
                                }
                            )
                            Text(argoModeLabel(mode))
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = { showArgoPicker = false }) { Text("关闭") }
            }
        )
    }
}

/** Full readable name for the Argo dropdown; never the bare variable. */
private fun argoModeLabel(mode: String): String = when (mode) {
    "vwpt" -> "VLESS-WS-enc"
    "vmpt" -> "VMess-WS"
    "vxpt" -> "VLESS-XHTTP-enc"
    else -> "不开"
}

@Composable
private fun ToggleRow(label: String, checked: Boolean, onCheckedChange: (Boolean) -> Unit) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(label, modifier = Modifier.weight(1f))
        Switch(checked = checked, onCheckedChange = onCheckedChange)
    }
}
