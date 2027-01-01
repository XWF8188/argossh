package com.weibreeze.argossh

import com.weibreeze.argossh.core.CommandBuilder
import com.weibreeze.argossh.core.CommandParser
import com.weibreeze.argossh.core.DeployConfig
import com.weibreeze.argossh.core.DeployInterlocks
import com.weibreeze.argossh.core.LinkExtractor
import com.weibreeze.argossh.core.ProtocolCatalog
import com.weibreeze.argossh.core.ProtocolState
import com.weibreeze.argossh.core.ServerProfile
import com.weibreeze.argossh.core.ServerStatus
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DeployCoreTest {

    @Test
    fun catalogHas15Protocols() {
        assertEquals(15, ProtocolCatalog.all.size)
        assertEquals(15, ProtocolCatalog.all.map { it.variable }.toSet().size)
    }

    @Test
    fun argoProtocolsAreMutuallyExclusive() {
        var config = DeployConfig()
        config = DeployInterlocks.setProtocol(config, "vwpt", true)
        assertEquals("vwpt", config.argoMode)
        config = DeployInterlocks.setProtocol(config, "vmpt", true)
        assertEquals("vmpt", config.argoMode)
        assertFalse(config.state("vwpt").enabled)
        assertTrue(config.state("vmpt").enabled)
        config = DeployInterlocks.setProtocol(config, "vmpt", false)
        assertEquals("", config.argoMode)
    }

    @Test
    fun eachArgoProtocolOpeningClosesTheOtherTwo() {
        for (first in DeployInterlocks.argoVariables) {
            for (second in DeployInterlocks.argoVariables) {
                var config = DeployInterlocks.setProtocol(DeployConfig(), first, true)
                config = DeployInterlocks.setProtocol(config, second, true)
                val enabled = DeployInterlocks.argoVariables.filter {
                    config.state(it).enabled
                }
                assertEquals(listOf(second), enabled)
                assertEquals(second, config.argoMode)
            }
        }
    }

    @Test
    fun argoSelectorSwitchingMovesProtocolSwitch() {
        for (mode in DeployInterlocks.argoVariables) {
            var config = DeployInterlocks.setArgoMode(DeployConfig(), "vwpt")
            config = DeployInterlocks.setArgoMode(config, mode)
            val enabled = DeployInterlocks.argoVariables.filter {
                config.state(it).enabled
            }
            assertEquals(listOf(mode), enabled)
            assertEquals(mode, config.argoMode)
        }
    }

    @Test
    fun allArgoProtocolsOffIsAllowed() {
        var config = DeployInterlocks.setProtocol(DeployConfig(), "vxpt", true)
        config = DeployInterlocks.setProtocol(config, "vxpt", false)
        assertTrue(
            DeployInterlocks.argoVariables.none { config.state(it).enabled }
        )
        assertEquals("", config.argoMode)
        // Turning the current one off must not auto-open another.
        assertTrue(
            DeployInterlocks.argoVariables.none {
                DeployInterlocks.lockedByOtherArgo(config, it)
            }
        )
    }

    @Test
    fun lockedByOtherArgoMatchesIosRowLocking() {
        val config = DeployInterlocks.setProtocol(DeployConfig(), "vmpt", true)
        assertFalse(DeployInterlocks.lockedByOtherArgo(config, "vmpt"))
        assertTrue(DeployInterlocks.lockedByOtherArgo(config, "vwpt"))
        assertTrue(DeployInterlocks.lockedByOtherArgo(config, "vxpt"))
        assertFalse(DeployInterlocks.lockedByOtherArgo(config, "hypt"))
    }

    @Test
    fun normalizedLegacyMultiOpenKeepsArgoModeFirst() {
        val config = DeployConfig(argoMode = "vxpt")
        DeployInterlocks.argoVariables.forEach {
            config.setState(it, ProtocolState(enabled = true, port = "443"))
        }
        val normalized = DeployInterlocks.normalized(config)
        val enabled = DeployInterlocks.argoVariables.filter {
            normalized.state(it).enabled
        }
        assertEquals(listOf("vxpt"), enabled)
        assertEquals("vxpt", normalized.argoMode)
        assertEquals("", normalized.state("vwpt").port)
    }

    @Test
    fun normalizedLegacyMultiOpenWithoutArgoModeKeepsIosOrder() {
        // iOS trio order vwpt > vmpt > vxpt when argoMode does not decide.
        val config = DeployConfig()
        config.setState("vmpt", ProtocolState(enabled = true))
        config.setState("vxpt", ProtocolState(enabled = true))
        val normalized = DeployInterlocks.normalized(config)
        assertTrue(normalized.state("vmpt").enabled)
        assertFalse(normalized.state("vxpt").enabled)
        assertEquals("vmpt", normalized.argoMode)
    }

    @Test
    fun commandFromMultiOpenConfigContainsOnlyOneArgoProtocol() {
        val config = DeployConfig(argoMode = "vmpt", agn = "a.example.com")
        DeployInterlocks.argoVariables.forEach {
            config.setState(it, ProtocolState(enabled = true, port = ""))
        }
        val command = CommandBuilder.deployCommand(config)
        val emitted = DeployInterlocks.argoVariables.filter {
            command.contains("$it=")
        }
        assertEquals(listOf("vmpt"), emitted)
        assertTrue(command.contains("argo='vmpt'"))
        assertTrue(
            CommandBuilder.validate(config).any { it.contains("互斥") }
        )
    }

    @Test
    fun setArgoModeEnablesProtocolAndDisablesOthers() {
        var config = DeployConfig()
        config.setState("vxpt", ProtocolState(enabled = true, port = "8443"))
        config = DeployInterlocks.setArgoMode(config, "vwpt")
        assertTrue(config.state("vwpt").enabled)
        assertFalse(config.state("vxpt").enabled)
        assertEquals("", config.state("vxpt").port)
    }

    @Test
    fun naiveproxyRequiresAlns() {
        var config = DeployConfig()
        config = DeployInterlocks.setProtocol(config, "nvpt", true)
        assertFalse("nvpt must not enable without alns", config.state("nvpt").enabled)
        config = DeployInterlocks.setAlns(config, true)
        config = DeployInterlocks.setProtocol(config, "nvpt", true)
        assertTrue(config.state("nvpt").enabled)
        config = DeployInterlocks.setAlns(config, false)
        assertFalse("turning alns off disables nvpt", config.state("nvpt").enabled)
    }

    @Test
    fun normalizedDisablesNaiveproxyWithoutAlns() {
        val config = DeployConfig()
        config.setState("nvpt", ProtocolState(enabled = true))
        val normalized = DeployInterlocks.normalized(config)
        assertFalse("alns must not be silently turned on", normalized.alns)
        assertFalse(normalized.state("nvpt").enabled)
    }

    @Test
    fun normalizedClearsInvalidArgoModeKeepsToken() {
        val config = DeployConfig(argoMode = "bogus", agn = "a.example.com", agk = "tok")
        val normalized = DeployInterlocks.normalized(config)
        assertEquals("", normalized.argoMode)
        assertEquals("a.example.com", normalized.agn)
        assertEquals("tok", normalized.agk)
        assertTrue(
            CommandBuilder.validate(config).any { it.contains("选择无效") }
        )
    }

    @Test
    fun selectingArgoOffKeepsProtocolAndToken() {
        var config = DeployInterlocks.setArgoMode(DeployConfig(), "vxpt")
        config.agn = "a.example.com"
        config.agk = "secret-token"
        config.agqcUdp = true
        config = DeployInterlocks.setArgoMode(config, "")
        // Mis-tapping "off" must not lose the fixed-tunnel token, and
        // the protocol switch stays on (iOS parity).
        assertEquals("a.example.com", config.agn)
        assertEquals("secret-token", config.agk)
        assertTrue(config.state("vxpt").enabled)
        // Protocol on means Argo on: normalized re-links the dropdown.
        val normalized = DeployInterlocks.normalized(config)
        assertEquals("vxpt", normalized.argoMode)
        assertEquals("secret-token", normalized.agk)
    }

    @Test
    fun argoOffWithProtocolOffEmitsNoTunnelParamsAndReselectRestores() {
        var config = DeployInterlocks.setArgoMode(DeployConfig(), "vxpt")
        config.agn = "a.example.com"
        config.agk = "secret-token"
        config.agqcUdp = true
        config = DeployInterlocks.setProtocol(config, "vxpt", false)
        assertEquals("", config.argoMode)
        assertEquals("a.example.com", config.agn)
        assertEquals("secret-token", config.agk)
        val command = CommandBuilder.deployCommand(config)
        assertFalse(command.contains("argo="))
        assertFalse(command.contains("agn="))
        assertFalse(command.contains("agk="))
        assertFalse(command.contains("agqc="))
        // Selecting the tunnel again restores domain/token into command.
        config = DeployInterlocks.setArgoMode(config, "vxpt")
        val restored = CommandBuilder.deployCommand(config)
        assertTrue(restored.contains("argo='vxpt'"))
        assertTrue(restored.contains("agn='a.example.com'"))
        assertTrue(restored.contains("agk='secret-token'"))
    }

    @Test
    fun singleArgoProtocolOnWithoutModeNormalizedFillsArgoMode() {
        val config = DeployConfig()
        config.setState("vmpt", ProtocolState(enabled = true))
        // Raw legacy state is flagged, not silently deployed tunnel-less.
        assertTrue(
            CommandBuilder.validate(config).any { it.contains("Argo 隧道未选择") }
        )
        val normalized = DeployInterlocks.normalized(config)
        assertEquals("vmpt", normalized.argoMode)
        assertTrue(normalized.state("vmpt").enabled)
        assertTrue(DeployInterlocks.lockedByOtherArgo(normalized, "vwpt"))
        assertTrue(DeployInterlocks.lockedByOtherArgo(normalized, "vxpt"))
        assertFalse(
            CommandBuilder.validate(normalized)
                .any { it.contains("Argo 隧道未选择") }
        )
        assertTrue(
            CommandBuilder.deployCommand(normalized).contains("argo='vmpt'")
        )
    }

    @Test
    fun argoModeMismatchUnifiesOnArgoModeAndValidateFlagsRaw() {
        val config = DeployConfig(
            argoMode = "vxpt", agn = "a.example.com", agk = "tok"
        )
        config.setState("vmpt", ProtocolState(enabled = true))
        assertTrue(
            CommandBuilder.validate(config).any { it.contains("不一致") }
        )
        val normalized = DeployInterlocks.normalized(config)
        assertEquals("vxpt", normalized.argoMode)
        assertTrue(normalized.state("vxpt").enabled)
        assertFalse(normalized.state("vmpt").enabled)
        val command = CommandBuilder.deployCommand(normalized)
        assertTrue(command.contains("vxpt="))
        assertFalse(command.contains("vmpt="))
    }

    @Test
    fun initialLoadMultiOpenNormalizedToOneWithOthersLocked() {
        // Simulates first-load write-back: loadPreset returns normalized
        // and DeployScreen saves it back, so the UI never shows all
        // three open with none locked.
        val config = DeployConfig()
        DeployInterlocks.argoVariables.forEach {
            config.setState(it, ProtocolState(enabled = true, port = "443"))
        }
        val normalized = DeployInterlocks.normalized(config)
        val enabled = DeployInterlocks.argoVariables.filter {
            normalized.state(it).enabled
        }
        assertEquals(listOf("vwpt"), enabled)
        assertEquals("vwpt", normalized.argoMode)
        assertTrue(DeployInterlocks.lockedByOtherArgo(normalized, "vmpt"))
        assertTrue(DeployInterlocks.lockedByOtherArgo(normalized, "vxpt"))
    }

    @Test
    fun argoProtocolTitlesMatchDropdownNames() {
        assertEquals("VLESS-WS-enc", ProtocolCatalog.title("vwpt"))
        assertEquals("VMess-WS", ProtocolCatalog.title("vmpt"))
        assertEquals("VLESS-XHTTP-enc", ProtocolCatalog.title("vxpt"))
    }

    @Test
    fun deployCommandQuotesValuesAndIncludesArgo() {
        val config = DeployConfig(
            uuid = "abc-123",
            name = "it's mine",
            argoMode = "vwpt"
        )
        config.setState("vwpt", ProtocolState(enabled = true, port = ""))
        config.setState("hypt", ProtocolState(enabled = true, port = "8443"))
        val command = CommandBuilder.deployCommand(config)
        assertTrue(command.contains("vwpt=''"))
        assertTrue(command.contains("hypt='8443'"))
        assertTrue(command.contains("uuid='abc-123'"))
        assertTrue(command.contains("name='it'\\''s mine'"))
        assertTrue(command.contains("argo='vwpt'"))
        assertTrue(command.contains("agqc=''"))
        assertTrue(command.endsWith("argosbx.sh)"))
        assertTrue(CommandBuilder.resetCommand(config).endsWith(" rep"))
    }

    @Test
    fun wgetCommandType() {
        val config = DeployConfig(commandType = "wget")
        config.setState("vlpt", ProtocolState(enabled = true))
        assertTrue(CommandBuilder.deployCommand(config).contains("wget -qO-"))
        assertTrue(
            CommandBuilder.maintenanceCommand("list", config).contains("wget -qO-")
        )
    }

    @Test
    fun maintenanceListCarriesIppz() {
        val config = DeployConfig(ippz = "6")
        assertTrue(
            CommandBuilder.maintenanceCommand("list", config)
                .startsWith("ippz='6' ")
        )
        assertFalse(
            CommandBuilder.maintenanceCommand("res", config).contains("ippz")
        )
    }

    @Test
    fun validateCatchesProblems() {
        assertTrue(CommandBuilder.validate(DeployConfig()).isNotEmpty())
        val badPort = DeployConfig()
        badPort.setState("hypt", ProtocolState(enabled = true, port = "99999"))
        assertTrue(CommandBuilder.validate(badPort).any { it.contains("端口") })
        val vxArgo = DeployConfig(argoMode = "vxpt")
        vxArgo.setState("vxpt", ProtocolState(enabled = true))
        assertTrue(CommandBuilder.validate(vxArgo).any { it.contains("固定隧道") })
        val ok = DeployConfig()
        ok.setState("hypt", ProtocolState(enabled = true, port = "8443"))
        assertTrue(CommandBuilder.validate(ok).isEmpty())
    }

    @Test
    fun parseRoundTripsGeneratedCommand() {
        val config = DeployConfig(
            uuid = "u-1",
            reym = "www.example.com",
            warp = "s4x4",
            subEnabled = true,
            subid = "sub-pass",
            subpt = "2096",
            argoMode = "vmpt",
            agqcUdp = true,
            cfip = "cdn.example.com",
            cdnym = "cf.example.com",
            alns = true,
            ippz = "4",
            oap = true,
            commandType = "wget"
        )
        config.setState("vmpt", ProtocolState(enabled = true, port = ""))
        config.setState("vlpt", ProtocolState(enabled = true, port = "443"))
        config.setState("nvpt", ProtocolState(enabled = true, port = "8443"))
        val command = CommandBuilder.deployCommand(config)
        val result = CommandParser.parse(command)
        assertNotNull(result)
        val parsed = result!!.config
        assertEquals("u-1", parsed.uuid)
        assertEquals("www.example.com", parsed.reym)
        assertEquals("s4x4", parsed.warp)
        assertTrue(parsed.subEnabled)
        assertEquals("sub-pass", parsed.subid)
        assertEquals("2096", parsed.subpt)
        assertEquals("vmpt", parsed.argoMode)
        assertTrue(parsed.agqcUdp)
        assertEquals("cdn.example.com", parsed.cfip)
        assertEquals("cf.example.com", parsed.cdnym)
        assertTrue(parsed.alns)
        assertEquals("4", parsed.ippz)
        assertTrue(parsed.oap)
        assertEquals("wget", parsed.commandType)
        assertEquals("443", parsed.state("vlpt").port)
        assertTrue(parsed.state("nvpt").enabled)
        assertEquals(command, CommandBuilder.deployCommand(parsed))
    }

    @Test
    fun parseRejectsGarbage() {
        assertNull(CommandParser.parse("echo hello"))
        assertNull(CommandParser.parse(""))
    }

    @Test
    fun parseKeepsOnlyOneArgoProtocol() {
        val text = "vwpt='' vmpt='' vxpt='' argo='vxpt' agn='a.example.com' " +
            "agk='token' bash <(curl -Ls https://raw.githubusercontent.com/" +
            "yonggekkk/argosbx/main/argosbx.sh)"
        val result = CommandParser.parse(text)
        assertNotNull(result)
        val enabled = DeployInterlocks.argoVariables.filter {
            result!!.config.state(it).enabled
        }
        assertEquals(listOf("vxpt"), enabled)
        assertTrue(result!!.notes.isNotEmpty())
    }

    @Test
    fun extractRecoveredCommandFromListOutput() {
        val command = "hypt='8443' bash <(curl -Ls https://raw.githubusercontent.com/" +
            "yonggekkk/argosbx/main/argosbx.sh)"
        val log = "节点列表\n上次输入的完整脚本：$command\n其他输出"
        assertEquals(command, CommandParser.extractRecoveredCommand(log))
        assertNull(CommandParser.extractRecoveredCommand("没有恢复命令"))
    }

    @Test
    fun linkExtractorFindsNodesAndSubscription() {
        val text = """
            vless://uuid@example.com:443?security=reality#node1
            hysteria2://pass@example.com:8443#hy2。
            订阅：https://example.com:2096/sub-pass
            脚本：https://raw.githubusercontent.com/yonggekkk/argosbx/main/argosbx.sh
            vless://uuid@example.com:443?security=reality#node1
        """.trimIndent()
        val links = LinkExtractor.extract(text)
        assertEquals(3, links.size)
        assertTrue(links[0].startsWith("vless://"))
        assertTrue(links[1].startsWith("hysteria2://"))
        assertFalse(links[1].endsWith("。"))
        assertTrue(links[2].contains("/sub-pass"))
    }

    @Test
    fun serverStatusParsesProbeOutput() {
        val output = """
            os=Debian GNU/Linux 12 (bookworm)
            uptime=90061
            load=0.10 0.20 0.30
            cores=2
            mem=2000000 500000
            disk=10000000 4000000 6000000
            cpu1=cpu  100 0 100 800 0 0 0 0 0 0
            net1=1000 2000
            cpu2=cpu  200 0 200 1600 0 0 0 0 0 0
            net2=3000 6000
        """.trimIndent()
        val status = ServerStatus.parse(output)
        assertEquals("Debian GNU/Linux 12 (bookworm)", status.osName)
        assertEquals("1天 1小时", status.uptimeText)
        assertEquals(2, status.cores)
        assertEquals(75.0, status.memPercent, 0.01)
        assertEquals(40.0, status.diskPercent, 0.01)
        assertEquals(20.0, status.cpuPercent, 0.01)
        assertEquals(2000.0, status.netRxBytesPerSec, 0.01)
        assertEquals(4000.0, status.netTxBytesPerSec, 0.01)
    }

    @Test
    fun serverProfileValidation() {
        assertNotNull(ServerProfile(host = "").validationError())
        assertNotNull(ServerProfile(host = "h", port = 70000).validationError())
        assertNotNull(ServerProfile(host = "h", username = "").validationError())
        assertNull(ServerProfile(host = "h").validationError())
        assertEquals("h", ServerProfile(host = "h").displayName)
    }

    @Test
    fun parseBooleanFlagsAreStrict() {
        val text = "hypt='8443' alns='n' oap='0' sub='no' " +
            "bash <(curl -Ls https://raw.githubusercontent.com/yonggekkk/argosbx/main/argosbx.sh)"
        val parsed = CommandParser.parse(text)!!.config
        assertFalse(parsed.alns)
        assertFalse(parsed.oap)
        assertFalse(parsed.subEnabled)
    }

    @Test
    fun parseRequiresArgosbxScript() {
        assertNull(CommandParser.parse("hypt='8443' bash <(curl -Ls https://example.com/x.sh)"))
    }

    @Test
    fun validateCatchesDuplicatePorts() {
        val config = DeployConfig()
        config.setState("hypt", ProtocolState(enabled = true, port = "8443"))
        config.setState("tupt", ProtocolState(enabled = true, port = "8443"))
        assertTrue(CommandBuilder.validate(config).any { it.contains("重复") })
    }

    @Test
    fun credentialsToStringIsRedacted() {
        val text = com.weibreeze.argossh.core.SshCredentials(
            password = "hunter2",
            privateKey = "KEYMATERIAL",
            privateKeyPassphrase = "myphrasevalue"
        ).toString()
        assertFalse(text.contains("hunter2"))
        assertFalse(text.contains("KEYMATERIAL"))
        assertFalse(text.contains("myphrasevalue"))
        val configText = DeployConfig(uuid = "uuid-secret", agk = "token-secret").toString()
        assertFalse(configText.contains("uuid-secret"))
        assertFalse(configText.contains("token-secret"))
    }

    @Test
    fun shellQuotingEscapesSingleQuotes() {
        assertEquals("'a'\\''b'", CommandBuilder.shellQuoted("a'b"))
        assertEquals("''", CommandBuilder.shellQuoted(""))
    }
}
