package com.weibreeze.argossh.core

import kotlin.math.max
import kotlin.math.min

object CommandBuilder {
    private const val SCRIPT_CURL =
        "bash <(curl -Ls https://raw.githubusercontent.com/yonggekkk/argosbx/main/argosbx.sh)"
    private const val SCRIPT_WGET =
        "bash <(wget -qO- https://raw.githubusercontent.com/yonggekkk/argosbx/main/argosbx.sh)"

    fun scriptCommand(config: DeployConfig): String =
        if (config.commandType == "wget") SCRIPT_WGET else SCRIPT_CURL

    fun shellQuoted(value: String): String =
        "'" + value.replace("'", "'\\''") + "'"

    fun isValidPort(text: String): Boolean {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return true
        if (!trimmed.all { it.isDigit() }) return false
        val value = trimmed.toIntOrNull() ?: return false
        return value in 1..65535
    }

    fun validate(config: DeployConfig): List<String> {
        val problems = mutableListOf<String>()
        val enabledArgo = DeployInterlocks.argoVariables.filter {
            config.state(it).enabled
        }
        if (enabledArgo.size > 1) {
            problems += "VLESS-WS-enc / VMess-WS / VLESS-XHTTP-enc 三个协议互斥，" +
                "同时只能开一个"
        }
        if (config.enabledVariables.isEmpty()) {
            problems += "至少选择一个协议"
        }
        config.enabledVariables.forEach { variable ->
            if (!isValidPort(config.state(variable).port)) {
                problems += "${ProtocolCatalog.title(variable)} 端口无效，留空为随机端口"
            }
        }
        if (config.subEnabled && !isValidPort(config.subpt)) {
            problems += "订阅端口无效，留空为随机端口"
        }
        if (config.argoMode.isNotEmpty() &&
            config.argoMode !in DeployInterlocks.argoVariables
        ) {
            problems += "Argo 隧道选择无效，请重新选择"
        } else if (config.argoMode.isNotEmpty() &&
            !config.state(config.argoMode).enabled
        ) {
            // Mismatch guard: never let normalized() silently swap the
            // deployed protocol to the Argo-selected one.
            val title = ProtocolCatalog.title(config.argoMode)
            problems += "Argo 已选择 $title，但该协议未启用，" +
                "与协议开关不一致，请重新选择 Argo 隧道协议"
        } else if (config.argoMode.isEmpty() && enabledArgo.isNotEmpty()) {
            // Protocol on means Argo on; a raw config like this (legacy
            // preset before normalized write-back) must not deploy
            // without the tunnel the locked rows imply.
            val title = ProtocolCatalog.title(enabledArgo.first())
            problems += "$title 已开启但 Argo 隧道未选择，" +
                "开启该协议即走 Argo，请确认隧道选择"
        }
        if (config.argoMode == "vxpt" &&
            (config.agn.trim().isEmpty() || config.agk.trim().isEmpty())
        ) {
            problems += "VLESS-XHTTP-enc 走 Argo 时必须填写固定隧道域名和 Token"
        }
        if (config.state("nvpt").enabled && !config.alns) {
            problems += "Naiveproxy 需要先开启域名 IP 证书 TLS（alns）"
        }
        val usedPorts = mutableMapOf<String, String>()
        config.enabledVariables.forEach { variable ->
            val port = config.state(variable).port.trim()
            if (port.isNotEmpty()) {
                val previous = usedPorts.put(port, ProtocolCatalog.title(variable))
                if (previous != null) {
                    problems += "端口 $port 被 $previous 与 " +
                        "${ProtocolCatalog.title(variable)} 重复使用"
                }
            }
        }
        if (config.subEnabled && config.subpt.trim().isNotEmpty() &&
            usedPorts.containsKey(config.subpt.trim())
        ) {
            problems += "订阅端口 ${config.subpt.trim()} 与协议端口重复"
        }
        if (config.uuid.isNotBlank() &&
            !Regex("^[0-9a-fA-F-]{36}$").matches(config.uuid.trim())
        ) {
            problems += "UUID 格式不正确，留空为随机生成"
        }
        if (config.state("hypt").enabled && config.hyjpt.isNotBlank() &&
            !Regex("""^\d{1,5}:\d{1,5}$""").matches(config.hyjpt.trim())
        ) {
            problems += "HY2 端口跳跃格式应为 起始:结束，如 20000:30000"
        }
        listOf(
            "Reality 域名" to config.reym,
            "固定隧道域名" to config.agn,
            "CDN 优选" to config.cfip,
            "CF 解析域名" to config.cdnym
        ).forEach { (label, value) ->
            if (value.any { it.isWhitespace() }) problems += "$label 不能包含空格"
        }
        return problems
    }

