package com.weibreeze.argossh.ui

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.util.Base64
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.expandVertically
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.Checkbox
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.weibreeze.argossh.ai.AiSettings
import com.weibreeze.argossh.ai.AiStore
import com.weibreeze.argossh.ai.BackupManager
import com.weibreeze.argossh.ai.EmptyConfirmState
import com.weibreeze.argossh.ai.LimitedReader
import com.weibreeze.argossh.ai.McpProtocol
import com.weibreeze.argossh.ai.McpServer
import com.weibreeze.argossh.ai.MemoryEntry
import com.weibreeze.argossh.ai.PersonaDoc
import com.weibreeze.argossh.ai.PersonaPrompt
import com.weibreeze.argossh.ai.AiProvider
import com.weibreeze.argossh.ai.ConfirmMode
import com.weibreeze.argossh.ai.ModelList
import com.weibreeze.argossh.ai.ModelTestKey
import com.weibreeze.argossh.ai.ProviderBook
import com.weibreeze.argossh.ai.ProviderClient
import com.weibreeze.argossh.ai.ProviderKind
import com.weibreeze.argossh.ai.SettingsCollapse
import com.weibreeze.argossh.ai.ProviderSettings
import com.weibreeze.argossh.ai.ProviderValidation
import com.weibreeze.argossh.ai.Skill
import com.weibreeze.argossh.core.ServerProfile
import com.weibreeze.argossh.data.ArgoStore
import java.io.ByteArrayOutputStream
import java.util.UUID
import java.util.concurrent.Executors

/**
 * Collapsible settings card, mirroring iOS GlassCard(collapseKey:):
 * headline title row with chevron (down = expanded, rotated -90 =
 * collapsed), whole title row tappable, collapsed card tappable
 * anywhere, state persisted per section, first visit uses the
 * section default. Card surface/spacing/blue accents unchanged.
 */
@Composable
private fun SettingCard(
    title: String,
    collapseKey: String,
    defaultExpanded: Boolean = true,
    content: @Composable () -> Unit
) {
    val context = LocalContext.current
    val prefs = remember {
        context.getSharedPreferences("settings_ui", android.content.Context.MODE_PRIVATE)
    }
    var expanded by remember(collapseKey) {
        mutableStateOf(SettingsCollapse.resolve(
            if (prefs.contains(SettingsCollapse.prefKey(collapseKey)))
                prefs.getBoolean(SettingsCollapse.prefKey(collapseKey), defaultExpanded)
            else null,
            defaultExpanded))
    }
    fun toggle() {
        expanded = !expanded
        prefs.edit().putBoolean(SettingsCollapse.prefKey(collapseKey), expanded).apply()
    }
    GlassCard(
        modifier = Modifier.padding(
            horizontal = GlassTokens.pagePadding,
            vertical = GlassTokens.cardGap / 2
        ),
        contentPadding = 0.dp
    ) {
        Column(
            Modifier
                .then(if (!expanded) Modifier.clickable { toggle() } else Modifier)
                .padding(
                    horizontal = GlassTokens.cardPadding,
                    vertical = if (expanded) GlassTokens.cardPadding else 12.dp
                )
        ) {
            Row(
                Modifier.fillMaxWidth().heightIn(min = 32.dp)
                    .clickable { toggle() },
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(title, style = MaterialTheme.typography.titleMedium,
                    modifier = Modifier.weight(1f))
                Text(
                    "⌄", fontSize = 16.sp, fontWeight = FontWeight.Bold,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.rotate(if (expanded) 0f else -90f)
                )
            }
            AnimatedVisibility(
                visible = expanded,
                enter = expandVertically(),
                exit = shrinkVertically()
            ) {
                Column {
                    Spacer(Modifier.height(GlassTokens.rowGap))
                    content()
                }
            }
        }
    }
}

