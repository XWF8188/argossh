package com.weibreeze.argossh.ai

import java.io.ByteArrayInputStream
import java.security.SecureRandom
import java.util.Base64
import java.util.zip.ZipInputStream
import javax.crypto.Cipher
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

enum class ChatRole { USER, ASSISTANT, SYSTEM, TOOL }

data class Attachment(
    val name: String,
    val mime: String,
    val kind: String, // image/file/pdf/office/epub/audio/video/zip/text
    val extractedText: String = "",
    val imageBase64: String = "", // jpeg, no data: prefix
    val note: String = "",
    /** Actual limited-read source size; budget accounting uses this,
     *  never provider-declared size or extracted-text length. */
    val sourceBytes: Long = 0
)

data class ChatMessage(
    val id: String,
    val role: ChatRole,
    var content: String,
    val attachments: List<Attachment> = emptyList(),
    var processNote: String = "", // thinking/tool summary, shown folded
    val createdAt: Long = System.currentTimeMillis()
)

data class Conversation(
    val id: String,
    var title: String,
    val serverId: String? = null, // null = standalone chat
    var pinned: Boolean = false,
    val messages: MutableList<ChatMessage> = mutableListOf(),
    var memoryEnabled: Boolean = true,
    var mcpLockedSkillId: String? = null,
    var updatedAt: Long = System.currentTimeMillis()
)

data class ProviderSettings(
    var baseUrl: String = "https://api.openai.com/v1",
    var model: String = "",
    var apiKey: String = "",
    var userAgent: String = ""
) {
    override fun toString() = "ProviderSettings(baseUrl=$baseUrl, model=$model, apiKey=${if (apiKey.isEmpty()) "" else "***"})"
}

data class PersonaDoc(val key: String, var content: String = "", var enabled: Boolean = true)
data class MemoryEntry(val id: String, var title: String, var content: String)
data class Skill(val id: String, var name: String, var content: String, var enabled: Boolean = true)
data class McpServer(val id: String, var name: String, var url: String, var token: String = "", var enabled: Boolean = true) {
    override fun toString() = "McpServer(name=$name, url=$url, token=${if (token.isEmpty()) "" else "***"})"
}

data class AiSettings(
    var appearance: String = "system", // system/light/dark
    var planMode: Boolean = false,
    var memoryDefaultOn: Boolean = true,
    var protectMemory: Boolean = false,
    var protectSkills: Boolean = false,
    var protectPersona: Boolean = false,
    var protectMcp: Boolean = false,
    var protectChats: Boolean = false,
    var aiName: String = "",
    var userName: String = "",
    var aiAvatarBase64: String = "",
    var userAvatarBase64: String = "",
    var confirmEveryCommand: Boolean = true,
    // Chat settings aligned with iOS AIChatSettings (batch 1).
    var systemPrompt: String = DEFAULT_SYSTEM_PROMPT,
    var temperatureEnabled: Boolean = false,
    var temperature: Double = 0.8,
    var maxOutputTokens: Int = 0, // 0 = 无限制；500/2000/8000
    var reasoningEffort: String = "off", // off/low/medium/high
    // Reasoning effort is only sent after the user explicitly picks
    // a level; the stored default never goes on the wire.
    var reasoningEffortSet: Boolean = false,
    var replyLanguage: String = "自动",
    var confirmMode: String = ConfirmMode.ONCE_PER_TURN.name,
    var commandTimeoutSeconds: Int = 180,
    var maxToolRounds: Int = 50,
    var userAgentMode: String = "默认", // 默认 / 自定义
    var customUserAgent: String = "",
    var protectProviders: Boolean = false
) {
    val confirmModeEnum: ConfirmMode get() = ConfirmMode.fromName(confirmMode)
    val effectiveMaxToolRounds: Int get() = maxToolRounds.coerceIn(1, 500)
    val effectiveCommandTimeoutSeconds: Int
        get() = commandTimeoutSeconds.coerceIn(5, 3600)

    companion object {
        const val DEFAULT_SYSTEM_PROMPT =
            "你是 ArgoSSH 内置的服务器运维助手。回答简洁准确；" +
                "涉及服务器操作时先说明再执行，优先只读巡检。"
        val MAX_OUTPUT_OPTIONS = listOf(0, 500, 2000, 8000)
        val TIMEOUT_OPTIONS = listOf(60, 120, 180, 300, 600, 1200, 1800)
        val TOOL_ROUND_OPTIONS = listOf(10, 25, 50, 100, 200, 500)
        val LANGUAGE_OPTIONS =
            listOf("自动", "英语", "中文", "日语", "韩语", "西班牙语", "法语", "德语")
        val REASONING_OPTIONS =
            listOf("off" to "关闭", "low" to "低", "medium" to "中", "high" to "高")
    }
}

/**
 * Immutable render snapshots of a conversation's messages.
 *
 * ChatMessage content/processNote are plain vars mutated in place while
 * streaming, and Conversation.messages is a plain MutableList: Compose
 * cannot observe either, and a copied conversations list compares equal
 * to the old one (same mutated elements), so the LazyColumn was skipped
 * and sent/streamed messages never appeared until the conversation was
 * reopened from history. The UI renders these copies instead, re-taken
 * on every stream tick / message-count change, so each delta produces a
 * new list whose changed bubble compares unequal and recomposes.
 */
fun messageSnapshots(messages: List<ChatMessage>): List<ChatMessage> =
    messages.map { it.copy() }

/**
 * Settings section collapse state (iOS GlassCard collapseKey behaviour):
 * persisted per section, first visit falls back to the section default.
 * Provider sub-cards use key "provider.<id>" with default = is active,
 * so only the current provider starts expanded.
 */
object SettingsCollapse {
    fun prefKey(section: String): String = "settingsSectionExpanded.$section"
    fun resolve(saved: Boolean?, defaultExpanded: Boolean): Boolean =
        saved ?: defaultExpanded
}

/**
 * Bottom-lock state machine (iOS v1.0.14 settled behaviour):
 * - streaming and final output are locked to the bottom;
 * - the user may scroll up during streaming, which pauses following;
 * - following resumes only when the user scrolls back to the bottom;
 * - IME open/close never changes the lock state.
 */
