// Purpose: Task 0231 — "Custom settings for this book" keeps its theme and
// typography edits out of the global defaults: other books open with the
// globals, the book reopens with its own, and turning it off brings the
// untouched globals back. Drives the same `PerBookSettingsStore` calls the
// reader (open) and the Display panel (toggle, edits) make.

import Testing
import Foundation
#if canImport(UIKit)
import UIKit
#endif
@testable import Shpindle

@Suite("PerBookSettings — global defaults isolation (task 0231)")
@MainActor
struct PerBookSettingsGlobalIsolationTests {
    private let keyA = "epub:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa:1000"
    private let keyB = "epub:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb:2000"

    private struct Fixture {
        let defaults: UserDefaults
        let suiteName: String
        let dir: URL

        func cleanUp() {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: dir)
        }
    }

    /// Globals: paper, 18 pt, 1.4 line spacing, CJK spacing off.
    private func makeFixture() throws -> Fixture {
        let suiteName = "PerBookGlobalIsolation-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerBookGlobalIsolation-\(UUID().uuidString)", isDirectory: true)
        let global = ReaderSettingsStore(defaults: defaults)
        global.theme = .paper
        global.typography.fontSize = 18
        global.typography.lineSpacing = 1.4
        return Fixture(defaults: defaults, suiteName: suiteName, dir: dir)
    }

    /// A reader opening `key`: a fresh store over the defaults, then the
    /// open-time per-book apply.
    private func open(_ key: String, _ fixture: Fixture) -> ReaderSettingsStore {
        let store = ReaderSettingsStore(defaults: fixture.defaults)
        PerBookSettingsStore.applyOnOpen(to: store, fingerprintKey: key, baseURL: fixture.dir)
        return store
    }

    private func expectGlobals(_ store: ReaderSettingsStore, _ comment: Comment) {
        #expect(store.theme == .paper, comment)
        #expect(store.typography.fontSize == 18, comment)
        #expect(store.typography.lineSpacing == 1.4, comment)
        #expect(store.typography.cjkSpacing == false, comment)
    }

    @Test func perBookEditsStayOutOfTheGlobalsAndOffBringsThemBack() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }

        // Book A: turn on custom settings, then change size, spacing, font and theme
        // (the panel saves a snapshot after each edit).
        let storeA = open(keyA, fixture)
        PerBookSettingsStore.saveDisplaySnapshot(of: storeA, fingerprintKey: keyA, baseURL: fixture.dir)
        storeA.typography.fontSize = 28
        PerBookSettingsStore.saveDisplaySnapshot(of: storeA, fingerprintKey: keyA, baseURL: fixture.dir)
        storeA.typography.lineSpacing = 1.8
        PerBookSettingsStore.saveDisplaySnapshot(of: storeA, fingerprintKey: keyA, baseURL: fixture.dir)
        storeA.typography.fontFamily = .serif
        PerBookSettingsStore.saveDisplaySnapshot(of: storeA, fingerprintKey: keyA, baseURL: fixture.dir)
        storeA.theme = .sepia
        PerBookSettingsStore.saveDisplaySnapshot(of: storeA, fingerprintKey: keyA, baseURL: fixture.dir)
        #expect(storeA.theme == .sepia)
        #expect(storeA.typography.fontSize == 28)

        // The global defaults (what other books, the app colour scheme and the
        // prefs sync read) are untouched.
        #expect(fixture.defaults.string(forKey: ReaderSettingsStore.themeKey) == ReaderThemeV2.paper.rawValue)
        expectGlobals(ReaderSettingsStore(defaults: fixture.defaults), "global defaults after A's edits")

        // Book B opens with the globals.
        expectGlobals(open(keyB, fixture), "book B")

        // Book A reopens with its own settings.
        let reopenedA = open(keyA, fixture)
        #expect(reopenedA.theme == .sepia)
        #expect(reopenedA.typography.fontSize == 28)
        #expect(reopenedA.typography.lineSpacing == 1.8)
        #expect(reopenedA.typography.fontFamily == .serif)

        // Turning custom settings off shows the globals in A at once.
        PerBookSettingsStore.removeDisplayOverride(from: reopenedA, fingerprintKey: keyA, baseURL: fixture.dir)
        expectGlobals(reopenedA, "A after custom settings off")
        #expect(reopenedA.typography.fontFamily == TypographySettings.defaultFontFamily)
        expectGlobals(open(keyA, fixture), "A reopened after custom settings off")

        // With it off, A's edits are global again.
        reopenedA.typography.fontSize = 22
        #expect(ReaderSettingsStore(defaults: fixture.defaults).typography.fontSize == 22)
    }

    @Test func withoutCustomSettingsEditsStillPersistGlobally() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }

        let storeA = open(keyA, fixture)
        #expect(storeA.perBookOverrideActive == false)
        storeA.typography.fontSize = 24
        storeA.theme = .dark
        storeA.typography.cjkSpacing = true

        let fresh = ReaderSettingsStore(defaults: fixture.defaults)
        #expect(fresh.typography.fontSize == 24)
        #expect(fresh.theme == .dark)
        #expect(fresh.typography.cjkSpacing == true)
        #expect(open(keyB, fixture).typography.fontSize == 24)
    }

    @Test func perBookCJKSpacingSurvivesReopenAndStaysOutOfTheGlobals() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }

        let storeA = open(keyA, fixture)
        PerBookSettingsStore.saveDisplaySnapshot(of: storeA, fingerprintKey: keyA, baseURL: fixture.dir)
        storeA.typography.cjkSpacing = true
        PerBookSettingsStore.saveDisplaySnapshot(of: storeA, fingerprintKey: keyA, baseURL: fixture.dir)

        #expect(ReaderSettingsStore(defaults: fixture.defaults).typography.cjkSpacing == false)
        #expect(open(keyA, fixture).typography.cjkSpacing == true)
        #expect(open(keyB, fixture).typography.cjkSpacing == false)
    }

    /// The bottom chrome saves its pages/time choice in the same file. That
    /// alone is not "custom settings": the book's edits stay global, and
    /// turning custom settings on and off keeps the choice.
    @Test func readoutChoiceAloneIsNotCustomSettingsAndSurvivesTheToggle() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        try PerBookSettingsStore.update(for: keyA, baseURL: fixture.dir) { $0.metricsReadout = "time" }
        #expect(PerBookSettingsStore.settings(for: keyA, baseURL: fixture.dir)?.hasDisplayOverride == false)

        let storeA = open(keyA, fixture)
        #expect(storeA.perBookOverrideActive == false)
        storeA.typography.fontSize = 20
        #expect(ReaderSettingsStore(defaults: fixture.defaults).typography.fontSize == 20)

        PerBookSettingsStore.saveDisplaySnapshot(of: storeA, fingerprintKey: keyA, baseURL: fixture.dir)
        let on = try #require(PerBookSettingsStore.settings(for: keyA, baseURL: fixture.dir))
        #expect(on.hasDisplayOverride)
        #expect(on.metricsReadout == "time")

        PerBookSettingsStore.removeDisplayOverride(from: storeA, fingerprintKey: keyA, baseURL: fixture.dir)
        let off = try #require(PerBookSettingsStore.settings(for: keyA, baseURL: fixture.dir))
        #expect(off.hasDisplayOverride == false)
        #expect(off.metricsReadout == "time")
    }

    @Test func turningCustomSettingsOffWithNoReadoutRemovesTheFile() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let storeA = open(keyA, fixture)
        PerBookSettingsStore.saveDisplaySnapshot(of: storeA, fingerprintKey: keyA, baseURL: fixture.dir)
        #expect(PerBookSettingsStore.settings(for: keyA, baseURL: fixture.dir) != nil)
        PerBookSettingsStore.removeDisplayOverride(from: storeA, fingerprintKey: keyA, baseURL: fixture.dir)
        #expect(PerBookSettingsStore.settings(for: keyA, baseURL: fixture.dir) == nil)
        #expect(storeA.perBookOverrideActive == false)
    }

    /// Prereview P1 decision: the settings the override doesn't hold are
    /// app-wide on purpose, so changing them with custom settings on changes
    /// them for every book, and turning custom settings off keeps them.
    @Test func appWideSettingsStayAppWideWhileCustomSettingsAreOn() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let storeA = open(keyA, fixture)
        PerBookSettingsStore.saveDisplaySnapshot(of: storeA, fingerprintKey: keyA, baseURL: fixture.dir)
        storeA.showMarginPercent = false
        storeA.epubLayout = .paged
        storeA.epubTextBrightnessOffset = 0.2

        let storeB = open(keyB, fixture)
        #expect(storeB.showMarginPercent == false)
        #expect(storeB.epubLayout == .paged)
        #expect(abs(storeB.epubTextBrightnessOffset - 0.2) < 0.0001)

        PerBookSettingsStore.removeDisplayOverride(from: storeA, fingerprintKey: keyA, baseURL: fixture.dir)
        #expect(storeA.showMarginPercent == false)
        #expect(storeA.epubLayout == .paged)
    }

    /// The panel tells the user which settings are this book's and that the
    /// rest are shared, naming every app-wide setting the panel shows.
    @Test func perBookFooterNamesWhatIsPerBookAndWhatIsShared() {
        let on = ReaderSettingsPanel.perBookFooter(enabled: true)
        for perBook in ["Theme", "font size", "line spacing", "typeface", "CJK spacing"] {
            #expect(on.contains(perBook), "per-book: \(perBook)")
        }
        #expect(on.contains("only to this book"))
        for shared in ["Text brightness", "background", "layout", "page turns", "readouts"] {
            #expect(on.contains(shared), "shared: \(shared)")
        }
        #expect(on.contains("all books"))
        #expect(ReaderSettingsPanel.perBookFooter(enabled: false) == "All books share the same settings.")
    }

    #if canImport(UIKit)
    /// The cold-launch restore picture of a book with custom settings was taken
    /// with them; the launch must expect them too, not the globals.
    @Test func launchKeyOfABookWithCustomSettingsMatchesItsPicture() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let storeA = open(keyA, fixture)
        PerBookSettingsStore.saveDisplaySnapshot(of: storeA, fingerprintKey: keyA, baseURL: fixture.dir)
        storeA.typography.fontSize = 30
        storeA.theme = .sepia
        storeA.typography.cjkSpacing = true
        PerBookSettingsStore.saveDisplaySnapshot(of: storeA, fingerprintKey: keyA, baseURL: fixture.dir)

        // The key the reader stores with the picture (as ReadiumEPUBHost builds it).
        let reopened = open(keyA, fixture)
        let typography = reopened.typography
        let pictured = OpenSnapshotKey(
            book: keyA, href: "ch1.xhtml", progression: 0.5, theme: reopened.theme.rawValue,
            fontFamily: String(describing: typography.fontFamily), fontSize: Double(typography.fontSize),
            lineSpacing: Double(typography.lineSpacing), cjkSpacing: typography.cjkSpacing,
            size: CGSize(width: 200, height: 300), scale: 2, sizeClass: 1)

        let perBook = PerBookSettingsStore.settings(for: keyA, baseURL: fixture.dir)
        let withBook = OpenSnapshotRestorePicture.launchKey(
            like: pictured, defaults: fixture.defaults, perBook: perBook, screenBrightness: 1)
        #expect(withBook.mismatchedFields(against: pictured).isEmpty)

        let globalsOnly = OpenSnapshotRestorePicture.launchKey(
            like: pictured, defaults: fixture.defaults, screenBrightness: 1)
        #expect(globalsOnly.mismatchedFields(against: pictured).contains("theme"))
        #expect(globalsOnly.mismatchedFields(against: pictured).contains("fontSize"))
    }
    #endif
}
