// Purpose: The system UI behind the selection menu's Look Up and Translate
// (task 0059): the dictionary in a sheet (UIReferenceLibraryViewController,
// offline with installed dictionaries) and Apple's translation overlay
// (iOS 17.4+, on-device once the language packs are downloaded).
//
// Key decisions:
// - Task 0088: the dictionary is presented by UIKit from the top-most view
//   controller, as Apple documents for UIReferenceLibraryViewController, not
//   from SwiftUI `@State` + `.sheet` + a representable. On the phone the first
//   Look Up after opening a book closed itself after about a second; a sheet
//   owned by SwiftUI view state goes away whenever that view is rebuilt, and
//   the dictionary embedded as a child of SwiftUI's sheet controller does not
//   own its presentation. Presented this way, only its Done button (or a
//   swipe) closes it.
// - The dictionary logs when it appears and disappears (with the caller stack
//   in DEBUG), so the copied log shows what closed it if it ever happens again.
// - Lives in one modifier on ReaderContainerView, so EPUB and PDF share it.
//
// @coordinates-with DictionaryLookup.swift, ReaderContainerView.swift,
//   SelectionPopoverActionRouter.swift

#if canImport(UIKit)
import SwiftUI
import Translation
import UIKit

/// Presents the system dictionary over whatever is on screen.
@MainActor
enum LookUpPresenter {
    /// Presents the dictionary for `term`. Returns false when there is no
    /// window to present from.
    @discardableResult
    static func present(term: String) -> Bool {
        guard let presenter = topViewController(from: activeRootViewController()) else {
            AppLogger.reader.error("Look Up: no view controller to present from")
            return false
        }
        if let shown = presenter as? LookUpViewController, shown.term == term { return true }
        let dictionary = LookUpViewController(term: term)
        presenter.present(dictionary, animated: true)
        AppLogger.reader.notice(
            "Look Up shown from \(String(describing: type(of: presenter)), privacy: .public)")
        return true
    }

    /// The view controller at the top of `root`'s presentation chain, skipping
    /// one that is on its way out.
    static func topViewController(from root: UIViewController?) -> UIViewController? {
        var top = root
        while let next = top?.presentedViewController, !next.isBeingDismissed {
            top = next
        }
        return top
    }

    private static func activeRootViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let window = scene?.keyWindow ?? scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
        return window?.rootViewController
    }
}

/// The system dictionary, logging when it appears and goes away.
final class LookUpViewController: UIReferenceLibraryViewController {
    let term: String
    private var shownAt: Date?

    override init(term: String) {
        self.term = term
        super.init(term: term)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        shownAt = Date()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let seconds = shownAt.map { Date().timeIntervalSince($0) } ?? 0
        AppLogger.reader.notice(
            "Look Up closing after \(seconds, format: .fixed(precision: 1), privacy: .public)s, dismissed: \(self.isBeingDismissed, privacy: .public)")
        #if DEBUG
        let stack = Thread.callStackSymbols.prefix(30).joined(separator: "\n")
        AppLogger.reader.notice("Look Up closing stack:\n\(stack, privacy: .public)")
        #endif
    }
}

/// Presents the system UI for `.readerDefineRequested` and
/// `.readerTranslateRequested`.
struct ReaderLookupTranslateObserver: ViewModifier {
    @State private var translationText = ""
    @State private var isTranslating = false
    #if DEBUG
    /// Task 0088: UI tests rebuild the Look Up host while the dictionary is up.
    @State private var hostGeneration = 0
    #endif

    func body(content: Content) -> some View {
        content
            .background { lookUpHost }
            .onReceive(NotificationCenter.default.publisher(for: .readerTranslateRequested)) { note in
                guard let info = note.object as? TextSelectionInfo,
                      let text = DictionaryLookup.translationText(from: info.selectedText) else { return }
                translationText = text
                isTranslating = true
            }
            .modifier(TranslationOverlay(isPresented: $isTranslating, text: translationText))
    }

    @ViewBuilder private var lookUpHost: some View {
        #if DEBUG
        LookUpRequestHost()
            .id(hostGeneration)
            .onReceive(NotificationCenter.default.publisher(for: .readerDefineRequested)) { _ in
                guard ProcessInfo.processInfo.arguments.contains(Self.rebuildHostArgument) else { return }
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1))
                    hostGeneration += 1
                }
            }
        #else
        LookUpRequestHost()
        #endif
    }

    #if DEBUG
    /// Launch argument: rebuild the Look Up host 1 s after a Look Up request,
    /// as a re-render of the reader around it would.
    static let rebuildHostArgument = "--uitest-rebuild-lookup-host"
    #endif
}

/// Turns `.readerDefineRequested` into the dictionary. Holds no state: what
/// is on screen belongs to UIKit, so rebuilding this view cannot close it.
private struct LookUpRequestHost: View {
    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onReceive(NotificationCenter.default.publisher(for: .readerDefineRequested)) { note in
                guard let info = note.object as? TextSelectionInfo,
                      let word = DictionaryLookup.lookUpTerm(from: info.selectedText) else { return }
                LookUpPresenter.present(term: word)
            }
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
