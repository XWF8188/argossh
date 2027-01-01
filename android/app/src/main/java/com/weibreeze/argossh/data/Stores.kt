package com.weibreeze.argossh.data

import android.content.Context
import android.content.SharedPreferences
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import com.weibreeze.argossh.core.DeployConfig
import com.weibreeze.argossh.core.DeployInterlocks
import com.weibreeze.argossh.core.ProtocolState
import com.weibreeze.argossh.core.ServerProfile
import com.weibreeze.argossh.core.SshAuthPriority
import com.weibreeze.argossh.ai.CredentialFields
import com.weibreeze.argossh.ai.CredentialMerge
import com.weibreeze.argossh.ai.WriteGuard
import com.weibreeze.argossh.core.SshCredentials
import org.json.JSONArray
import org.json.JSONObject
import java.net.URLEncoder
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Local persistence for the Android proof of concept.
 *
 * Server metadata is plain JSON. SSH credentials and the whole deployment
 * preset (which can contain UUID, subscription password and Argo token) are
 * encrypted with an AES-GCM key held by Android Keystore.
 */
class StoreException(message: String, cause: Throwable? = null) :
    Exception(message, cause)

class ArgoStore(context: Context) {
    private val preferences: SharedPreferences =
        context.applicationContext.getSharedPreferences(PREFERENCES_NAME, Context.MODE_PRIVATE)

    /** Set when stored data was unreadable; the UI surfaces this instead of
     *  silently pretending nothing was saved. */
    var lastLoadError: String? = null
        private set

    /** Slots that failed decrypt/parse; writes to them are refused so an
     *  empty in-memory default can never overwrite recoverable data. */
    val writeGuard = WriteGuard()

    fun loadServers(): List<ServerProfile> {
        val raw = preferences.getString(KEY_SERVERS, null) ?: return emptyList()
        return runCatching {
            val array = JSONArray(raw)
            List(array.length()) { index -> serverFromJson(array.getJSONObject(index)) }
        }.getOrElse { error ->
            // Keep the corrupt payload for recovery instead of overwriting it.
            preferences.edit().putString("$KEY_SERVERS.corrupt", raw).apply()
            lastLoadError = "服务器列表数据损坏，已保留原始数据备份：${error.message}"
            emptyList()
        }
    }

    fun saveServers(servers: List<ServerProfile>) {
        val array = JSONArray()
        servers.forEach { array.put(serverToJson(it)) }
        commitOrThrow(preferences.edit().putString(KEY_SERVERS, array.toString()))
    }

    /** Save the server list and one server's credentials in a single commit
     *  so a process kill cannot leave them inconsistent. */
    fun saveServersAndCredentials(
        servers: List<ServerProfile>,
        serverId: String,
        credentials: SshCredentials
    ) {
        val array = JSONArray()
        servers.forEach { array.put(serverToJson(it)) }
        val editor = preferences.edit()
            .putString(KEY_SERVERS, array.toString())
            .putString(
                credentialsKey(serverId),
                encrypt(credentialsToJson(credentials), credentialsKey(serverId))
            )
        commitOrThrow(editor)
    }

    fun loadCredentials(serverId: String): SshCredentials {
        val encrypted = preferences.getString(credentialsKey(serverId), null)
            ?: return SshCredentials()
        val json = decrypt(encrypted, credentialsKey(serverId))
            ?: throw StoreException(
                "SSH 凭据解密失败（密钥可能已失效）。为避免覆盖可恢复数据，" +
                    "已停止加载；请确认后删除该服务器重新添加。"
            )
        return runCatching {
            val obj = JSONObject(json)
            SshCredentials(
                password = obj.optString("password"),
                privateKey = obj.optString("privateKey"),
                privateKeyPassphrase = obj.optString("privateKeyPassphrase")
            )
        }.getOrElse { throw StoreException("SSH 凭据数据损坏", it) }
    }

