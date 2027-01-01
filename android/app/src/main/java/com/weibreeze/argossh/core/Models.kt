package com.weibreeze.argossh.core

import java.util.UUID

enum class SshAuthPriority {
    PRIVATE_KEY_FIRST,
    PASSWORD_FIRST
}

data class ServerProfile(
    val id: String = UUID.randomUUID().toString(),
    var name: String = "",
    var host: String = "",
    var port: Int = 22,
    var username: String = "root",
    var authPriority: SshAuthPriority = SshAuthPriority.PRIVATE_KEY_FIRST
) {
    val displayName: String
        get() = name.trim().ifEmpty { host.trim() }

    fun validationError(): String? = when {
        host.trim().isEmpty() -> "服务器地址不能为空"
        username.trim().isEmpty() -> "SSH 用户名不能为空"
        port !in 1..65535 -> "SSH 端口必须在 1–65535 之间"
        else -> null
    }
}

data class SshCredentials(
    var password: String = "",
    var privateKey: String = "",
    var privateKeyPassphrase: String = ""
) {
    val hasPassword: Boolean get() = password.isNotEmpty()
    val hasPrivateKey: Boolean get() = privateKey.trim().isNotEmpty()

    // Never let credentials leak through logs or crash reports.
    override fun toString(): String =
        "SshCredentials(password=${if (hasPassword) "***" else ""}, " +
            "privateKey=${if (hasPrivateKey) "***" else ""}, " +
            "privateKeyPassphrase=${if (privateKeyPassphrase.isNotEmpty()) "***" else ""})"
}

data class ProtocolOption(
    val variable: String,
    val title: String,
    val group: String
)

object ProtocolCatalog {
    val all: List<ProtocolOption> = listOf(
        ProtocolOption("vlpt", "Vless-tcp-reality-enc", "Xray"),
        ProtocolOption("xhpt", "Vless-xhttp-reality-enc", "Xray"),
        ProtocolOption("vxpt", "VLESS-XHTTP-enc", "Xray"),
        ProtocolOption("vwpt", "VLESS-WS-enc", "Xray"),
        ProtocolOption("xupt", "Vless-xhttp-tls-UDP", "Xray"),
        ProtocolOption("xcpt", "Vless-xhttp-tls-TCP/UDP", "Xray"),
        ProtocolOption("vmpt", "VMess-WS", "Sing-box"),
        ProtocolOption("hypt", "Hysteria2", "Sing-box"),
        ProtocolOption("tupt", "Tuic", "Sing-box"),
        ProtocolOption("anpt", "AnyTLS", "Sing-box"),
        ProtocolOption("snpt", "Snell-v6", "Sing-box"),
        ProtocolOption("nvpt", "Naiveproxy", "Sing-box"),
        ProtocolOption("arpt", "Any-reality", "Sing-box"),
        ProtocolOption("sspt", "Shadowsocks-2022", "Sing-box"),
        ProtocolOption("sopt", "Socks5", "Sing-box")
    )

    fun title(variable: String): String =
        all.firstOrNull { it.variable == variable }?.title ?: variable
}

data class ProtocolState(
    var enabled: Boolean = false,
    var port: String = ""
)

/**
 * Deployment preset. Field names intentionally match the iOS DeployConfig so
 * command generation and future backup compatibility use one vocabulary.
 */
data class DeployConfig(
    var protocols: MutableMap<String, ProtocolState> = mutableMapOf(),
    var uuid: String = "",
    var reym: String = "apple.com",
    var name: String = "",
    var warp: String = "",
    var subEnabled: Boolean = false,
    var subid: String = "",
    var subpt: String = "",
    var argoMode: String = "",
    var agn: String = "",
    var agk: String = "",
    var agqcUdp: Boolean = false,
    var cfip: String = "",
    var cdnym: String = "",
    var alns: Boolean = false,
    var hyjpt: String = "",
    var ippz: String = "",
    var oap: Boolean = false,
    var commandType: String = "curl"
) {
    fun state(variable: String): ProtocolState = protocols[variable] ?: ProtocolState()

    fun setState(variable: String, state: ProtocolState) {
        protocols[variable] = state
    }

    val enabledVariables: List<String>
        get() = ProtocolCatalog.all.map { it.variable }.filter { state(it).enabled }

    fun deepCopy(): DeployConfig = copy(
        protocols = protocols.mapValues { it.value.copy() }.toMutableMap()
    )

    // Redacted: uuid / subid / agk must never reach logs via toString().
    override fun toString(): String =
        "DeployConfig(protocols=$protocols, uuid=${if (uuid.isNotEmpty()) "***" else ""}, " +
            "reym=$reym, name=$name, warp=$warp, subEnabled=$subEnabled, " +
            "subid=${if (subid.isNotEmpty()) "***" else ""}, subpt=$subpt, " +
            "argoMode=$argoMode, agn=$agn, agk=${if (agk.isNotEmpty()) "***" else ""}, " +
            "agqcUdp=$agqcUdp, cfip=$cfip, cdnym=$cdnym, alns=$alns, hyjpt=$hyjpt, " +
            "ippz=$ippz, oap=$oap, commandType=$commandType)"
}