class BottomLock {
    var following: Boolean = true
        private set
    var streaming: Boolean = false
        private set

    fun onStreamStart() { streaming = true; following = true }
    /** Stop-view priority: ending never yanks a user who scrolled up back
     *  to the bottom. Following resumes only by scrolling to the bottom. */
    fun onStreamEnd() { streaming = false }
    /** New chat: welcome stays pinned at the top, no bottom scroll. */
    fun onNewChat() { streaming = false; following = false }
    /** Opening history lands on the latest message (never a blank screen). */
    fun onOpenConversation() { following = true }
    fun onUserScroll(atBottom: Boolean) {
        following = atBottom
    }
    fun onImeChanged() { /* deliberately no state change */ }
    fun shouldScrollToBottom(): Boolean = following
}

/**
 * Outbound redaction: known secrets (collected from the store) plus
 * credential-shaped patterns are masked before anything reaches a model.
 * Known values are masked; values the app does not know (e.g. server-
 * generated Reality keys) cannot be masked by value, only by shape.
 */
object Redactor {
    private val patterns = listOf(
        // JSON / quoted forms first: "password": "…", 'api_key': '…'
        Regex("""(?i)("(?:password|passwd|api[_-]?key|access[_-]?token|secret[_-]?key|token|secret|private_?key|public_?key|passphrase|agk|agn|subid|uuid|authorization|short_?id|pbk|sid|reality)"\s*:\s*")[^"]*(")"""),
        Regex("""(?i)('(?:password|passwd|api[_-]?key|secret[_-]?key|token|secret|private_?key|public_?key|passphrase|agk|agn|subid|uuid|short_?id|pbk|sid)'\s*:\s*')[^']*(')"""),
        // No \b before the key: OPENAI_API_KEY=… must match API_KEY even
        // though '_' is a word character and defeats \b.
        Regex("""(?i)(?<![A-Za-z0-9])(password|passwd|api[_-]?key|access[_-]?token|secret[_-]?key|token|secret|private_?key|public_?key|passphrase|agk|agn|subid|uuid|short_?id|pbk|sid)\s*[:=]\s*("[^"]*"|'[^']*'|\S+)"""),
        Regex("""(?i)(?<![A-Za-z0-9])([A-Z][A-Z0-9_]*(?:API_KEY|ACCESS_KEY|SECRET|TOKEN|PASSWORD|PASSWD|PRIVATE_KEY|AUTH)[A-Z0-9_]*)\s*=\s*("[^"]*"|'[^']*'|\S+)"""),
        Regex("-----BEGIN [A-Z ]*PRIVATE KEY-----[\\s\\S]*?-----END [A-Z ]*PRIVATE KEY-----"),
        Regex("(vless|vmess|trojan|ss|hysteria2|hy2|tuic|naive)://\\S+"),
        Regex("(?i)bearer\\s+[A-Za-z0-9._\\-]{12,}"),
        Regex("\\bsk-[A-Za-z0-9_\\-]{16,}\\b"),
        Regex("\\bgh[pousr]_[A-Za-z0-9]{20,}\\b"),
        Regex("\\bAKIA[0-9A-Z]{16}\\b"),
        Regex("(?i)(https?://)[^/@\\s:]+:[^/@\\s]+@")
    )

    fun redact(text: String, secrets: Collection<String> = emptyList()): String {
        var out = text
        // Longest first so a full private key is masked before its lines.
        secrets.filter { it.length >= 4 }.sortedByDescending { it.length }
            .forEach { out = out.replace(it, "***") }
        patterns.forEachIndexed { index, pattern ->
            out = if (index < 2) pattern.replace(out, "$1***$2")
            else if (index == 2 || index == 3) pattern.replace(out, "$1=***")
            else if (index == patterns.lastIndex) pattern.replace(out, "$1***@")
            else pattern.replace(out, "***")
        }
        return out
    }

    fun isDestructive(command: String): Boolean = CommandPolicy.isDestructive(command)
}

/**
 * AI command confirmation policy. Auto-execution (only when the user turned
 * off per-command confirmation) is whitelist-only: a single read-only
 * command with no shell metacharacters. Everything else is confirmed, and
 * destructive commands always get the red second confirmation.
 */
object CommandPolicy {
    private val destructivePatterns = listOf(
        Regex("""(?i)(^|[;&|]\s*|\bsudo\s+)(rm|shred|unlink)\b"""),
        Regex("""(?i)\b(mkfs|fdisk|parted|wipefs|cryptsetup)\b"""),
        Regex("""(?i)(^|[;&|]\s*|\bsudo\s+)dd\b"""),
        Regex("""(?i)\b(shutdown|reboot|poweroff|halt|init\s+[06])\b"""),
        Regex("""(?i)\bsystemctl\s+(stop|restart|disable|mask|kill|poweroff|reboot)\b"""),
        Regex("""(?i)\bservice\s+\S+\s+(stop|restart)\b"""),
        Regex("""(?i)\b(kill|killall|pkill)\b"""),
        Regex("""(?i)\bdocker\s+(rm|rmi|stop|kill|prune|volume\s+rm|system\s+prune|compose\s+down)\b"""),
        Regex("""(?i)\bkubectl\s+delete\b"""),
        Regex("""(?i)(^|[;&|]\s*|\bsudo\s+)(passwd|useradd|userdel|usermod|groupadd|groupdel|groupmod|visudo|chpasswd)\b"""),
        Regex("""(?i)authorized_keys"""),
        Regex("""(?i)\b(iptables|ip6tables)\s+(-F|-D|--flush|--delete)\b"""),
        Regex("""(?i)\bufw\s+(disable|delete|reset)\b"""),
        Regex("""(?i)\b(curl|wget)\b[^|]*\|\s*(sudo\s+)?(sh|bash|zsh)\b"""),
        Regex("""(?i)\|\s*(sudo\s+)?(sh|bash|zsh)\b"""),
        Regex("""(?i)\bsed\s+[^|;&]*-i\b"""),
        Regex("""(?i)>\s*/dev/(sd|nvme|vd|hd)"""),
        Regex("""(?i)>\s*/(etc|usr|boot|bin|sbin|lib)/"""),
        Regex("""(?i)\b(chmod|chown)\s+[^|;&]*-[a-z]*R\b"""),
        Regex("""(?i)\b(drop\s+(table|database)|truncate\s+table|delete\s+from)\b"""),
        Regex("""(?i)\b(uninstall|del)\b"""),
        Regex("""(?i):\(\)\s*\{"""),
        Regex("""(?i)\bhistory\s+-c\b"""),
        Regex("""(?i)\bmv\b[^|;&]*\s/(etc|usr|boot|bin|sbin)/"""),
        Regex("""(?i)\btruncate\s+[^|;&]*-s\s*0\b""")
    )