    private fun credentialsToJson(credentials: SshCredentials): String = JSONObject()
        .put("password", credentials.password)
        .put("privateKey", credentials.privateKey)
        .put("privateKeyPassphrase", credentials.privateKeyPassphrase)
        .toString()

    fun saveCredentials(serverId: String, credentials: SshCredentials) {
        commitOrThrow(
            preferences.edit().putString(
                credentialsKey(serverId),
                encrypt(credentialsToJson(credentials), credentialsKey(serverId))
            )
        )
    }

    fun deleteCredentials(serverId: String) {
        commitOrThrow(preferences.edit().remove(credentialsKey(serverId)))
    }

    fun loadPreset(server: ServerProfile): DeployConfig {
        // Strict per-server isolation: keyed by server ID only. No host
        // identity fallback, so a new profile can never inherit another
        // profile's UUID / subscription password / Argo token.
        val encrypted = preferences.getString(presetKey(server.id), null)
            ?: return DeployConfig()
        val json = decrypt(encrypted, presetKey(server.id))
            ?: throw StoreException(
                "部署预设解密失败（密钥可能已失效）。为避免覆盖可恢复数据，" +
                    "已停止加载且不会自动保存。"
            )
        return runCatching {
            DeployInterlocks.normalized(configFromJson(JSONObject(json)))
        }.getOrElse { throw StoreException("部署预设数据损坏", it) }
    }

    fun savePreset(server: ServerProfile, config: DeployConfig) {
        val encrypted = encrypt(
            configToJson(DeployInterlocks.normalized(config)).toString(),
            presetKey(server.id)
        )
        commitOrThrow(preferences.edit().putString(presetKey(server.id), encrypted))
    }

    fun deletePreset(server: ServerProfile) {
        commitOrThrow(preferences.edit().remove(presetKey(server.id)))
    }

    // ---- interrupted-task marker (process-death repeat-deploy guard) ----

    fun markTaskStarted(serverId: String, title: String) {
        commitOrThrow(
            preferences.edit().putString(
                KEY_RUNNING_TASK,
                JSONObject()
                    .put("serverId", serverId)
                    .put("title", title)
                    .put("startedAt", System.currentTimeMillis())
                    .toString()
            )
        )
    }

    fun clearTaskMarker() {
        commitOrThrow(preferences.edit().remove(KEY_RUNNING_TASK))
    }

    fun interruptedTask(): Pair<String, String>? {
        val raw = preferences.getString(KEY_RUNNING_TASK, null) ?: return null
        return runCatching {
            val obj = JSONObject(raw)
            obj.getString("serverId") to obj.getString("title")
        }.getOrNull()
    }

    fun knownHostKey(host: String, port: Int): KnownHostKey? {
        val stored = preferences.getString(hostKeyKey(host, port), null) ?: return null
        // Encrypted at rest so the pinned fingerprint cannot be quietly
        // rewritten in the preferences file. Legacy plaintext is still read.
        val raw = decrypt(stored, hostKeyKey(host, port)) ?: stored
        return runCatching {
            val obj = JSONObject(raw)
            KnownHostKey(
                algorithm = obj.getString("algorithm"),
                fingerprint = obj.getString("fingerprint")
            )
        }.getOrNull()
    }

    fun saveHostKey(host: String, port: Int, algorithm: String, fingerprint: String) {
        val raw = JSONObject()
            .put("algorithm", algorithm)
            .put("fingerprint", fingerprint)
            .toString()
        commitOrThrow(
            preferences.edit()
                .putString(hostKeyKey(host, port), encrypt(raw, hostKeyKey(host, port)))
        )
    }

    fun forgetHostKey(host: String, port: Int) {
        commitOrThrow(preferences.edit().remove(hostKeyKey(host, port)))
    }

    /** Decrypted preset JSON per server id, for encrypted backup only. */
    /** Throws on any preset decrypt failure: export must never silently
     *  drop credentials/presets and report success. */
    fun exportPresetsJson(servers: List<ServerProfile>): JSONObject {
        val out = JSONObject()
        servers.forEach { server ->
            if (preferences.contains(presetKey(server.id))) {
                out.put(server.id, configToJson(loadPreset(server)))
            }
        }
        return out
    }

