package com.weibreeze.argossh.ai

import com.weibreeze.argossh.core.ServerProfile
import com.weibreeze.argossh.data.ArgoStore
import org.json.JSONArray
import org.json.JSONObject

/**
 * Full encrypted backup. Categories are individually selectable; import
 * only overwrites selected categories present in the backup and skips
 * delete-protected ones. A category missing from the backup is skipped
 * (never treated as empty); an explicitly empty category warns, and an
 * empty server list needs a second confirmation. Import validates the
 * whole package before writing and rolls back to a raw snapshot on any
 * failure. Plain export is always redacted.
 */
object BackupManager {
    /** Every AI slot an import may touch; the rollback snapshot must
     *  cover all of them, providers and model tests included. */
    val SNAPSHOT_AI_KEYS = listOf(
        AiStore.KEY_CHATS, AiStore.KEY_PERSONA, AiStore.KEY_MEMORY,
        AiStore.KEY_SKILLS, AiStore.KEY_MCP, AiStore.KEY_SETTINGS,
        AiStore.KEY_PROVIDER, AiStore.KEY_PROVIDERS,
        AiStore.KEY_MODEL_TESTS
    )

    val CATEGORIES = listOf(
        "servers" to "服务器与凭据/预设",
        "chats" to "AI 聊天历史",
        "persona" to "人格与规则",
        "memory" to "记忆库",
        "skills" to "技能",
        "mcp" to "MCP 服务器",
        "settings" to "AI 设置与服务商列表"
    )

    /** Backup categories explicitly empty; user has not confirmed clearing. */
    class EmptyCategoriesConfirmRequired(val categories: List<String>) :
        AiException("备份中以下类别为空，导入将清空现有数据：" +
            categories.joinToString("、") + "。确认后再次导入。")

    fun exportEncrypted(
        store: ArgoStore,
        aiStore: AiStore,
        servers: List<ServerProfile>,
        selected: Set<String>,
        password: String
    ): String {
        require(password.length >= 8) { "备份口令至少 8 位" }
        val root = JSONObject()
            .put("format", "argossh-android-backup")
            .put("version", 2)
            .put("createdAt", System.currentTimeMillis())
        if ("servers" in selected) {
            val arr = JSONArray()
            servers.forEach { server ->
                // No silent credential loss: decrypt failure aborts export
                // instead of writing empty passwords and reporting success.
                val credentials = store.loadCredentials(server.id)
                arr.put(JSONObject()
                    .put("id", server.id).put("name", server.name)
                    .put("host", server.host).put("port", server.port)
                    .put("username", server.username)
                    .put("authPriority", server.authPriority.name)
                    .put("password", credentials.password)
                    .put("privateKey", credentials.privateKey)
                    .put("passphrase", credentials.privateKeyPassphrase))
            }
            root.put("servers", arr)
            root.put("presets", store.exportPresetsJson(servers))
        }
        // Missing local slots are omitted, never written as []/{}:
        // import must tell "absent" apart from "genuinely empty".
        // A slot that fails to decrypt throws and aborts the export.
        val slotValues = mapOf(
            "chats" to AiStore.KEY_CHATS, "persona" to AiStore.KEY_PERSONA,
            "memory" to AiStore.KEY_MEMORY, "skills" to AiStore.KEY_SKILLS,
            "mcp" to AiStore.KEY_MCP
        ).filterKeys { it in selected }
            .mapValues { (_, key) -> store.getEncrypted(key) }
        val included = BackupPlanner.exportIncluded(
            selected, slotValues.filterValues { it != null }.keys)
        slotValues.forEach { (name, value) ->
            if (name in included && value != null) root.put(name, value)
        }
        if ("settings" in selected) {
            store.getEncrypted(AiStore.KEY_SETTINGS)?.let { root.put("settings", it) }
            val providersRaw = store.getEncrypted(AiStore.KEY_PROVIDERS)
            // Empty book = every provider deleted: never export the
            // stale legacy slot, or the deleted key revives on import.
            val bookEmpty = providersRaw?.let {
                runCatching { ProviderBookCodec.decode(it).providers.isEmpty() }
                    .getOrDefault(false)
            } ?: false
            if (!bookEmpty) {
                store.getEncrypted(AiStore.KEY_PROVIDER)
                    ?.let { root.put("provider", it) }
            }
            providersRaw?.let { root.put("providers", it) }
        }
        val encrypted = BackupCrypto.encrypt(root.toString().toByteArray(Charsets.UTF_8), password)
        return JSONObject()
            .put("format", "argossh-android-backup-encrypted")
            .put("version", 2)
            .put("payload", BackupCrypto.encodeBase64(encrypted))
            .toString()
    }

