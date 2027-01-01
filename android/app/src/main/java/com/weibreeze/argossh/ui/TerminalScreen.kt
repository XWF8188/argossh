package com.weibreeze.argossh.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.weibreeze.argossh.core.ServerProfile
import com.weibreeze.argossh.data.ArgoStore
import com.weibreeze.argossh.ssh.SshService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicReference

@Composable
fun TerminalScreen(
    server: ServerProfile,
    store: ArgoStore,
    newSshService: () -> SshService,
    prefillCommand: String?,
    onBack: () -> Unit,
    onNotice: (String) -> Unit
) {
    val executor = remember { Executors.newSingleThreadExecutor() }
    var output by remember { mutableStateOf("") }
    var input by remember { mutableStateOf(prefillCommand ?: "") }
    var connected by remember { mutableStateOf(false) }
    var connecting by remember { mutableStateOf(false) }
    val handleRef = remember { AtomicReference<SshService.TerminalHandle?>(null) }
    val scrollState = rememberScrollState()
    val main = remember { android.os.Handler(android.os.Looper.getMainLooper()) }

    fun append(text: String) {
        main.post {
            val next = output + text
            output = if (next.length > 200_000) next.takeLast(200_000) else next
        }
    }

    fun connect() {
        if (connected || connecting) return
        connecting = true
        append("连接 ${server.username}@${server.host}:${server.port} …\n")
        executor.execute {
            try {
                val credentials = store.loadCredentials(server.id)
                val handle = newSshService().openTerminal(
                    server, credentials,
                    onOutput = { append(it) },
                    onClosed = { failure ->
                        main.post {
                            connected = false
                            connecting = false
                            append("\n[终端已断开${failure?.let { "：$it" } ?: ""}]\n")
                        }
                    }
                )
                handleRef.set(handle)
                main.post {
                    connected = true
                    connecting = false
                    if (!prefillCommand.isNullOrEmpty()) {
                        append("\n[命令已填入输入框，按「发送」才执行]\n")
                    }
                }
            } catch (error: Throwable) {
                main.post {
                    connecting = false
                    append("\n[连接失败] ${error.message}\n")
                    onNotice(error.message ?: "终端连接失败")
                }
            }
        }
    }

    LaunchedEffect(server.id) { connect() }
    LaunchedEffect(output) { scrollState.scrollTo(scrollState.maxValue) }
    DisposableEffect(Unit) {
        onDispose { handleRef.get()?.close() }
    }

    Column(
        Modifier.fillMaxSize().padding(
            horizontal = GlassTokens.pagePadding, vertical = 10.dp
        )
    ) {
        GlassBar(Modifier.fillMaxWidth()) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 8.dp),
            verticalAlignment = androidx.compose.ui.Alignment.CenterVertically
        ) {
            OutlinedButton(onClick = onBack) { Text("返回") }
            Spacer(Modifier.width(8.dp))
            Column(Modifier.weight(1f)) {
                Text("终端 · ${server.displayName}",
                    style = MaterialTheme.typography.titleMedium)
                Text("${server.username}@${server.host}:${server.port} · " +
                    when {
                        connected -> "已连接"
                        connecting -> "连接中"
                        else -> "未连接"
                    }, fontSize = 12.sp)
            }
            if (connected) {
                OutlinedButton(onClick = {
                    handleRef.get()?.close()
                    connected = false
                }) { Text("断开") }
            } else {
                Button(onClick = { connect() }, enabled = !connecting) { Text("连接") }
            }
        }
        }
        Spacer(Modifier.height(10.dp))
        Row(Modifier.horizontalScroll(rememberScrollState())) {
            listOf("ls -la", "df -h", "free -m", "ss -tlnp", "systemctl status ssh --no-pager")
                .forEach { snippet ->
                    FilterChip(
                        selected = false,
                        onClick = { input = snippet },
                        label = { Text(snippet, fontSize = 12.sp) },
                        modifier = Modifier.padding(end = 6.dp)
                    )
                }
        }
        Spacer(Modifier.height(8.dp))
        Text(
            output.ifEmpty { "等待输出…" },
            fontFamily = FontFamily.Monospace,
            fontSize = 13.sp,
            color = Color(0xFFE6EDF3),
            modifier = Modifier.weight(1f).fillMaxWidth()
                .glassSurface(
                    GlassTokens.cardShape, GlassLevel.INSET,
                    tint = Color(0xFF0D1117)
                )
                .padding(14.dp)
                .verticalScroll(scrollState)
        )
        Spacer(Modifier.height(10.dp))
        GlassBar(Modifier.fillMaxWidth()) {
        Row(
            Modifier.fillMaxWidth().padding(8.dp),
            verticalAlignment = androidx.compose.ui.Alignment.Bottom
        ) {
            OutlinedTextField(
                value = input,
                onValueChange = { input = it },
                modifier = Modifier.weight(1f),
                placeholder = { Text("输入命令，按发送执行") },
                singleLine = false,
                maxLines = 3
            )
            Spacer(Modifier.width(8.dp))
            Column {
                Button(
                    onClick = {
                        val handle = handleRef.get()
                        if (handle == null || !connected) {
                            onNotice("终端未连接")
                        } else {
                            append("$ $input\n")
                            handle.send(input + "\n")
                            input = ""
                        }
                    },
                    enabled = connected
                ) { Text("发送") }
                OutlinedButton(onClick = {
                    handleRef.get()?.send("\u0003")
                }, enabled = connected) { Text("Ctrl+C") }
            }
        }
        }
    }
}