    /**
     * Restore servers + credentials + presets from a decrypted backup.
     * Everything is parsed and validated before the first write. Empty
     * credential fields in the backup never overwrite existing non-empty
     * credentials for the same server id.
     */
    fun importServersJson(serversJson: JSONArray, presetsJson: JSONObject) {
        data class Parsed(
            val server: ServerProfile,
            val credentials: SshCredentials,
            val preset: DeployConfig?
        )
        val parsed = mutableListOf<Parsed>()
        val seenIds = mutableSetOf<String>()
        for (i in 0 until serversJson.length()) {
            val o = serversJson.getJSONObject(i)
            val id = o.optString("id").ifEmpty { java.util.UUID.randomUUID().toString() }
            require(seenIds.add(id)) { "备份中服务器 id 重复：$id" }
            val host = o.optString("host")
            val port = o.optInt("port", 22)
            require(host.isNotBlank()) { "备份中第 ${i + 1} 台服务器缺少主机地址" }
            require(port in 1..65535) { "备份中第 ${i + 1} 台服务器端口无效：$port" }
            val server = ServerProfile(
                id = id,
                name = o.optString("name"), host = host,
                port = port, username = o.optString("username", "root"),
                authPriority = runCatching {
                    SshAuthPriority.valueOf(o.optString("authPriority"))
                }.getOrDefault(SshAuthPriority.PASSWORD_FIRST)
            )
            val incoming = SshCredentials(
                password = o.optString("password"),
                privateKey = o.optString("privateKey"),
                privateKeyPassphrase = o.optString("passphrase"))
            // Existing credentials that cannot be decrypted abort the
            // import: empty incoming fields must never overwrite them.
            var existingLoadFailed = false
            val existing = try {
                if (preferences.contains(credentialsKey(id))) loadCredentials(id)
                else null
            } catch (error: Exception) {
                existingLoadFailed = true
                null
            }
            val mergedFields = CredentialMerge.merge(
                existing?.let {
                    CredentialFields(it.password, it.privateKey, it.privateKeyPassphrase)
                },
                existingLoadFailed,
                CredentialFields(incoming.password, incoming.privateKey,
                    incoming.privateKeyPassphrase)
            ) ?: throw StoreException(
                "服务器 ${server.displayName} 现有凭据解密失败，已中止导入以免空凭据覆盖可恢复数据")
            val merged = SshCredentials(
                password = mergedFields.password,
                privateKey = mergedFields.privateKey,
                privateKeyPassphrase = mergedFields.passphrase)
            val preset = presetsJson.optJSONObject(id)?.let { configFromJson(it) }
            parsed += Parsed(server, merged, preset)
        }
        // Validation complete; only now write.
        parsed.forEach { (server, credentials, preset) ->
            saveCredentials(server.id, credentials)
            if (preset != null) savePreset(server, preset)
        }
        saveServers(parsed.map { it.server })
    }

    // ---- backup snapshot / rollback over raw preference slots ----

    /** Raw snapshot of every slot a backup import may touch. */
    fun backupSnapshot(serverIds: Collection<String>, aiKeys: Collection<String>):
        Map<String, String?> {
        val keys = mutableListOf(KEY_SERVERS)
        serverIds.forEach { keys += credentialsKey(it); keys += presetKey(it) }
        aiKeys.forEach { keys += "enc.$it" }
        return keys.associateWith { preferences.getString(it, null) }
    }

    fun restoreSnapshot(snapshot: Map<String, String?>) {
        val editor = preferences.edit()
        snapshot.forEach { (key, value) ->
            if (value == null) editor.remove(key) else editor.putString(key, value)
        }
        commitOrThrow(editor)
    }

