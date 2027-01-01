package com.weibreeze.argossh

import com.weibreeze.argossh.ai.AiProvider
import com.weibreeze.argossh.ai.AiSettings
import com.weibreeze.argossh.ai.AiStore
import com.weibreeze.argossh.ai.BackupManager
import com.weibreeze.argossh.ai.BackupProtection
import com.weibreeze.argossh.ai.BackupSchema
import com.weibreeze.argossh.ai.ChatRequestParams
import com.weibreeze.argossh.ai.ModelTestKey
import com.weibreeze.argossh.ai.ProviderBookValidation
import com.weibreeze.argossh.ai.ProviderKeyRetention
import com.weibreeze.argossh.ai.ConfirmDecision
import com.weibreeze.argossh.ai.ConfirmMode
import com.weibreeze.argossh.ai.ConfirmPolicy
import com.weibreeze.argossh.ai.ModelList
import com.weibreeze.argossh.ai.ProviderBook
import com.weibreeze.argossh.ai.ProviderBookCodec
import com.weibreeze.argossh.ai.ProviderKind
import com.weibreeze.argossh.ai.ProviderSettings
import com.weibreeze.argossh.ai.ProviderValidation
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ProvidersTest {

    @Test fun presetsMatchIosTable() {
        assertEquals(8, ProviderKind.entries.size)
        assertEquals("https://api.deepseek.com/v1",
            ProviderKind.DEEPSEEK.defaultBaseUrl)
        assertEquals(listOf("glm-4-plus", "glm-4-flash"),
            ProviderKind.ZHIPU.defaultModels)
        val preset = AiProvider.preset(ProviderKind.OPENROUTER)
        assertEquals("openai/gpt-4o-mini", preset.selectedModel)
    }

    @Test fun legacyMigrationKeepsKeyAndModel() {
        val book = ProviderBookCodec.migrateLegacy(ProviderSettings(
            "https://token.sensenova.cn/v1", "sensenova-6.9-flash", "sk-testkey"))
        val active = book.active()!!
        assertEquals(ProviderKind.CUSTOM, active.kind)
        assertEquals("sensenova-6.9-flash", active.selectedModel)
        assertEquals("sk-testkey", active.apiKey)
        assertEquals(active.id, book.activeProviderId)
        // Known base URL matches its preset kind.
        val ds = ProviderBookCodec.migrateLegacy(ProviderSettings(
            "https://api.deepseek.com/v1", "deepseek-chat", "k"))
        assertEquals(ProviderKind.DEEPSEEK, ds.active()!!.kind)
    }

    @Test fun codecRoundTripAndSelectActivates() {
        val a = AiProvider.preset(ProviderKind.OPENAI).copy(apiKey = "k1")
        val b = AiProvider.preset(ProviderKind.DEEPSEEK).copy(
            apiKey = "k2", customUserAgent = "MyUA/1.0")
        var book = ProviderBook(listOf(a, b), a.id)
        book = book.selectModel(b.id, "deepseek-reasoner")
        assertEquals(b.id, book.activeProviderId)
        assertEquals("deepseek-reasoner", book.active()!!.selectedModel)
        val decoded = ProviderBookCodec.decode(ProviderBookCodec.encode(book))
        assertEquals(book, decoded)
        // Deleting the active provider falls back to the first remaining.
        val afterDelete = decoded.delete(b.id)
        assertEquals(a.id, afterDelete.activeProviderId)
        assertEquals(1, afterDelete.providers.size)
    }

    @Test fun modelSyncMergeKeepsManual() {
        assertEquals(listOf("b", "a", "manual"),
            ModelList.merged(listOf("manual", "a"), listOf("b", "a", "b")))
        assertEquals(listOf("x", "y"), ModelList.parseFetched(
            """{"data":[{"id":"y"},{"id":"x"},{"id":"x"}]}"""))
    }

    @Test fun validationRejectsBadUrlAndMissingModel() {
        assertNotNull(ProviderValidation.error(
            AiProvider.preset(ProviderKind.CUSTOM).copy(
                name = "x", baseUrl = "not a url",
                models = listOf("m"), selectedModel = "m")))
        assertNotNull(ProviderValidation.error(
            AiProvider.preset(ProviderKind.OPENAI).copy(models = emptyList(),
                selectedModel = "")))
        assertNotNull(ProviderValidation.error(
            AiProvider.preset(ProviderKind.OPENAI_OAUTH)))
        assertNull(ProviderValidation.error(
            AiProvider.preset(ProviderKind.OPENAI)))
        // Public http is refused at save time, private IP http allowed.
        assertNotNull(ProviderValidation.error(
            AiProvider.preset(ProviderKind.CUSTOM).copy(
                name = "x", baseUrl = "http://example.com/v1",
                models = listOf("m"), selectedModel = "m")))
        assertNull(ProviderValidation.error(
            AiProvider.preset(ProviderKind.CUSTOM).copy(
                name = "x", baseUrl = "http://100.84.83.125:8766/v1",
                models = listOf("m"), selectedModel = "m")))
    }

    @Test fun confirmPolicyTiers() {
        // Destructive always double-confirms, read-only never.
        assertEquals(ConfirmDecision.CONFIRM_DESTRUCTIVE, ConfirmPolicy.decide(
            ConfirmMode.DESTRUCTIVE_ONLY, isReadOnly = false,
            isDestructive = true, alreadyConfirmedThisTurn = true))
        assertEquals(ConfirmDecision.EXECUTE, ConfirmPolicy.decide(
            ConfirmMode.EVERY_TIME, isReadOnly = true,
            isDestructive = false, alreadyConfirmedThisTurn = false))
        assertEquals(ConfirmDecision.CONFIRM, ConfirmPolicy.decide(
            ConfirmMode.EVERY_TIME, isReadOnly = false,
            isDestructive = false, alreadyConfirmedThisTurn = true))
        assertEquals(ConfirmDecision.CONFIRM, ConfirmPolicy.decide(
            ConfirmMode.ONCE_PER_TURN, isReadOnly = false,
            isDestructive = false, alreadyConfirmedThisTurn = false))
        assertEquals(ConfirmDecision.EXECUTE, ConfirmPolicy.decide(
            ConfirmMode.ONCE_PER_TURN, isReadOnly = false,
            isDestructive = false, alreadyConfirmedThisTurn = true))
        assertEquals(ConfirmDecision.EXECUTE, ConfirmPolicy.decide(
            ConfirmMode.DESTRUCTIVE_ONLY, isReadOnly = false,
            isDestructive = false, alreadyConfirmedThisTurn = false))
    }

    @Test fun userAgentPriority() {
        val settings = AiSettings(userAgentMode = "自定义",
            customUserAgent = "GlobalUA")
        val own = AiProvider.preset(ProviderKind.OPENAI)
            .copy(customUserAgent = "OwnUA")
        assertEquals("OwnUA", own.effectiveUserAgent(settings))
        assertEquals("GlobalUA",
            AiProvider.preset(ProviderKind.OPENAI).effectiveUserAgent(settings))
        assertTrue(AiProvider.preset(ProviderKind.OPENAI)
            .effectiveUserAgent(AiSettings()).startsWith("ArgoSSH/"))
    }

    @Test fun backupSchemaAcceptsProvidersAndSettings() {
        assertNull(BackupSchema.validateCategory("providers", mapOf(
            "providers" to listOf(mapOf(
                "id" to "1", "kind" to "OPENAI", "name" to "OpenAI",
                "baseUrl" to "https://api.openai.com/v1",
                "models" to listOf("gpt-4o"), "selectedModel" to "gpt-4o",
                "apiKey" to "k")),
            "activeProviderId" to "1")))
        assertNotNull(BackupSchema.validateCategory("providers", mapOf(
            "providers" to listOf(mapOf("id" to 3)))))
        assertNull(BackupSchema.validateCategory("settings", mapOf(
            "temperature" to 0.8, "maxToolRounds" to 50,
            "confirmMode" to "ONCE_PER_TURN", "protectProviders" to true)))
        assertNotNull(BackupSchema.validateCategory("settings", mapOf(
            "temperature" to "hot")))
    }

    // P1-4: legacy confirm migration must not downgrade.
    @Test fun confirmMigrationNoDowngrade() {
        assertEquals(ConfirmMode.EVERY_TIME,
            ConfirmMode.migrateLegacy(true))
        assertEquals(ConfirmMode.DESTRUCTIVE_ONLY,
            ConfirmMode.migrateLegacy(false))
    }

    // P1-5: defaults are never sent; explicit settings are.
    @Test fun chatParamsDefaultsNotSent() {
        val body = org.json.JSONObject()
        ChatRequestParams.apply(body, AiSettings())
        assertFalse(body.has("temperature"))
        assertFalse(body.has("reasoning_effort"))
        assertFalse(body.has("max_tokens"))
        // Stored-but-never-picked reasoning level stays off the wire.
        val stored = org.json.JSONObject()
        ChatRequestParams.apply(stored,
            AiSettings(reasoningEffort = "medium"))
        assertFalse(stored.has("reasoning_effort"))
        val explicit = org.json.JSONObject()
        ChatRequestParams.apply(explicit, AiSettings(
            temperatureEnabled = true, temperature = 0.5,
            reasoningEffort = "high", reasoningEffortSet = true,
            maxOutputTokens = 2000))
        assertEquals(0.5, explicit.getDouble("temperature"), 0.0)
        assertEquals("high", explicit.getString("reasoning_effort"))
        assertEquals(2000, explicit.getInt("max_tokens"))
    }

    // P1-1/2 building blocks: legacy rebuild source + empty book.
    @Test fun legacyRebuildAndEmptyBook() {
        val book = ProviderBookCodec.migrateLegacy(ProviderSettings(
            "https://api.deepseek.com/v1", "deepseek-chat", "sk-old"))
        assertEquals("sk-old", book.active()!!.apiKey)
        assertEquals("deepseek-chat", book.active()!!.selectedModel)
        val empty = ProviderBookCodec.decode(
            ProviderBookCodec.encode(ProviderBook()))
        assertTrue(empty.providers.isEmpty())
        assertNull(empty.active())
    }

    // P1-6: test dots bind to endpoint + key fingerprint.
    @Test fun modelTestKeyBindsEndpointAndKey() {
        val p = AiProvider.preset(ProviderKind.OPENAI).copy(apiKey = "k1")
        val key = ModelTestKey.of(p, "gpt-4o")
        assertEquals(key, ModelTestKey.of(p.copy(), "gpt-4o"))
        assertTrue(key != ModelTestKey.of(
            p.copy(baseUrl = "https://other.example/v1"), "gpt-4o"))
        assertTrue(key != ModelTestKey.of(p.copy(apiKey = "k2"), "gpt-4o"))
        assertFalse(key.contains("k1"))
    }

    // P1-3: rollback snapshot covers providers + model tests.
    @Test fun snapshotCoversProvidersAndModelTests() {
        assertTrue(AiStore.KEY_PROVIDERS in BackupManager.SNAPSHOT_AI_KEYS)
        assertTrue(AiStore.KEY_MODEL_TESTS in BackupManager.SNAPSHOT_AI_KEYS)
        assertTrue(AiStore.KEY_PROVIDER in BackupManager.SNAPSHOT_AI_KEYS)
    }

    // Supplement 1: local key retention bound to endpoint.
    @Test fun keyRetentionBoundToEndpoint() {
        assertTrue(ProviderKeyRetention.mayPreserveLocalKey(
            "https://api.openai.com/v1/", "https://api.openai.com/v1", "k"))
        assertFalse(ProviderKeyRetention.mayPreserveLocalKey(
            "https://api.openai.com/v1", "https://evil.example/v1", "k"))
        assertFalse(ProviderKeyRetention.mayPreserveLocalKey(
            null, "https://api.openai.com/v1", "k"))
        assertFalse(ProviderKeyRetention.mayPreserveLocalKey(
            "https://api.openai.com/v1", "https://api.openai.com/v1", ""))
    }

    // Supplement 2: damaged settings fully protect providers.
    @Test fun damagedSettingsProtectProviders() {
        val resolved = BackupProtection.resolve(
            settingsDamaged = true, storedFlags = emptySet())
        assertTrue("providers" in resolved)
        assertTrue("settings" in resolved)
    }

    // P1-7: Anthropic preset saveable but never activatable.
    @Test fun anthropicNotActivatable() {
        assertFalse(AiProvider.preset(ProviderKind.ANTHROPIC).canActivate)
        assertTrue(AiProvider.preset(ProviderKind.OPENAI).canActivate)
        assertNull(ProviderValidation.error(
            AiProvider.preset(ProviderKind.ANTHROPIC)))
    }

    // P2: URL/UA validation and book structural validation.
    @Test fun validationRejectsUserinfoQueryFragmentAndUaNewline() {
        for (url in listOf("https://user:pass@api.openai.com/v1",
            "https://api.openai.com/v1?x=1",
            "https://api.openai.com/v1#frag")) {
            assertNotNull(url, ProviderValidation.error(
                AiProvider.preset(ProviderKind.CUSTOM).copy(
                    name = "x", baseUrl = url,
                    models = listOf("m"), selectedModel = "m")))
        }
        assertNotNull(ProviderValidation.error(
            AiProvider.preset(ProviderKind.OPENAI)
                .copy(customUserAgent = "UA\r\nInjected: 1")))
        val dup = AiProvider.preset(ProviderKind.OPENAI)
        assertNotNull(ProviderBookValidation.error(
            ProviderBook(listOf(dup, dup.copy()), dup.id)))
        assertNotNull(ProviderBookValidation.error(ProviderBook(
            listOf(dup.copy(selectedModel = "nope")), dup.id)))
        assertNull(ProviderBookValidation.error(
            ProviderBook(listOf(dup), dup.id)))
    }

    @Test fun settingsClamps() {
        assertEquals(500, AiSettings(maxToolRounds = 9999).effectiveMaxToolRounds)
        assertEquals(1, AiSettings(maxToolRounds = 0).effectiveMaxToolRounds)
        assertEquals(3600,
            AiSettings(commandTimeoutSeconds = 99999).effectiveCommandTimeoutSeconds)
    }
}