object DeployInterlocks {
    // iOS trio order: normalization keeps argoMode when enabled, otherwise
    // the first enabled in this order (vwpt > vmpt > vxpt).
    val argoVariables = listOf("vwpt", "vmpt", "vxpt")

    /**
     * iOS row locking: while one Argo protocol is on, the other two rows
     * are greyed out and cannot be toggled; turn the current one off (or
     * switch via the Argo selector) to free them.
     */
    fun lockedByOtherArgo(config: DeployConfig, variable: String): Boolean =
        variable in argoVariables &&
            !config.state(variable).enabled &&
            argoVariables.any { it != variable && config.state(it).enabled }

    fun setProtocol(config: DeployConfig, variable: String, enabled: Boolean): DeployConfig {
        val next = config.deepCopy()
        if (enabled && variable == "nvpt" && !next.alns) return next

        val state = next.state(variable).copy(enabled = enabled)
        if (!enabled) state.port = ""
        next.setState(variable, state)

        if (enabled && variable in argoVariables) {
            next.argoMode = variable
            disableOtherArgoProtocols(next, variable)
        } else if (!enabled && next.argoMode == variable) {
            next.argoMode = ""
        }
        return next
    }

    fun setArgoMode(config: DeployConfig, mode: String): DeployConfig {
        val next = config.deepCopy()
        next.argoMode = mode
        if (mode.isEmpty()) {
            // iOS parity: selecting "off" keeps the protocol switch and the
            // fixed-tunnel domain/token, so a mis-tap never loses agk.
            // normalized() then re-links argoMode to the still-enabled
            // protocol ("protocol on means Argo on"); turning the tunnel
            // off for real means turning the protocol switch off. While
            // argoMode is empty the command builder emits no argo/agn/
            // agk/agqc parameters.
            return next
        }
        require(mode in argoVariables) { "不支持的 Argo 模式" }
        val state = next.state(mode).copy(enabled = true)
        next.setState(mode, state)
        disableOtherArgoProtocols(next, mode)
        return next
    }

    fun setAlns(config: DeployConfig, enabled: Boolean): DeployConfig {
        val next = config.deepCopy()
        next.alns = enabled
        if (!enabled && next.state("nvpt").enabled) {
            next.setState("nvpt", ProtocolState(enabled = false, port = ""))
        }
        return next
    }

    fun normalized(config: DeployConfig): DeployConfig {
        var next = config.deepCopy()
        if (next.argoMode.isNotEmpty() && next.argoMode !in argoVariables) {
            // Invalid legacy mode: drop the mode only. agn/agk are kept
            // (same retention rule as selecting "off") and are not emitted
            // while argoMode is empty.
            next.argoMode = ""
        }
        if (!next.alns && next.state("nvpt").enabled) {
            // Consistent with setAlns(false): Naiveproxy cannot stay on
            // without alns; never silently turn alns on behind the user.
            next.setState("nvpt", ProtocolState(enabled = false, port = ""))
        }
        val enabledArgo = argoVariables.filter { next.state(it).enabled }
        when {
            enabledArgo.size > 1 -> {
                // Legacy multi-open: keep argoMode when it is one of the
                // enabled, otherwise the first in iOS trio order. The
                // other two end up off and locked, never all-open.
                val keep = if (next.argoMode in enabledArgo) {
                    next.argoMode
                } else {
                    enabledArgo.first()
                }
                next.argoMode = keep
                disableOtherArgoProtocols(next, keep)
            }
            enabledArgo.size == 1 && next.argoMode.isEmpty() -> {
                // Protocol on means Argo on: a single enabled Argo
                // protocol with no tunnel selection (legacy preset, or
                // "off" picked while the switch stayed on) re-links the
                // dropdown to that protocol instead of leaving the other
                // two rows locked with no tunnel in the command.
                next.argoMode = enabledArgo.single()
            }
            next.argoMode.isNotEmpty() && !next.state(next.argoMode).enabled -> {
                // Mismatch (e.g. argoMode=vxpt but only vmpt on): unify
                // on argoMode, as iOS does when parsing — enable the
                // Argo-selected protocol and turn the other two off.
                // validate() flags the raw mismatch so this never
                // silently swaps the deployed protocol.
                next = setArgoMode(next, next.argoMode)
            }
        }
        return next
    }

    private fun disableOtherArgoProtocols(config: DeployConfig, keep: String) {
        argoVariables.filter { it != keep }.forEach { variable ->
            if (config.state(variable).enabled) {
                config.setState(variable, ProtocolState(enabled = false, port = ""))
            }
        }
    }
}