    /** Redacted plain export: structure only, never secrets. */
    fun exportPlainRedacted(servers: List<ServerProfile>): String {
        val arr = JSONArray()
        servers.forEach {
            arr.put(JSONObject().put("name", it.name).put("host", it.host)
                .put("port", it.port).put("username", it.username)
                .put("credentials", "***已脱敏***"))
        }
        return JSONObject()
            .put("format", "argossh-android-backup-plain-redacted")
            .put("note", "明文导出已脱敏：不含密码、私钥、API Key、令牌与节点配置")
            .put("servers", arr).toString(2)
    }

    data class ImportResult(
        val applied: List<String>,
        val skipped: List<String>,
        val warnings: List<String> = emptyList()
    )

    /** True when [text] is a legacy unencrypted backup (UI must warn). */
    fun isLegacyPlain(text: String): Boolean =
        runCatching { JSONObject(text).optString("format") == "argossh-android-backup" }
            .getOrDefault(false)

    fun importEncrypted(
        store: ArgoStore,
        text: String,
        password: String,
        selected: Set<String>,
        settings: AiSettings,
        confirmEmpty: Boolean = false
    ): ImportResult {
        val outer = runCatching { JSONObject(text) }
            .getOrElse { throw AiException("备份文件不是有效 JSON") }
        val legacy: Boolean
        val root: JSONObject
        when (outer.optString("format")) {
            "argossh-android-backup-encrypted" -> {
                legacy = false
                val payload = outer.optString("payload")
                if (payload.isBlank()) throw AiException("备份文件缺少加密载荷")
                val plain = runCatching {
                    BackupCrypto.decrypt(BackupCrypto.decodeBase64(payload), password)
                }.getOrElse { throw AiException("备份解密失败：口令错误或文件损坏") }
                root = runCatching { JSONObject(String(plain, Charsets.UTF_8)) }
                    .getOrElse { throw AiException("备份内容损坏（解密后不是有效 JSON）") }
            }
            "argossh-android-backup" -> {
                legacy = true
                root = outer
            }
            else -> throw AiException("不是 ArgoSSH 备份文件")
        }

        // ---- whole-package validation before any write ----
        val present = mutableSetOf<String>()
        val empty = mutableSetOf<String>()
        fun markPresent(name: String, isEmpty: Boolean) {
            present += name
            if (isEmpty) empty += name
        }
        if (root.has("servers")) {
            val arr = root.optJSONArray("servers")
                ?: throw AiException("备份校验失败：servers 不是数组")
            validateServers(arr)
            if (root.has("presets") && root.optJSONObject("presets") == null) {
                throw AiException("备份校验失败：presets 不是对象")
            }
            markPresent("servers", arr.length() == 0)
        }
        if (root.has("presets")) {
            BackupSchema.validateCategory("presets", toGeneric(root.getJSONObject("presets")))
                ?.let { throw AiException(it) }
        }
        for (name in listOf("chats", "memory", "skills", "mcp")) {
            validateJsonStringCategory(root, name, array = true)?.let { count ->
                BackupSchema.validateCategory(name, toGeneric(JSONArray(root.getString(name))))
                    ?.let { throw AiException(it) }
                markPresent(name, count == 0)
            }
        }
        validateJsonStringCategory(root, "persona", array = false)?.let { count ->
            BackupSchema.validateCategory("persona", toGeneric(JSONObject(root.getString("persona"))))
                ?.let { throw AiException(it) }
            markPresent("persona", count == 0)
        }
        if (root.has("settings") || root.has("provider") || root.has("providers")) {
            val settingsCount = validateJsonStringCategory(root, "settings", array = false)
            val providerCount = validateJsonStringCategory(root, "provider", array = false)
            val providersCount = validateJsonStringCategory(root, "providers", array = false)
            if (root.has("settings")) {
                BackupSchema.validateCategory("settings",
                    toGeneric(JSONObject(root.getString("settings"))))
                    ?.let { throw AiException(it) }
            }
            if (root.has("provider")) {
                BackupSchema.validateCategory("provider",
                    toGeneric(JSONObject(root.getString("provider"))))
                    ?.let { throw AiException(it) }
            }
            if (root.has("providers")) {
                BackupSchema.validateCategory("providers",
                    toGeneric(JSONObject(root.getString("providers"))))
                    ?.let { throw AiException(it) }
                // Whole-book decode + structural validation before
                // any write (dup/empty ids, selected model, caps).
                val decoded = runCatching {
                    ProviderBookCodec.decode(root.getString("providers"))
                }.getOrElse { throw AiException("备份校验失败：providers 内容损坏") }
                ProviderBookValidation.error(decoded)
                    ?.let { throw AiException(it) }
            }
            val bothEmpty = (settingsCount ?: 0) == 0 &&
                (providerCount ?: 0) == 0 && (providersCount ?: 0) == 0
            markPresent("settings", bothEmpty)
        }

        // Protection flags come from the stored settings slot, not just
        // the in-memory copy. A damaged slot means flags are unknown:
        // every protectable category plus settings is protected, so a
        // default protect=false can never let import overwrite the key.
        var settingsDamaged = false
        val storedFlags = mutableSetOf<String>()
        try {
            store.getEncrypted(AiStore.KEY_SETTINGS)?.let { raw ->
                val o = JSONObject(raw)
                if (o.optBoolean("protectChats")) storedFlags += "chats"
                if (o.optBoolean("protectPersona")) storedFlags += "persona"
                if (o.optBoolean("protectMemory")) storedFlags += "memory"
                if (o.optBoolean("protectSkills")) storedFlags += "skills"
                if (o.optBoolean("protectMcp")) storedFlags += "mcp"
                if (o.optBoolean("protectProviders")) storedFlags += "providers"
            }
        } catch (error: Exception) {
            settingsDamaged = true
        }
        if (settings.protectChats) storedFlags += "chats"
        if (settings.protectPersona) storedFlags += "persona"
        if (settings.protectMemory) storedFlags += "memory"
        if (settings.protectSkills) storedFlags += "skills"
        if (settings.protectMcp) storedFlags += "mcp"
        if (settings.protectProviders) storedFlags += "providers"
        val protectedCategories = BackupProtection.resolve(settingsDamaged, storedFlags)

        val plan = BackupPlanner.plan(
            categories = CATEGORIES.map { it.first },
            present = present,
            emptyCategories = empty,
            selected = selected,
            protectedCategories = protectedCategories,
            confirmEmpty = confirmEmpty,
            legacyPlain = legacy
        )
        if (plan.needsEmptyConfirm.isNotEmpty()) {
            throw EmptyCategoriesConfirmRequired(plan.needsEmptyConfirm)
        }

        val warnings = plan.warnings.toMutableList()
        if (settingsDamaged) {
            warnings += "本机设置损坏：删除保护状态未知，受保护类别与设置已全部跳过，API Key 未被覆盖"
        }
        val anyProtection = protectedCategories.isNotEmpty()

        // ---- snapshot, apply, roll back on any failure ----
        val oldServerIds = runCatching { store.loadServers().map { it.id } }
            .getOrDefault(emptyList())
        val newServerIds = if ("servers" in plan.applied) {
            val arr = root.getJSONArray("servers")
            List(arr.length()) { arr.getJSONObject(it).optString("id") }
                .filter { it.isNotEmpty() }
        } else emptyList()
        val snapshot = store.backupSnapshot(
            oldServerIds + newServerIds, SNAPSHOT_AI_KEYS)
        val guardSnapshot = store.writeGuard.snapshot()
        try {
            for (name in plan.applied) {
                when (name) {
                    "servers" -> store.importServersJson(
                        root.getJSONArray("servers"),
                        root.optJSONObject("presets") ?: JSONObject())
                    "chats" -> store.putEncryptedForce(AiStore.KEY_CHATS, root.getString("chats"))
                    "persona" -> store.putEncryptedForce(AiStore.KEY_PERSONA, root.getString("persona"))
                    "memory" -> store.putEncryptedForce(AiStore.KEY_MEMORY, root.getString("memory"))
                    "skills" -> store.putEncryptedForce(AiStore.KEY_SKILLS, root.getString("skills"))
                    "mcp" -> store.putEncryptedForce(AiStore.KEY_MCP, root.getString("mcp"))
                    "settings" -> applySettings(store, root, settings, anyProtection,
                        settingsDamaged, protectedCategories, warnings)
                }
            }
        } catch (error: Throwable) {
            runCatching {
                store.restoreSnapshot(snapshot)
                store.writeGuard.restore(guardSnapshot)
            }.onFailure {
                throw AiException(
                    "导入失败且回滚失败，数据可能不一致：${error.message}；回滚错误：${it.message}")
            }
            throw AiException("导入失败，已回滚到导入前数据：${error.message}")
        }
        return ImportResult(plan.applied, plan.skipped, warnings)
    }

