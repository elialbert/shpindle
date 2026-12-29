import os
import SwiftUI

/// Determines which screen the Shpindex nav-bar sheet renders.
enum ShpindexLibrarySheetRoute: Equatable {
    case unavailable
    case signIn
    case library

    static func resolve(hasSync: Bool, isSignedIn: Bool) -> Self {
        guard hasSync else { return .unavailable }
        return isSignedIn ? .library : .signIn
    }
}

/// Presents the Shpindex library sheet (or the existing sign-in flow when signed
/// out) from the library nav bar. Owns `ShpindexLibraryModel` so queued downloads
/// keep running after the sheet closes (including while reading).
struct ShpindexLibrarySheetModifier: ViewModifier {
    private static let logger = TailLogger(subsystem: "com.elialbert.shpindle", category: "ShpindexLibrary")
    @Environment(\.shpindexSync) private var sync
    @Environment(\.bookImporter) private var importer
    @Environment(\.persistenceActor) private var store

    @Binding var isPresented: Bool
    /// Reloads the phone's library after a server book lands on it.
    let onImported: @MainActor () async -> Void
    /// Opens a book through the library's normal reader navigation.
    let onOpen: (LibraryBookItem) -> Void

    @State private var model: ShpindexLibraryModel?
    @State private var bookToOpen: LibraryBookItem?

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented, onDismiss: openSelectedBook) {
                sheetContent
                    // Task 0152: dims with the screen in the dark appearance.
                    .lowLightDimmed(.overlay)
            }
            .onChange(of: isPresented) { _, presented in
                if presented { ensureModelIfSignedIn() }
            }
            .onChange(of: sync?.librarySession) { _, _ in
                model?.stop()
                model = nil
                if isPresented { ensureModelIfSignedIn() }
            }
            .onChange(of: sync?.pendingRestoreBookIds ?? [], initial: true) { _, ids in
                if !ids.isEmpty { startRestore() }
            }
    }

    /// New-device restore (task 92): downloads the coordinator's chosen books in the
    /// background through the same queue as a select-mode download. Each opens at its
    /// synced position because linking adopts the stored server position.
    private func startRestore() {
        guard let sync else { return }
        ensureModelIfSignedIn()
        let ids = sync.takeRestoreBookIds().compactMap { raw in UUID(uuidString: raw).map { (raw, $0) } }
        guard !ids.isEmpty else { return }
        guard let model, model.client.session == sync.librarySession else {
            // The ids stay persisted in the coordinator and come back after the next sync.
            Self.logger.notice("Restore: library not ready, \(ids.count, privacy: .public) downloads deferred to next sync")
            return
        }
        let session = sync.librarySession
        Task {
            var books: [ShpindexLibraryBook] = []
            var failedIds: [String] = []
            for (raw, id) in ids {
                do {
                    if let book = try await model.client.book(id: id) { books.append(book) }
                } catch {
                    failedIds.append(raw)
                }
            }
            // Signed out or switched account while looking up: drop the result.
            guard session == sync.librarySession else {
                Self.logger.notice("Restore: account changed during lookup, result discarded")
                return
            }
            let failed = failedIds.count
            let queued = await model.restore(books)
            Self.logger.notice(
                "Restore: queued \(queued, privacy: .public) of \(ids.count, privacy: .public) downloads, \(failed, privacy: .public) lookups failed"
            )
            // Failed lookups (e.g. offline) stay pending for the next sync; only the
            // handled ids are cleared.
            sync.restoreDidQueue(retrying: failedIds, session: session)
            if !failedIds.isEmpty {
                Self.logger.notice("Restore: \(failed, privacy: .public) lookups failed, retrying after next sync")
            }
        }
    }

    @ViewBuilder
    private var sheetContent: some View {
        let route = ShpindexLibrarySheetRoute.resolve(
            hasSync: sync != nil,
            isSignedIn: sync?.libraryAccount != nil
        )
        switch route {
        case .library:
            if let sync, let activeModel = model,
               activeModel.client.session == sync.librarySession {
                ShpindexLibraryView(model: activeModel) { book in
                    bookToOpen = book
                    isPresented = false
                }
            } else {
                loadingSheet
                    .onAppear { ensureModelIfSignedIn() }
            }
        case .signIn:
            if let sync {
                signInSheet(coordinator: sync)
            }
        case .unavailable:
            unavailableSheet
        }
    }

    private func signInSheet(coordinator: ShpindexSyncCoordinator) -> some View {
        NavigationStack {
            ShpindexAccountView(coordinator: coordinator)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { isPresented = false }
                    }
                }
        }
    }

    private var loadingSheet: some View {
        NavigationStack {
            ProgressView()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { isPresented = false }
                    }
                }
        }
    }

    private var unavailableSheet: some View {
        NavigationStack {
            ContentUnavailableView(
                "Shpindex Unavailable",
                systemImage: LibraryNavBar.shpindexSystemImage,
                description: Text("Sign in from Settings to connect to your Shpindex library.")
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { isPresented = false }
                }
            }
        }
    }

    private func ensureModelIfSignedIn() {
        guard let sync, sync.libraryAccount != nil, let store, let importer else { return }
        if model?.client.session != sync.librarySession {
            model?.stop()
            model = ShpindexLibraryModel(
                client: ShpindexLibraryClient(sync: sync),
                store: store,
                importer: importer,
                onImported: onImported,
                onDownloaded: { [weak sync] id in sync?.deviceLibrary?.recordManualPin(bookID: id) }
            )
        }
    }

    private func openSelectedBook() {
        let book = bookToOpen
        bookToOpen = nil
        Task {
            await onImported()
            if let book { onOpen(book) }
        }
    }
}

extension View {
    func shpindexLibrarySheet(
        isPresented: Binding<Bool>,
        onImported: @escaping @MainActor () async -> Void,
        onOpen: @escaping (LibraryBookItem) -> Void
    ) -> some View {
        modifier(ShpindexLibrarySheetModifier(
            isPresented: isPresented,
            onImported: onImported,
            onOpen: onOpen
        ))
    }
}