    fun variableAssignments(rawConfig: DeployConfig): String {
        // Defense in depth: even a raw multi-open config (legacy preset,
        // hand-built) must never emit more than one Argo protocol.
        val config = DeployInterlocks.normalized(rawConfig)
        val pairs = mutableListOf<Pair<String, String>>()

        config.enabledVariables.forEach { variable ->
            pairs += variable to config.state(variable).port.trim()
        }

        fun addIfNotEmpty(key: String, value: String) {
            val trimmed = value.trim()
            if (trimmed.isNotEmpty()) pairs += key to trimmed
        }

        addIfNotEmpty("warp", config.warp)
        addIfNotEmpty("uuid", config.uuid)
        if (listOf("vlpt", "xhpt", "arpt").any { config.state(it).enabled }) {
            addIfNotEmpty("reym", config.reym)
        }
        if (listOf("vmpt", "xcpt", "vwpt", "vxpt").any { config.state(it).enabled }) {
            addIfNotEmpty("cfip", config.cfip)
        }
        if (config.alns) pairs += "alns" to "y"
        if (config.state("hypt").enabled) addIfNotEmpty("hyjpt", config.hyjpt)
        if (listOf("vmpt", "vwpt", "vxpt").any { config.state(it).enabled }) {
            addIfNotEmpty("cdnym", config.cdnym)
        }
        addIfNotEmpty("name", config.name)
        addIfNotEmpty("ippz", config.ippz)

        if (config.subEnabled) {
            pairs += "sub" to "y"
            addIfNotEmpty("subid", config.subid)
            addIfNotEmpty("subpt", config.subpt)
        }

        if (config.argoMode.isNotEmpty()) {
            pairs += "argo" to config.argoMode
            pairs += "agqc" to if (config.agqcUdp) "y" else ""
            addIfNotEmpty("agn", config.agn)
            addIfNotEmpty("agk", config.agk)
        }

        if (config.oap) pairs += "oap" to "y"

        return pairs.joinToString(" ") { (key, value) -> "$key=${shellQuoted(value)}" }
    }

    fun deployCommand(config: DeployConfig): String {
        val variables = variableAssignments(config)
        val script = scriptCommand(config)
        return if (variables.isEmpty()) script else "$variables $script"
    }

    fun resetCommand(config: DeployConfig): String = deployCommand(config) + " rep"

    fun maintenanceCommand(subcommand: String, config: DeployConfig): String {
        if (subcommand == "list" && config.ippz in setOf("4", "6")) {
            return "ippz=${shellQuoted(config.ippz)} ${scriptCommand(config)} list"
        }
        return "${scriptCommand(config)} $subcommand"
    }
}

object CommandParser {
    data class Result(
        val config: DeployConfig,
        val recognized: Int,
        val notes: List<String>
    )

    fun extractRecoveredCommand(log: String): String? {
        log.lineSequence().forEach { line ->
            val marker = "上次输入的完整脚本："
            val index = line.indexOf(marker)
            if (index < 0) return@forEach
            val command = line.substring(index + marker.length).trim()
            if (command.contains("argosbx.sh") && parse(command) != null) {
                return command
            }
        }
        return null
    }