    /**
     * Settings import never overwrites local delete-protection switches.
     * While any protection is on, the existing provider API key is also
     * preserved; an empty incoming key never overwrites a stored one.
     */
    private fun applySettings(
        store: ArgoStore,
        root: JSONObject,
        current: AiSettings,
        anyProtection: Boolean,
        settingsDamaged: Boolean,
        protectedCategories: Set<String>,
        warnings: MutableList<String>
    ) {
        // Damaged local settings: protection flags are unknown, so
        // providers are fully protected (list and keys), never just
        // key-preserved while the whole list is replaced.
        val providersProtected = settingsDamaged ||
            current.protectProviders || "providers" in protectedCategories
        if (root.has("settings") && JSONObject(root.getString("settings")).length() == 0) {
            warnings += "settings（备份中为空对象，已跳过，不覆盖本机设置）"
        } else if (root.has("settings")) {
            val incoming = JSONObject(root.getString("settings"))
            incoming.put("protectMemory", current.protectMemory)
            incoming.put("protectSkills", current.protectSkills)
            incoming.put("protectPersona", current.protectPersona)
            incoming.put("protectMcp", current.protectMcp)
            incoming.put("protectChats", current.protectChats)
            incoming.put("protectProviders", current.protectProviders)
            store.putEncryptedForce(AiStore.KEY_SETTINGS, incoming.toString())
            warnings += "settings（删除保护开关保留本机设置，未被备份覆盖）"
        }
        if (root.has("provider") && JSONObject(root.getString("provider")).length() == 0) {
            warnings += "provider（备份中为空对象，已跳过，不覆盖本机服务商与 Key）"
        } else if (root.has("provider") && providersProtected) {
            warnings += "provider（服务商删除保护开启，已跳过，不覆盖本机服务商与 Key）"
        } else if (root.has("provider")) {
            val incoming = JSONObject(root.getString("provider"))
            // Decrypt failure of the existing provider aborts (and rolls
            // back) instead of treating the key as empty and overwriting.
            val existing = store.getEncrypted(AiStore.KEY_PROVIDER)
                ?.let { JSONObject(it) }
            val existingKey = existing?.optString("apiKey") ?: ""
            // Key retention is bound to the endpoint: if the backup
            // points elsewhere, the local key is not carried over.
            val mayPreserve = ProviderKeyRetention.mayPreserveLocalKey(
                existing?.optString("baseUrl"),
                incoming.optString("baseUrl"), existingKey)
            when {
                anyProtection && mayPreserve -> {
                    incoming.put("apiKey", existingKey)
                    warnings += "provider（删除保护开启，保留本机 API Key，未被备份覆盖）"
                }
                incoming.optString("apiKey").isEmpty() && mayPreserve -> {
                    incoming.put("apiKey", existingKey)
                    warnings += "provider（备份中 API Key 为空，保留本机现有 Key）"
                }
                incoming.optString("apiKey").isEmpty() &&
                    existingKey.isNotEmpty() && !mayPreserve -> {
                    warnings += "provider（备份端点与本机不同，未保留本机 API Key，需重新填写）"
                }
            }
            store.putEncryptedForce(AiStore.KEY_PROVIDER, incoming.toString())
            if (!root.has("providers")) {
                // Old backup, legacy slot only: rebuild the provider
                // book from it and overwrite, so the restore actually
                // takes effect even when a book already exists.
                val book = ProviderBookCodec.migrateLegacy(ProviderSettings(
                    incoming.optString("baseUrl"),
                    incoming.optString("model"),
                    incoming.optString("apiKey")))
                store.putEncryptedForce(AiStore.KEY_PROVIDERS,
                    ProviderBookCodec.encode(book))
                warnings += "providers（旧备份无服务商列表，已按旧单服务商重建）"
            }
        }
        applyProviders(store, root, current, anyProtection,
            providersProtected, warnings)
    }

