import SwiftUI
import WebKit
import CoreFoundation
import UIKit
import UniformTypeIdentifiers

// MARK: - 服务器标签（历史/Open Chats 行共用）

/// 一行聊天所属目标服务器的小标签：服务器名 / 快照名（已删除）/ 单独聊天。
struct AIServerLabelChip: View {
    var tag: AIHistoryGrouping.ServerTag

    var body: some View {
        Label(tag.text, systemImage: tag.isStandalone ? "bubble.left" : "server.rack")
            .font(.caption2.bold())
            .lineLimit(1).truncationMode(.middle)
            .minimumScaleFactor(0.85)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(tag.isDeleted
                                       ? Color.primary.opacity(0.07)
                                       : GlassTheme.accent.opacity(0.12)))
            .foregroundStyle(tag.isDeleted
                             ? GlassTheme.readableSecondary : GlassTheme.accent)
    }
}

// MARK: - 会话重命名弹窗（历史 / Open Chats / 当前聊天共用）

/// 弹窗输入新标题：预填现标题；空标题（纯空白）保存按钮禁用，
/// 说明里明说留空不保存、也不恢复默认标题。保存回调收到原始输入，
/// 归一化与空值拒绝由 AIConversationTitleLogic / AIStore 再把关一层。
struct AIConversationRenameAlert: ViewModifier {
    @Binding var target: AIConversation?
    @Binding var draft: String
    var language: AppLanguage
    var onSave: (AIConversation, String) -> Void

    func body(content: Content) -> some View {
        content.alert(L10n.t("chat.rename.current", language),
                      isPresented: Binding(
                        get: { target != nil },
                        set: { if !$0 { target = nil } })) {
            TextField(L10n.t("chat.rename.placeholder", language), text: $draft)
            Button(L10n.t("common.cancel", language), role: .cancel) {}
            Button(L10n.t("common.save", language)) {
                if let target { onSave(target, draft) }
            }
            .disabled(AIConversationTitleLogic.normalizedCustomTitle(draft) == nil)
        } message: {
            Text(L10n.t("chat.rename.emptyNote", language))
        }
    }
}

extension View {
    func aiConversationRenameAlert(target: Binding<AIConversation?>,
                                   draft: Binding<String>,
                                   language: AppLanguage,
                                   onSave: @escaping (AIConversation, String) -> Void)
        -> some View {
        modifier(AIConversationRenameAlert(target: target, draft: draft,
                                           language: language, onSave: onSave))
    }
}

// MARK: - Open Chats（多会话后台切换）