    fun isDestructive(command: String): Boolean =
        destructivePatterns.any { it.containsMatchIn(command) }

    private val readOnlyHeads = setOf(
        "ls", "pwd", "whoami", "hostname", "date", "uptime", "uname", "id",
        "df", "free", "ps", "ss", "netstat", "wc", "du", "lsblk", "stat",
        "file", "md5sum", "sha256sum", "which", "nproc", "lscpu", "vmstat",
        "echo", "printf", "true", "false", "test", "[", "cat", "head",
        "tail", "grep", "find", "mount", "ping", "dig", "nslookup", "host",
        "getent", "readlink", "realpath", "basename", "dirname", "sort",
        "uniq", "cut", "awk", "journalctl", "dmesg", "lsmod", "lsof"
    )
    private val sensitivePath = Regex(
        """(?i)(/etc/shadow|/etc/gshadow|id_(rsa|ed25519|ecdsa|dsa)(\.pub)?\b|\.pem\b|\.key\b|\.env(rc)?\b|credentials|kubeconfig|\.aws/|\.ssh/|authorized_keys|\.netrc|\.npmrc|\.ovpn\b|\.ppk\b)"""
    )
    // Glob, quotes and backslash are shell syntax: sha*, sha''dow and
    // sha\dow must never slip past the sensitive-path check, so any of
    // them forces confirmation instead of auto-run.
    private val shellMeta = Regex("""[;&|<>`$*?'"\\~(){}\n\r]|\$\(|&&|\|\|""")

    /** Lexically normalise a path token (//, ./, ../) for sensitive checks. */
    fun normalizePathToken(token: String): String {
        val absolute = token.startsWith("/")
        val parts = mutableListOf<String>()
        token.split('/').forEach { part ->
            when (part) {
                "", "." -> Unit
                ".." -> if (parts.isNotEmpty()) parts.removeAt(parts.lastIndex)
                else -> parts += part
            }
        }
        val joined = parts.joinToString("/")
        return if (absolute) "/$joined" else joined
    }

    private fun touchesSensitivePath(tokens: List<String>): Boolean =
        tokens.any { token ->
            sensitivePath.containsMatchIn(token) ||
                sensitivePath.containsMatchIn(normalizePathToken(token)) ||
                sensitivePath.containsMatchIn("/" + normalizePathToken(token))
        }

    /** True only for a single whitelisted read-only command. The head must
     *  be a bare name: any slash (./cat, /tmp/evil/ls, //bin/ls) forces
     *  confirmation so an arbitrary binary can never pose as whitelisted. */
    fun isReadOnlyWhitelisted(command: String): Boolean {
        val cmd = command.trim()
        if (cmd.isEmpty() || shellMeta.containsMatchIn(cmd)) return false
        if (isDestructive(cmd)) return false
        val tokens = cmd.split(Regex("""\s+""")).filter { it.isNotEmpty() }
        if (tokens.isEmpty()) return false
        val head = tokens[0]
        if (head.contains('/') || head.contains('=') ||
            (head.startsWith(".") && head != "[")) return false
        if (touchesSensitivePath(tokens)) return false
        val args = tokens.drop(1)
        val lowerArgs = args.map { it.lowercase() }
        return when (head) {
            in readOnlyHeads -> when (head) {
                "find" -> args.none {
                    it in setOf("-exec", "-execdir", "-ok", "-okdir", "-delete",
                        "-fprint", "-fprint0", "-fprintf", "-fls")
                }
                "awk" -> lowerArgs.none {
                    it.contains("system(") || it.contains("getline") ||
                        it == "inplace" || it.contains("inplace") ||
                        it.startsWith("-i") || it == "--in-place"
                }
                "journalctl" -> args.none {
                    it.startsWith("--vacuum") || it == "--rotate" ||
                        it == "--flush" || it == "-f" || it == "--follow"
                }
                "mount" -> args.isEmpty()
                "ping" -> {
                    val idx = args.indexOf("-c")
                    val count = when {
                        idx >= 0 -> args.getOrNull(idx + 1)?.toIntOrNull()
                        else -> args.firstOrNull { it.startsWith("-c") && it.length > 2 }
                            ?.removePrefix("-c")?.toIntOrNull()
                    }
                    count != null && count in 1..20
                }
                "tail" -> args.none {
                    it == "-f" || it == "-F" || it == "--follow" ||
                        it.startsWith("--follow") || it == "--retry"
                }
                "grep" -> args.none {
                    it == "-r" || it == "-R" || it == "--recursive" ||
                        (it.startsWith("-") && !it.startsWith("--") &&
                            (it.contains('r') || it.contains('R')))
                }
                "getent" -> args.firstOrNull() in
                    setOf("hosts", "ahosts", "ahostsv4", "ahostsv6",
                        "services", "protocols", "networks")
                "ps" -> args.none { arg ->
                    // BSD-style e modifier prints the process environment.
                    arg == "e" || arg.contains("eww") ||
                        (!arg.startsWith("-") && arg.matches(Regex("[a-z]*e[a-z]*"))) ||
                        arg.lowercase().contains("environ")
                }
                "sort" -> args.none {
                    it == "-o" || it.startsWith("-o") && it.length > 2 ||
                        it.startsWith("--output") ||
                        it.startsWith("--compress-program") ||
                        it.startsWith("--temporary-directory") || it == "-T"
                }
                "uniq" -> args.count { !it.startsWith("-") } <= 1
                else -> true
            }
            "systemctl" -> args.firstOrNull() in
                setOf("status", "is-active", "is-enabled", "is-failed", "show", "list-units", "list-timers")
            "docker" -> when (args.firstOrNull()) {
                // inspect leaks container env; logs/stats can hang.
                "ps", "images", "version", "info" -> true
                "logs" -> args.none { it == "-f" || it == "--follow" }
                "stats" -> args.any { it == "--no-stream" }
                else -> false
            }
            "kubectl" -> {
                val verb = args.firstOrNull()
                verb in setOf("get", "describe", "logs", "version", "top") &&
                    lowerArgs.none { it.contains("secret") } &&
                    args.none {
                        it == "-w" || it == "--watch" || it.startsWith("--watch") ||
                            it == "-f" || it == "--follow"
                    }
            }
            "ip" -> args.firstOrNull() in setOf("addr", "address", "link", "route", "a", "l", "r") &&
                args.none { it in setOf("add", "del", "delete", "set", "flush") }
            "top" -> args.any { it.startsWith("-b") }
            "command" -> args.firstOrNull() == "-v"
            else -> false
        }
    }

