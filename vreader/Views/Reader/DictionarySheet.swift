// Purpose: The system UI behind the selection menu's Look Up and Translate
// (task 0059): the dictionary in a sheet (UIReferenceLibraryViewController,
// offline with installed dictionaries) and Apple's translation overlay
// (iOS 17.4+, on-device once the language packs are downloaded).
//
// Key decisions:
// - Uses UIViewControllerRepresentable to wrap UIReferenceLibraryViewController.
// - `sheet(item:)`, so the first presentation cannot show an empty term.
// - Lives in one modifier on ReaderContainerView, so EPUB and PDF share it.
//
// @coordinates-with DictionaryLookup.swift, ReaderContainerView.swift,
//   SelectionPopoverActionRouter.swift

#if canImport(UIKit)
import SwiftUI
import Translation
import UIKit

/// Sheet that displays the system dictionary definition for a term.
struct DictionarySheet: UIViewControllerRepresentable {
    let word: String

    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController {
        DictionaryLookup.viewController(for: word)
    }

    func updateUIViewController(
        _ uiViewController: UIReferenceLibraryViewController,
        context: Context
    ) {
        // No updates needed — word is immutable for the sheet's lifetime.
    }
}

/// Presents the system UI for `.readerDefineRequested` and
/// `.readerTranslateRequested`.
struct ReaderLookupTranslateObserver: ViewModifier {
    private struct Term: Identifiable {
        let id: String
    }

    @State private var term: Term?
    @State private var translationText = ""
    @State private var isTranslating = false

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .readerDefineRequested)) { note in
                guard let info = note.object as? TextSelectionInfo,
                      let word = DictionaryLookup.lookUpTerm(from: info.selectedText) else { return }
                term = Term(id: word)
            }
            .onReceive(NotificationCenter.default.publisher(for: .readerTranslateRequested)) { note in
                guard let info = note.object as? TextSelectionInfo,
                      let text = DictionaryLookup.translationText(from: info.selectedText) else { return }
                translationText = text
                isTranslating = true
            }
            .sheet(item: $term) { term in
                DictionarySheet(word: term.id).ignoresSafeArea()
            }
            .modifier(TranslationOverlay(isPresented: $isTranslating, text: translationText))
    }
}

private struct TranslationOverlay: ViewModifier {
    @Binding var isPresented: Bool
    let text: String

    func body(content: Content) -> some View {
        if #available(iOS 17.4, *) {
            content.translationPresentation(isPresented: $isPresented, text: text)
        } else {
            content
        }
    }
}
#endif