struct AIOpenChatsView: View {
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    @EnvironmentObject private var ai: AIStore
    @EnvironmentObject private var serverStore: ServerStore
    @Environment(\.dismiss) private var dismiss
    var currentID: UUID
    var onPick: (AIConversation) -> Void
    var onNew: () -> Void
    /// 生成中/待确认徽标（引擎状态，聊天页传入）
    var badge: (UUID) -> String? = { _ in nil }
    /// 关闭会话时处理引擎（停流/切走当前会话）
    var onClose: (AIConversation) -> Void = { _ in }
    /// 重命名落库后同步内存引擎副本（防旧副本落盘覆盖新标题），参数为归一化后的标题
    var onRename: (AIConversation, String) -> Void = { _, _ in }
    @State private var renameTarget: AIConversation?
    @State private var renameDraft = ""
    /// 现存服务器 id → 显示名（行标签现名优先，删了用快照名）
    private var currentServerNames: [UUID: String] {
        Dictionary(uniqueKeysWithValues: serverStore.servers.map { ($0.id, $0.displayName) })
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlassTheme.cardSpacing) {
                    if ai.openConversations.isEmpty {
                        GlassCard { Text(L10n.t("extras.openChats.empty", language)).foregroundStyle(GlassTheme.readableSecondary) }
                    }
                    ForEach(ai.openConversations, id: \.id) { (conversation: AIConversation) in
                        GlassCard {
                            openChatRow(conversation)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    onPick(conversation)
                                    dismiss()
                                }
                        }
                        // 卡片列表非 List，无左滑；长按菜单重命名/关闭
                        .contextMenu {
                            Button { beginRename(conversation) } label: {
                                Label(L10n.t("chat.rename", language),
                                      systemImage: "pencil")
                            }
                            Button { close(conversation) } label: {
                                Label(L10n.t("extras.closeChatA11y", language),
                                      systemImage: "xmark.circle")
                            }
                        }
                        .accessibilityAction(named: Text(L10n.t("chat.rename", language))) {
                            beginRename(conversation)
                        }
                    }
                }
                .padding(.horizontal, GlassTheme.pagePadding)
                .padding(.vertical, GlassTheme.cardSpacing)
            }
            .glassPage()
            .navigationTitle(L10n.t("extras.openChats", language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("chat.done", language)) { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { onNew(); dismiss() } label: { Image(systemName: "plus") }
                        .accessibilityLabel(L10n.t("chat.new", language))
                }
            }
            .aiConversationRenameAlert(target: $renameTarget, draft: $renameDraft,
                                       language: language) { conversation, raw in
                guard let title = AIConversationTitleLogic.normalizedCustomTitle(raw),
                      ai.renameConversation(id: conversation.id, title: title)
                else { return }
                onRename(conversation, title)
            }
        }
    }

    /// Open Chats 行：横排优先填满；长语言徽标（如法语待确认）
    /// 同排会挤标题时，ViewThatFits 自动改上下排兜底。
    @ViewBuilder
    private func openChatRow(_ conversation: AIConversation) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                chatIcon(conversation)
                VStack(alignment: .leading, spacing: 3) {
                    Text(conversation.title).font(.headline).lineLimit(1)
                    AIServerLabelChip(tag: AIHistoryGrouping.serverTag(
                        for: conversation, currentServerNames: currentServerNames))
                    metaText(conversation)
                }
                Spacer(minLength: 8)
                badgeView(conversation)
                currentView(conversation)
                closeButton(conversation)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    chatIcon(conversation)
                    Text(conversation.title).font(.headline).lineLimit(2)
                    Spacer(minLength: 8)
                    closeButton(conversation)
                }
                AIServerLabelChip(tag: AIHistoryGrouping.serverTag(
                    for: conversation, currentServerNames: currentServerNames))
                metaText(conversation)
                HStack(spacing: 8) {
                    badgeView(conversation)
                    currentView(conversation)
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func chatIcon(_ conversation: AIConversation) -> some View {
        Image(systemName: conversation.id == currentID
              ? "bubble.left.fill" : "bubble.left")
            .foregroundStyle(GlassTheme.accent)
    }

    private func metaText(_ conversation: AIConversation) -> some View {
        Text(L10n.tf("extras.openChats.meta", language, conversation.messages.count, TokenUsage.format(conversation.usage.totalTokens), conversation.updatedAt.formatted(date: .omitted, time: .shortened)))
            .font(.caption).foregroundStyle(GlassTheme.readableSecondary)
            .lineLimit(2).minimumScaleFactor(0.85)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func badgeView(_ conversation: AIConversation) -> some View {
        if let badgeText = badge(conversation.id) {
            Text(badgeText)
                .font(.caption.bold())
                .lineLimit(2).minimumScaleFactor(0.85)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(
                    badgeText == L10n.t("chat.badge.pending", language)
                        ? GlassTheme.statusOrange.opacity(0.14)
                        : GlassTheme.accent.opacity(0.12)))
                .foregroundStyle(badgeText == L10n.t("chat.badge.pending", language) ? GlassTheme.statusOrange : GlassTheme.accent)
        }
    }

    @ViewBuilder
    private func currentView(_ conversation: AIConversation) -> some View {
        if conversation.id == currentID {
            Text(L10n.t("extras.current", language)).font(.caption)
                .lineLimit(1).minimumScaleFactor(0.85)
                .foregroundStyle(GlassTheme.accent)
        }
    }

    private func closeButton(_ conversation: AIConversation) -> some View {
        Button {
            close(conversation)
        } label: { Image(systemName: "xmark.circle") }
        .buttonStyle(.glass)
        .accessibilityLabel(L10n.t("extras.closeChatA11y", language))
    }

    private func beginRename(_ conversation: AIConversation) {
        renameDraft = conversation.title
        renameTarget = conversation
    }

    private func close(_ conversation: AIConversation) {
        ai.closeChat(conversation.id)
        onClose(conversation)
    }
}

// MARK: - 已发送消息