    /** Auto-run only when confirmation is off AND the command is whitelisted. */
    fun mayAutoRun(command: String, confirmEveryCommand: Boolean): Boolean =
        !confirmEveryCommand && isReadOnlyWhitelisted(command)
}

/** Sensitive attachment screening, applied to every channel incl. images. */
object SensitiveAttachment {
    private val sensitiveNames = listOf(
        Regex("""(?i)^\.env(\..+)?$"""),
        Regex("""(?i)^\.envrc$"""),
        Regex("""(?i)^id_(rsa|ed25519|ecdsa|dsa)(\.pub)?$"""),
        Regex("""(?i)\.(pem|key|p12|pfx|keystore|jks|kdbx|ovpn|ppk|p8)$"""),
        Regex("""(?i)(^|[._\-])auth([._\-]|$)"""),
        Regex("""(?i)(^|[._\-])kubeconfig([._\-]|$)"""),
        Regex("""(?i)service[-_]account"""),
        Regex("""(?i)(^|[._\-])(credentials?|secrets?|passwords?|passwd|private[_-]?key)([._\-]|$)"""),
        Regex("""(?i)argossh.*backup.*\.json$"""),
        Regex("""(?i)(^|[._\-])backup[._\-].*\.json$"""),
        Regex("""(?i)(^|[._\-])presets?([._\-].*)?\.json$"""),
        Regex("""(?i)^\.(netrc|npmrc|git-credentials)$"""),
        Regex("""(?i)(^|[._\-])\.?(aws|ssh)([._\-]|$)""")
    )
    // No .pub allowance: renaming a private key to *.pub must not bypass
    // the name screen. Only env templates are allowed.
    private val allowedNames = listOf(
        Regex("""(?i)^\.env\.(example|sample|template)$""")
    )

    /** Returns a block reason for a file name, or null when allowed. */
    fun nameBlockReason(name: String): String? {
        val base = name.substringAfterLast('/').substringAfterLast('\\')
        if (allowedNames.any { it.containsMatchIn(base) }) return null
        return if (sensitiveNames.any { it.containsMatchIn(base) }) {
            "附件 $base 名称疑似凭据/备份/预设文件，已拦截，不发送给模型"
        } else null
    }

    private val strongMarkers = listOf(
        "-----BEGIN" to "私钥",
        "argossh-android-backup" to "ArgoSSH 备份",
        "\"privateKey\"" to "私钥字段",
        "BEGIN OPENSSH PRIVATE KEY" to "私钥"
    )

    /** Returns a block reason for extracted text, or null. Credential-shaped
     *  values that are not strong markers are redacted, not blocked. */
    fun contentBlockReason(text: String): String? {
        for ((marker, label) in strongMarkers) {
            if (text.contains(marker)) return "附件内容含${label}标记，已拦截，不发送给模型"
        }
        if (text.contains("\"agk\"") && text.contains("\"subid\"")) {
            return "附件内容疑似部署预设（含节点配置），已拦截，不发送给模型"
        }
        return null
    }
}

/**
 * Decrypt/parse failure write guard: once a stored slot fails to load, all
 * writes to it are refused so the (possibly recoverable) ciphertext is
 * never overwritten by an empty in-memory default. Backup import uses an
 * explicit force path and clears the guard.
 */
class WriteGuard {
    private val blocked = mutableSetOf<String>()
    @Synchronized fun markFailed(key: String) { blocked += key }
    @Synchronized fun clear(key: String) { blocked -= key }
    @Synchronized fun snapshot(): Set<String> = blocked.toSet()
    @Synchronized fun restore(state: Set<String>) {
        blocked.clear(); blocked += state
    }
    @Synchronized fun isBlocked(key: String): Boolean = key in blocked
    fun check(key: String) {
        if (isBlocked(key)) throw IllegalStateException(
            "本地数据（$key）此前解密/解析失败，已禁止写回以免覆盖可恢复数据；" +
                "请先导出/导入备份或确认后清除该数据")
    }
}

/** Pure backup import planner (missing vs empty vs protected vs selected).
 *  Any explicitly empty category (not just servers) needs a second
 *  confirmation before it may clear existing data. */
object BackupPlanner {
    data class Plan(
        val applied: List<String>,
        val skipped: List<String>,
        val warnings: List<String>,
        val needsEmptyConfirm: List<String>
    ) {
        val needsEmptyServersConfirm: Boolean get() = "servers" in needsEmptyConfirm
    }

    fun plan(
        categories: List<String>,
        present: Set<String>,
        emptyCategories: Set<String>,
        selected: Set<String>,
        protectedCategories: Set<String>,
        confirmEmpty: Boolean,
        legacyPlain: Boolean
    ): Plan {
        val applied = mutableListOf<String>()
        val skipped = mutableListOf<String>()
        val warnings = mutableListOf<String>()
        val needsConfirm = mutableListOf<String>()
        if (legacyPlain) warnings += "旧版明文备份：文件未加密，含凭据明文，导入后请妥善保管/删除原文件"
        for (name in categories) {
            when {
                name !in selected -> skipped += "$name（未勾选）"
                name in protectedCategories -> skipped += "$name（删除保护开启或本机设置损坏，已跳过）"
                name !in present -> skipped += "$name（备份中无此项，已跳过，不清空现有数据）"
                name in emptyCategories && !confirmEmpty -> {
                    needsConfirm += name
                    skipped += "$name（备份中此类别为空，覆盖将清空现有数据，需二次确认）"
                }
                else -> {
                    applied += name
                    if (name in emptyCategories) {
                        warnings += "$name（备份中为空，已确认清空该类别现有数据）"
                    }
                }
            }
        }
        return Plan(applied, skipped, warnings, needsConfirm)
    }

