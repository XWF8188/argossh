package com.weibreeze.argossh.ssh

import com.jcraft.jsch.ChannelExec
import com.jcraft.jsch.ChannelShell
import com.jcraft.jsch.HostKey
import com.jcraft.jsch.HostKeyRepository
import com.jcraft.jsch.JSch
import com.jcraft.jsch.JSchException
import com.jcraft.jsch.Session
import com.jcraft.jsch.UserInfo
import com.weibreeze.argossh.core.ServerProfile
import com.weibreeze.argossh.core.SshAuthPriority
import com.weibreeze.argossh.core.SshCredentials
import com.weibreeze.argossh.data.ArgoStore
import java.io.InputStream
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.security.MessageDigest
import java.security.Security
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread
import org.bouncycastle.jce.provider.BouncyCastleProvider

data class HostKeyPrompt(
    val host: String,
    val port: Int,
    val algorithm: String,
    val fingerprint: String,
    val changed: Boolean,
    val knownFingerprint: String? = null
)

fun interface HostKeyDecisionHandler {
    /** Called on the SSH worker thread; return true only after user approval. */
    fun approve(prompt: HostKeyPrompt): Boolean
}

data class SshRunResult(
    val exitCode: Int?,
    val output: String,
    val cancelled: Boolean = false
)

class SshFailure(message: String, cause: Throwable? = null) : Exception(message, cause)

/**
 * Blocking SSH runner. Call it from a worker thread.
 *
 * Authentication is attempted in the user's chosen order. A fresh JSch
 * session is used for each credential so a rejected password cannot poison
 * the private-key attempt (and vice versa).
 */
