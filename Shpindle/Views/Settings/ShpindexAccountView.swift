import SwiftUI

struct ShpindexAccountView: View {
    let coordinator: ShpindexSyncCoordinator

    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @AppStorage(TeamPresenceController.enabledKey) private var showTeammatePresence = true

    var body: some View {
        Form {
            if let account = coordinator.account, !coordinator.requiresSignIn {
                accountSection(account)
            } else {
                signInSection
            }
            if coordinator.requiresSignIn {
                Text(ShpindexSyncCoordinator.reLoginMessage)
                if coordinator.account != nil { signOutButton }
            }
            if let error = coordinator.lastError,
               !coordinator.requiresSignIn || error != ShpindexSyncCoordinator.reLoginMessage {
                Text(error).foregroundStyle(.red)
            }
        }
        .disabled(coordinator.isUpdatingAccount)
        .alert("Reset ink sync?", isPresented: Binding(
            get: { coordinator.needsInkResetConfirmation },
            set: { _ in }
        )) {
            Button("Reset Sync", role: .destructive) {
                Task {
                    await coordinator.confirmInkReset()
                    coordinator.requestSync()
                }
            }
            Button("Cancel", role: .cancel) {
                Task { await coordinator.cancelInkReset() }
            }
        } message: {
            Text(coordinator.inkResetMessage)
        }
        .navigationTitle("Shpindex Account")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task {
            if let account = coordinator.account {
                server = account.serverURL.absoluteString
                username = account.username
            }
            await coordinator.refreshPendingChanges()
        }
    }

    private var signInSection: some View {
        Section {
            TextField("Server URL (https://)", text: $server)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("Username", text: $username)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Password", text: $password)
                .textContentType(.password)
            if let name = coordinator.serverName {
                LabeledContent("Server name", value: name)
            }
            Button("Sign In") {
                Task {
                    await coordinator.signIn(server: server, username: username, password: password)
                    password = ""
                    coordinator.requestSync()
                }
            }
            .disabled(server.isEmpty || username.isEmpty || password.isEmpty)
        }
    }

    private func accountSection(_ account: ShpindexAccount) -> some View {
        Section {
            LabeledContent("Server", value: account.serverName)
            LabeledContent("Server URL", value: account.serverURL.absoluteString)
            LabeledContent("Username", value: account.username)
            LabeledContent("Last sync") {
                if let lastSync = coordinator.lastSync {
                    Text(lastSync, format: .dateTime)
                } else {
                    Text("Never")
                }
            }
            if let pending = coordinator.pendingStatusText {
                Text(pending)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("shpindexSyncPendingStatus")
            }
            Toggle("Show teammate presence", isOn: $showTeammatePresence)
            Button("Sync Now") { coordinator.requestSync(manual: true) }
            if coordinator.isSyncing { ProgressView("Syncing ink…") }
            if let uploads = coordinator.uploads { uploadStatus(uploads) }
            signOutButton
        }
    }

    /// Quiet book-upload status (task 0029): a count, never an alert.
    @ViewBuilder
    private func uploadStatus(_ uploads: ShpindexBookUploader) -> some View {
        if uploads.pendingCount > 0 || uploads.failedCount > 0 {
            LabeledContent("Book uploads") {
                Text(Self.uploadSummary(pending: uploads.pendingCount, failed: uploads.failedCount))
            }
            .accessibilityIdentifier("shpindexUploadStatus")
        }
    }

    static func uploadSummary(pending: Int, failed: Int) -> String {
        var parts: [String] = []
        if pending > 0 { parts.append("\(pending) waiting") }
        if failed > 0 { parts.append("\(failed) couldn't upload") }
        return parts.joined(separator: ", ")
    }

    private var signOutButton: some View {
        Button("Sign Out", role: .destructive) {
            Task { await coordinator.signOut() }
        }
    }
}

extension ShpindexSyncCoordinator {
    /// The Settings › Account row: the account when signed in, a sign-in prompt
    /// when signed out or when the server has asked for a fresh login.
    var settingsRowTitle: String {
        account != nil && !requiresSignIn ? "Shpindex Account" : "Sign in to Shpindex"
    }
}