struct AISentMessagesView: View {
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    @EnvironmentObject private var ai: AIStore
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    var onPick: (String) -> Void

    private var filtered: [AISentMessage] {
        search.isEmpty ? ai.sentMessages
            : ai.sentMessages.filter { $0.text.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlassTheme.cardSpacing) {
                    if filtered.isEmpty {
                        GlassCard {
                            Text(L10n.t(ai.sentMessages.isEmpty ? "extras.sent.empty" : "extras.sent.noMatch", language))
                                .foregroundStyle(GlassTheme.readableSecondary)
                        }
                    }
                    ForEach(filtered) { message in
                        GlassCard {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(message.text).lineLimit(3)
                                    Text(message.date.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption).foregroundStyle(GlassTheme.readableSecondary)
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    ai.deleteSent(message)
                                } label: { Image(systemName: "trash") }
                                .buttonStyle(.glass)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                onPick(message.text)
                                dismiss()
                            }
                        }
                    }
                }
                .padding(.horizontal, GlassTheme.pagePadding)
                .padding(.vertical, GlassTheme.cardSpacing)
            }
            .glassPage()
            .navigationTitle(L10n.t("chat.sent", language))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: Text(L10n.t("extras.sent.search", language)))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("chat.done", language)) { dismiss() }
                }
            }
        }
    }
}

// MARK: - Token 用量详情

struct AIUsageDetailView: View {
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    @Environment(\.dismiss) private var dismiss
    var conversation: AIConversation
    /// 全局各模型累计（v1.1.3 起，跨会话、删会话不清）
    var modelStats: [ModelUsageStat] = []