    private fun serverToJson(server: ServerProfile): JSONObject = JSONObject()
        .put("id", server.id)
        .put("name", server.name)
        .put("host", server.host)
        .put("port", server.port)
        .put("username", server.username)
        .put("authPriority", server.authPriority.name)

    private fun serverFromJson(obj: JSONObject): ServerProfile = ServerProfile(
        id = obj.getString("id"),
        name = obj.optString("name"),
        host = obj.optString("host"),
        port = obj.optInt("port", 22),
        username = obj.optString("username", "root"),
        authPriority = runCatching {
            SshAuthPriority.valueOf(obj.optString("authPriority"))
        }.getOrDefault(SshAuthPriority.PRIVATE_KEY_FIRST)
    )

    private fun configToJson(config: DeployConfig): JSONObject {
        val protocols = JSONObject()
        config.protocols.forEach { (variable, state) ->
            protocols.put(
                variable,
                JSONObject()
                    .put("enabled", state.enabled)
                    .put("port", state.port)
            )
        }
        return JSONObject()
            .put("protocols", protocols)
            .put("uuid", config.uuid)
            .put("reym", config.reym)
            .put("name", config.name)
            .put("warp", config.warp)
            .put("subEnabled", config.subEnabled)
            .put("subid", config.subid)
            .put("subpt", config.subpt)
            .put("argoMode", config.argoMode)
            .put("agn", config.agn)
            .put("agk", config.agk)
            .put("agqcUdp", config.agqcUdp)
            .put("cfip", config.cfip)
            .put("cdnym", config.cdnym)
            .put("alns", config.alns)
            .put("hyjpt", config.hyjpt)
            .put("ippz", config.ippz)
            .put("oap", config.oap)
            .put("commandType", config.commandType)
    }

    private fun configFromJson(obj: JSONObject): DeployConfig {
        val protocols = mutableMapOf<String, ProtocolState>()
        val protocolObj = obj.optJSONObject("protocols")
        if (protocolObj != null) {
            val keys = protocolObj.keys()
            while (keys.hasNext()) {
                val variable = keys.next()
                val state = protocolObj.optJSONObject(variable) ?: continue
                protocols[variable] = ProtocolState(
                    enabled = state.optBoolean("enabled"),
                    port = state.optString("port")
                )
            }
        }
        return DeployConfig(
            protocols = protocols,
            uuid = obj.optString("uuid"),
            reym = obj.optString("reym", "apple.com"),
            name = obj.optString("name"),
            warp = obj.optString("warp"),
            subEnabled = obj.optBoolean("subEnabled"),
            subid = obj.optString("subid"),
            subpt = obj.optString("subpt"),
            argoMode = obj.optString("argoMode"),
            agn = obj.optString("agn"),
            agk = obj.optString("agk"),
            agqcUdp = obj.optBoolean("agqcUdp"),
            cfip = obj.optString("cfip"),
            cdnym = obj.optString("cdnym"),
            alns = obj.optBoolean("alns"),
            hyjpt = obj.optString("hyjpt"),
            ippz = obj.optString("ippz"),
            oap = obj.optBoolean("oap"),
            commandType = obj.optString("commandType", "curl")
        )
    }

    /** Generic Keystore-encrypted value for AI settings/history/backup.
     *  Refused when the slot previously failed to load (see WriteGuard). */
    fun putEncrypted(key: String, plain: String) {
        try {
            writeGuard.check(key)
        } catch (error: IllegalStateException) {
            throw StoreException(error.message ?: "已禁止写回", error)
        }
        commitOrThrow(preferences.edit().putString("enc.$key", encrypt(plain, "enc.$key")))
    }

    /** Backup-import-only write that replaces a slot deliberately and
     *  clears its write guard after a validated, snapshotted import. */
    fun putEncryptedForce(key: String, plain: String) {
        commitOrThrow(preferences.edit().putString("enc.$key", encrypt(plain, "enc.$key")))
        writeGuard.clear(key)
    }

