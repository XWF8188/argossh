import SwiftUI

/// 人格与规则文件：IDENTITY / SOUL / USER / AGENTS。
/// 文件内容只保存在 App 本地；启用后每次请求注入系统提示词。
struct AIContextFilesView: View {
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    @EnvironmentObject private var ai: AIStore
    @State private var status: String?
    @State private var filePicker = AIFilePickerPresenter()
    @State private var pendingImports: [(AIContextFileKind, String)] = []
    @State private var pendingIgnored = 0
    @State private var showImportConfirm = false

    private var totalTokens: Int {
        AIContextFileLogic.enabledEstimatedTokens(ai.contextFiles)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: GlassTheme.cardSpacing) {
                Text(L10n.t("aiset.context.note", language))
                    .font(.footnote)
                    .foregroundStyle(GlassTheme.readableSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                GlassCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            Image(systemName: "doc.text")
                                .foregroundStyle(GlassTheme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.tf("aiset.enabledCount", language,
                                             ai.enabledContextFiles.count,
                                             ai.contextFiles.count))
                                    .font(.headline)
                                Text(L10n.tf("aiset.context.total", language, totalTokens))
                                    .font(.caption)
                                    .foregroundStyle(GlassTheme.readableSecondary)
                            }
                            Spacer()
                            Button {
                                importFiles()
                            } label: {
                                Label(L10n.t("aiset.context.import", language),
                                      systemImage: "square.and.arrow.down")
                                    .lineLimit(2)
                                    .multilineTextAlignment(.trailing)
                            }
                            .buttonStyle(.glass)
                        }
                        if totalTokens > 12_000 {
                            Label(L10n.t("aiset.context.totalWarning", language),
                                  systemImage: "exclamationmark.triangle")
                                .font(.footnote)
                                .foregroundStyle(GlassTheme.statusOrange)
                        }
                        if let status {
                            Text(status)
                                .font(.footnote)
                                .foregroundStyle(GlassTheme.readableSecondary)
                        }
                    }
                }

                ForEach(AIContextFileLogic.normalized(ai.contextFiles)) { file in
                    contextFileCard(file)
                }
            }
            .padding(.horizontal, GlassTheme.pagePadding)
            .padding(.vertical, GlassTheme.cardSpacing)
        }
        .glassPage()
        .navigationTitle(L10n.t("aiset.context.title", language))
        .navigationBarTitleDisplayMode(.inline)
        .alert(L10n.t("aiset.context.overwriteTitle", language),
               isPresented: $showImportConfirm) {
            Button(L10n.t("aiset.context.import", language), role: .destructive) {
                finishImport(pendingImports, ignored: pendingIgnored)
                pendingImports = []
            }
            Button(L10n.t("common.cancel", language), role: .cancel) {
                pendingImports = []
            }
        } message: {
            Text(L10n.tf("aiset.context.overwriteBody", language,
                         pendingImports.map(\.0.fileName).joined(separator: ", ")))
        }
    }

    @ViewBuilder
    private func contextFileCard(_ file: AIContextFile) -> some View {
        let isPrimary = file.kind == .identity || file.kind == .soul
        return GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: file.kind.icon)
                        .font(isPrimary ? .title2 : .title3)
                        .foregroundStyle(GlassTheme.accent)
                        .frame(width: isPrimary ? 36 : 30,
                               height: isPrimary ? 36 : 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.kind.fileName)
                            .font(.headline)
                            .lineLimit(1)
                        if let summary = AIContextFileLogic.summary(file.content) {
                            Text(summary)
                                .font(isPrimary ? .subheadline : .footnote)
                                .foregroundStyle(.primary)
                                .lineLimit(isPrimary ? 2 : 1)
                                .truncationMode(.tail)
                        }
                        Text("\(L10n.t(file.kind.titleKey, language)) · \(L10n.t(file.kind.detailKey, language))")
                            .font(.footnote)
                            .foregroundStyle(GlassTheme.readableSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(file.isEmpty
                             ? L10n.t("aiset.context.empty", language)
                             : L10n.tf("aiset.context.meta", language,
                                       file.content.count,
                                       AIContextFileLogic.estimatedTokens(file.content)))
                            .font(.caption)
                            .foregroundStyle(GlassTheme.readableSecondary)
                    }
                    Spacer(minLength: 8)
                    Toggle("", isOn: Binding(
                        get: { file.isEnabled },
                        set: { ai.updateContextFile(kind: file.kind, isEnabled: $0) }
                    ))
                    .labelsHidden()
                    .tint(GlassTheme.accent)
                    .accessibilityLabel(file.kind.fileName)
                }

                HStack(spacing: 10) {
                    Spacer()
                    NavigationLink {
                        AIContextFileEditorView(kind: file.kind)
                    } label: {
                        Label(L10n.t("common.edit", language),
                              systemImage: "square.and.pencil")
                    }
                    .buttonStyle(.glass)

                    if file.isEmpty {
                        Button {
                            ai.updateContextFile(kind: file.kind,
                                                 content: file.kind.template,
                                                 isEnabled: true)
                        } label: {
                            Label(L10n.t("aiset.context.template", language),
                                  systemImage: "doc.badge.plus")
                        }
                        .buttonStyle(.glass)
                    }
                }
            }
            .frame(minHeight: isPrimary ? 132 : 112, alignment: .top)
        }
    }

    private func importFiles() {
        filePicker.present { urls in
            var imported: [(AIContextFileKind, String)] = []
            var seen: Set<AIContextFileKind> = []
            var ignored = 0
            for url in urls {
                guard let kind = AIContextFileLogic.kind(
                    forFilename: url.lastPathComponent),
                      seen.insert(kind).inserted else {
                    ignored += 1
                    continue
                }
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                let size = (try? url.resourceValues(
                    forKeys: [.fileSizeKey]).fileSize) ?? Int.max
                guard size <= AIContextFileLogic.maxImportBytes,
                      let data = try? Data(contentsOf: url),
                      let text = AIAttachmentLoader.decodeText(data),
                      text.count <= AIContextFileLogic.maxCharactersPerFile,
                      !text.contains("\0") else {
                    ignored += 1
                    continue
                }
                imported.append((kind, text))
            }
            let overwrites = imported.filter { kind, _ in
                ai.contextFiles.first { $0.kind == kind }?.isEmpty == false
            }
            if overwrites.isEmpty {
                finishImport(imported, ignored: ignored)
            } else {
                pendingImports = imported
                pendingIgnored = ignored
                showImportConfirm = true
            }
        }
    }

    private func finishImport(_ imported: [(AIContextFileKind, String)],
                              ignored: Int) {
        let count = ai.importContextFiles(imported)
        status = L10n.tf("aiset.context.importResult", language, count, ignored)
    }

}