    private var sortedStats: [ModelUsageStat] {
        ModelUsageStat.sortedForDisplay(modelStats)
    }
    private var allTotal: TokenUsage { ModelUsageStat.total(of: modelStats) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlassTheme.cardSpacing) {
                    GlassCard(title: L10n.t("extras.usage.session", language)) {
                        VStack(spacing: 10) {
                            usageRows(conversation.usage)
                            GlassDivider()
                            HStack(spacing: 12) {
                                Text(L10n.t("extras.usage.context", language))
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 8)
                                Text(TokenUsage.exact(conversation.contextTokens)).monospacedDigit()
                                    .lineLimit(1).minimumScaleFactor(0.85)
                                    .layoutPriority(1)
                            }
                            if conversation.usage.requestCount == 0 {
                                Text(L10n.t("extras.usage.zeroNote", language))
                                    .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    GlassCard(title: L10n.t("extras.usage.allTotal", language)) {
                        VStack(spacing: 10) {
                            usageRows(allTotal)
                        }
                    }
                    GlassCard(title: L10n.t("extras.usage.byModel", language)) {
                        VStack(spacing: 10) {
                            if sortedStats.isEmpty {
                                Text(L10n.t("extras.usage.modelEmpty", language))
                                    .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            ForEach(sortedStats) { stat in
                                VStack(spacing: 6) {
                                    HStack(spacing: 8) {
                                        Text(stat.model)
                                            .font(.subheadline.weight(.semibold))
                                            .lineLimit(1).truncationMode(.middle)
                                            .layoutPriority(1)
                                        Spacer(minLength: 8)
                                        Text(stat.providerName)
                                            .font(.footnote)
                                            .foregroundStyle(GlassTheme.readableSecondary)
                                            .lineLimit(1).truncationMode(.tail)
                                            .minimumScaleFactor(0.85)
                                    }
                                    row(L10n.t("extras.usage.total", language), stat.usage.totalTokens)
                                    row(L10n.t("extras.usage.input", language), stat.usage.inputTokens)
                                    row(L10n.t("extras.usage.output", language), stat.usage.outputTokens)
                                    HStack {
                                        Text(L10n.t("extras.usage.requests", language))
                                            .lineLimit(2)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Spacer(minLength: 8)
                                        Text("\(stat.usage.requestCount)").monospacedDigit()
                                            .lineLimit(1).minimumScaleFactor(0.85)
                                            .layoutPriority(1)
                                    }
                                }
                                if stat.id != sortedStats.last?.id {
                                    GlassDivider()
                                }
                            }
                        }
                    }
                    Text(L10n.t("extras.usage.sinceNote", language))
                        .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, GlassTheme.pagePadding)
                .padding(.vertical, GlassTheme.cardSpacing)
            }
            .glassPage()
            .navigationTitle(L10n.t("extras.usage.title", language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("chat.done", language)) { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private func usageRows(_ usage: TokenUsage) -> some View {
        row(L10n.t("extras.usage.total", language), usage.totalTokens)
        GlassDivider()
        row(L10n.t("extras.usage.input", language), usage.inputTokens)
        row(L10n.t("extras.usage.cacheRead", language), usage.cachedInputTokens)
        row(L10n.t("extras.usage.cacheWrite", language), usage.cacheCreationTokens)
        row(L10n.t("extras.usage.output", language), usage.outputTokens)
        GlassDivider()
        HStack {
            Text(L10n.t("extras.usage.requests", language))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Text("\(usage.requestCount)").monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.85)
                .layoutPriority(1)
        }
    }

    private func row(_ title: String, _ value: Int) -> some View {
        HStack(spacing: 12) {
            Text(title).lineLimit(2)
            Spacer(minLength: 8)
            Text(TokenUsage.exact(value)).monospacedDigit()
                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
        }
    }
}

// MARK: - / 技能面板

struct AISkillPanelView: View {
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    @EnvironmentObject private var ai: AIStore
    @Environment(\.dismiss) private var dismiss
    var memoryEnabled: Bool = false
    var thinkingEffort: AIReasoningEffort = .medium
    var onPickSkill: (AISkill) -> Void
    var onPickCommand: (String) -> Void
    var onRunCommand: (String) -> Void = { _ in }
    var onSetThinking: (AIReasoningEffort) -> Void = { _ in }

    @State private var localMemoryEnabled: Bool?
    @State private var localThinking: AIReasoningEffort?
    private let commandIconWidth: CGFloat = 24

    private var memoryOn: Bool { localMemoryEnabled ?? memoryEnabled }
    private var thinking: AIReasoningEffort { localThinking ?? thinkingEffort }

    private func commandRow(icon: String, title: String, detail: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon)
                    .font(.title3).foregroundStyle(GlassTheme.readableSecondary)
                    .frame(width: commandIconWidth)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline).foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(detail).font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 思考档位选择：分段优先；长语言分段放不下时改菜单行。
    @ViewBuilder
    private var thinkingPicker: some View {
        ViewThatFits(in: .horizontal) {
            thinkingSegmented
            thinkingMenuRow
        }
    }

    private var thinkingSelection: Binding<AIReasoningEffort> {
        Binding(
            get: {
                switch thinking {
                case .off: return AIReasoningEffort.off
                case .minimal, .low: return .low
                case .medium, .high, .xhigh: return .high
                case .max: return .max
                }
            },
            set: { localThinking = $0; onSetThinking($0) })
    }

    private var thinkingSegmented: some View {
        Picker(L10n.t("extras.thinking.title", language),
               selection: thinkingSelection) {
            Text(L10n.t("extras.thinking.low", language)).tag(AIReasoningEffort.low)
            Text(L10n.t("extras.thinking.high", language)).tag(AIReasoningEffort.high)
            Text(L10n.t("extras.thinking.max", language)).tag(AIReasoningEffort.max)
        }
        .pickerStyle(.segmented)
    }

    private var thinkingMenuRow: some View {
        HStack(spacing: 8) {
            Text(L10n.t("extras.thinking.title", language))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Picker(L10n.t("extras.thinking.title", language),
                   selection: thinkingSelection) {
                Text(L10n.t("extras.thinking.low", language)).tag(AIReasoningEffort.low)
                Text(L10n.t("extras.thinking.high", language)).tag(AIReasoningEffort.high)
                Text(L10n.t("extras.thinking.max", language)).tag(AIReasoningEffort.max)
            }
            .pickerStyle(.menu)
            .labelsHidden()
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlassTheme.cardSpacing) {
                    Text(L10n.t("settings.skills", language)).font(.headline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(ai.skills, id: \.id) { (skill: AISkill) in
                        GlassCard {
                            HStack(spacing: 10) {
                                Image(systemName: "star.fill").foregroundStyle(GlassTheme.accent)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(skill.name).font(.headline)
                                        .lineLimit(1).truncationMode(.tail)
                                    Text(skill.description)
                                        .font(.footnote).foregroundStyle(GlassTheme.readableSecondary).lineLimit(2)
                                    Text(L10n.t(skill.isEnabled ? "extras.skill.enabled" : "extras.skill.disabled", language))
                                        .font(.caption)
                                        .foregroundStyle(skill.isEnabled ? GlassTheme.readableSecondary : GlassTheme.statusOrange)
                                }
                                Spacer(minLength: 0)
                            }
                            .opacity(skill.isEnabled ? 1 : 0.55)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                guard skill.isEnabled else { return }
                                onPickSkill(skill)
                                dismiss()
                            }
                        }
                    }
                    Text(L10n.t("extras.slash.title", language)).font(.headline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    GlassCard {
                        VStack(alignment: .leading, spacing: 16) {
                            commandRow(icon: "trash", title: "/clear",
                                       detail: L10n.t("extras.cmd.clearDetail", language)) {
                                onRunCommand("/clear")
                                dismiss()
                            }
                            commandRow(icon: "arrow.down.right.and.arrow.up.left",
                                       title: "/compact",
                                       detail: L10n.t("extras.cmd.compactDetail", language)) {
                                onRunCommand("/compact")
                                dismiss()
                            }
                            commandRow(icon: "brain.head.profile", title: "/memory",
                                       detail: AIMemoryLogic.description(enabled: memoryOn)) {
                                localMemoryEnabled = !memoryOn
                                onRunCommand("/memory")
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .top, spacing: 12) {
                                    Image(systemName: "lightbulb.max")
                                        .font(.title3)
                                        .foregroundStyle(thinking == .off ? GlassTheme.readableSecondary : GlassTheme.accent)
                                        .frame(width: commandIconWidth)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("/thinking").font(.headline)
                                            .foregroundStyle(thinking == .off ? Color.primary : GlassTheme.accent)
                                        Text(L10n.t("extras.thinking.detail", language))
                                            .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                                    }
                                    Spacer()
                                    if thinking != .off {
                                        Button(L10n.t("extras.thinking.off", language)) {
                                            localThinking = .off
                                            onSetThinking(.off)
                                        }
                                        .font(.footnote)
                                        .lineLimit(2).minimumScaleFactor(0.85)
                                        .multilineTextAlignment(.trailing)
                                    }
                                }
                                thinkingPicker
                            }
                            Divider()
                            ForEach(["/new " + L10n.t("chat.new", language),
                                     "/plan " + L10n.t("extras.cmd.plan", language),
                                     "/model " + L10n.t("settings.model", language),
                                     "/server " + L10n.t("extras.cmd.server", language),
                                     "/skills " + L10n.t("settings.skills", language),
                                     "/usage " + L10n.t("extras.cmd.usage", language),
                                     "/help " + L10n.t("extras.cmd.help", language)],
                                    id: \.self) { line in
                                Button(line) {
                                    onPickCommand(String(line.split(separator: " ").first ?? ""))
                                    dismiss()
                                }
                                .foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
                .padding(.horizontal, GlassTheme.pagePadding)
                .padding(.vertical, GlassTheme.cardSpacing)
            }
            .glassPage()
            .navigationTitle(L10n.t("extras.skillsAndCommands", language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("chat.done", language)) { dismiss() }
                }
            }
        }
    }
}

// MARK: - 记忆库

struct AIMemoryLibraryView: View {
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    @EnvironmentObject private var ai: AIStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlassTheme.cardSpacing) {
                    if ai.memories.isEmpty {
                        GlassCard {
                            VStack(spacing: 8) {
                                Image(systemName: "brain.head.profile")
                                    .font(.largeTitle).foregroundStyle(GlassTheme.readableSecondary)
                                Text(L10n.t("extras.memory.emptyTitle", language)).font(.headline)
                                Text(L10n.t("extras.memory.emptyBody", language))
                                    .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    Text(L10n.t("extras.memory.note", language))
                        .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !ai.memories.isEmpty {
                        ForEach(ai.memories, id: \.id) { (entry: AIMemoryEntry) in
                            GlassCard {
                                HStack(alignment: .top, spacing: 10) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(entry.content)
                                            .textSelection(.enabled)
                                        Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption).foregroundStyle(GlassTheme.readableSecondary)
                                    }
                                    Spacer()
                                    Button(role: .destructive) {
                                        ai.deleteMemory(entry)
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .accessibilityLabel(L10n.t("extras.memory.deleteA11y", language))
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, GlassTheme.pagePadding)
                .padding(.vertical, GlassTheme.cardSpacing)
            }
            .glassPage()
            .navigationTitle(L10n.t("settings.memory", language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("chat.done", language)) { dismiss() }
                }
            }
        }
    }
}

// MARK: - 内置浏览器（多标签）

struct AIBrowserTab: Identifiable, Equatable {
    var id: UUID = UUID()
    var url: URL
    var title: String { url.host ?? url.absoluteString }
}

/// 浏览器标签库：手动打开与 AI browser_open 打开的页面都进这里。
@MainActor
final class AIBrowserTabs: ObservableObject {
    static let shared = AIBrowserTabs()
    @Published private(set) var tabs: [AIBrowserTab] = []
    @Published var selectedID: UUID?

