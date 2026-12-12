// Purpose: Task 0110 — the Display screen in app Settings edits the same
// UserDefaults-backed store the reader uses: one source of truth both ways.
//
// @coordinates-with ReaderSettingsPanel.swift (embedded), SettingsView.swift

import Testing
import Foundation
@testable import Shpindle

@Suite("Settings Display store sharing")
@MainActor
struct SettingsDisplayStoreTests {
    private let suiteName = "SettingsDisplayStoreTests.\(UUID().uuidString)"
    private let defaults: UserDefaults

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suiteName))
    }

    @Test("a change made in Settings is what the next reader store loads")
    func settingsEditReachesReader() {
        let settings = ReaderSettingsStore(defaults: defaults)
        settings.theme = .sepia
        settings.typography.fontSize = 22
        settings.typography.fontFamily = .inter
        settings.showTimeLeft = true
        settings.hapticOnPageTurn = true

        let reader = ReaderSettingsStore(defaults: defaults)
        #expect(reader.theme == .sepia)
        #expect(reader.typography.fontSize == 22)
        #expect(reader.typography.fontFamily == .inter)
        #expect(reader.showTimeLeft)
        #expect(reader.hapticOnPageTurn)
    }

    @Test("a live reader store picks up a Settings edit on reconcile")
    func openReaderReconciles() {
        let reader = ReaderSettingsStore(defaults: defaults)
        let settings = ReaderSettingsStore(defaults: defaults)
        settings.theme = .dark
        settings.typography.lineSpacing = 1.8
        reader.reconcileFromDefaults()
        #expect(reader.theme == .dark)
        #expect(reader.typography.lineSpacing == 1.8)
    }

    @Test("a reader-sheet edit shows in a fresh Settings store")
    func readerEditReachesSettings() {
        let reader = ReaderSettingsStore(defaults: defaults)
        reader.theme = .paper
        reader.typography.fontSize = 18
        let settings = ReaderSettingsStore(defaults: defaults)
        #expect(settings.theme == .paper)
        #expect(settings.typography.fontSize == 18)
    }

    @Test("the embedded panel binds to the store it is given")
    func embeddedPanelUsesGivenStore() {
        let store = ReaderSettingsStore(defaults: defaults)
        let panel = ReaderSettingsPanel(store: store, embedded: true)
        #expect(panel.embedded)
        #expect(panel.bookFingerprintKey == nil) // no per-book section in Settings
        #expect(panel.store === store)
    }
}