    /** Export inclusion: a selected category whose local slot is missing
     *  is omitted from the backup entirely, never written as []/{} (which
     *  import could not tell apart from a genuinely empty category). */
    fun exportIncluded(selected: Set<String>, presentSlots: Set<String>): Set<String> =
        selected intersect presentSlots
}

/**
 * Delete-protection resolution for backup import. When the local settings
 * slot is damaged, protection flags are unknown: every protectable
 * category plus settings itself is treated as protected, so import can
 * never silently overwrite the provider key or protected data.
 */
object BackupProtection {
    val PROTECTABLE = setOf("chats", "persona", "memory", "skills", "mcp", "providers")

    fun resolve(settingsDamaged: Boolean, storedFlags: Set<String>): Set<String> =
        if (settingsDamaged) PROTECTABLE + "settings" else storedFlags
}

/**
 * Second-confirmation arming for empty-category import, bound to one
 * specific backup text. Arming for file A never authorises file B, and
 * dismissing the dialog clears the arm.
 */
class EmptyConfirmState {
    private var armedForHash: Int? = null
    fun arm(backupText: String) { armedForHash = backupText.hashCode() }
    fun isArmedFor(backupText: String): Boolean =
        armedForHash != null && armedForHash == backupText.hashCode()
    fun clear() { armedForHash = null }
}

/** Credential fields for merge decisions (pure, unit-testable). */
data class CredentialFields(
    val password: String = "",
    val privateKey: String = "",
    val passphrase: String = ""
)

object CredentialMerge {
    /**
     * Empty incoming fields keep existing values. When existing
     * credentials cannot be decrypted, merging is refused outright:
     * an empty incoming field must never overwrite recoverable data.
     * Returns null to signal refusal.
     */
    fun merge(
        existing: CredentialFields?,
        existingLoadFailed: Boolean,
        incoming: CredentialFields
    ): CredentialFields? {
        if (existingLoadFailed) return null
        if (existing == null) return incoming
        return CredentialFields(
            password = incoming.password.ifEmpty { existing.password },
            privateKey = incoming.privateKey.ifEmpty { existing.privateKey },
            passphrase = incoming.passphrase.ifEmpty { existing.passphrase }
        )
    }
}

/**
 * One-shot stop token for a single AI generation. Every stage (stream,
 * tool confirmation, SSH, MCP load/call) rechecks the same token, and
 * nothing resets it: a stop pressed during thinking/MCP loading or
 * right after confirming still prevents execution.
 */
class StopToken {
    @Volatile var stopped: Boolean = false
        private set
    fun stop() { stopped = true }
    fun throwIfStopped(stage: String) {
        if (stopped) throw IllegalStateException("已停止生成（$stage），未继续执行")
    }
}

/**
 * Known-secret collection for outbound redaction. Fail-closed: if any
 * source cannot be decrypted/loaded, collection throws and the caller
 * must abort sending instead of sending with an incomplete secret set.
 */
object SecretCollector {
    fun collect(sources: List<Pair<String, () -> List<String>>>): List<String> {
        val secrets = mutableListOf<String>()
        for ((label, load) in sources) {
            val values = try {
                load()
            } catch (error: Exception) {
                throw IllegalStateException(
                    "已知密钥收集失败（$label）：${error.message}。" +
                        "为避免密钥明文出站，已中止发送。", error)
            }
            secrets += values.filter { it.isNotEmpty() }
        }
        return secrets
    }
}

/**
 * Element-level backup schema validation over generic parsed JSON
 * (Map/List/String/Number/Boolean/null). Top-level shape alone is not
 * enough: a corrupt inner element must fail validation before any
 * write, never be written and reported as success.
 */