    var selectedTab: AIBrowserTab? { tabs.first { $0.id == selectedID } }

    /// 打开 URL：已有同址标签则选中它，否则新建标签并选中。
    func open(_ url: URL) {
        if let existing = tabs.first(where: { $0.url == url }) {
            selectedID = existing.id
            return
        }
        let tab = AIBrowserTab(url: url)
        tabs.append(tab)
        selectedID = tab.id
    }

    func close(_ tab: AIBrowserTab) {
        tabs.removeAll { $0.id == tab.id }
        if selectedID == tab.id {
            selectedID = tabs.last?.id
        }
    }

    func closeAll() {
        tabs = []
        selectedID = nil
    }
}

struct AIBrowserView: View {
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var browserTabs = AIBrowserTabs.shared
    /// 标签标题上限随字体缩放（标题尾部截断，地址类截断可接受）。
    private let tabTitleMaxWidth: CGFloat = 130
    @State private var urlText: String
    @State private var addressError: String?

    init(initialURL: String = "") {
        _urlText = State(initialValue: initialURL)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 地址栏 + 打开钮：长文案放不下改上下排，
                // 输入框不被按钮挤窄、按钮文字不截断
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        addressField
                        openButton
                    }
                    VStack(spacing: 8) {
                        addressField
                        openButton.frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, GlassTheme.pagePadding)
                .padding(.top, 10)
                if let addressError {
                    Label(addressError, systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(GlassTheme.statusRed)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, GlassTheme.pagePadding)
                        .padding(.top, 6)
                }
                Text(L10n.t("extras.browser.note", language))
                    .font(.caption).foregroundStyle(GlassTheme.readableSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, GlassTheme.pagePadding)
                    .padding(.vertical, 8)

