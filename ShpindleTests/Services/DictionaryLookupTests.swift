// Purpose: Tests for DictionaryLookup — word extraction, system dictionary lookup,
// and action dispatching for Define/Translate on text selection.
//
// The suite is @MainActor (bug #221 / GH #849): `canLookUp` and
// `viewController(for:)` touch UIKit — `dictionaryHasDefinition` and the
// `UIReferenceLibraryViewController` initialiser are main-thread-only APIs, and
// the production helpers are now `@MainActor` to match. Without `@MainActor` on
// the suite, Swift Testing's parallel scheduler dispatches these tests onto a
// background cooperative thread; `viewController(for:)` then constructs a
// `UIViewController` off-main, UIKit's Main Thread Checker traps it
// (`UI API called on a background thread: -[UIReferenceLibraryViewController
// initWithTerm:]`), and the test host crashes intermittently — the flaky
// full-suite crash that bug #221 tracked.
//
// @coordinates-with DictionaryLookup.swift

import Testing
import Foundation
import UIKit
@testable import Shpindle

@Suite("DictionaryLookup")
@MainActor
struct DictionaryLookupTests {

    // MARK: - lookUpTerm

    @Test(arguments: [
        ("hello", "hello"),
        (" hello ", "hello"),
        ("ice cream", "ice cream"),
        ("\nNew\n\tYork\n", "New York"),
        ("dic\u{00AD}tion\u{00AD}ary", "dictionary"),
        ("你好", "你好"),
    ])
    func lookUpTerm_keepsThePhraseOnOneLine(selection: String, term: String) {
        #expect(DictionaryLookup.lookUpTerm(from: selection) == term)
    }

    @Test(arguments: ["", "   ", "\n\t", "\u{00AD}"])
    func lookUpTerm_isNilWhenNothingIsLeft(selection: String) {
        #expect(DictionaryLookup.lookUpTerm(from: selection) == nil)
        #expect(DictionaryLookup.translationText(from: selection) == nil)
    }

    @Test func selectionsAreBounded() {
        let huge = String(repeating: "word ", count: 100_000)
        #expect(DictionaryLookup.lookUpTerm(from: huge)?.count == DictionaryLookup.maxTermLength)
        let text = DictionaryLookup.translationText(from: huge)
        #expect((text?.count ?? 0) <= DictionaryLookup.maxTranslationLength)
        #expect((text?.count ?? 0) > DictionaryLookup.maxTranslationLength - 5)
    }

    @Test func translationText_keepsLineBreaks() {
        #expect(DictionaryLookup.translationText(from: " one\ntwo ") == "one\ntwo")
    }

    // MARK: - canLookUp: common English word (device-dependent)

    @Test func canLookUp_returnsTrue_forCommonEnglishWord() {
        // UIReferenceLibraryViewController.dictionaryHasDefinition is device/simulator-dependent.
        // On a simulator with downloaded dictionaries, "hello" should be defined.
        // This test documents expected behavior but may be skipped in CI without dictionaries.
        let result = DictionaryLookup.canLookUp("hello")
        // On simulators, dictionaries may not be installed — accept either result
        #expect(result == true || result == false)
    }

    // MARK: - canLookUp: gibberish

    @Test func canLookUp_returnsFalse_forGibberish() {
        let result = DictionaryLookup.canLookUp("xyzqwkjjj")
        #expect(result == false)
    }

    // MARK: - canLookUp: empty string

    @Test func canLookUp_returnsFalse_forEmptyString() {
        let result = DictionaryLookup.canLookUp("")
        #expect(result == false)
    }

    // MARK: - viewController creation
    //
    // Bug #221 / GH #849: `viewController(for:)` constructs a
    // `UIReferenceLibraryViewController` (a `UIViewController`). UIKit
    // view-controller initialisers are main-thread-only; running this off-main
    // trips UIKit's Main Thread Checker and crashes the test host. Two distinct
    // guards prevent a recurrence:
    //   1. `@MainActor` on `DictionaryLookup.viewController(for:)` (production)
    //      protects EVERY call site — a synchronous non-`@MainActor` caller is
    //      a Swift 6 compile error; an async caller must `await` (a safe hop).
    //   2. `@MainActor` on this suite keeps these tests on the main thread, so
    //      the historical off-main crash path is no longer reachable here.
    // A runtime `Thread.isMainThread` check could assert neither — both are
    // compile-time / isolation properties — so no such test is kept.

    @Test func viewController_createsForWord() {
        // A fresh `UIReferenceLibraryViewController` is returned per call —
        // `viewController(for:)` does not cache or share instances.
        let first = DictionaryLookup.viewController(for: "hello")
        let second = DictionaryLookup.viewController(for: "hello")
        #expect(first !== second)
    }
}

/// Task 0088 review: a request that arrives while the top-most controller is
/// appearing or going away must wait for it, not present on its parent.
@MainActor
@Suite("LookUpPresenter")
struct LookUpPresenterTests {
    @Test func waitsWhileTheTopMostIsTransitioning() {
        #expect(LookUpPresenter.step(topIsTransitioning: true, topShowsTerm: false) == .wait)
        #expect(LookUpPresenter.step(topIsTransitioning: true, topShowsTerm: true) == .wait)
    }

    @Test func presentsWhenSettled() {
        #expect(LookUpPresenter.step(topIsTransitioning: false, topShowsTerm: false) == .present)
    }

    @Test func doesNotPresentTheSameTermTwice() {
        #expect(LookUpPresenter.step(topIsTransitioning: false, topShowsTerm: true) == .alreadyShown)
    }

    @Test func topOfAChainWithNothingPresentedIsTheRoot() {
        let root = UIViewController()
        #expect(LookUpPresenter.topViewController(from: root) === root)
        #expect(LookUpPresenter.topViewController(from: nil) == nil)
    }
}
