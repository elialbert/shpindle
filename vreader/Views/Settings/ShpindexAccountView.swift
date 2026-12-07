import SwiftUI

struct ShpindexAccountView: View {
    let coordinator: ShpindexSyncCoordinator

    @State private var server = ""
    @State private var username = ""
    @State private var password = ""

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
            Text("This phone has ink that may be synced with another account. Reset sync to keep your drawings and queue them as new uploads for this account, or cancel to keep the current sync data.")
        }
        .navigationTitle("Shpindex Account")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task {
            if let account = coordinator.account {
                server = account.serverURL.absoluteString
                username = account.username
            }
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
            Button("Sync Now") { coordinator.requestSync(manual: true) }
            if coordinator.isSyncing { ProgressView("Syncing ink…") }
            signOutButton
        }
    }

    private var signOutButton: some View {
        Button("Sign Out", role: .destructive) {
            Task { await coordinator.signOut() }
        }
    }
}