private struct AIContextFileEditorView: View {
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    @EnvironmentObject private var ai: AIStore
    @Environment(\.dismiss) private var dismiss
    let kind: AIContextFileKind
    @State private var content = ""
    @State private var loaded = false
    @State private var showClearConfirm = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: GlassTheme.cardSpacing) {
                Text(L10n.t(kind.detailKey, language))
                    .font(.footnote)
                    .foregroundStyle(GlassTheme.readableSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                GlassCard {
                    TextEditor(text: $content)
                        .frame(minHeight: 420)
                        .scrollContentBackground(.hidden)
                        .glassField()
                }

                Text(L10n.tf("aiset.context.meta", language,
                             content.count,
                             AIContextFileLogic.estimatedTokens(content)))
                    .font(.caption)
                    .foregroundStyle(GlassTheme.readableSecondary)
                if content.count > AIContextFileLogic.maxCharactersPerFile {
                    Label(L10n.tf("aiset.context.limitWarning", language,
                                  AIContextFileLogic.maxCharactersPerFile),
                          systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(GlassTheme.statusRed)
                }

                HStack(spacing: 10) {
                    Button {
                        content = content.trimmingCharacters(
                            in: .whitespacesAndNewlines).isEmpty
                            ? kind.template
                            : content + "\n\n" + kind.template
                    } label: {
                        Label(L10n.t("aiset.context.template", language),
                              systemImage: "doc.badge.plus")
                    }
                    .buttonStyle(.glass)

                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        Label(L10n.t("chat.clear", language),
                              systemImage: "trash")
                    }
                    .buttonStyle(.glass)
                    Spacer()
                }
            }
            .padding(.horizontal, GlassTheme.pagePadding)
            .padding(.vertical, GlassTheme.cardSpacing)
        }
        .glassPage()
        .navigationTitle(kind.fileName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(L10n.t("common.save", language)) {
                    save()
                    dismiss()
                }
                .disabled(content.count > AIContextFileLogic.maxCharactersPerFile)
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            content = ai.contextFiles.first { $0.kind == kind }?.content ?? ""
        }
        .onDisappear {
            if loaded { save() }
        }
        .alert(L10n.t("aiset.context.clearTitle", language),
               isPresented: $showClearConfirm) {
            Button(L10n.t("chat.clear", language), role: .destructive) {
                content = ""
                ai.resetContextFile(kind: kind)
            }
            Button(L10n.t("aiset.gotIt", language), role: .cancel) {}
        } message: {
            Text(L10n.t("aiset.context.clearBody", language))
        }
    }

    private func save() {
        guard content.count <= AIContextFileLogic.maxCharactersPerFile else { return }
        ai.updateContextFile(kind: kind, content: content)
    }
}
