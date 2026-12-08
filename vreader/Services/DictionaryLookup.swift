// Purpose: Look Up and Translate on a selection: system dictionary access via
// UIReferenceLibraryViewController, and cleanup of the selected text.
//
// Key decisions:
// - enum namespace (no instances needed — all static).
// - lookUpTerm keeps phrases whole: the system dictionary defines them too.
// - canLookUp wraps UIReferenceLibraryViewController.dictionaryHasDefinition.
// - The two UIKit-touching members (`canLookUp`, `viewController(for:)`) are
//   `@MainActor`: `UIReferenceLibraryViewController` is a `UIViewController`
//   subclass, and both constructing it and calling `dictionaryHasDefinition`
//   are main-thread-only UIKit APIs. Isolating them makes any off-main call a
//   compile error rather than a runtime crash — bug #221 was a flaky test-host
//   crash caused by `viewController(for:)` running on a background cooperative
//   thread under Swift Testing's parallel scheduler. The text helpers stay
//   non-isolated — they touch no UIKit.
//
// @coordinates-with ReaderNotifications.swift

#if canImport(UIKit)
import UIKit

/// Utilities for Look Up and Translate on a text selection.
enum DictionaryLookup {

    /// Check if the system dictionary can define a word.
    ///
    /// `@MainActor`: `UIReferenceLibraryViewController.dictionaryHasDefinition`
    /// is a UIKit main-thread-only API.
    ///
    /// - Parameter word: The word to look up.
    /// - Returns: `true` if a definition is available, `false` otherwise.
    @MainActor
    static func canLookUp(_ word: String) -> Bool {
        guard !word.isEmpty else { return false }
        return UIReferenceLibraryViewController.dictionaryHasDefinition(forTerm: word)
    }

    /// Create a system dictionary view controller for a word.
    ///
    /// `@MainActor`: constructs a `UIReferenceLibraryViewController`
    /// (`UIViewController` subclass) — UIKit view-controller initialisers must
    /// run on the main thread.
    ///
    /// - Parameter word: The word to define.
    /// - Returns: A `UIReferenceLibraryViewController` displaying the definition.
    @MainActor
    static func viewController(for word: String) -> UIReferenceLibraryViewController {
        UIReferenceLibraryViewController(term: word)
    }

    /// Longest term handed to the dictionary; book text is untrusted.
    static let maxTermLength = 100
    /// Longest text handed to the translation overlay.
    static let maxTranslationLength = 5_000

    /// The selection as a dictionary term: the whole phrase, on one line,
    /// without soft hyphens. `nil` if nothing is left.
    static func lookUpTerm(from selection: String) -> String? {
        let term = selection.prefix(maxTermLength * 2)
            .replacingOccurrences(of: "\u{00AD}", with: "")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return term.isEmpty ? nil : String(term.prefix(maxTermLength))
    }

    /// The selection as translation input: line breaks kept, soft hyphens
    /// dropped. `nil` if nothing is left.
    static func translationText(from selection: String) -> String? {
        let text = String(selection.prefix(maxTranslationLength))
            .replacingOccurrences(of: "\u{00AD}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
#endif