class SshService(
    private val store: ArgoStore,
    private val hostKeyDecisionHandler: HostKeyDecisionHandler
) {
    @Volatile
    private var activeSession: Session? = null

    @Volatile
    private var activeChannel: ChannelExec? = null

    private val cancelled = AtomicBoolean(false)
    private val timedOut = AtomicBoolean(false)

    init {
        ensureBouncyCastle()
    }

    fun cancel() {
        cancelled.set(true)
        runCatching { activeChannel?.disconnect() }
        runCatching { activeSession?.disconnect() }
    }

    fun runCommand(
        server: ServerProfile,
        credentials: SshCredentials,
        command: String,
        connectTimeoutMillis: Int = 15_000,
        totalTimeoutMillis: Long = 30 * 60_000L,
        isStopped: () -> Boolean = { false },
        onOutput: (String) -> Unit = {}
    ): SshRunResult {
        // A stop pressed before execution must not be reset away.
        if (isStopped()) return SshRunResult(null, "", cancelled = true)
        cancelled.set(false)
        timedOut.set(false)
        val attempts = authAttempts(server, credentials)
        if (attempts.isEmpty()) {
            throw SshFailure("尚未保存 SSH 密码或私钥，请先编辑服务器")
        }

        var lastFailure: Throwable? = null
        attempts.forEachIndexed { index, attempt ->
            try {
                if (isStopped()) return SshRunResult(null, "", cancelled = true)
                return runOnce(
                    server, credentials, attempt, command,
                    connectTimeoutMillis, totalTimeoutMillis, onOutput, isStopped
                )
            } catch (error: Throwable) {
                if (cancelled.get()) {
                    return SshRunResult(exitCode = null, output = "", cancelled = true)
                }
                lastFailure = error
                // Fall back to the other credential only when authentication
                // failed before the command started. Retrying after the
                // command may have run could deploy twice.
                val canFallback = index < attempts.lastIndex &&
                    error is AuthFailureBeforeExec
                if (!canFallback) throw mapFailure(error)
            }
        }
        throw mapFailure(lastFailure ?: IllegalStateException("SSH 连接失败"))
    }

    private enum class AuthAttempt { PASSWORD, PRIVATE_KEY }

    private class AuthFailureBeforeExec(cause: Throwable) : Exception(cause)

    class TerminalHandle internal constructor(
        private val sendAction: (String) -> Unit,
        private val closeAction: () -> Unit
    ) {
        fun send(text: String) = sendAction(text)
        fun close() = closeAction()
    }

    /**
     * Interactive shell terminal. Blocking connect; call from a worker
     * thread. Output arrives via [onOutput] on a reader thread.
     * Auth fallback only happens before the shell opens.
     */
    fun openTerminal(
        server: ServerProfile,
        credentials: SshCredentials,
        onOutput: (String) -> Unit,
        onClosed: (String?) -> Unit
    ): TerminalHandle {
        cancelled.set(false)
        val attempts = authAttempts(server, credentials)
        if (attempts.isEmpty()) throw SshFailure("尚未保存 SSH 密码或私钥")
        var lastError: Throwable? = null
        for ((index, attempt) in attempts.withIndex()) {
            try {
                return openTerminalOnce(server, credentials, attempt, onOutput, onClosed)
            } catch (error: Throwable) {
                lastError = error
                val canFallback = index < attempts.lastIndex &&
                    error is AuthFailureBeforeExec
                if (!canFallback) throw mapFailure(error)
            }
        }
        throw mapFailure(lastError ?: SshFailure("终端连接失败"))
    }

    private fun openTerminalOnce(
        server: ServerProfile,
        credentials: SshCredentials,
        attempt: AuthAttempt,
        onOutput: (String) -> Unit,
        onClosed: (String?) -> Unit
    ): TerminalHandle {
        val jsch = JSch()
        jsch.hostKeyRepository = PromptingHostKeyRepository(
            server = server,
            knownHostKey = { store.knownHostKey(server.host, server.port) },
            saveHostKey = { algorithm, fingerprint ->
                store.saveHostKey(server.host, server.port, algorithm, fingerprint)
            },
            hostKeyDecisionHandler = hostKeyDecisionHandler
        )
        val session = jsch.getSession(server.username.trim(), server.host.trim(), server.port)
        activeSession = session
        session.setConfig("StrictHostKeyChecking", "yes")
        session.setConfig("PreferredAuthentications", when (attempt) {
            AuthAttempt.PASSWORD -> "password,keyboard-interactive"
            AuthAttempt.PRIVATE_KEY -> "publickey"
        })
        session.setConfig("ServerAliveInterval", "20")
        session.setConfig("ServerAliveCountMax", "3")
        var passwordBytes: ByteArray? = null
        var privateKeyBytes: ByteArray? = null
        var passphraseBytes: ByteArray? = null
        when (attempt) {
            AuthAttempt.PASSWORD -> {
                passwordBytes = credentials.password.toByteArray(Charsets.UTF_8)
                session.setPassword(passwordBytes)
                session.userInfo = PasswordUserInfo(credentials.password)
            }
            AuthAttempt.PRIVATE_KEY -> {
                privateKeyBytes = credentials.privateKey.trim().toByteArray(Charsets.UTF_8)
                passphraseBytes = credentials.privateKeyPassphrase
                    .takeIf { it.isNotEmpty() }?.toByteArray(Charsets.UTF_8)
                jsch.addIdentity("argossh-${server.id}", privateKeyBytes, null, passphraseBytes)
            }
        }
        try {
            session.connect(15_000)
        } catch (error: Throwable) {
            passwordBytes?.fill(0); privateKeyBytes?.fill(0); passphraseBytes?.fill(0)
            runCatching { session.disconnect() }
            if (isAuthenticationFailure(error)) throw AuthFailureBeforeExec(error)
            throw error
        }
        val channel = session.openChannel("shell") as ChannelShell
        channel.setPtyType("xterm-256color", 120, 40, 0, 0)
        val input = channel.inputStream
        val output = channel.outputStream
        channel.connect(15_000)
        val closed = AtomicBoolean(false)
        thread(name = "argossh-terminal-reader", isDaemon = true) {
            var failure: String? = null
            try {
                val reader = input.bufferedReader(Charsets.UTF_8)
                val buffer = CharArray(4096)
                while (!closed.get()) {
                    val count = reader.read(buffer)
                    if (count < 0) break
                    if (count > 0) onOutput(stripAnsi(String(buffer, 0, count)))
                }
            } catch (error: Throwable) {
                if (!closed.get()) failure = error.message
            } finally {
                passwordBytes?.fill(0); privateKeyBytes?.fill(0); passphraseBytes?.fill(0)
                runCatching { channel.disconnect() }
                runCatching { session.disconnect() }
                if (activeSession === session) activeSession = null
                onClosed(failure)
            }
        }
        return TerminalHandle(
            sendAction = { text ->
                thread(name = "argossh-terminal-writer", isDaemon = true) {
                    runCatching {
                        output.write(text.toByteArray(Charsets.UTF_8))
                        output.flush()
                    }
                }
            },
            closeAction = {
                closed.set(true)
                runCatching { channel.disconnect() }
                runCatching { session.disconnect() }
            }
        )
    }

    private fun stripAnsi(text: String): String =
        text.replace(Regex("""\u001B\[[0-9;?]*[A-Za-z]"""), "")
            .replace(Regex("""\u001B\][^\u0007]*\u0007"""), "")
            .replace("\r\n", "\n").replace("\r", "\n")

    private fun authAttempts(
        server: ServerProfile,
        credentials: SshCredentials
    ): List<AuthAttempt> {
        val ordered = when (server.authPriority) {
            SshAuthPriority.PRIVATE_KEY_FIRST ->
                listOf(AuthAttempt.PRIVATE_KEY, AuthAttempt.PASSWORD)
            SshAuthPriority.PASSWORD_FIRST ->
                listOf(AuthAttempt.PASSWORD, AuthAttempt.PRIVATE_KEY)
        }
        return ordered.filter { attempt ->
            when (attempt) {
                AuthAttempt.PASSWORD -> credentials.hasPassword
                AuthAttempt.PRIVATE_KEY -> credentials.hasPrivateKey
            }
        }
    }

    private fun runOnce(
        server: ServerProfile,
        credentials: SshCredentials,
        attempt: AuthAttempt,
        command: String,
        connectTimeoutMillis: Int,
        totalTimeoutMillis: Long,
        onOutput: (String) -> Unit,
        isStopped: () -> Boolean = { false }
    ): SshRunResult {
        val jsch = JSch()
        jsch.hostKeyRepository = PromptingHostKeyRepository(
            server = server,
            knownHostKey = { store.knownHostKey(server.host, server.port) },
            saveHostKey = { algorithm, fingerprint ->
                store.saveHostKey(server.host, server.port, algorithm, fingerprint)
            },
            hostKeyDecisionHandler = hostKeyDecisionHandler
        )
        var passwordBytes: ByteArray? = null
        var privateKeyBytes: ByteArray? = null
        var passphraseBytes: ByteArray? = null
        var session: Session? = null
        var channel: ChannelExec? = null

        try {
            session = jsch.getSession(server.username.trim(), server.host.trim(), server.port)
            activeSession = session
            session.setConfig("StrictHostKeyChecking", "yes")
            session.setConfig("PreferredAuthentications", when (attempt) {
                AuthAttempt.PASSWORD -> "password,keyboard-interactive"
                AuthAttempt.PRIVATE_KEY -> "publickey"
            })
            session.setConfig("ConnectTimeout", connectTimeoutMillis.toString())
            session.setConfig("ServerAliveInterval", "20")
            session.setConfig("ServerAliveCountMax", "3")

            when (attempt) {
                AuthAttempt.PASSWORD -> {
                    passwordBytes = credentials.password.toByteArray(Charsets.UTF_8)
                    session.setPassword(passwordBytes)
                    session.userInfo = PasswordUserInfo(credentials.password)
                }
                AuthAttempt.PRIVATE_KEY -> {
                    privateKeyBytes = credentials.privateKey.trim().toByteArray(Charsets.UTF_8)
                    passphraseBytes = credentials.privateKeyPassphrase
                        .takeIf { it.isNotEmpty() }
                        ?.toByteArray(Charsets.UTF_8)
                    jsch.addIdentity(
                        "argossh-${server.id}",
                        privateKeyBytes,
                        null,
                        passphraseBytes
                    )
                }
            }

            try {
                session.connect(connectTimeoutMillis)
            } catch (error: Throwable) {
                if (!cancelled.get() && isAuthenticationFailure(error)) {
                    throw AuthFailureBeforeExec(error)
                }
                throw error
            }
            if (cancelled.get() || isStopped()) {
                return SshRunResult(null, "", cancelled = true)
            }

            channel = session.openChannel("exec") as ChannelExec
            activeChannel = channel
            channel.setCommand(command)
            channel.inputStream = null
            val stdout = channel.inputStream
            val stderr = channel.errStream
            channel.connect(connectTimeoutMillis)

            // Overall watchdog: a hung script must not block forever.
            val watchdog = thread(name = "argossh-ssh-watchdog", isDaemon = true) {
                try {
                    Thread.sleep(totalTimeoutMillis)
                    if (!cancelled.get()) {
                        timedOut.set(true)
                        runCatching { activeChannel?.disconnect() }
                        runCatching { activeSession?.disconnect() }
                    }
                } catch (_: InterruptedException) {
                    // finished in time
                }
            }

            val output = StringBuilder()
            val outputLock = Any()
            fun append(chunk: String) {
                if (chunk.isEmpty()) return
                synchronized(outputLock) {
                    output.append(chunk)
                    if (output.length > MAX_OUTPUT_CHARS) {
                        output.delete(0, output.length - MAX_OUTPUT_CHARS)
                    }
                }
                onOutput(chunk)
            }

            val stderrThread = thread(name = "argossh-ssh-stderr", isDaemon = true) {
                readStream(stderr, ::append)
            }
            readStream(stdout, ::append)
            stderrThread.join(2_000)

            while (!channel.isClosed && !cancelled.get()) {
                Thread.sleep(50)
            }
            watchdog.interrupt()
            if (timedOut.get()) {
                throw SshFailure(
                    "执行超时（${totalTimeoutMillis / 60_000} 分钟）已断开，" +
                        "服务器端脚本可能仍在运行，请查看节点确认结果"
                )
            }
            val exitCode = channel.exitStatus.takeIf { it >= 0 }
            return SshRunResult(
                exitCode = exitCode,
                output = synchronized(outputLock) { output.toString() },
                cancelled = cancelled.get()
            )
        } finally {
            runCatching { channel?.disconnect() }
            runCatching { session?.disconnect() }
            if (activeChannel === channel) activeChannel = null
            if (activeSession === session) activeSession = null
            passwordBytes?.fill(0)
            privateKeyBytes?.fill(0)
            passphraseBytes?.fill(0)
            jsch.removeAllIdentity()
        }
    }

    private fun readStream(input: InputStream, onChunk: (String) -> Unit) {
        // Reader-based decoding keeps multi-byte UTF-8 intact across chunks.
        val reader = input.bufferedReader(Charsets.UTF_8)
        val buffer = CharArray(4096)
        while (!cancelled.get()) {
            val count = runCatching { reader.read(buffer) }.getOrDefault(-1)
            if (count < 0) break
            if (count > 0) onChunk(String(buffer, 0, count))
        }
    }

    private fun isAuthenticationFailure(error: Throwable): Boolean {
        val text = generateSequence(error) { it.cause }
            .joinToString(" ") { it.message.orEmpty() }
            .lowercase()
        return "auth fail" in text ||
            "authentication" in text ||
            "permission denied" in text ||
            "invalid privatekey" in text ||
            "invalid private key" in text
    }

    private fun mapFailure(error: Throwable): SshFailure {
        if (error is SshFailure) return error
        val causes = generateSequence(error) { it.cause }.toList()
        causes.filterIsInstance<SshFailure>().firstOrNull()?.let { return it }
        val text = causes.joinToString(" ") { it.message.orEmpty() }
        val lower = text.lowercase()
        val message = when {
            causes.any { it is UnknownHostException } ->
                "无法解析服务器地址，请检查主机名或 DNS"
            causes.any { it is SocketTimeoutException } || "timeout" in lower ->
                "SSH 连接超时，请检查地址、端口、防火墙和私网连接"
            "hostkey has been changed" in lower || "host key" in lower && "changed" in lower ->
                "服务器主机密钥已变化，已阻止连接；确认服务器重装或密钥轮换后再重新信任"
            "reject hostkey" in lower || "hostkey" in lower && "reject" in lower ->
                "未信任服务器主机密钥，连接已取消"
            "auth fail" in lower || "permission denied" in lower ->
                "SSH 认证失败，请检查用户名、密码或私钥"
            "invalid privatekey" in lower || "invalid private key" in lower ->
                "私钥格式无法识别，请粘贴 OpenSSH 私钥全文"
            "algorithm negotiation" in lower || "no matching" in lower ->
                "SSH 算法协商失败，服务器主机密钥或密钥交换算法与客户端不兼容"
            "connection refused" in lower ->
                "SSH 端口拒绝连接，请检查端口和 sshd 状态"
            error is JSchException && text.isNotBlank() ->
                "SSH 连接失败：${text.take(240)}"
            text.isNotBlank() -> "SSH 操作失败：${text.take(240)}"
            else -> "SSH 操作失败"
        }
        return SshFailure(message, error)
    }

    companion object {
        private val bcInstalled = AtomicBoolean(false)

        /**
         * Android ships a stripped provider also named "BC", which shadows the
         * full Bouncy Castle jar JSch needs for Ed25519 / Curve25519. Replace
         * it once, appended at the END of the provider list: inserting it
         * first would make Cipher.getInstance("AES/GCM/NoPadding") resolve to
         * BC, which cannot use AndroidKeyStore keys and would break the
         * encrypted credential store. At the end, Conscrypt still wins for
         * AES/GCM while BC supplies the algorithms Android lacks.
         */
        private fun ensureBouncyCastle() {
            if (bcInstalled.get()) return
            synchronized(bcInstalled) {
                if (bcInstalled.get()) return
                runCatching {
                    Security.removeProvider(BouncyCastleProvider.PROVIDER_NAME)
                    Security.addProvider(BouncyCastleProvider())
                    bcInstalled.set(true)
                }
            }
        }

        private const val MAX_OUTPUT_CHARS = 1_000_000
    }

    private class PasswordUserInfo(private val password: String) : UserInfo {
        override fun getPassphrase(): String? = null
        override fun getPassword(): String = password
        override fun promptPassword(message: String?): Boolean {
            val text = message.orEmpty().lowercase()
            // Only answer a plain password prompt; never feed the SSH
            // password into OTP / token / passphrase prompts.
            return "password" in text &&
                listOf("passphrase", "verification", "otp", "token", "code")
                    .none { it in text }
        }
        override fun promptPassphrase(message: String?): Boolean = false
        override fun promptYesNo(message: String?): Boolean = false
        override fun showMessage(message: String?) = Unit
    }
}