    fun parse(text: String): Result? {
        if (!text.contains("argosbx.sh")) return null
        val head = text.substringBefore("bash <(")
        val pattern = Regex("""([A-Za-z_][A-Za-z0-9_]*)=('(?:[^']|'\\'')*'|"[^"]*"|[^\s]*)""")
        val variables = pattern.findAll(head).map { match ->
            var value = match.groupValues[2]
            if (value.length >= 2 && value.first() == '\'' && value.last() == '\'') {
                value = value.drop(1).dropLast(1).replace("'\\''", "'")
            } else if (value.length >= 2 && value.first() == '"' && value.last() == '"') {
                value = value.drop(1).dropLast(1)
            }
            match.groupValues[1] to value
        }.toList()

        val known = ProtocolCatalog.all.map { it.variable }.toSet() + setOf(
            "warp", "uuid", "reym", "cfip", "alns", "hyjpt", "cdnym", "name", "ippz",
            "sub", "subid", "subpt", "argo", "agqc", "agn", "agk", "oap"
        )
        val recognized = variables.filter { it.first in known }
        if (recognized.isEmpty()) return null

        var config = DeployConfig()
        val notes = mutableListOf<String>()
        config.commandType = when {
            text.contains("wget -qO-") -> "wget"
            text.contains("curl -Ls") -> "curl"
            else -> config.commandType
        }

        val seen = mutableSetOf<String>()
        recognized.forEach { (key, value) ->
            if (!seen.add(key)) notes += "变量 $key 重复出现，已取最后一个值。"
            if (ProtocolCatalog.all.any { it.variable == key }) {
                config.setState(key, ProtocolState(enabled = true, port = value))
                return@forEach
            }
            when (key) {
                "warp" -> config.warp = value
                "uuid" -> config.uuid = value
                "reym" -> config.reym = value
                "cfip" -> config.cfip = value
                "alns" -> config.alns = isTruthy(value)
                "hyjpt" -> config.hyjpt = value
                "cdnym" -> config.cdnym = value
                "name" -> config.name = value
                "ippz" -> config.ippz = value
                "sub" -> if (isTruthy(value)) config.subEnabled = true
                "subid" -> {
                    config.subid = value
                    if (value.isNotEmpty()) config.subEnabled = true
                }
                "subpt" -> {
                    config.subpt = value
                    if (value.isNotEmpty()) config.subEnabled = true
                }
                "argo" -> if (value in DeployInterlocks.argoVariables) config.argoMode = value
                "agqc" -> config.agqcUdp = value == "y"
                "agn" -> config.agn = value
                "agk" -> config.agk = value
                "oap" -> config.oap = isTruthy(value)
            }
        }

        if (config.state("nvpt").enabled && !config.alns) {
            notes += "Naiveproxy 需要 alns，已关闭 Naiveproxy，请开启 alns 后再打开。"
        }
        val enabledArgo = DeployInterlocks.argoVariables.filter { config.state(it).enabled }
        if (enabledArgo.size > 1) {
            val keep = if (config.argoMode in enabledArgo) config.argoMode else enabledArgo.first()
            notes += "三个 Argo 协议互斥，已保留 ${ProtocolCatalog.title(keep)}。"
            config.argoMode = keep
        }
        config = DeployInterlocks.normalized(config)
        if (config.enabledVariables.isEmpty()) return null
        return Result(config, recognized.size, notes)
    }
}

private fun isTruthy(value: String): Boolean =
    value.trim().lowercase() in setOf("y", "yes", "true", "1")

object LinkExtractor {
    private val schemes = listOf(
        "vless", "vmess", "hysteria2", "hy2", "tuic", "anytls",
        "ss", "socks5", "socks", "snell", "naive+https", "trojan"
    )

    fun extract(text: String): List<String> {
        val schemePattern = schemes.joinToString("|") { Regex.escape(it) }
        val pattern = Regex("""(?:$schemePattern)://[^\s"'<>{}|]+|https?://[^\s"'<>{}|]+""")
        val found = linkedSetOf<String>()
        pattern.findAll(text).forEach { match ->
            var link = match.value
            while (link.isNotEmpty() && link.last() in "，。；、,.);") {
                link = link.dropLast(1)
            }
            while (link.endsWith("]") &&
                link.count { it == ']' } > link.count { it == '[' }
            ) {
                link = link.dropLast(1)
            }
            if (isNodeOrSubscriptionLink(link)) found += link
        }
        return found.toList()
    }