    /**
     * Provider-list import. Delete protection on providers skips the
     * whole list; other protection keeps local keys; an empty incoming
     * key never overwrites the stored key of the same provider id.
     * Old backups without "providers" skip here and migrate from the
     * legacy single-provider slot on next load.
     */
    private fun applyProviders(
        store: ArgoStore,
        root: JSONObject,
        current: AiSettings,
        anyProtection: Boolean,
        providersProtected: Boolean,
        warnings: MutableList<String>
    ) {
        if (!root.has("providers")) return
        if (providersProtected) {
            warnings += "providers（服务商删除保护开启，已跳过，不覆盖本机服务商列表）"
            return
        }
        if (JSONObject(root.getString("providers")).length() == 0) {
            warnings += "providers（备份中为空对象，已跳过，不覆盖本机服务商列表）"
            return
        }
        val incoming = ProviderBookCodec.decode(root.getString("providers"))
        if (incoming.providers.isEmpty()) {
            warnings += "providers（备份中服务商列表为空，已跳过，不清空本机服务商）"
            return
        }
        val existing = store.getEncrypted(AiStore.KEY_PROVIDERS)?.let {
            ProviderBookCodec.decode(it)
        }
        val existingById = existing?.providers?.associateBy { it.id }
            ?: emptyMap()
        var preserved = 0
        var droppedForEndpoint = 0
        val merged = incoming.copy(providers = incoming.providers.map { p ->
            val local = existingById[p.id]
            val localKey = local?.apiKey.orEmpty()
            // Retention is bound to the endpoint: same id but a
            // changed base URL never receives the local key.
            val mayPreserve = ProviderKeyRetention.mayPreserveLocalKey(
                local?.baseUrl, p.baseUrl, localKey)
            when {
                anyProtection && mayPreserve && p.apiKey != localKey -> {
                    preserved++; p.copy(apiKey = localKey)
                }
                p.apiKey.isEmpty() && mayPreserve -> {
                    preserved++; p.copy(apiKey = localKey)
                }
                p.apiKey.isEmpty() && localKey.isNotEmpty() &&
                    !mayPreserve -> {
                    droppedForEndpoint++; p
                }
                else -> p
            }
        })
        if (preserved > 0) {
            warnings += "providers（$preserved 个服务商保留本机 API Key，未被备份覆盖）"
        }
        if (droppedForEndpoint > 0) {
            warnings += "providers（$droppedForEndpoint 个服务商端点已变更，" +
                "未保留本机 API Key，需重新填写）"
        }
        store.putEncryptedForce(AiStore.KEY_PROVIDERS, ProviderBookCodec.encode(merged))
        // Mirror active into the legacy slot for downgrade compatibility.
        merged.active()?.let { active ->
            store.putEncryptedForce(AiStore.KEY_PROVIDER, JSONObject()
                .put("baseUrl", active.baseUrl)
                .put("model", active.selectedModel)
                .put("apiKey", active.apiKey).toString())
        }
    }