@Composable
private fun ToggleLine(label: String, checked: Boolean, onChange: (Boolean) -> Unit) {
    Row(
        Modifier.fillMaxWidth().heightIn(min = 44.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(label, Modifier.weight(1f),
            style = MaterialTheme.typography.bodyLarge)
        Switch(checked = checked, onCheckedChange = onChange)
    }
}

@Composable
fun SettingsScreen(
    store: ArgoStore,
    aiStore: AiStore,
    servers: List<ServerProfile>,
    settings: AiSettings,
    onSettingsChanged: (AiSettings) -> Unit,
    onNotice: (String) -> Unit,
    onDataRestored: () -> Unit,
    reloadTick: Int = 0
) {
    val context = LocalContext.current
    val executor = remember { Executors.newCachedThreadPool() }
    var loadError by remember { mutableStateOf<String?>(null) }
    var providerBook by remember {
        mutableStateOf(try { aiStore.loadProviderBook() } catch (error: Exception) {
            loadError = error.message
            ProviderBook()
        })
    }
    var modelTests by remember {
        mutableStateOf(runCatching { aiStore.loadModelTestResults() }
            .getOrDefault(emptyMap()))
    }
    var editingProvider by remember { mutableStateOf<AiProvider?>(null) }
    var editingIsNew by remember { mutableStateOf(false) }
    var persona by remember {
        mutableStateOf(try { aiStore.loadPersona() } catch (error: Exception) {
            if (loadError == null) loadError = error.message
            emptyList()
        })
    }
    var memory by remember {
        mutableStateOf(try { aiStore.loadMemory() } catch (error: Exception) {
            if (loadError == null) loadError = error.message
            mutableListOf()
        })
    }
    var skills by remember {
        mutableStateOf(try { aiStore.loadSkills() } catch (error: Exception) {
            if (loadError == null) loadError = error.message
            mutableListOf()
        })
    }
    var mcpServers by remember {
        mutableStateOf(try { aiStore.loadMcpServers() } catch (error: Exception) {
            if (loadError == null) loadError = error.message
            mutableListOf()
        })
    }
    var editingDoc by remember { mutableStateOf<PersonaDoc?>(null) }
    var editingMemory by remember { mutableStateOf<MemoryEntry?>(null) }
    var expandedMemory by remember { mutableStateOf<Set<String>>(emptySet()) }
    var backupPassword by remember { mutableStateOf("") }
    var selectedCategories by remember {
        mutableStateOf(BackupManager.CATEGORIES.map { it.first }.toSet())
    }
    var pendingImportText by remember { mutableStateOf<String?>(null) }
    // Armed only for one specific backup text; dismiss/new file clears it.
    val emptyConfirm = remember { EmptyConfirmState() }
    var confirmEmptyArmed by remember { mutableStateOf(false) }

    // Backup restore: reload every settings-side state from the store.
    LaunchedEffect(reloadTick) {
        if (reloadTick > 0) {
            loadError = null
            providerBook = try { aiStore.loadProviderBook() } catch (error: Exception) {
                loadError = error.message; ProviderBook()
            }
            modelTests = runCatching { aiStore.loadModelTestResults() }
                .getOrDefault(emptyMap())
            persona = try { aiStore.loadPersona() } catch (error: Exception) {
                if (loadError == null) loadError = error.message; emptyList()
            }
            memory = try { aiStore.loadMemory() } catch (error: Exception) {
                if (loadError == null) loadError = error.message; mutableListOf()
            }
            skills = try { aiStore.loadSkills() } catch (error: Exception) {
                if (loadError == null) loadError = error.message; mutableListOf()
            }
            mcpServers = try { aiStore.loadMcpServers() } catch (error: Exception) {
                if (loadError == null) loadError = error.message; mutableListOf()
            }
            pendingImportText = null
            emptyConfirm.clear()
            confirmEmptyArmed = false
        }
    }

    fun saveBook(next: ProviderBook, notice: String? = null) {
        providerBook = next
        runCatching { aiStore.saveProviderBook(next) }
            .onSuccess { notice?.let(onNotice) }
            .onFailure { onNotice(it.message ?: "服务商保存失败") }
    }

    fun saveSettings(next: AiSettings) {
        onSettingsChanged(next)
        runCatching { aiStore.saveSettings(next) }
            .onFailure { onNotice(it.message ?: "设置保存失败") }
    }

    val personaImporter = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenDocument()
    ) { uri: Uri? ->
        val doc = editingDoc
        if (uri != null && doc != null) {
            executor.execute {
                val text = runCatching {
                    context.contentResolver.openInputStream(uri)?.bufferedReader()?.readText()
                }.getOrNull()
                android.os.Handler(android.os.Looper.getMainLooper()).post {
                    if (text != null) {
                        persona = persona.map {
                            if (it.key == doc.key) it.copy(content = text) else it
                        }
                        runCatching { aiStore.savePersona(persona) }
                        onNotice("${doc.key} 已导入")
                    } else onNotice("文件读取失败")
                }
            }
        }
    }
    var skillImportTarget by remember { mutableStateOf(false) }
    val skillImporter = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenDocument()
    ) { uri: Uri? ->
        if (uri != null && skillImportTarget) {
            executor.execute {
                val text = runCatching {
                    context.contentResolver.openInputStream(uri)?.bufferedReader()?.readText()
                }.getOrNull()
                android.os.Handler(android.os.Looper.getMainLooper()).post {
                    if (text != null) {
                        val name = text.lineSequence().firstOrNull { it.startsWith("#") }
                            ?.trim('#', ' ')?.ifEmpty { "导入技能" } ?: "导入技能"
                        skills = (skills + Skill(UUID.randomUUID().toString(), name, text))
                            .toMutableList()
                        runCatching { aiStore.saveSkills(skills) }
                        onNotice("技能已导入")
                    } else onNotice("技能文件读取失败")
                }
            }
        }
    }
    var avatarForAi by remember { mutableStateOf(true) }
    val avatarPicker = rememberLauncherForActivityResult(
        ActivityResultContracts.GetContent()
    ) { uri: Uri? ->
        if (uri != null) {
            executor.execute {
                val encoded = runCatching {
                    val bytes = context.contentResolver.openInputStream(uri)?.use {
                        LimitedReader.readLimited(it, 10L * 1024 * 1024, "头像")
                    }
                    val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes!!.size)
                    val scaled = Bitmap.createScaledBitmap(bitmap, 256, 256, true)
                    val out = ByteArrayOutputStream()
                    scaled.compress(Bitmap.CompressFormat.JPEG, 85, out)
                    Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
                }.getOrNull()
                android.os.Handler(android.os.Looper.getMainLooper()).post {
                    if (encoded != null) {
                        saveSettings(
                            if (avatarForAi) settings.copy(aiAvatarBase64 = encoded)
                            else settings.copy(userAvatarBase64 = encoded)
                        )
                        onNotice("头像已保存")
                    } else onNotice("头像读取失败")
                }
            }
        }
    }
    val backupExporter = rememberLauncherForActivityResult(
        ActivityResultContracts.CreateDocument("application/json")
    ) { uri: Uri? ->
        if (uri != null) {
            executor.execute {
                val result = runCatching {
                    val text = BackupManager.exportEncrypted(
                        store, aiStore, servers, selectedCategories, backupPassword)
                    val out = context.contentResolver.openOutputStream(uri)
                        ?: throw IllegalStateException("无法打开导出文件")
                    out.use { it.write(text.toByteArray(Charsets.UTF_8)) }
                }
                android.os.Handler(android.os.Looper.getMainLooper()).post {
                    onNotice(result.exceptionOrNull()?.message ?: "加密备份已导出")
                }
            }
        }
    }
    val plainExporter = rememberLauncherForActivityResult(
        ActivityResultContracts.CreateDocument("application/json")
    ) { uri: Uri? ->
        if (uri != null) {
            executor.execute {
                val result = runCatching {
                    val out = context.contentResolver.openOutputStream(uri)
                        ?: throw IllegalStateException("无法打开导出文件")
                    out.use {
                        it.write(BackupManager.exportPlainRedacted(servers)
                            .toByteArray(Charsets.UTF_8))
                    }
                }
                android.os.Handler(android.os.Looper.getMainLooper()).post {
                    result.onSuccess { onNotice("脱敏明文已导出（不含任何凭据）") }
                        .onFailure { onNotice("明文导出失败：${it.message}") }
                }
            }
        }
    }
    val backupImporter = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenDocument()
    ) { uri: Uri? ->
        if (uri != null) {
            executor.execute {
                val text = runCatching {
                    context.contentResolver.openInputStream(uri)?.bufferedReader()?.readText()
                }.getOrNull()
                android.os.Handler(android.os.Looper.getMainLooper()).post {
                    if (text != null) {
                        emptyConfirm.clear()
                        confirmEmptyArmed = false
                        pendingImportText = text
                    }
                    else onNotice("备份文件读取失败")
                }
            }
        }
    }

    LazyColumn(Modifier.fillMaxSize().padding(vertical = 8.dp)) {
        loadError?.let { error ->
            item {
                Text(
                    "⚠ $error\n相关数据已禁止写回以免覆盖，可导入备份恢复。",
                    color = MaterialTheme.colorScheme.error, fontSize = 13.sp,
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp))
            }
        }
        item {
            SettingCard("外观", collapseKey = "appearance") {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    listOf("system" to "跟随系统", "light" to "浅色", "dark" to "深色")
                        .forEach { (value, label) ->
                            FilterChip(
                                selected = settings.appearance == value,
                                onClick = { saveSettings(settings.copy(appearance = value)) },
                                label = { Text(label) }
                            )
                        }
                }
                Text("背景光晕与样式保持原样，仅原紫色文字/图标/按钮为蓝色。",
                    fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        item {
            SettingCard("AI 服务商", collapseKey = "ai") {
                ToggleLine("服务商删除保护（只防删除与备份覆盖，不防编辑）", settings.protectProviders) {
                    saveSettings(settings.copy(protectProviders = it))
                }
                if (providerBook.providers.isEmpty()) {
                    Text("还没有服务商，点下方预设添加。API Key 只存本机 Keystore 加密存储。",
                        fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                providerBook.providers.forEach { provider ->
                    key(provider.id) {
                    val isActive = providerBook.active()?.id == provider.id
                    // Each provider folds on its own (iOS style); first
                    // visit only the active provider starts expanded.
                    val uiPrefs = remember {
                        context.getSharedPreferences(
                            "settings_ui", android.content.Context.MODE_PRIVATE)
                    }
                    var providerExpanded by remember(provider.id) {
                        mutableStateOf(SettingsCollapse.resolve(
                            if (uiPrefs.contains(
                                    SettingsCollapse.prefKey("provider.${provider.id}")))
                                uiPrefs.getBoolean(
                                    SettingsCollapse.prefKey("provider.${provider.id}"),
                                    isActive)
                            else null,
                            isActive))
                    }
                    fun toggleProvider() {
                        providerExpanded = !providerExpanded
                        uiPrefs.edit().putBoolean(
                            SettingsCollapse.prefKey("provider.${provider.id}"),
                            providerExpanded).apply()
                    }
                    Column(
                        Modifier.fillMaxWidth().padding(vertical = 5.dp)
                            .glassSurface(GlassTokens.insetShape, GlassLevel.INSET)
                            .padding(horizontal = 12.dp, vertical = 8.dp)
                    ) {
                        Row(Modifier.fillMaxWidth().heightIn(min = 36.dp)
                            .clickable { toggleProvider() },
                            verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f)) {
                                Text(provider.name.ifBlank { provider.kind.title },
                                    fontWeight = FontWeight.Bold, maxLines = 1)
                                Text(provider.baseUrl, fontSize = 12.sp, maxLines = 1,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            if (isActive && !providerExpanded) {
                                Text("使用中", fontSize = 12.sp,
                                    color = MaterialTheme.colorScheme.primary)
                            }
                            TextButton(onClick = {
                                editingProvider = provider; editingIsNew = false
                            }) { Text("编辑") }
                            Text(
                                "⌄", fontSize = 16.sp, fontWeight = FontWeight.Bold,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.rotate(
                                    if (providerExpanded) 0f else -90f)
                            )
                        }
                        AnimatedVisibility(
                            visible = providerExpanded,
                            enter = expandVertically(),
                            exit = shrinkVertically()
                        ) {
                        Column {
                        if (provider.models.isEmpty()) {
                            Text("暂无模型，编辑里同步或手动添加", fontSize = 12.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        provider.models.forEach { model ->
                            val selected = isActive && provider.selectedModel == model
                            Row(Modifier.fillMaxWidth()
                                .clip(GlassTokens.insetShape)
                                .background(
                                    if (selected) {
                                        MaterialTheme.colorScheme.primary
                                            .copy(alpha = 0.14f)
                                    } else {
                                        Color.Transparent
                                    }
                                )
                                .clickable {
                                    if (!provider.canActivate) {
                                        onNotice("该服务商协议尚未接入" +
                                            "（第五批），可保存但不能设为当前")
                                    } else {
                                        saveBook(providerBook.selectModel(
                                            provider.id, model),
                                            "已切换到 ${provider.name} / $model")
                                    }
                                }
                                .padding(horizontal = 10.dp, vertical = 8.dp),
                                verticalAlignment = Alignment.CenterVertically) {
                                Text(if (selected) "◉" else "○",
                                    color = if (selected)
                                        MaterialTheme.colorScheme.primary
                                    else MaterialTheme.colorScheme.onSurfaceVariant)
                                Spacer(Modifier.width(8.dp))
                                Text(model, Modifier.weight(1f), maxLines = 1)
                                when (modelTests[ModelTestKey.of(provider, model)]) {
                                    true -> Box(Modifier.size(10.dp).clip(CircleShape)
                                        .background(Color(0xFF2E9E5B)))
                                    false -> Box(Modifier.size(10.dp).clip(CircleShape)
                                        .background(Color(0xFFD64545)))
                                    null -> Unit
                                }
                                if (selected) {
                                    Spacer(Modifier.width(8.dp))
                                    Text("使用中", fontSize = 12.sp,
                                        color = MaterialTheme.colorScheme.primary)
                                }
                            }
                        }
                        }
                        }
                    }
                    }
                }
                Spacer(Modifier.height(GlassTokens.rowGap))
                Text("添加服务商（预设）", fontSize = 13.sp,
                    fontWeight = FontWeight.Bold)
                ProviderKind.entries.chunked(4).forEach { row ->
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        row.forEach { kind ->
                            FilterChip(selected = false, onClick = {
                                if (kind.isOAuth) {
                                    onNotice("OpenAI (OAuth) 尚未接入，请用 OpenAI 预设填 API Key")
                                } else if (kind == ProviderKind.ANTHROPIC) {
                                    onNotice("Anthropic 协议尚未接入（第五批），" +
                                        "可先保存配置，但不能设为当前服务商")
                                    editingProvider = AiProvider.preset(kind)
                                    editingIsNew = true
                                } else {
                                    editingProvider = AiProvider.preset(kind)
                                    editingIsNew = true
                                }
                            }, label = { Text(kind.title, fontSize = 12.sp) })
                        }
                    }
                }
                ToggleLine("Plan 模式（零工具调用）", settings.planMode) {
                    saveSettings(settings.copy(planMode = it))
                }
            }
        }
        item {
            SettingCard("聊天设置", collapseKey = "chatSettings", defaultExpanded = false) {
                ToggleLine("启用温度", settings.temperatureEnabled) {
                    saveSettings(settings.copy(temperatureEnabled = it))
                }
                if (settings.temperatureEnabled) {
                    var tempText by remember(settings.temperature) {
                        mutableStateOf("%.2f".format(settings.temperature))
                    }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Slider(value = settings.temperature.toFloat(),
                            onValueChange = { tempText = "%.2f".format(it) },
                            onValueChangeFinished = {
                                saveSettings(settings.copy(
                                    temperature = tempText.toDoubleOrNull()
                                        ?: settings.temperature))
                            },
                            valueRange = 0f..1f, steps = 99,
                            modifier = Modifier.weight(1f))
                        Text(tempText)
                    }
                }
                Text("最大输出", fontSize = 13.sp, fontWeight = FontWeight.Bold)
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    AiSettings.MAX_OUTPUT_OPTIONS.forEach { option ->
                        FilterChip(selected = settings.maxOutputTokens == option,
                            onClick = {
                                saveSettings(settings.copy(maxOutputTokens = option))
                            },
                            label = { Text(if (option == 0) "无限制" else "$option") })
                    }
                }
                Text("推理强度", fontSize = 13.sp, fontWeight = FontWeight.Bold)
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    AiSettings.REASONING_OPTIONS.forEach { (value, label) ->
                        FilterChip(selected = settings.reasoningEffort == value,
                            onClick = {
                                saveSettings(settings.copy(
                                    reasoningEffort = value,
                                    reasoningEffortSet = true))
                            },
                            label = { Text(label) })
                    }
                }
                Text("回复语言", fontSize = 13.sp, fontWeight = FontWeight.Bold)
                AiSettings.LANGUAGE_OPTIONS.chunked(4).forEach { row ->
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        row.forEach { lang ->
                            FilterChip(selected = settings.replyLanguage == lang,
                                onClick = {
                                    saveSettings(settings.copy(replyLanguage = lang))
                                },
                                label = { Text(lang, fontSize = 12.sp) })
                        }
                    }
                }
                Text("命令确认", fontSize = 13.sp, fontWeight = FontWeight.Bold)
                ConfirmMode.entries.forEach { mode ->
                    Row(Modifier.fillMaxWidth()
                        .clickable {
                            saveSettings(settings.copy(confirmMode = mode.name))
                        }
                        .padding(vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        Text(if (settings.confirmModeEnum == mode) "◉" else "○",
                            color = if (settings.confirmModeEnum == mode)
                                MaterialTheme.colorScheme.primary
                            else MaterialTheme.colorScheme.onSurfaceVariant)
                        Spacer(Modifier.width(8.dp))
                        Column {
                            Text(mode.title)
                            Text(mode.detail, fontSize = 12.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
                Text("命令超时（秒）", fontSize = 13.sp, fontWeight = FontWeight.Bold)
                AiSettings.TIMEOUT_OPTIONS.chunked(4).forEach { row ->
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        row.forEach { option ->
                            FilterChip(
                                selected = settings.commandTimeoutSeconds == option,
                                onClick = {
                                    saveSettings(settings.copy(
                                        commandTimeoutSeconds = option))
                                },
                                label = { Text("$option") })
                        }
                    }
                }
                Text("工具轮数上限", fontSize = 13.sp, fontWeight = FontWeight.Bold)
                AiSettings.TOOL_ROUND_OPTIONS.chunked(4).forEach { row ->
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        row.forEach { option ->
                            FilterChip(selected = settings.maxToolRounds == option,
                                onClick = {
                                    saveSettings(settings.copy(maxToolRounds = option))
                                },
                                label = { Text("$option") })
                        }
                    }
                }
                Text("全局 User Agent（用户代理）", fontSize = 13.sp,
                    fontWeight = FontWeight.Bold)
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    listOf("默认", "自定义").forEach { mode ->
                        FilterChip(selected = settings.userAgentMode == mode,
                            onClick = {
                                saveSettings(settings.copy(userAgentMode = mode))
                            },
                            label = { Text(mode) })
                    }
                }
                if (settings.userAgentMode == "自定义") {
                    OutlinedTextField(settings.customUserAgent,
                        { saveSettings(settings.copy(customUserAgent = it)) },
                        label = { Text("自定义 User Agent（服务商单独设置优先）") },
                        modifier = Modifier.fillMaxWidth(), singleLine = true)
                }
                var promptDraft by remember(settings.systemPrompt) {
                    mutableStateOf(settings.systemPrompt)
                }
                OutlinedTextField(promptDraft, { promptDraft = it },
                    label = { Text("系统提示词") },
                    modifier = Modifier.fillMaxWidth().heightIn(min = 80.dp))
                OutlinedButton(onClick = {
                    saveSettings(settings.copy(systemPrompt = promptDraft))
                    onNotice("系统提示词已保存")
                }) { Text("保存系统提示词") }
            }
        }
        item {
            SettingCard("名称与头像", collapseKey = "nameAvatar", defaultExpanded = false) {
                val identityName = PersonaPrompt.nameFromMarkdown(
                    persona.firstOrNull { it.key == "IDENTITY.md" }?.content ?: "")
                OutlinedTextField(settings.aiName,
                    { saveSettings(settings.copy(aiName = it)) },
                    label = { Text("AI 名称（留空读 IDENTITY.md${if (identityName.isNotEmpty()) "：$identityName" else ""}）") },
                    modifier = Modifier.fillMaxWidth(), singleLine = true)
                OutlinedTextField(settings.userName,
                    { saveSettings(settings.copy(userName = it)) },
                    label = { Text("用户名称（留空读 USER.md）") },
                    modifier = Modifier.fillMaxWidth(), singleLine = true)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(onClick = { avatarForAi = true; avatarPicker.launch("image/*") }) {
                        Text("AI 头像")
                    }
                    OutlinedButton(onClick = { avatarForAi = false; avatarPicker.launch("image/*") }) {
                        Text("用户头像")
                    }
                }
            }
        }
        item {
            SettingCard("人格与规则", collapseKey = "persona", defaultExpanded = false) {
                ToggleLine("删除保护（备份恢复跳过）", settings.protectPersona) {
                    saveSettings(settings.copy(protectPersona = it))
                }
                persona.forEach { doc ->
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(doc.key, fontWeight = FontWeight.Bold)
                            Text(doc.content.lineSequence().firstOrNull { it.isNotBlank() }
                                ?: "（空）", fontSize = 12.sp, maxLines = 1,
                                color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        Switch(doc.enabled, { enabled ->
                            persona = persona.map {
                                if (it.key == doc.key) it.copy(enabled = enabled) else it
                            }
                            runCatching { aiStore.savePersona(persona) }
                        })
                        TextButton(onClick = { editingDoc = doc }) { Text("编辑") }
                        TextButton(onClick = {
                            editingDoc = doc
                            personaImporter.launch(arrayOf("text/*", "*/*"))
                        }) { Text("导入") }
                    }
                }
            }
        }
        item {
            SettingCard("记忆库", collapseKey = "memory", defaultExpanded = false) {
                ToggleLine("新聊天默认注入记忆", settings.memoryDefaultOn) {
                    saveSettings(settings.copy(memoryDefaultOn = it))
                }
                ToggleLine("删除保护", settings.protectMemory) {
                    saveSettings(settings.copy(protectMemory = it))
                }
                memory.forEach { entry ->
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        TextButton(onClick = {
                            expandedMemory = if (entry.id in expandedMemory)
                                expandedMemory - entry.id else expandedMemory + entry.id
                        }) {
                            Text("${if (entry.id in expandedMemory) "▼" else "▶"} ${entry.title}")
                        }
                        Spacer(Modifier.weight(1f))
                        TextButton(onClick = { editingMemory = entry }) { Text("编辑") }
                        TextButton(
                            onClick = {
                                memory = memory.filter { it.id != entry.id }.toMutableList()
                                runCatching { aiStore.saveMemory(memory) }
                            },
                            enabled = !settings.protectMemory
                        ) { Text("删除") }
                    }
                    if (entry.id in expandedMemory) {
                        Text(entry.content, fontSize = 13.sp,
                            modifier = Modifier.padding(start = 12.dp, bottom = 6.dp))
                    }
                }
                OutlinedButton(onClick = {
                    editingMemory = MemoryEntry(UUID.randomUUID().toString(), "", "")
                }) { Text("＋新增记忆") }
            }
        }
        item {
            SettingCard("技能", collapseKey = "skills", defaultExpanded = false) {
                ToggleLine("删除保护", settings.protectSkills) {
                    saveSettings(settings.copy(protectSkills = it))
                }
                skills.forEach { skill ->
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Text(skill.name, Modifier.weight(1f), maxLines = 1)
                        Switch(skill.enabled, { enabled ->
                            skills = skills.map {
                                if (it.id == skill.id) it.copy(enabled = enabled) else it
                            }.toMutableList()
                            runCatching { aiStore.saveSkills(skills) }
                        })
                        TextButton(
                            onClick = {
                                skills = skills.filter { it.id != skill.id }.toMutableList()
                                runCatching { aiStore.saveSkills(skills) }
                            },
                            enabled = !settings.protectSkills
                        ) { Text("删除") }
                    }
                }
                OutlinedButton(onClick = {
                    skillImportTarget = true
                    skillImporter.launch(arrayOf("text/*", "*/*"))
                }) { Text("导入 MD 技能") }
                Text("技能在聊天页点选后按需注入；MCP 只在技能调用时触发并锁定本会话。",
                    fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        item {
            SettingCard("远程 MCP", collapseKey = "mcp", defaultExpanded = false) {
                ToggleLine("删除保护", settings.protectMcp) {
                    saveSettings(settings.copy(protectMcp = it))
                }
                var newName by remember { mutableStateOf("") }
                var newUrl by remember { mutableStateOf("") }
                var newToken by remember { mutableStateOf("") }
                mcpServers.forEach { server ->
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(server.name, fontWeight = FontWeight.Bold)
                            Text(server.url, fontSize = 12.sp, maxLines = 1)
                        }
                        Switch(server.enabled, { enabled ->
                            mcpServers = mcpServers.map {
                                if (it.id == server.id) it.copy(enabled = enabled) else it
                            }.toMutableList()
                            runCatching { aiStore.saveMcpServers(mcpServers) }
                        })
                        TextButton(
                            onClick = {
                                mcpServers = mcpServers.filter { it.id != server.id }
                                    .toMutableList()
                                runCatching { aiStore.saveMcpServers(mcpServers) }
                            },
                            enabled = !settings.protectMcp
                        ) { Text("删除") }
                    }
                }
                OutlinedTextField(newName, { newName = it }, label = { Text("名称") },
                    modifier = Modifier.fillMaxWidth(), singleLine = true)
                OutlinedTextField(newUrl, { newUrl = it },
                    label = { Text("URL（公网强制 HTTPS，私网 IP 可 http，域名不算私网）") },
                    modifier = Modifier.fillMaxWidth(), singleLine = true)
                OutlinedTextField(newToken, { newToken = it },
                    label = { Text("令牌（Keystore 加密）") },
                    modifier = Modifier.fillMaxWidth(), singleLine = true,
                    visualTransformation = PasswordVisualTransformation())
                Button(onClick = {
                    val error = McpProtocol.urlAllowed(newUrl)
                    if (newName.isBlank() || error != null) {
                        onNotice(error ?: "请填写 MCP 名称")
                    } else {
                        mcpServers = (mcpServers + McpServer(
                            UUID.randomUUID().toString(), newName.trim(),
                            newUrl.trim(), newToken)).toMutableList()
                        runCatching { aiStore.saveMcpServers(mcpServers) }
                        newName = ""; newUrl = ""; newToken = ""
                        onNotice("MCP 服务器已保存")
                    }
                }) { Text("添加 MCP") }
            }
        }
        item {
            SettingCard("备份与恢复", collapseKey = "backup", defaultExpanded = false) {
                Text("逐项勾选类别（默认全选），导入只覆盖勾选且备份中存在的类别，" +
                    "缺项跳过不清空；删除保护开启的类别恢复时跳过，" +
                    "保护开关与（保护开启时）API Key 保留本机。旧版明文备份可兼容导入但会警示。",
                    fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                BackupManager.CATEGORIES.forEach { (key, label) ->
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(selectedCategories.contains(key), { checked ->
                            selectedCategories = if (checked) selectedCategories + key
                            else selectedCategories - key
                        })
                        Text(label)
                    }
                }
                OutlinedTextField(backupPassword, { backupPassword = it },
                    label = { Text("备份口令（至少 8 位）") },
                    modifier = Modifier.fillMaxWidth(), singleLine = true,
                    visualTransformation = PasswordVisualTransformation())
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(onClick = {
                        if (backupPassword.length < 8) onNotice("备份口令至少 8 位")
                        else backupExporter.launch("argossh-backup.json")
                    }) { Text("加密导出") }
                    OutlinedButton(onClick = {
                        backupImporter.launch(arrayOf("application/json", "*/*"))
                    }) { Text("导入备份") }
                    OutlinedButton(onClick = {
                        plainExporter.launch("argossh-plain-redacted.json")
                    }) { Text("明文导出（脱敏）") }
                }
                ToggleLine("聊天删除保护", settings.protectChats) {
                    saveSettings(settings.copy(protectChats = it))
                }
            }
        }
        item {
            SettingCard("缓存与关于", collapseKey = "storageAbout", defaultExpanded = false) {
                OutlinedButton(onClick = {
                    executor.execute {
                        runCatching { context.cacheDir.deleteRecursively() }
                        android.os.Handler(android.os.Looper.getMainLooper()).post {
                            onNotice("缓存已清理")
                        }
                    }
                }) { Text("清理缓存") }
                Spacer(Modifier.height(8.dp))
                Text("ArgoSSH Android v1.0.16（versionCode 4）")
                Text("全量复刻 iOS：服务器/部署/AI 聊天/终端/备份。" +
                    "Android 10（API 29）及以上，未真机验证。",
                    fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }

    editingProvider?.let { initial ->
        var draft by remember(initial.id, editingIsNew) { mutableStateOf(initial) }
        var newModel by remember(initial.id) { mutableStateOf("") }
        var status by remember(initial.id) { mutableStateOf<String?>(null) }
        var busy by remember(initial.id) { mutableStateOf(false) }
        var confirmDelete by remember(initial.id) { mutableStateOf(false) }
        AlertDialog(
            onDismissRequest = { editingProvider = null },
            title = { Text(if (editingIsNew) "添加服务商" else "编辑服务商") },
            text = {
                Column(Modifier.verticalScroll(rememberScrollState())) {
                    OutlinedTextField(draft.name,
                        { draft = draft.copy(name = it) },
                        label = { Text("名称") },
                        modifier = Modifier.fillMaxWidth(), singleLine = true)
                    OutlinedTextField(draft.baseUrl,
                        { draft = draft.copy(baseUrl = it) },
                        label = { Text("Base URL（接口地址）") },
                        modifier = Modifier.fillMaxWidth(), singleLine = true)
                    OutlinedTextField(draft.apiKey,
                        { draft = draft.copy(apiKey = it) },
                        label = { Text("API Key（Keystore 加密，不进日志/历史）") },
                        modifier = Modifier.fillMaxWidth(), singleLine = true,
                        visualTransformation = PasswordVisualTransformation())
                    OutlinedTextField(draft.customUserAgent,
                        { draft = draft.copy(customUserAgent = it) },
                        label = { Text("单独 User Agent（留空用全局）") },
                        modifier = Modifier.fillMaxWidth(), singleLine = true)
                    Text("聊天接口：${draft.chatEndpointPreview}",
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Text("模型接口：${draft.modelsEndpointPreview}",
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                    if (draft.protocolKind != "openAIChat") {
                        Text("协议 ${draft.protocolKind} 尚未接入发送，本批只支持 " +
                            "OpenAI Chat Completions",
                            fontSize = 12.sp, color = MaterialTheme.colorScheme.error)
                    }
                    Spacer(Modifier.height(8.dp))
                    Text("模型", fontWeight = FontWeight.Bold)
                    draft.models.forEach { model ->
                        Row(Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically) {
                            Text(if (draft.selectedModel == model) "◉" else "○",
                                color = if (draft.selectedModel == model)
                                    MaterialTheme.colorScheme.primary
                                else MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.clickable {
                                    draft = draft.copy(selectedModel = model)
                                }.padding(6.dp))
                            Text(model, Modifier.weight(1f), maxLines = 1)
                            when (modelTests[ModelTestKey.of(draft, model)]) {
                                true -> Box(Modifier.size(10.dp).clip(CircleShape)
                                    .background(Color(0xFF2E9E5B)))
                                false -> Box(Modifier.size(10.dp).clip(CircleShape)
                                    .background(Color(0xFFD64545)))
                                null -> Unit
                            }
                            TextButton(enabled = !busy, onClick = {
                                busy = true
                                val target = draft
                                executor.execute {
                                    val result = runCatching {
                                        ProviderClient.testModel(target, settings, model)
                                    }
                                    android.os.Handler(
                                        android.os.Looper.getMainLooper()).post {
                                        busy = false
                                        val ok = result.isSuccess
                                        runCatching {
                                            aiStore.saveModelTestResult(
                                                target, model, ok)
                                        }
                                        modelTests = modelTests +
                                            (ModelTestKey.of(target, model) to ok)
                                        status = if (ok) "模型 $model 测试成功"
                                        else "模型 $model 测试失败：" +
                                            (result.exceptionOrNull()?.message ?: "")
                                    }
                                }
                            }) { Text("测试") }
                            TextButton(onClick = {
                                val next = draft.models.filter { it != model }
                                draft = draft.copy(models = next,
                                    selectedModel = if (draft.selectedModel == model)
                                        next.firstOrNull() ?: ""
                                    else draft.selectedModel)
                            }) { Text("删除") }
                        }
                    }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        OutlinedTextField(newModel, { newModel = it },
                            label = { Text("手动添加模型") },
                            modifier = Modifier.weight(1f), singleLine = true)
                        TextButton(onClick = {
                            val m = newModel.trim()
                            if (m.isNotEmpty() && m !in draft.models) {
                                draft = draft.copy(
                                    models = draft.models + m,
                                    selectedModel = draft.selectedModel.ifEmpty { m })
                                newModel = ""
                            }
                        }) { Text("添加") }
                    }
                    OutlinedButton(enabled = !busy, onClick = {
                        busy = true
                        val target = draft
                        executor.execute {
                            val result = runCatching {
                                ProviderClient.fetchModels(target, settings)
                            }
                            android.os.Handler(
                                android.os.Looper.getMainLooper()).post {
                                busy = false
                                result.onSuccess { fetched ->
                                    // Merge into the latest draft, never
                                    // the stale snapshot from fetch start:
                                    // edits made during sync survive.
                                    val before = ModelList.dedup(draft.models)
                                    val merged = ModelList.merged(draft.models, fetched)
                                    draft = draft.copy(models = merged,
                                        selectedModel =
                                            if (draft.selectedModel in merged)
                                                draft.selectedModel
                                            else merged.firstOrNull() ?: "")
                                    val kept = before.count { it !in fetched }
                                    status = "同步完成：拉取 ${fetched.size} 个，" +
                                        "共 ${merged.size} 个" +
                                        if (kept > 0) "，保留手动模型 $kept 个" else ""
                                }.onFailure { error ->
                                    status = "同步模型失败：${error.message}。" +
                                        "可手动添加模型，不影响已保存配置。"
                                }
                            }
                        }
                    }) { Text(if (busy) "处理中…" else "同步模型") }
                    status?.let {
                        Text(it, fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    if (!editingIsNew) {
                        Spacer(Modifier.height(8.dp))
                        if (confirmDelete) {
                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                Button(enabled = !settings.protectProviders,
                                    onClick = {
                                        saveBook(providerBook.delete(draft.id),
                                            "服务商已删除")
                                        editingProvider = null
                                    }) { Text("确认删除") }
                                OutlinedButton(onClick = { confirmDelete = false }) {
                                    Text("取消")
                                }
                            }
                            if (settings.protectProviders) {
                                Text("服务商删除保护开启，先关闭保护才能删除",
                                    fontSize = 12.sp,
                                    color = MaterialTheme.colorScheme.error)
                            }
                        } else {
                            OutlinedButton(onClick = { confirmDelete = true }) {
                                Text("删除服务商")
                            }
                        }
                    }
                }
            },
            confirmButton = {
                Button(onClick = {
                    val cleaned = draft.copy(
                        name = draft.name.trim(),
                        baseUrl = draft.baseUrl.trim(),
                        models = ModelList.dedup(draft.models))
                    val error = ProviderValidation.error(cleaned)
                    if (error != null) {
                        status = error
                    } else {
                        saveBook(providerBook.upsert(cleaned,
                                activate = editingIsNew && cleaned.canActivate),
                            "AI 服务商已保存")
                        editingProvider = null
                    }
                }) { Text("保存") }
            },
            dismissButton = {
                TextButton(onClick = { editingProvider = null }) { Text("取消") }
            }
        )
    }

    editingDoc?.let { doc ->
        var text by remember(doc.key) { mutableStateOf(doc.content) }
        AlertDialog(
            onDismissRequest = { editingDoc = null },
            title = { Text("编辑 ${doc.key}") },
            text = {
                OutlinedTextField(text, { text = it },
                    modifier = Modifier.fillMaxWidth().heightIn(min = 200.dp, max = 420.dp))
            },
            confirmButton = {
                Button(onClick = {
                    persona = persona.map {
                        if (it.key == doc.key) it.copy(content = text) else it
                    }
                    runCatching { aiStore.savePersona(persona) }
                    editingDoc = null
                    onNotice("${doc.key} 已保存")
                }) { Text("保存") }
            },
            dismissButton = {
                TextButton(onClick = { editingDoc = null }) { Text("取消") }
            }
        )
    }

    editingMemory?.let { entry ->
        var title by remember(entry.id) { mutableStateOf(entry.title) }
        var content by remember(entry.id) { mutableStateOf(entry.content) }
        AlertDialog(
            onDismissRequest = { editingMemory = null },
            title = { Text("记忆条目") },
            text = {
                Column {
                    OutlinedTextField(title, { title = it }, label = { Text("标题") },
                        modifier = Modifier.fillMaxWidth(), singleLine = true)
                    OutlinedTextField(content, { content = it }, label = { Text("内容") },
                        modifier = Modifier.fillMaxWidth().heightIn(min = 120.dp))
                }
            },
            confirmButton = {
                Button(onClick = {
                    val updated = entry.copy(title = title.ifBlank { "未命名记忆" },
                        content = content)
                    memory = if (memory.any { it.id == entry.id }) {
                        memory.map { if (it.id == entry.id) updated else it }.toMutableList()
                    } else (memory + updated).toMutableList()
                    runCatching { aiStore.saveMemory(memory) }
                    editingMemory = null
                }) { Text("保存") }
            },
            dismissButton = {
                TextButton(onClick = { editingMemory = null }) { Text("取消") }
            }
        )
    }

    pendingImportText?.let { text ->
        AlertDialog(
            onDismissRequest = {
                pendingImportText = null
                emptyConfirm.clear()
                confirmEmptyArmed = false
            },
            title = { Text("确认导入备份") },
            text = {
                Column(Modifier.verticalScroll(rememberScrollState())) {
                    if (BackupManager.isLegacyPlain(text)) {
                        Text(
                            "⚠ 这是旧版明文备份：文件未加密，含密码/私钥明文。" +
                                "导入后请妥善保管或删除原文件。",
                            color = MaterialTheme.colorScheme.error)
                        Spacer(Modifier.height(8.dp))
                    }
                    Text("只覆盖已勾选且备份中存在的类别，缺项跳过不清空；" +
                        "删除保护开启的类别会跳过。服务器类别会整体替换现有服务器列表。")
                    Spacer(Modifier.height(8.dp))
                    Text("类别：" + BackupManager.CATEGORIES
                        .filter { it.first in selectedCategories }
                        .joinToString("、") { it.second })
                }
            },
            confirmButton = {
                Button(onClick = {
                    executor.execute {
                        val result = runCatching {
                            BackupManager.importEncrypted(
                                store, text, backupPassword, selectedCategories,
                                settings, emptyConfirm.isArmedFor(text))
                        }
                        android.os.Handler(android.os.Looper.getMainLooper()).post {
                            result.onSuccess {
                                emptyConfirm.clear()
                                confirmEmptyArmed = false
                                onNotice("导入完成：${it.applied.joinToString("、")}" +
                                    (if (it.skipped.isEmpty()) ""
                                    else "；跳过：${it.skipped.joinToString("、")}") +
                                    (if (it.warnings.isEmpty()) ""
                                    else "；注意：${it.warnings.joinToString("；")}"))
                                onDataRestored()
                                pendingImportText = null
                            }.onFailure { error ->
                                if (error is BackupManager.EmptyCategoriesConfirmRequired &&
                                    !emptyConfirm.isArmedFor(text)) {
                                    // Second confirmation, bound to this file.
                                    emptyConfirm.arm(text)
                                    confirmEmptyArmed = true
                                    onNotice(error.message ?: "需二次确认")
                                } else {
                                    emptyConfirm.clear()
                                    confirmEmptyArmed = false
                                    onNotice("导入失败：${error.message}")
                                    pendingImportText = null
                                }
                            }
                        }
                    }
                }) {
                    Text(if (confirmEmptyArmed) "确认清空空类别并导入" else "确认导入")
                }
            },
            dismissButton = {
                TextButton(onClick = {
                    pendingImportText = null
                    emptyConfirm.clear(); confirmEmptyArmed = false
                }) { Text("取消") }
            }
        )
    }
}