                if !browserTabs.tabs.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(browserTabs.tabs) { tab in
                                HStack(spacing: 6) {
                                    Image(systemName: "globe").font(.caption)
                                    Text(tab.title).lineLimit(1).truncationMode(.tail).frame(maxWidth: tabTitleMaxWidth)
                                    Button {
                                        browserTabs.close(tab)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption)
                                    }
                                    .accessibilityLabel(L10n.tf("extras.browser.closeTabA11y", language, tab.title))
                                }
                                .font(.subheadline)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(Capsule().fill(
                                    browserTabs.selectedID == tab.id
                                        ? GlassTheme.accent.opacity(0.35)
                                        : Color.primary.opacity(0.08)))
                                .contentShape(Capsule())
                                .onTapGesture {
                                    browserTabs.selectedID = tab.id
                                    urlText = tab.url.absoluteString
                                }
                            }
                        }
                        .padding(.horizontal, GlassTheme.pagePadding)
                    }
                    .padding(.bottom, 8)
                }

                if let tab = browserTabs.selectedTab {
                    AIWebView(url: tab.url)
                        .id(tab.id)
                } else {
                    Spacer()
                    VStack(spacing: 12) {
                        Image(systemName: "safari.fill")
                            .font(.system(size: 54))
                            .foregroundStyle(.white)
                            .frame(width: 72, height: 72)
                            .background(RoundedRectangle(cornerRadius: 22, style: .continuous)
                                .fill(LinearGradient(
                                    colors: [Color(hex: "#0B63CE"), Color(hex: "#0B6E8C")],
                                    startPoint: .topLeading, endPoint: .bottomTrailing)))
                        Text(L10n.t("extras.browser.noTabs", language)).font(.title3.bold())
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(L10n.t("extras.browser.noTabsHint", language))
                            .font(.footnote).foregroundStyle(GlassTheme.readableSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding()
                    Spacer()
                }
            }
            .glassPage()
            .navigationTitle(L10n.t("chat.browser", language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("extras.browser.closeAll", language)) { browserTabs.closeAll() }
                        .disabled(browserTabs.tabs.isEmpty)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("chat.done", language)) { dismiss() }
                }
            }
            .onAppear {
                if let tab = browserTabs.selectedTab {
                    urlText = tab.url.absoluteString
                } else if !urlText.isEmpty {
                    openFromAddressBar()
                }
            }
        }
    }

    private var addressField: some View {
        TextField("https://example.com", text: $urlText)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .glassField()
            .onSubmit { openFromAddressBar() }
    }

    private var openButton: some View {
        Button(L10n.t("extras.browser.open", language)) { openFromAddressBar() }
            .lineLimit(2).minimumScaleFactor(0.85)
            .multilineTextAlignment(.center)
            .buttonStyle(.glass)
    }

    private func openFromAddressBar() {
        switch AIBrowserURL.validate(urlText) {
        case .success(let url):
            addressError = nil
            urlText = url.absoluteString
            browserTabs.open(url)
        case .failure(let error):
            addressError = error.message
        }
    }
}