object BackupSchema {
    /** Returns an error message, or null when valid. */
    fun validateCategory(name: String, value: Any?): String? = when (name) {
        "chats" -> validateObjectArray(name, value, required = setOf("id")) { i, o ->
            typeError("chats[$i].messages", o["messages"], List::class) ?:
            (o["messages"] as? List<*>)?.let { msgs ->
                msgs.indices.firstNotNullOfOrNull { j ->
                    val m = msgs[j] as? Map<*, *>
                        ?: return@let "备份校验失败：chats[$i].messages[$j] 不是对象"
                    if (m["id"] !is String || (m["id"] as String).isEmpty())
                        "备份校验失败：chats[$i].messages[$j] 缺少 id"
                    else if (m["role"] != null && m["role"] !in
                        setOf("USER", "ASSISTANT", "SYSTEM", "TOOL"))
                        "备份校验失败：chats[$i].messages[$j].role 无效"
                    else if (m["content"] != null && m["content"] !is String)
                        "备份校验失败：chats[$i].messages[$j].content 类型无效"
                    else if (m["attachments"] != null && m["attachments"] !is List<*>)
                        "备份校验失败：chats[$i].messages[$j].attachments 类型无效"
                    else null
                }
            }
        }
        "memory", "skills", "mcp" -> validateObjectArray(name, value,
            required = setOf("id")) { i, o ->
            listOf("title", "content", "name", "url", "token").firstNotNullOfOrNull { f ->
                if (o[f] != null && o[f] !is String)
                    "备份校验失败：$name[$i].$f 类型无效" else null
            } ?: if (o["enabled"] != null && o["enabled"] !is Boolean)
                "备份校验失败：$name[$i].enabled 类型无效" else null
        }
        "persona" -> {
            val map = value as? Map<*, *>
                ?: return "备份校验失败：persona 不是对象"
            for ((k, v) in map) {
                val doc = v as? Map<*, *>
                    ?: return "备份校验失败：persona.$k 不是对象"
                if (doc["content"] != null && doc["content"] !is String)
                    return "备份校验失败：persona.$k.content 类型无效"
                if (doc["enabled"] != null && doc["enabled"] !is Boolean)
                    return "备份校验失败：persona.$k.enabled 类型无效"
            }
            null
        }
        "settings" -> validateFlatObject(name, value,
            stringFields = setOf("appearance", "aiName", "userName", "aiAvatar",
                "userAvatar", "systemPrompt", "reasoningEffort", "replyLanguage",
                "confirmMode", "userAgentMode", "customUserAgent"),
            boolFields = setOf("planMode", "memoryDefaultOn", "protectMemory",
                "protectSkills", "protectPersona", "protectMcp", "protectChats",
                "confirmEveryCommand", "temperatureEnabled", "protectProviders",
                "reasoningEffortSet"),
            numberFields = setOf("temperature", "maxOutputTokens",
                "commandTimeoutSeconds", "maxToolRounds"))
        "providers" -> {
            val map = value as? Map<*, *>
                ?: return "备份校验失败：providers 不是对象"
            val list = map["providers"]
            if (list != null && list !is List<*>)
                return "备份校验失败：providers.providers 类型无效"
            (list as? List<*>)?.firstNotNullOfOrNull { item ->
                val o = item as? Map<*, *>
                    ?: return@firstNotNullOfOrNull "备份校验失败：providers 条目不是对象"
                listOf("id", "kind", "name", "baseUrl", "selectedModel",
                    "protocolKind", "customUserAgent", "apiKey")
                    .firstNotNullOfOrNull { f ->
                        if (o[f] != null && o[f] !is String)
                            "备份校验失败：providers.$f 类型无效" else null
                    } ?: if (o["models"] != null && o["models"] !is List<*>)
                        "备份校验失败：providers.models 类型无效" else null
            } ?: if (map["activeProviderId"] != null &&
                map["activeProviderId"] !is String)
                "备份校验失败：providers.activeProviderId 类型无效" else null
        }
        "provider" -> validateFlatObject(name, value,
            stringFields = setOf("baseUrl", "model", "apiKey"), boolFields = emptySet())
        "presets" -> {
            val map = value as? Map<*, *>
                ?: return "备份校验失败：presets 不是对象"
            for ((serverId, v) in map) {
                val preset = v as? Map<*, *>
                    ?: return "备份校验失败：presets.$serverId 不是对象"
                val protocols: Any? = preset["protocols"]
                if (protocols != null && protocols !is Map<*, *>) {
                    return "备份校验失败：presets.$serverId.protocols 类型无效"
                }
                if (protocols is Map<*, *>) {
                    for ((variable, state) in protocols) {
                        val st = state as? Map<*, *>
                            ?: return "备份校验失败：presets.$serverId.protocols.$variable 不是对象"
                        if (st["enabled"] != null && st["enabled"] !is Boolean)
                            return "备份校验失败：presets.$serverId.protocols.$variable.enabled 类型无效"
                        if (st["port"] != null && st["port"] !is String)
                            return "备份校验失败：presets.$serverId.protocols.$variable.port 类型无效"
                    }
                }
                for (f in listOf("uuid", "reym", "name", "warp", "subid", "subpt",
                    "argoMode", "agn", "agk", "cfip", "cdnym", "hyjpt", "ippz",
                    "commandType")) {
                    if (preset[f] != null && preset[f] !is String)
                        return "备份校验失败：presets.$serverId.$f 类型无效"
                }
                for (f in listOf("subEnabled", "agqcUdp", "alns", "oap")) {
                    if (preset[f] != null && preset[f] !is Boolean)
                        return "备份校验失败：presets.$serverId.$f 类型无效"
                }
            }
            null
        }
        else -> null
    }

    private fun typeError(
        label: String, value: Any?, type: kotlin.reflect.KClass<*>
    ): String? =
        if (value != null && !type.isInstance(value))
            "备份校验失败：$label 类型无效" else null

    private fun validateObjectArray(
        name: String,
        value: Any?,
        required: Set<String>,
        elementCheck: (Int, Map<*, *>) -> String?
    ): String? {
        val list = value as? List<*>
            ?: return "备份校验失败：$name 不是数组"
        val seenIds = mutableSetOf<String>()
        for (i in list.indices) {
            val o = list[i] as? Map<*, *>
                ?: return "备份校验失败：$name[$i] 不是对象"
            for (field in required) {
                val v = o[field]
                if (v !is String || v.isEmpty())
                    return "备份校验失败：$name[$i] 缺少 $field"
                if (field == "id" && !seenIds.add(v))
                    return "备份校验失败：$name id 重复"
            }
            elementCheck(i, o)?.let { return it }
        }
        return null
    }

    private fun validateFlatObject(
        name: String,
        value: Any?,
        stringFields: Set<String>,
        boolFields: Set<String>,
        numberFields: Set<String> = emptySet()
    ): String? {
        val map = value as? Map<*, *>
            ?: return "备份校验失败：$name 不是对象"
        for ((k, v) in map) {
            if (v == null) continue
            when (k) {
                in stringFields -> if (v !is String)
                    return "备份校验失败：$name.$k 类型无效"
                in boolFields -> if (v !is Boolean)
                    return "备份校验失败：$name.$k 类型无效"
                in numberFields -> if (v !is Number)
                    return "备份校验失败：$name.$k 类型无效"
            }
        }
        return null
    }
}

/** Bounded stream reading so size limits bite before memory does. */
object LimitedReader {
    class TooLarge(message: String) : Exception(message)

    fun readLimited(input: java.io.InputStream, maxBytes: Long, label: String): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        val buffer = ByteArray(64 * 1024)
        var total = 0L
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            total += count
            if (total > maxBytes) throw TooLarge("$label 超过 ${maxBytes / 1024 / 1024}MB 上限，已停止读取")
            out.write(buffer, 0, count)
        }
        return out.toByteArray()
    }
}

object PersonaPrompt {
    fun build(
        docs: List<PersonaDoc>,
        memory: List<MemoryEntry>,
        memoryOn: Boolean,
        skill: Skill?
    ): String {
        val sb = StringBuilder()
        sb.append("你是 ArgoSSH 内置 AI 助手。已知密钥与凭据形态在出站前脱敏；")
        sb.append("执行命令前说明目的，破坏性操作必须等待用户二次确认。\n")
        docs.filter { it.enabled && it.content.isNotBlank() }.forEach {
            sb.append("\n## ").append(it.key).append("\n").append(it.content.trim()).append("\n")
        }
        if (memoryOn && memory.isNotEmpty()) {
            sb.append("\n## 记忆\n")
            memory.forEach { sb.append("- ").append(it.title).append("：").append(it.content).append("\n") }
        }
        if (skill != null && skill.enabled) {
            sb.append("\n## 当前技能：").append(skill.name).append("\n").append(skill.content.trim()).append("\n")
        }
        return sb.toString()
    }

