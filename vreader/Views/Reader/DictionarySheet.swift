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
    /// How many times a request waits for a transition before giving up.
    static let maxAttempts = 20

    /// What to do with a request, given the top of the presentation chain.
    enum Step: Equatable {
        /// Present on the top-most controller.
        case present
        /// The dictionary for this term is already up.
        case alreadyShown
        /// The top-most controller is appearing or going away: wait for it.
        case wait
    }

    /// Pure decision: a controller mid-transition still holds the
    /// presentation slot, so presenting on it (or on its parent) is dropped.
    static func step(topIsTransitioning: Bool, topShowsTerm: Bool) -> Step {
        if topIsTransitioning { return .wait }
        if topShowsTerm { return .alreadyShown }
        return .present
    }

    /// Presents the dictionary for `term`, waiting out any presentation or
    /// dismissal in flight and retrying if UIKit refuses it.
    static func present(term: String, attempt: Int = 0) {
        guard let top = topViewController(from: activeRootViewController()) else {
            AppLogger.reader.error("Look Up: no view controller to present from")
            return
        }
        let transitioning = top.isBeingDismissed || top.isBeingPresented
            || top.transitionCoordinator != nil
        let showsTerm = (top as? LookUpViewController)?.term == term
        switch step(topIsTransitioning: transitioning, topShowsTerm: showsTerm) {
        case .alreadyShown:
            return
        case .wait:
            retry(term: term, attempt: attempt, after: top.transitionCoordinator)
        case .present:
            let dictionary = LookUpViewController(term: term)
            top.present(dictionary, animated: true)
            // UIKit drops a presentation it cannot make (it only logs a
            // warning); `presentingViewController` is set at once when it took.
            guard dictionary.presentingViewController != nil else {
                AppLogger.reader.notice("Look Up: presentation refused, retrying")
                retry(term: term, attempt: attempt, after: nil)
                return
            }
            AppLogger.reader.notice(
                "Look Up shown from \(String(describing: type(of: top)), privacy: .public)")
        }
    }

    private static func retry(
        term: String, attempt: Int, after coordinator: (any UIViewControllerTransitionCoordinator)?
    ) {
        guard attempt + 1 < maxAttempts else {
            AppLogger.reader.error("Look Up: gave up waiting for a transition to finish")
            return
        }
        if let coordinator {
            coordinator.animate(alongsideTransition: nil) { _ in
                Task { @MainActor in present(term: term, attempt: attempt + 1) }
            }
        } else {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(50))
                present(term: term, attempt: attempt + 1)
            }
        }
    }

    /// The view controller at the top of `root`'s presentation chain. One on
    /// its way out still holds the slot, so it is returned, not skipped.
    static func topViewController(from root: UIViewController?) -> UIViewController? {
        var top = root
        while let next = top?.presentedViewController {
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

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .readerDefineRequested)) { note in
                guard let info = note.object as? TextSelectionInfo,
                      let word = DictionaryLookup.lookUpTerm(from: info.selectedText) else { return }
                LookUpPresenter.present(term: word)
            }
            .onReceive(NotificationCenter.default.publisher(for: .readerTranslateRequested)) { note in
                guard let info = note.object as? TextSelectionInfo,
                      let text = DictionaryLookup.translationText(from: info.selectedText) else { return }
                translationText = text
                isTranslating = true
            }
            .modifier(TranslationOverlay(isPresented: $isTranslating, text: translationText))
    }
}

/// Attaches `ReaderLookupTranslateObserver` to the reader. In DEBUG, with
/// `rebuildArgument`, it hangs the observer on its own view instead and
/// rebuilds that view (new identity, fresh state) one second after each Look
/// Up request: what a re-render around the old SwiftUI-owned sheet did.
/// `lookupObserverRebuilds` reports how many rebuilds happened.
struct ReaderLookupTranslateAttachment: ViewModifier {
    #if DEBUG
    static let rebuildArgument = "--uitest-rebuild-lookup-host"
    @State private var rebuilds = 0
    private let rebuildsObserver = ProcessInfo.processInfo.arguments.contains(rebuildArgument)
    #endif

    func body(content: Content) -> some View {
        #if DEBUG
        if rebuildsObserver {
            content
                .background {
                    Color.clear
                        .modifier(ReaderLookupTranslateObserver())
                        .id(rebuilds)
                        .accessibilityElement()
                        .accessibilityIdentifier("lookupObserverRebuilds")
                        .accessibilityValue("\(rebuilds)")
                }
                .onReceive(NotificationCenter.default.publisher(for: .readerDefineRequested)) { _ in
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1))
                        rebuilds += 1
                    }
                }
        } else {
            content.modifier(ReaderLookupTranslateObserver())
        }
        #else
        content.modifier(ReaderLookupTranslateObserver())
        #endif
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