struct AIWebView: UIViewRepresentable {
    var url: URL
    func makeUIView(context: Context) -> WKWebView { WKWebView() }
    func updateUIView(_ webView: WKWebView, context: Context) {
        if webView.url != url {
            webView.load(URLRequest(url: url))
        }
    }
}

/// AI browser_open 工具：用 WKWebView 真加载页面并运行 JavaScript，
/// 取渲染后的正文文本（innerText）交回助手；失败时回退抓 HTML 剥文本。
/// 地址栏 / browser_open 共用的 URL 校验：只许 http/https 且带主机名。
enum AIBrowserURL {
    struct Failure: Error, Equatable { var message: String }
    static func validate(_ raw: String) -> Result<URL, Failure> {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failure(Failure(message: L10n.c("extras.url.empty"))) }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased() else {
            return .failure(Failure(message: L10n.cf("extras.url.invalid", raw)))
        }
        guard ["http", "https"].contains(scheme) else {
            return .failure(Failure(message: L10n.cf("extras.url.scheme", scheme)))
        }
        guard let host = url.host, !host.isEmpty else {
            return .failure(Failure(message: L10n.cf("extras.url.noHost", raw)))
        }
        return .success(url)
    }

    /// 回传文本截断并标注（先由调用方脱敏，这里只截断标注）。
    static func truncated(_ text: String, limit: Int = 8000) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit))
            + "\n" + L10n.cf("extras.browser.truncated", text.count, limit)
    }
}

enum AIBrowserTool {
    static func fetchText(urlString: String) async -> String {
        let url: URL
        switch AIBrowserURL.validate(urlString) {
        case .success(let valid): url = valid
        case .failure(let error): return L10n.cf("extras.browser.invalidURL", error.message)
        }
        // AI 打开的页面进浏览器标签列表，用户可在浏览器页查看
        await MainActor.run { AIBrowserTabs.shared.open(url) }
        if let rendered = await AIBrowserRenderer.shared.renderText(url: url),
           !rendered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "[\(url.absoluteString)]\n" + AIBrowserURL.truncated(rendered)
        }
        do {
            var req = URLRequest(url: url)
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15",
                         forHTTPHeaderField: "User-Agent")
            req.timeoutInterval = 30
            let (data, response) = try await URLSession.shared.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let html = String(decoding: data.prefix(400_000), as: UTF8.self)
            let plain = stripHTML(html)
            return "[\(url.absoluteString) HTTP \(status)]\n" + AIBrowserURL.truncated(plain)
        } catch {
            return L10n.cf("extras.browser.fetchFailed", error.localizedDescription)
        }
    }

    static func stripHTML(_ html: String) -> String {
        var text = html
        for pattern in [#"(?is)<script.*?</script>"#, #"(?is)<style.*?</style>"#,
                        #"(?is)<noscript.*?</noscript>"#, #"(?s)<[^>]+>"#] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        text = text.replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.joined(separator: "\n")
    }
}

