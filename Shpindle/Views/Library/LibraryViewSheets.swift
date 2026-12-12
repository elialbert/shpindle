import SwiftUI

/// The sheet / alert / importer chain for the re-skinned `LibraryView`.
struct LibraryViewSheets: ViewModifier {

    let viewModel: LibraryViewModel

    @Binding var bookToDelete: LibraryBookItem?
    @Binding var bookForInfo: LibraryBookItem?
    @Binding var bookToShare: LibraryBookItem?
    @Binding var isShowingImporter: Bool
    @Binding var isShowingSettings: Bool
    /// Coordinates the custom-cover PhotosPicker flow (feature #61 WI-2).
    let coverPickCoordinator: CoverPickCoordinator

    func body(content: Content) -> some View {
        content
            .modifier(LibraryAlerts(
                viewModel: viewModel,
                bookToDelete: $bookToDelete
            ))
            .sheet(item: $bookForInfo) { book in
                BookInfoSheet(book: book)
                    .lowLightDimmed(.overlay)
            }
            .sheet(item: $bookToShare) { book in
                ShareSheet(book: book)
            }
            .sheet(isPresented: $isShowingSettings) {
                SettingsView()
                    // Task 0152: dims with the screen in the dark appearance.
                    .lowLightDimmed(.overlay)
            }
            .fileImporter(
                isPresented: $isShowingImporter,
                allowedContentTypes: LibraryView.importableTypes,
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    Task { await viewModel.importFiles(urls) }
                case .failure(let error):
                    viewModel.setError(ErrorMessageAuditor.sanitize(error))
                }
            }
            .coverPicker(coverPickCoordinator)
    }

}

/// The delete-confirmation + error alerts — split into its own
/// modifier so the sheet chain above stays under the type-check ceiling.
private struct LibraryAlerts: ViewModifier {
    let viewModel: LibraryViewModel
    @Binding var bookToDelete: LibraryBookItem?

    func body(content: Content) -> some View {
        content
            .alert("Error", isPresented: hasError) {
                Button("OK") { viewModel.clearError() }
            } message: {
                Text(viewModel.errorMessage ?? "")
            }
            .alert("Shpindex", isPresented: hasNotice) {
                Button("OK") { viewModel.clearNotice() }
            } message: {
                Text(viewModel.noticeMessage ?? "")
            }
            .alert(
                "Delete Book",
                isPresented: .init(
                    get: { bookToDelete != nil },
                    set: { if !$0 { bookToDelete = nil } }
                )
            ) {
                Button("Cancel", role: .cancel) { bookToDelete = nil }
                Button("Delete", role: .destructive) {
                    if let book = bookToDelete {
                        let key = book.fingerprintKey
                        bookToDelete = nil
                        Task { await viewModel.deleteBook(fingerprintKey: key) }
                    }
                }
            } message: {
                if let book = bookToDelete {
                    Text("Are you sure you want to delete \"\(book.title)\"? This cannot be undone.")
                }
            }
    }

    private var hasNotice: Binding<Bool> {
        Binding(get: { viewModel.noticeMessage != nil }, set: { if !$0 { viewModel.clearNotice() } })
    }

    private var hasError: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.clearError() } }
        )
    }
}