    fun nameFromMarkdown(content: String): String {
        content.lineSequence().take(100).forEach { line ->
            val m = Regex("^\\s*-\\s*\\*\\*Name:\\*\\*\\s*(.+)$").find(line)
            if (m != null) return m.groupValues[1].trim()
        }
        return ""
    }
}

object McpProtocol {
    fun request(id: Int, method: String, paramsJson: String): String =
        """{"jsonrpc":"2.0","id":$id,"method":${jsonString(method)},"params":$paramsJson}"""

    fun initializeParams(): String =
        """{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"ArgoSSH Android","version":"1.0.16"}}"""

    fun callParams(tool: String, argumentsJson: String): String =
        """{"name":${jsonString(tool)},"arguments":${argumentsJson.ifBlank { "{}" }}}"""

    /**
     * Public endpoints must be HTTPS. Plain http is allowed only for IP
     * literals in loopback/private/CGNAT ranges (checked as parsed
     * addresses, never by string prefix, so 127.0.0.1.evil.com and other
     * domain names never count as private). The app permits cleartext at
     * the platform level solely so these gated private-IP http endpoints
     * work; every HTTP client in the app passes through this check and
     * refuses redirects, so tokens never go to a public http endpoint.
     */
    fun urlAllowed(url: String, label: String = "MCP"): String? {
        val trimmed = url.trim()
        val uri = runCatching { java.net.URI(trimmed) }.getOrNull()
            ?: return "$label 地址格式无效"
        val scheme = uri.scheme?.lowercase()
        // java.net.URI returns null host for IPv4-mapped IPv6 literals.
        val host = uri.host ?: uri.authority
            ?.takeIf { it.startsWith("[") }
            ?.substringAfter("[")?.substringBefore("]")
            ?: return "$label 地址缺少主机名"
        return when (scheme) {
            "https" -> null
            "http" -> if (isPrivateIpLiteral(host)) null
                else "公网 $label 强制 HTTPS，http 只放宽本机与私网 IP 地址（域名不算私网）"
            else -> "$label 地址必须以 https:// 开头（私网 IP 可用 http://）"
        }
    }

    fun isPrivateIpLiteral(host: String): Boolean {
        val h = host.trim().lowercase().removeSurrounding("[", "]")
        if (h == "localhost") return true
        if (h.contains(':')) return isPrivateIpv6(h)
        val parts = h.split('.')
        if (parts.size != 4) return false
        val octets = parts.map { part ->
            if (part.isEmpty() || part.length > 3 || !part.all { it.isDigit() }) return false
            if (part.length > 1 && part.startsWith("0")) return false // no octal tricks
            part.toInt().also { if (it > 255) return false }
        }
        val (a, b) = octets[0] to octets[1]
        return a == 127 || a == 10 || (a == 172 && b in 16..31) ||
            (a == 192 && b == 168) || (a == 169 && b == 254) ||
            (a == 100 && b in 64..127)
    }

    /** Numeric hextet judgement: fc00::/7, fe80::/10 and ::1 only.
     *  Prefix tricks like fc1:: / fd1:: / fe8:: are public addresses
     *  and must not be treated as private (http would leak the token). */
    fun isPrivateIpv6(host: String): Boolean {
        var h = host.trim().lowercase().removeSurrounding("[", "]")
        // IPv4-mapped tail, e.g. ::ffff:192.168.1.1
        if (h.contains('.')) {
            val tail = h.substringAfterLast(':')
            // Only the IPv4-mapped form ::ffff:a.b.c.d inherits the
            // embedded IPv4 judgement.
            return h == "::ffff:$tail" && isPrivateIpLiteral(tail)
        }
        val halves = h.split("::")
        if (halves.size > 2) return false
        fun parseGroups(part: String): List<Int>? {
            if (part.isEmpty()) return emptyList()
            return part.split(':').map { group ->
                if (group.isEmpty() || group.length > 4 ||
                    !group.all { it in '0'..'9' || it in 'a'..'f' }) return null
                group.toInt(16)
            }
        }
        val left = parseGroups(halves[0]) ?: return false
        val groups: List<Int> = if (halves.size == 2) {
            val right = parseGroups(halves[1]) ?: return false
            if (left.size + right.size > 7) return false
            left + List(8 - left.size - right.size) { 0 } + right
        } else {
            if (left.size != 8) return false
            left
        }
        if (groups.size != 8) return false
        val first = groups[0]
        return (first and 0xfe00) == 0xfc00 ||   // fc00::/7 unique local
            (first and 0xffc0) == 0xfe80 ||      // fe80::/10 link local
            groups == listOf(0, 0, 0, 0, 0, 0, 0, 1) // ::1 loopback
    }
}

fun jsonString(value: String): String {
    val sb = StringBuilder("\"")
    value.forEach { ch ->
        when (ch) {
            '"' -> sb.append("\\\"")
            '\\' -> sb.append("\\\\")
            '\n' -> sb.append("\\n")
            '\r' -> sb.append("\\r")
            '\t' -> sb.append("\\t")
            else -> if (ch.code < 0x20) sb.append(String.format("\\u%04x", ch.code)) else sb.append(ch)
        }
    }
    return sb.append('"').toString()
}

/** Text extraction for zip / Office Open XML / EPUB (all zip containers).
 *  Decompression is bounded per entry and in total so a zip bomb cannot
 *  exhaust memory; sensitive-named entries are skipped, never extracted. */
object ZipTextExtractor {
    private val textExtensions = setOf(
        "txt", "md", "json", "csv", "log", "xml", "yml", "yaml", "ini", "conf",
        "sh", "py", "kt", "java", "swift", "js", "ts", "html", "css", "toml"
    )
    const val MAX_ENTRIES = 200
    const val MAX_ENTRY_BYTES = 4L * 1024 * 1024
    const val MAX_TOTAL_BYTES = 12L * 1024 * 1024