    private fun isNodeOrSubscriptionLink(link: String): Boolean {
        val lower = link.lowercase()
        if (schemes.any { lower.startsWith("$it://") }) return true
        if (!lower.startsWith("http://") && !lower.startsWith("https://")) return false
        val excluded = listOf(
            "github.com", "raw.githubusercontent.com", "argosbx", "cloudflare.com",
            "letsencrypt.org", "wikipedia.org"
        )
        return excluded.none { lower.contains(it) }
    }
}

data class ServerStatus(
    var osName: String = "",
    var uptimeSeconds: Long = 0,
    var load1: Double = 0.0,
    var load5: Double = 0.0,
    var load15: Double = 0.0,
    var cores: Int = 0,
    var cpuPercent: Double = 0.0,
    var memTotalKb: Long = 0,
    var memAvailableKb: Long = 0,
    var diskTotalKb: Long = 0,
    var diskUsedKb: Long = 0,
    var diskAvailKb: Long = 0,
    var netRxBytesPerSec: Double = 0.0,
    var netTxBytesPerSec: Double = 0.0,
    var netRxTotalBytes: Long = 0,
    var netTxTotalBytes: Long = 0
) {
    val memUsedKb: Long get() = max(memTotalKb - memAvailableKb, 0)
    val memPercent: Double
        get() = if (memTotalKb > 0) memUsedKb.toDouble() / memTotalKb * 100 else 0.0
    val diskPercent: Double
        get() {
            val denominator = if (diskAvailKb > 0) {
                (diskUsedKb + diskAvailKb).toDouble()
            } else {
                diskTotalKb.toDouble()
            }
            return if (denominator > 0) {
                min(max(diskUsedKb / denominator * 100, 0.0), 100.0)
            } else {
                0.0
            }
        }

    val uptimeText: String
        get() {
            val days = uptimeSeconds / 86400
            val hours = (uptimeSeconds % 86400) / 3600
            val minutes = (uptimeSeconds % 3600) / 60
            return when {
                days > 0 -> "${days}天 ${hours}小时"
                hours > 0 -> "${hours}小时 ${minutes}分钟"
                else -> "${minutes}分钟"
            }
        }

    companion object {
        // Same read-only probe as iOS: no package is installed on the server.
        val probeCommand: String = """
            os=${'$'}(. /etc/os-release 2>/dev/null; echo "${'$'}PRETTY_NAME")
            [ -z "${'$'}os" ] && os=${'$'}(uname -sr)
            echo "os=${'$'}os"
            echo "uptime=${'$'}(cut -d. -f1 /proc/uptime)"
            echo "load=${'$'}(cut -d' ' -f1-3 /proc/loadavg)"
            echo "cores=${'$'}(grep -c ^processor /proc/cpuinfo)"
            awk '/^MemTotal:/{t=${'$'}2} /^MemAvailable:/{a=${'$'}2} /^MemFree:/{f=${'$'}2} /^Buffers:/{b=${'$'}2} /^Cached:/{c=${'$'}2} /^SReclaimable:/{sr=${'$'}2} /^Shmem:/{sh=${'$'}2} END{if(a==""){a=f+b+c+sr-sh; if(a<0)a=0; if(t>0&&a>t)a=t} print "mem=" t " " a}' /proc/meminfo
            df -Pk / | awk 'NR==2{print "disk=" ${'$'}2 " " ${'$'}3 " " ${'$'}4}'
            echo "cpu1=${'$'}(head -1 /proc/stat)"
            awk 'NR>2{gsub(":","",${'$'}1); if(${'$'}1!="lo"){rx+=${'$'}2; tx+=${'$'}10}} END{printf "net1=%.0f %.0f\n", rx, tx}' /proc/net/dev
            sleep 1
            echo "cpu2=${'$'}(head -1 /proc/stat)"
            awk 'NR>2{gsub(":","",${'$'}1); if(${'$'}1!="lo"){rx+=${'$'}2; tx+=${'$'}10}} END{printf "net2=%.0f %.0f\n", rx, tx}' /proc/net/dev
        """.trimIndent()

        fun parse(output: String): ServerStatus {
            val status = ServerStatus()
            var cpu1 = emptyList<Long>()
            var cpu2 = emptyList<Long>()
            var net1 = emptyList<Long>()
            var net2 = emptyList<Long>()

            output.lineSequence().forEach { line ->
                val separator = line.indexOf('=')
                if (separator < 0) return@forEach
                val key = line.substring(0, separator)
                val value = line.substring(separator + 1).trim()
                val numbers = value.split(Regex("\\s+")).mapNotNull { it.toDoubleOrNull() }
                fun safeLong(number: Double?): Long {
                    if (number == null || !number.isFinite()) return 0
                    return min(max(number, 0.0), 9_007_199_254_740_992.0).toLong()
                }
                when (key) {
                    "os" -> status.osName = value
                    "uptime" -> status.uptimeSeconds = safeLong(numbers.firstOrNull())
                    "load" -> if (numbers.size >= 3) {
                        status.load1 = numbers[0]
                        status.load5 = numbers[1]
                        status.load15 = numbers[2]
                    }
                    "cores" -> status.cores = safeLong(numbers.firstOrNull()).toInt()
                    "mem" -> if (numbers.isNotEmpty()) {
                        status.memTotalKb = safeLong(numbers[0])
                        status.memAvailableKb = if (numbers.size >= 2) {
                            min(safeLong(numbers[1]), status.memTotalKb)
                        } else {
                            status.memTotalKb
                        }
                    }
                    "disk" -> if (numbers.size >= 2) {
                        status.diskTotalKb = safeLong(numbers[0])
                        status.diskUsedKb = safeLong(numbers[1])
                        if (numbers.size >= 3) status.diskAvailKb = safeLong(numbers[2])
                    }
                    "cpu1" -> cpu1 = value.split(Regex("\\s+")).drop(1).mapNotNull { it.toLongOrNull() }
                    "cpu2" -> cpu2 = value.split(Regex("\\s+")).drop(1).mapNotNull { it.toLongOrNull() }
                    "net1" -> net1 = value.split(Regex("\\s+")).mapNotNull { it.toLongOrNull() }
                    "net2" -> net2 = value.split(Regex("\\s+")).mapNotNull { it.toLongOrNull() }
                }
            }

            if (cpu1.size >= 5 && cpu2.size >= 5) {
                fun total(fields: List<Long>) = fields.take(8).sumOf { it.toDouble() }
                fun idle(fields: List<Long>) = fields[3].toDouble() + fields[4].toDouble()
                val totalDiff = total(cpu2) - total(cpu1)
                if (totalDiff > 0) {
                    val busy = 1.0 - (idle(cpu2) - idle(cpu1)) / totalDiff
                    status.cpuPercent = min(max(busy * 100, 0.0), 100.0)
                }
            }
            if (net1.size >= 2 && net2.size >= 2) {
                status.netRxBytesPerSec = max((net2[0] - net1[0]).toDouble(), 0.0)
                status.netTxBytesPerSec = max((net2[1] - net1[1]).toDouble(), 0.0)
                status.netRxTotalBytes = net2[0]
                status.netTxTotalBytes = net2[1]
            }
            return status
        }

        fun formatBytes(bytes: Double): String {
            val units = listOf("B", "K", "M", "G", "T")
            var value = bytes
            var unit = 0
            while (value >= 1024 && unit < units.lastIndex) {
                value /= 1024
                unit++
            }
            return if (unit == 0) {
                "${value.toInt()} B"
            } else if (value >= 100) {
                "${value.toInt()} ${units[unit]}"
            } else {
                "%.1f %s".format(value, units[unit])
            }
        }

        fun formatKb(kb: Long): String = formatBytes(kb.toDouble() * 1024)
    }
}
