import SwiftUI

struct ServerListView: View {
    @EnvironmentObject private var store: ServerStore
    @AppStorage("appearance") private var appearance: AppearanceMode = .system
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans
    @State private var editingServer: ServerProfile?
    @State private var isAdding = false
    @State private var refreshToken = 0
    @State private var pendingDelete: ServerProfile?
    @State private var isReordering = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: GlassTheme.cardSpacing) {
                    if store.servers.isEmpty {
                        emptyState
                            .padding(.top, 60)
                    } else {
                        LazyVStack(spacing: GlassTheme.cardSpacing) {
                            ForEach(store.servers) { server in
                                serverRow(server)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, GlassTheme.pagePadding)
            .padding(.vertical, GlassTheme.cardSpacing)
            .glassPage()
            .navigationTitle("ArgoSSH")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Picker(L10n.t("settings.displayMode", language), selection: $appearance) {
                            ForEach(AppearanceMode.allCases, id: \.self) { mode in
                                Label(L10n.t("appearance.\(mode.rawValue)", language),
                                      systemImage: mode.icon).tag(mode)
                            }
                        }
                    } label: {
                        Image(systemName: appearance.icon)
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        withAnimation { isReordering.toggle() }
                    } label: {
                        Image(systemName: isReordering ? "checkmark" : "arrow.up.arrow.down")
                    }
                    .accessibilityLabel(L10n.t(isReordering ? "servers.sortDone" : "servers.sort", language))
                    .disabled(store.servers.count < 2)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isAdding = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $isAdding) {
                ServerEditView(server: ServerProfile(), isNew: true)
            }
            .sheet(item: $editingServer) { server in
                ServerEditView(server: server, isNew: false)
            }
            .confirmationDialog(
                L10n.t("servers.deleteTitle", language),
                isPresented: Binding(
                    get: { pendingDelete != nil },
                    set: { if !$0 { pendingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button(L10n.t("common.delete", language), role: .destructive) {
                    if let server = pendingDelete {
                        store.delete(server)
                        PresetStore.delete(serverID: server.id)
                    }
                    pendingDelete = nil
                }
                Button(L10n.t("common.cancel", language), role: .cancel) { pendingDelete = nil }
            } message: {
                Text(L10n.t("servers.deleteMsg", language))
            }
        }
    }

    private var emptyState: some View {
        GlassCard {
            VStack(spacing: 12) {
                Image(systemName: "server.rack")
                    .font(.largeTitle)
                    .foregroundStyle(GlassTheme.accent)
                Text(L10n.t("servers.empty", language))
                    .font(.headline)
                Text(L10n.t("servers.emptyHint", language))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(GlassTheme.readableSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
    }

    private func serverRow(_ server: ServerProfile) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                NavigationLink {
                    DeployView(server: server).id(server.id)  // 每台独立页面状态，防止串台
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "server.rack")
                            .font(.title3)
                            .foregroundStyle(GlassTheme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(server.displayName)
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text(verbatim: "\(server.username)@\(server.host):\(server.port)")
                                .font(.subheadline)
                                .foregroundStyle(GlassTheme.readableSecondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                                .allowsTightening(true)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.bold())
                            .foregroundStyle(GlassTheme.readableSecondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isReordering {
                    let index = store.servers.firstIndex(where: { $0.id == server.id }) ?? 0
                    Button {
                        withAnimation { store.move(server, by: -1) }
                    } label: {
                        Image(systemName: "chevron.up")
                    }
                    .buttonStyle(.glass)
                    .disabled(index == 0)
                    .accessibilityLabel(L10n.t("servers.moveUp", language))
                    Button {
                        withAnimation { store.move(server, by: 1) }
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .buttonStyle(.glass)
                    .disabled(index == store.servers.count - 1)
                    .accessibilityLabel(L10n.t("servers.moveDown", language))
                }

                Button {
                    editingServer = server
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.glass)
                .accessibilityLabel(L10n.t("servers.edit", language))

                Button(role: .destructive) {
                    pendingDelete = server
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(GlassTheme.statusRed)
                }
                .buttonStyle(.glass)
                .accessibilityLabel(L10n.t("servers.delete", language))
            }

            GlassDivider()

            ServerStatusSection(server: server, refreshToken: refreshToken)
        }
        .padding(GlassTheme.cardPadding)
        .themedGlassCard(cornerRadius: GlassTheme.cardRadius)
        .contextMenu {
            Button {
                editingServer = server
            } label: {
                Label(L10n.t("common.edit", language), systemImage: "pencil")
            }
            Button(role: .destructive) {
                pendingDelete = server
            } label: {
                Label(L10n.t("common.delete", language), systemImage: "trash")
            }
        }
    }
}

struct ServerEditView: View {
    @EnvironmentObject private var store: ServerStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage("appLanguage") private var language: AppLanguage = .zhHans

    @State private var draft: ServerProfile
    @State private var portText: String
    @State private var password: String
    @State private var showPassword = false
    @State private var errorMessage: String?
    @State private var showDeleteConfirm = false

    private let isNew: Bool

    init(server: ServerProfile, isNew: Bool) {
        self.isNew = isNew
        _draft = State(initialValue: server)
        _portText = State(initialValue: String(server.port))
        _password = State(initialValue: isNew ? "" : (KeychainStore.password(for: server.id) ?? ""))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlassTheme.cardSpacing) {
                    GlassCard(title: L10n.t("tab.servers", language)) {
                        VStack(spacing: 10) {
                            TextField(L10n.t("server.namePlaceholder", language), text: $draft.name)
                                .glassField()
                            TextField(L10n.t("server.hostPlaceholder", language), text: $draft.host)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .glassField()
                            HStack {
                                Text(L10n.t("server.sshPort", language))
                                Spacer()
                                TextField("22", text: $portText)
                                    .keyboardType(.numberPad)
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 110)
                                    .glassField()
                            }
                        }
                    }

                    GlassCard(
                        title: L10n.t("server.login", language),
                        footer: L10n.t("server.loginFooter", language)
                    ) {
                        VStack(spacing: 10) {
                            TextField(L10n.t("server.username", language), text: $draft.username)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .glassField()
                            HStack(spacing: 8) {
                                Group {
                                    if showPassword {
                                        TextField(L10n.t("server.sshPassword", language), text: $password)
                                    } else {
                                        SecureField(L10n.t("server.sshPassword", language), text: $password)
                                    }
                                }
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                Button {
                                    showPassword.toggle()
                                } label: {
                                    Image(systemName: showPassword ? "eye.slash" : "eye")
                                        .foregroundStyle(GlassTheme.readableSecondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L10n.t(showPassword ? "server.hidePassword" : "server.showPassword", language))
                            }
                            .glassField()
                        }
                    }

                    if !isNew {
                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Label(L10n.t("servers.deleteThis", language), systemImage: "trash")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.glass)
                        .foregroundStyle(GlassTheme.statusRed)
                    }

                    if let errorMessage {
                        GlassCard {
                            Label(errorMessage, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(GlassTheme.statusRed)
                        }
                    }
                }
                .padding(.horizontal, GlassTheme.pagePadding)
                .padding(.vertical, GlassTheme.cardSpacing)
            }
            .glassPage()
            .navigationTitle(L10n.t(isNew ? "servers.add" : "servers.edit", language))
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog(L10n.t("servers.deleteTitle", language), isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button(L10n.t("common.delete", language), role: .destructive) {
                    store.delete(draft)
                    PresetStore.delete(serverID: draft.id)
                    dismiss()
                }
                Button(L10n.t("common.cancel", language), role: .cancel) {}
            } message: {
                Text(L10n.t("servers.deleteMsg", language))
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("common.cancel", language)) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("common.save", language)) { save() }
                }
            }
        }
    }

    private func save() {
        var server = draft
        server.host = server.host.trimmingCharacters(in: .whitespaces)
        server.username = server.username.trimmingCharacters(in: .whitespaces)
        guard let port = Int(portText.trimmingCharacters(in: .whitespaces)) else {
            errorMessage = L10n.t("server.portError", language)
            return
        }
        server.port = port
        if let problem = server.validationError {
            errorMessage = problem
            return
        }
        if password.isEmpty {
            errorMessage = L10n.t("server.passwordError", language)
            return
        }
        if isNew {
            store.add(server)
        } else {
            store.update(server)
        }
        KeychainStore.savePassword(password, for: server.id)
        dismiss()
    }
}