    fun getEncrypted(key: String): String? {
        val payload = preferences.getString("enc.$key", null) ?: return null
        val plain = decrypt(payload, "enc.$key")
        if (plain == null) {
            writeGuard.markFailed(key)
            throw StoreException(
                "本地加密数据解密失败（$key，密钥可能已失效）。已停止加载并禁止写回，" +
                    "原数据保留未覆盖；可导入备份恢复。")
        }
        return plain
    }

    /** Record a parse failure (decrypted but corrupt) as write-blocked. */
    fun markEncryptedLoadFailed(key: String) = writeGuard.markFailed(key)
    fun isEncryptedWriteBlocked(key: String): Boolean = writeGuard.isBlocked(key)

    fun removeEncrypted(key: String) {
        commitOrThrow(preferences.edit().remove("enc.$key"))
    }

    private fun commitOrThrow(editor: SharedPreferences.Editor) {
        if (!editor.commit()) throw StoreException("本地保存失败")
    }

    /**
     * v2 payloads bind the ciphertext to its storage key via GCM AAD, so a
     * value copied to another server's slot will not decrypt. Legacy v1
     * payloads (iv:ciphertext, no AAD) are still readable.
     */
    private fun encrypt(plainText: String, aad: String): String {
        try {
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.ENCRYPT_MODE, secretKey())
            cipher.updateAAD(aad.toByteArray(Charsets.UTF_8))
            val iv = cipher.iv
            val encrypted = cipher.doFinal(plainText.toByteArray(Charsets.UTF_8))
            return "v2:" + Base64.encodeToString(iv, Base64.NO_WRAP) + ":" +
                Base64.encodeToString(encrypted, Base64.NO_WRAP)
        } catch (error: Exception) {
            throw StoreException("本地加密保存失败：${error.message}", error)
        }
    }

    private fun decrypt(payload: String, aad: String): String? = runCatching {
        if (payload.startsWith("v2:")) {
            val parts = payload.removePrefix("v2:").split(":", limit = 2)
            require(parts.size == 2)
            val iv = Base64.decode(parts[0], Base64.NO_WRAP)
            val encrypted = Base64.decode(parts[1], Base64.NO_WRAP)
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.DECRYPT_MODE, secretKey(), GCMParameterSpec(128, iv))
            cipher.updateAAD(aad.toByteArray(Charsets.UTF_8))
            String(cipher.doFinal(encrypted), Charsets.UTF_8)
        } else {
            val parts = payload.split(":", limit = 2)
            require(parts.size == 2)
            val iv = Base64.decode(parts[0], Base64.NO_WRAP)
            val encrypted = Base64.decode(parts[1], Base64.NO_WRAP)
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.DECRYPT_MODE, secretKey(), GCMParameterSpec(128, iv))
            String(cipher.doFinal(encrypted), Charsets.UTF_8)
        }
    }.getOrNull()

    private fun secretKey(): SecretKey {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (keyStore.getEntry(KEY_ALIAS, null) as? KeyStore.SecretKeyEntry)?.let {
            return it.secretKey
        }
        val generator = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES,
            "AndroidKeyStore"
        )
        val spec = KeyGenParameterSpec.Builder(
            KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        generator.init(spec)
        return generator.generateKey()
    }

    private fun credentialsKey(serverId: String) = "credentials.$serverId"
    private fun presetKey(serverId: String) = "deployPreset.v1.$serverId"

    private fun hostKeyKey(host: String, port: Int): String {
        val identity = "${host.trim().lowercase()}:$port"
        return "hostKey.v1." + URLEncoder.encode(identity, Charsets.UTF_8.name())
    }

    data class KnownHostKey(val algorithm: String, val fingerprint: String)

    companion object {
        private const val PREFERENCES_NAME = "argossh_android"
        private const val KEY_SERVERS = "servers.v1"
        private const val KEY_RUNNING_TASK = "runningTask.v1"
        private const val KEY_ALIAS = "argossh_credentials_v1"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
    }
}