/// 后台 WKWebView 渲染器：加载页面、等 JS 跑完、取 document.body.innerText。
@MainActor
final class AIBrowserRenderer: NSObject, WKNavigationDelegate {
    static let shared = AIBrowserRenderer()
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<String?, Never>?
    private var timeoutTask: Task<Void, Never>?

    func renderText(url: URL) async -> String? {
        finish(nil)   // 上一个未完成的先收尾，避免 continuation 泄漏
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844),
                             configuration: config)
        view.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15"
        view.navigationDelegate = self
        webView = view
        return await withCheckedContinuation { cont in
            continuation = cont
            timeoutTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                self.finish(nil)
            }
            view.load(URLRequest(url: url, timeoutInterval: 25))
        }
    }

    private func finish(_ text: String?) {
        timeoutTask?.cancel()
        timeoutTask = nil
        webView?.stopLoading()
        webView = nil
        continuation?.resume(returning: text)
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // 给页面 JS 一点时间渲染动态内容，再取正文
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard self.webView === webView else { return }
            let result = try? await webView.evaluateJavaScript(
                "document.body ? document.body.innerText : ''")
            self.finish(result as? String)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(nil)
    }

    func webView(_ webView: WKWebView,
                 didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        finish(nil)
    }
}

// MARK: - 相机

struct AICameraPicker: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    var onImage: (UIImage) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: AICameraPicker
        init(_ parent: AICameraPicker) { self.parent = parent }
        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage {
                parent.onImage(image)
            }
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

// MARK: - 附件加载

enum AIAttachmentLoader {
    /// 图片压缩到最长边 1568 后 JPEG base64，随消息发给视觉模型。
    static func imageAttachment(_ image: UIImage, name: String = "photo.jpg") -> AIAttachment? {
        let maxSide: CGFloat = 1568
        let size = image.size
        let scale = min(1, maxSide / max(size.width, size.height))
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: target)
        let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
        guard let data = resized.jpegData(compressionQuality: 0.8) else { return nil }
        return AIAttachment(kind: .image, name: name, mimeType: "image/jpeg",
                            base64: data.base64EncodedString())
    }

    /// 文件：复制到 AI 工作目录（Documents/AIWorkspace），文本文件读内容注入。
    static func fileAttachment(url: URL) -> AIAttachment {
        let name = url.lastPathComponent
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        copyToWorkspace(url: url, name: name)
        let data = (try? Data(contentsOf: url)) ?? Data()
        let ext = url.pathExtension.lowercased()
        let imageExts = ["jpg", "jpeg", "png", "gif", "webp", "heic"]
        if imageExts.contains(ext), let image = UIImage(data: data),
           let att = imageAttachment(image, name: name) {
            return att
        }
        if let text = decodeText(data), !text.contains("\0") {
            var content = String(text.prefix(60_000))
            if text.count > 60_000 || data.count > 200_000 {
                content += "\n" + L10n.cf("extras.attachment.truncated", data.count, text.count)
            }
            return AIAttachment(kind: .file, name: name, mimeType: "text/plain",
                                textContent: content)
        }
        return AIAttachment(kind: .file, name: name,
                            note: L10n.cf("extras.attachment.binaryNote", data.count))
    }

    /// 文本解码依次试 UTF-8、UTF-16、GB18030（兼容 GBK 中文文件），都不行算二进制。
    static func decodeText(_ data: Data) -> String? {
        let slice = data.prefix(200_000)
        if let text = String(data: slice, encoding: .utf8) { return text }
        // UTF-16 只认 BOM，免得把 GBK 字节误解成 UTF-16 乱码
        if slice.starts(with: [0xFF, 0xFE]) || slice.starts(with: [0xFE, 0xFF]),
           let text = String(data: slice, encoding: .utf16) { return text }
        let gb18030 = String.Encoding(rawValue:
            CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        return String(data: slice, encoding: gb18030)
    }

    static func copyToWorkspace(url: URL, name: String) {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        else { return }
        let dir = docs.appendingPathComponent("AIWorkspace", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: dest)
        try? FileManager.default.copyItem(at: url, to: dest)
    }
}