    /** Hard cap on total inflated bytes, extracted AND drained alike,
     *  so skipping a huge entry cannot burn unbounded CPU inflating it. */
    const val MAX_INFLATED_BYTES = 64L * 1024 * 1024

    fun extract(
        bytes: ByteArray,
        maxChars: Int = 60_000,
        maxInflatedBytes: Long = MAX_INFLATED_BYTES
    ): String {
        val sb = StringBuilder()
        var totalRead = 0L
        var totalInflated = 0L
        ZipInputStream(ByteArrayInputStream(bytes)).use { zip ->
            var entry = zip.nextEntry
            var count = 0
            while (entry != null && sb.length < maxChars) {
                count++
                if (count > MAX_ENTRIES) {
                    sb.append("\n[条目超过 $MAX_ENTRIES 个，其余已跳过]")
                    break
                }
                if (totalInflated > maxInflatedBytes) {
                    sb.append("\n[解压总量超过上限，其余条目已跳过]")
                    break
                }
                val name = entry.name
                val ext = name.substringAfterLast('.', "").lowercase()
                val officeXml = name.startsWith("word/") || name.startsWith("xl/") ||
                    name.startsWith("ppt/") || ext == "xhtml" || ext == "opf" || ext == "ncx"
                var extractedHere = 0L
                when {
                    entry.isDirectory -> Unit
                    SensitiveAttachment.nameBlockReason(name) != null ->
                        sb.append("\n[已拦截敏感文件] ").append(name)
                    ext in textExtensions || officeXml -> {
                        val budget = minOf(MAX_ENTRY_BYTES, MAX_TOTAL_BYTES - totalRead)
                        if (budget <= 0) {
                            sb.append("\n[解压总量超限，其余条目已跳过]")
                            break
                        }
                        val rawBytes = readEntryLimited(zip, budget)
                        extractedHere = rawBytes.size.toLong()
                        totalRead += extractedHere
                        val raw = rawBytes.toString(Charsets.UTF_8)
                        val block = SensitiveAttachment.contentBlockReason(raw)
                        if (block != null) {
                            sb.append("\n[已拦截] ").append(name).append("：").append(block)
                        } else {
                            val text = if (officeXml || ext == "xml" || ext == "xhtml" || ext == "html") {
                                stripXml(raw)
                            } else raw
                            if (text.isNotBlank()) {
                                sb.append("\n--- ").append(name).append(" ---\n")
                                sb.append(Redactor.redact(text).take(maxChars - sb.length))
                            }
                        }
                    }
                    else -> sb.append("\n[文件] ").append(name)
                }
                // Drain the remainder ourselves and count it: letting
                // nextEntry() drain silently would inflate gigabytes
                // of a skipped entry with no cap.
                val drainBudget = maxInflatedBytes - totalInflated - extractedHere
                val drained = drainEntry(zip, drainBudget)
                totalInflated += extractedHere + drained
                if (drained > drainBudget) {
                    sb.append("\n[条目 $name 解压量超过上限，已停止解压其余条目]")
                    break
                }
                entry = zip.nextEntry
            }
            if (count == 0) sb.append("（压缩包为空或无法读取）")
        }
        return sb.toString().trim()
    }

    /** Read at most [maxBytes] from the current entry. */
    private fun readEntryLimited(zip: ZipInputStream, maxBytes: Long): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        val buffer = ByteArray(32 * 1024)
        var total = 0L
        while (total < maxBytes) {
            val want = minOf(buffer.size.toLong(), maxBytes - total).toInt()
            val count = zip.read(buffer, 0, want)
            if (count < 0) break
            total += count
            out.write(buffer, 0, count)
        }
        return out.toByteArray()
    }

    /** Drain at most [budget]+1 bytes; returns bytes drained. A return
     *  greater than [budget] means the cap was exceeded. */
    private fun drainEntry(zip: ZipInputStream, budget: Long): Long {
        if (budget < 0) return 1
        val buffer = ByteArray(32 * 1024)
        var total = 0L
        while (total <= budget) {
            val want = minOf(buffer.size.toLong(), budget + 1 - total).toInt()
            if (want <= 0) break
            val count = zip.read(buffer, 0, want)
            if (count < 0) break
            total += count
        }
        return total
    }

    fun stripXml(xml: String): String = xml
        .replace(Regex("(?i)</(w:p|a:p|p|div|li|tr|h[1-6])>"), "\n")
        .replace(Regex("<[^>]+>"), " ")
        .replace("&amp;", "&").replace("&lt;", "<").replace("&gt;", ">")
        .replace("&quot;", "\"").replace("&apos;", "'").replace("&nbsp;", " ")
        .replace(Regex("[ \t]+"), " ")
        .replace(Regex("\n{3,}"), "\n\n")
        .trim()
}

/** Password-derived AES-GCM backup encryption (PBKDF2-HmacSHA256). */
object BackupCrypto {
    private const val ITERATIONS = 210_000

    fun encrypt(plain: ByteArray, password: String): ByteArray {
        val salt = ByteArray(16).also { SecureRandom().nextBytes(it) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key(password, salt))
        val iv = cipher.iv
        val body = cipher.doFinal(plain)
        return salt + iv + body
    }

    fun decrypt(payload: ByteArray, password: String): ByteArray {
        require(payload.size > 28) { "备份文件损坏" }
        val salt = payload.copyOfRange(0, 16)
        val iv = payload.copyOfRange(16, 28)
        val body = payload.copyOfRange(28, payload.size)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(password, salt), GCMParameterSpec(128, iv))
        return cipher.doFinal(body)
    }

    private fun key(password: String, salt: ByteArray): SecretKeySpec {
        val spec = PBEKeySpec(password.toCharArray(), salt, ITERATIONS, 256)
        val bytes = SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256")
            .generateSecret(spec).encoded
        return SecretKeySpec(bytes, "AES")
    }

    fun encodeBase64(bytes: ByteArray): String = Base64.getEncoder().encodeToString(bytes)
    fun decodeBase64(text: String): ByteArray = Base64.getDecoder().decode(text.trim())
}