    private fun validateServers(arr: JSONArray) {
        val seen = mutableSetOf<String>()
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i)
                ?: throw AiException("备份校验失败：servers[$i] 不是对象")
            for (field in listOf("id", "name", "host", "username", "password",
                "privateKey", "passphrase", "authPriority")) {
                if (o.has(field) && !o.isNull(field) && o.get(field) !is String) {
                    throw AiException("备份校验失败：servers[$i].$field 类型无效")
                }
            }
            if (o.has("port") && o.get("port") !is Number) {
                throw AiException("备份校验失败：servers[$i].port 类型无效")
            }
            if (o.optString("host").isBlank()) {
                throw AiException("备份校验失败：servers[$i] 缺少主机地址")
            }
            if (o.optInt("port", 22) !in 1..65535) {
                throw AiException("备份校验失败：servers[$i] 端口无效")
            }
            val id = o.optString("id")
            if (id.isEmpty()) {
                throw AiException("备份校验失败：servers[$i] 缺少 id")
            }
            if (!seen.add(id)) {
                throw AiException("备份校验失败：服务器 id 重复")
            }
            val auth = o.optString("authPriority")
            if (auth.isNotEmpty() && auth !in
                setOf("PASSWORD_FIRST", "PRIVATE_KEY_FIRST")) {
                throw AiException("备份校验失败：servers[$i].authPriority 无效")
            }
        }
    }

    /** Returns element/field count when present, null when absent. */
    private fun validateJsonStringCategory(
        root: JSONObject,
        name: String,
        array: Boolean
    ): Int? {
        if (!root.has(name)) return null
        val raw = root.get(name)
        if (raw !is String) throw AiException("备份校验失败：$name 不是字符串")
        return try {
            if (array) JSONArray(raw).length() else JSONObject(raw).length()
        } catch (error: Exception) {
            throw AiException("备份校验失败：$name 内容不是有效 JSON")
        }
    }

    /** JSONObject/JSONArray -> generic Map/List for BackupSchema. */
    private fun toGeneric(value: Any?): Any? = when (value) {
        is JSONObject -> {
            val map = mutableMapOf<String, Any?>()
            val keys = value.keys()
            while (keys.hasNext()) {
                val key = keys.next()
                map[key] = if (value.isNull(key)) null else toGeneric(value.get(key))
            }
            map
        }
        is JSONArray -> List(value.length()) { i ->
            if (value.isNull(i)) null else toGeneric(value.get(i))
        }
        else -> value
    }
}