/**
 * TOFU host-key repository. JSch (Java) may pass null for host/type/key
 * (e.g. getHostKey(host, null) to query every type), so every override
 * parameter is nullable; a non-null Kotlin signature would trip the
 * Intrinsics null check and fail the connection before check() runs.
 * Only the fingerprint is pinned, never the raw key, so getHostKey
 * returns empty and JSch falls through to check() for the decision.
 */
internal class PromptingHostKeyRepository(
    private val server: ServerProfile,
    private val knownHostKey: () -> ArgoStore.KnownHostKey?,
    private val saveHostKey: (algorithm: String, fingerprint: String) -> Unit,
    private val hostKeyDecisionHandler: HostKeyDecisionHandler
) : HostKeyRepository {
    override fun check(host: String?, key: ByteArray?): Int {
        val parsed = key?.let(::parseHostKey) ?: return HostKeyRepository.CHANGED
        val known = knownHostKey()
        if (known != null &&
            known.algorithm == parsed.first &&
            known.fingerprint == parsed.second
        ) {
            return HostKeyRepository.OK
        }
        val changed = known != null
        val approved = hostKeyDecisionHandler.approve(
            HostKeyPrompt(
                host = server.host,
                port = server.port,
                algorithm = parsed.first,
                fingerprint = parsed.second,
                changed = changed,
                knownFingerprint = known?.fingerprint
            )
        )
        if (!approved) {
            throw SshFailure(
                if (changed) {
                    "服务器主机密钥已变化且未获信任，已阻止连接"
                } else {
                    "未信任服务器主机密钥，连接已取消"
                }
            )
        }
        saveHostKey(parsed.first, parsed.second)
        return HostKeyRepository.OK
    }

    override fun add(hostkey: HostKey?, ui: UserInfo?) = Unit
    override fun remove(host: String?, type: String?) = Unit
    override fun remove(host: String?, type: String?, key: ByteArray?) = Unit
    override fun getKnownHostsRepositoryID(): String = "argossh-android"
    override fun getHostKey(): Array<HostKey> = emptyArray()
    override fun getHostKey(host: String?, type: String?): Array<HostKey> = emptyArray()

    private fun parseHostKey(key: ByteArray): Pair<String, String>? {
        if (key.size < 4) return null
        val length = ((key[0].toInt() and 0xff) shl 24) or
            ((key[1].toInt() and 0xff) shl 16) or
            ((key[2].toInt() and 0xff) shl 8) or
            (key[3].toInt() and 0xff)
        if (length <= 0 || 4 + length > key.size) return null
        val algorithm = String(key, 4, length, Charsets.UTF_8)
        val digest = MessageDigest.getInstance("SHA-256").digest(key)
        val fingerprint = "SHA256:" + java.util.Base64.getEncoder()
            .encodeToString(digest).trimEnd('=')
        return algorithm to fingerprint
    }
}
