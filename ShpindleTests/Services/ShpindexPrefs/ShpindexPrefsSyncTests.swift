// Purpose: Task 0111 — preference sync with Shpindex (spec §23): key mapping,
// device-type scoping, stage-then-apply, 409 handling, never-synced keys,
// first use and the feed rows.

import Foundation
import Testing
import UIKit
@testable import Shpindle

@MainActor
private final class OpenFlag {
    var value = false
}

@MainActor
private final class PrefsHarness {
    let defaults: UserDefaults
    let stateDefaults: UserDefaults
    let server: ShpindexPrefsFakeServer
    private(set) var engine: ShpindexPrefsSync
    private let deviceType: ShpindexPrefDeviceType
    private let account: String?
    private let openFlag = OpenFlag()
    var bookOpen: Bool {
        get { openFlag.value }
        set { openFlag.value = newValue }
    }
    let http: ShpindexPrefsHTTP

    init(server: ShpindexPrefsFakeServer = ShpindexPrefsFakeServer(), device: String = "phone-1",
         deviceType: ShpindexPrefDeviceType = .phone, account: String? = "acct") {
        let suite = "ShpindexPrefsSyncTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        stateDefaults = UserDefaults(suiteName: suite + ".state")!
        self.server = server
        self.deviceType = deviceType
        self.account = account
        http = ShpindexPrefsHTTP(baseURL: URL(string: "https://prefs.test")!, token: "t",
                                 transport: ShpindexPrefsFakeTransport(server: server, device: device))
        let flag = openFlag
        engine = ShpindexPrefsSync(prefsDefaults: defaults, stateDefaults: stateDefaults,
                                   deviceType: deviceType, isBookOpen: { flag.value }, observeDefaults: false)
        if let account { engine.accountDidSignIn(account) }
    }

    /// A local edit: write the setting, then let the engine see the change.
    func edit(_ body: (UserDefaults) -> Void) {
        body(defaults)
        engine.localDefaultsDidChange()
    }

    func local(_ key: String) -> ShpindexJSONValue? {
        ShpindexPrefCatalog.descriptor(for: key)?.read(defaults)
    }

    func sync() async throws { try await engine.syncBeforePull(http) }

    /// The app relaunches after an upgrade: a new engine loads the saved state, with
    /// `fields` removed as an older version wrote it.
    func relaunch(droppingSavedFields fields: [String]) throws {
        let key = ShpindexPrefsSync.stateKeyPrefix + (account ?? "")
        let data = try #require(stateDefaults.data(forKey: key))
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        for field in fields { #expect(object.removeValue(forKey: field) != nil, "\(field) was saved") }
        stateDefaults.set(try JSONSerialization.data(withJSONObject: object), forKey: key)
        let flag = openFlag
        engine = ShpindexPrefsSync(prefsDefaults: defaults, stateDefaults: stateDefaults,
                                   deviceType: deviceType, isBookOpen: { flag.value }, observeDefaults: false)
        engine.setAccount(account)
    }

    /// Pulls the feed rows the server has after `since`.
    func pullFeed(since: Int64 = 0) async {
        engine.receiveFeed(await server.feedRows(since: since), epoch: await server.epoch)
    }
}

@MainActor
private func setTheme(_ theme: ReaderThemeV2) -> (UserDefaults) -> Void {
    let key = ReaderSettingsStore.themeKey
    return { $0.set(theme.rawValue, forKey: key) }
}

@MainActor
private func setFontSize(_ size: CGFloat) -> (UserDefaults) -> Void {
    let key = ReaderSettingsStore.typographyKey
    return { defaults in
        var typo = TypographySettings()
        if let data = defaults.data(forKey: key),
           let saved = try? JSONDecoder().decode(TypographySettings.self, from: data) { typo = saved }
        typo.fontSize = size
        defaults.set(try! JSONEncoder().encode(typo), forKey: key)
    }
}

/// A PATCH body the fake server received, as a JSON object.
private func patchBody(_ server: ShpindexPrefsFakeServer, last: Bool = true) async throws -> [String: Any] {
    let data = try #require(await server.patchBodyData(last: last))
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

// MARK: - Mapping

@Suite("Prefs sync — key mapping")
@MainActor
struct ShpindexPrefsMappingTests {
    /// A non-default sample per key, so the round trip cannot pass by reading defaults.
    static let samples: [String: ShpindexJSONValue] = [
        "reader.theme": .string("sepia"),
        "reader.font_family": .string("serif"),
        "reader.cjk_spacing": .bool(true),
        "reader.chinese_conversion": .string("simpToTrad"),
        "reader.show_progress": .bool(false),
        "reader.show_clock": .bool(false),
        "reader.show_time_left": .bool(true),
        "reader.haptic_page_turn": .bool(true),
        "reader.font_size": .int(22),
        "reader.line_spacing": .double(1.8),
        "reader.page_layout": .string("paged"),
        "library.sort": .string("lastReadAt"),
        "library.view_mode": .string("list"),
        "library.auto_download": .bool(false),
        "team.show_teammates": .bool(false),
        "tts.rate": .double(0.7),
        "tts.voices": .object(["en": .string("com.apple.voice.premium.en-US.Zoe"), "fr": .string("fr.voice")]),
    ]

    @Test func ttsRateIsGlobalAndVoicesAreDeviceType() throws {
        #expect(ShpindexPrefCatalog.descriptor(for: "tts.rate")?.scopeKind == .global)
        #expect(ShpindexPrefCatalog.descriptor(for: "tts.voices")?.scopeKind == .deviceType)
    }

    @Test func ttsRateWritesALocalFloatTheServiceReads() throws {
        let defaults = UserDefaults(suiteName: "mapping.\(UUID().uuidString)")!
        let rate = try #require(ShpindexPrefCatalog.descriptor(for: "tts.rate"))
        rate.write(.double(0.7), defaults)
        #expect(TTSPreferences(defaults: defaults).rate == 0.7)
        #expect(rate.validate(.double(1.67)) == .double(1.67))
        #expect(rate.validate(.double(1.8)) == nil)
        #expect(rate.validate(.string("fast")) == nil)
    }

    @Test func ttsVoicesRejectsMalformedValues() throws {
        let voices = try #require(ShpindexPrefCatalog.descriptor(for: "tts.voices"))
        #expect(voices.validate(.string("x")) == nil)
        #expect(voices.validate(.object(["en": .int(3)])) == nil)
        #expect(voices.validate(.object([:])) == .object([:]))
    }

    @Test func syncedVoiceMissingOnThisDeviceFallsBackSilently() throws {
        let defaults = UserDefaults(suiteName: "mapping.\(UUID().uuidString)")!
        let voices = try #require(ShpindexPrefCatalog.descriptor(for: "tts.voices"))
        voices.write(.object(["en": .string("gone.voice")]), defaults)
        let prefs = TTSPreferences(defaults: defaults)
        #expect(prefs.voiceID(forLanguage: "en") == "gone.voice")
        let installed = [
            TTSVoice(id: "en.def", name: "Samantha", language: "en-US", quality: .default),
            TTSVoice(id: "en.enh", name: "Evan", language: "en-US", quality: .enhanced),
        ]
        let resolved = TTSVoiceCatalog.resolve(savedID: prefs.voiceID(forLanguage: "en"), language: "en", in: installed)
        #expect(resolved.voice?.id == "en.enh")
    }

    @Test func everyKeyRoundTripsThroughUserDefaults() throws {
        let defaults = UserDefaults(suiteName: "mapping.\(UUID().uuidString)")!
        #expect(Set(ShpindexPrefCatalog.all.map(\.key)) == Set(Self.samples.keys))
        for descriptor in ShpindexPrefCatalog.all {
            let sample = try #require(Self.samples[descriptor.key])
            #expect(sample != descriptor.defaultValue, "\(descriptor.key) sample must differ from default")
            #expect(descriptor.read(defaults) == descriptor.defaultValue, "\(descriptor.key) unset reads default")
            let valid = try #require(descriptor.validate(sample), "\(descriptor.key) accepts its sample")
            descriptor.write(valid, defaults)
            #expect(descriptor.read(defaults) == sample, "\(descriptor.key) round-trips")
        }
    }

    @Test func writingOneTypographyFieldKeepsTheOthers() {
        let defaults = UserDefaults(suiteName: "mapping.\(UUID().uuidString)")!
        let size = ShpindexPrefCatalog.descriptor(for: "reader.font_size")!
        let family = ShpindexPrefCatalog.descriptor(for: "reader.font_family")!
        family.write(.string("monospace"), defaults)
        size.write(.int(25), defaults)
        #expect(family.read(defaults) == .string("monospace"))
        #expect(size.read(defaults) == .int(25))
    }

    @Test func pageLayoutUsesSpecNames() {
        let defaults = UserDefaults(suiteName: "mapping.\(UUID().uuidString)")!
        let layout = ShpindexPrefCatalog.descriptor(for: "reader.page_layout")!
        defaults.set(EPUBLayoutPreference.paged.rawValue, forKey: ReaderSettingsStore.epubLayoutKey)
        #expect(layout.read(defaults) == .string("paged"))
        layout.write(.string("scrolled"), defaults)
        #expect(defaults.string(forKey: ReaderSettingsStore.epubLayoutKey) == "scroll")
    }

    @Test func unexpectedServerValuesAreRejected() {
        let theme = ShpindexPrefCatalog.descriptor(for: "reader.theme")!
        let size = ShpindexPrefCatalog.descriptor(for: "reader.font_size")!
        let flag = ShpindexPrefCatalog.descriptor(for: "reader.show_clock")!
        #expect(theme.validate(.string("neon")) == nil)
        #expect(theme.validate(.int(3)) == nil)
        #expect(size.validate(.int(500)) == nil)
        #expect(size.validate(.string("17")) == nil)
        #expect(size.validate(.double(17.0)) == .int(17))
        #expect(flag.validate(.string("true")) == nil)
    }

    @Test func keysFollowTheSpecGrammar() {
        for descriptor in ShpindexPrefCatalog.all {
            #expect(ShpindexPrefCatalog.isValidKey(descriptor.key), "\(descriptor.key)")
        }
        #expect(!ShpindexPrefCatalog.isValidKey("Reader.theme"))
        #expect(!ShpindexPrefCatalog.isValidKey("theme"))
        #expect(!ShpindexPrefCatalog.isValidKey("reader..theme"))
    }
}

// MARK: - Device type scoping

@Suite("Prefs sync — device type scoping")
@MainActor
struct ShpindexPrefsScopingTests {
    @Test func idiomMapsToDeviceType() {
        #expect(ShpindexPrefDeviceType.from(.phone) == .phone)
        #expect(ShpindexPrefDeviceType.from(.pad) == .tablet)
        #expect(ShpindexPrefDeviceType.from(.mac) == .tablet)
        #expect(ShpindexPrefDeviceType.from(.vision) == .tablet)
    }

    @Test func sizeAndLayoutKeysAreScopedPerDeviceTypeOthersGlobal() {
        let scoped = Set(ShpindexPrefCatalog.all.filter { $0.scopeKind == .deviceType }.map(\.key))
        #expect(scoped == ["reader.font_size", "reader.line_spacing", "reader.page_layout", "tts.voices"])
    }

    @Test func localEditsUseOwnDeviceScope() async throws {
        let server = ShpindexPrefsFakeServer()
        let tablet = PrefsHarness(server: server, device: "ipad-1", deviceType: .tablet)
        try await tablet.sync()
        tablet.edit(setFontSize(28))
        tablet.edit(setTheme(.sepia))
        try await tablet.sync()
        #expect(await server.value("reader.font_size", scope: "device_type:tablet") == .int(28))
        #expect(await server.value("reader.font_size", scope: "device_type:phone") == nil)
        #expect(await server.value("reader.font_size") == nil)
        #expect(await server.value("reader.theme") == .string("sepia"))
    }

    @Test func phoneNeverUsesTheTabletEntry() async throws {
        let server = ShpindexPrefsFakeServer()
        await server.serverSet("reader.font_size", scope: "device_type:tablet", .int(28))
        await server.serverSet("reader.theme", .string("paper"))
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        phone.engine.applyStaged(reason: .foreground)
        #expect(phone.local("reader.font_size") == .int(17))
        #expect(phone.local("reader.theme") == .string("paper"))
    }

    @Test func ownDeviceEntryWinsOverGlobal() async throws {
        let server = ShpindexPrefsFakeServer()
        await server.serverSet("reader.font_size", scope: "global", .int(20))
        await server.serverSet("reader.font_size", scope: "device_type:phone", .int(15))
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        phone.engine.applyStaged(reason: .bookOpen)
        #expect(phone.local("reader.font_size") == .int(15))
    }
}

// MARK: - Stage then apply

@Suite("Prefs sync — stage then apply")
@MainActor
struct ShpindexPrefsApplyTests {
    @Test func pulledValueWaitsWhileABookIsOpen() async throws {
        let server = ShpindexPrefsFakeServer()
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        await server.serverSet("reader.theme", .string("sepia"), device: "ipad-1")
        await server.serverSet("reader.font_size", scope: "device_type:phone", .int(25), device: "phone-2")
        phone.bookOpen = true
        await phone.pullFeed()

        // Stored at once, nothing applied while reading, even on foreground.
        #expect(phone.engine.hasStagedChanges)
        #expect(phone.local("reader.theme") == .string(ReaderThemeV2.default.rawValue))
        #expect(phone.engine.applyStaged(reason: .foreground) == false)
        #expect(phone.local("reader.theme") == .string(ReaderThemeV2.default.rawValue))
        #expect(phone.local("reader.font_size") == .int(17))

        phone.bookOpen = false
        #expect(phone.engine.applyStaged(reason: .foreground))
        #expect(phone.local("reader.theme") == .string("sepia"))
        #expect(phone.local("reader.font_size") == .int(25))
        #expect(!phone.engine.hasStagedChanges)
    }

    @Test func bookOpenApplies() async throws {
        let server = ShpindexPrefsFakeServer()
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        await server.serverSet("reader.page_layout", scope: "device_type:phone", .string("paged"))
        await phone.pullFeed()
        #expect(phone.engine.applyStaged(reason: .bookOpen))
        #expect(phone.defaults.string(forKey: ReaderSettingsStore.epubLayoutKey) == "paged")
    }

    @Test func applyingIsNotALocalEdit() async throws {
        let server = ShpindexPrefsFakeServer()
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        await server.serverSet("reader.theme", .string("sepia"))
        await phone.pullFeed()
        phone.engine.applyStaged(reason: .foreground)
        phone.engine.localDefaultsDidChange()
        #expect(phone.engine.state.pendingChanges().isEmpty)
    }

    @Test func tombstoneResetsToDefault() async throws {
        let server = ShpindexPrefsFakeServer()
        await server.serverSet("reader.show_clock", .bool(false))
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        phone.engine.applyStaged(reason: .foreground)
        #expect(phone.local("reader.show_clock") == .bool(false))
        await server.serverSet("reader.show_clock", nil)
        await phone.pullFeed()
        phone.engine.applyStaged(reason: .foreground)
        #expect(phone.local("reader.show_clock") == .bool(true))
    }

    @Test func pendingLocalEditIsNotOverwrittenByAPulledRow() async throws {
        let server = ShpindexPrefsFakeServer()
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        phone.edit(setTheme(.paper))
        await server.serverSet("reader.theme", .string("sepia"))
        await phone.pullFeed()
        phone.engine.applyStaged(reason: .foreground)
        #expect(phone.local("reader.theme") == .string("paper"))
    }

    @Test func invalidServerValueIsIgnored() async throws {
        let server = ShpindexPrefsFakeServer()
        await server.serverSet("reader.font_size", scope: "device_type:phone", .string("huge"))
        await server.serverSet("reader.font_size", scope: "global", .int(20))
        await server.serverSet("reader.future_thing", .object(["a": .int(1)]))
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        phone.engine.applyStaged(reason: .foreground)
        // Unexpected value is absent: the lookup falls through to global.
        #expect(phone.local("reader.font_size") == .int(20))
        // The unknown key is kept, never sent back.
        #expect(await server.patchCount == 0)
    }
}

// MARK: - Push and 409

@Suite("Prefs sync — push and conflicts")
@MainActor
struct ShpindexPrefsPushTests {
    @Test func editsAreBatchedIntoOnePatchWithBaseRevs() async throws {
        let server = ShpindexPrefsFakeServer()
        await server.serverSet("reader.theme", .string("sepia"), device: "phone-1")
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        let themeRev = try #require(await server.rev("reader.theme"))
        phone.edit(setFontSize(18))
        phone.edit(setFontSize(20))
        phone.edit(setFontSize(22))
        phone.edit(setTheme(.paper))
        let before = await server.patchCount
        try await phone.sync()
        #expect(await server.patchCount == before + 1)
        let body = try await patchBody(server)
        let changes = try #require(body["changes"] as? [[String: Any]])
        #expect(changes.count == 2)
        let theme = try #require(changes.first { $0["key"] as? String == "reader.theme" })
        #expect((theme["base_rev"] as? NSNumber)?.int64Value == themeRev)
        #expect(body["epoch"] as? String == "e1")
        #expect(await server.value("reader.font_size", scope: "device_type:phone") == .int(22))
        #expect(phone.engine.state.pendingChanges().isEmpty)
    }

    @Test func conflictAdoptsTheServerValue() async throws {
        let server = ShpindexPrefsFakeServer()
        await server.serverSet("reader.theme", .string("paper"))
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        phone.engine.applyStaged(reason: .foreground)
        phone.edit(setTheme(.sepia))
        // Another device changes it first.
        await server.serverSet("reader.theme", .string("dark"), device: "ipad-1")
        try await phone.sync()
        #expect(await server.value("reader.theme") == .string("dark"))
        #expect(phone.engine.state.pendingChanges().isEmpty)
        // Server wins, applied at the next open/foreground (not mid-read).
        #expect(phone.local("reader.theme") == .string("sepia"))
        phone.engine.applyStaged(reason: .bookOpen)
        #expect(phone.local("reader.theme") == .string("dark"))
    }

    @Test func conflictResendsTheRestOfTheBatch() async throws {
        let server = ShpindexPrefsFakeServer()
        await server.serverSet("reader.theme", .string("paper"))
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        phone.edit(setTheme(.sepia))
        phone.edit { $0.set(false, forKey: ReaderSettingsStore.showMarginClockKey) }
        await server.serverSet("reader.theme", .string("dark"), device: "ipad-1")
        try await phone.sync()
        #expect(await server.value("reader.show_clock") == .bool(false))
        #expect(await server.value("reader.theme") == .string("dark"))
    }

    /// Task 0214 (e2e `phoneToTabletRoundTrip`): `GET /v1/prefs` lists no tombstones,
    /// so an edit of a key another device once reset goes out with base 0 and the
    /// server answers 409 with the tombstone. Adopting it dropped the edit and reset
    /// the setting. The edit was made on top of "no value" too: it is resent.
    @Test func editOverAnUnlistedTombstoneIsResentNotLost() async throws {
        let server = ShpindexPrefsFakeServer()
        await server.serverSet("reader.font_size", scope: "device_type:phone", .int(30), device: "old-phone")
        await server.serverSet("reader.font_size", scope: "device_type:phone", nil, device: "old-phone")
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        phone.edit(setFontSize(25))
        phone.edit(setTheme(.sepia))
        try await phone.sync()
        #expect(await server.value("reader.font_size", scope: "device_type:phone") == .int(25))
        #expect(await server.value("reader.theme") == .string("sepia"))
        #expect(phone.engine.state.pendingChanges().isEmpty)
        #expect(!phone.engine.applyStaged(reason: .foreground), "nothing to reset locally")
        #expect(phone.local("reader.font_size") == .int(25))
    }

    /// The other half of rule 5 stays: another device's reset of a value this device
    /// knew wins over an edit based on that value.
    @Test func anotherDevicesResetOfAKnownValueStillWins() async throws {
        let server = ShpindexPrefsFakeServer()
        await server.serverSet("reader.theme", .string("paper"), device: "ipad-1")
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        phone.engine.applyStaged(reason: .foreground)
        phone.edit(setTheme(.sepia))
        await server.serverSet("reader.theme", nil, device: "ipad-1")
        try await phone.sync()
        #expect(await server.value("reader.theme") == nil)
        #expect(await server.rev("reader.theme") != nil, "still the ipad's tombstone")
        #expect(phone.engine.state.pendingChanges().isEmpty)
        phone.engine.applyStaged(reason: .bookOpen)
        #expect(phone.local("reader.theme") == .string(ReaderThemeV2.default.rawValue))
    }

    /// Review of #219: a reset this device knew, then another device's set and reset
    /// while it was offline. The newer reset wins over the offline edit (rule 5); only a
    /// tombstone older than this device's last full read is resent over.
    @Test func aResetMadeWhileThisDeviceWasOfflineStillWins() async throws {
        let server = ShpindexPrefsFakeServer()
        await server.serverSet("reader.theme", .string("paper"), device: "ipad-1")
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        phone.engine.applyStaged(reason: .foreground)
        await server.serverSet("reader.theme", nil, device: "ipad-1")
        await phone.pullFeed()
        phone.engine.applyStaged(reason: .foreground)
        #expect(phone.local("reader.theme") == .string(ReaderThemeV2.default.rawValue))

        phone.edit(setTheme(.sepia))  // offline
        await server.serverSet("reader.theme", .string("paper"), device: "ipad-1")
        await server.serverSet("reader.theme", nil, device: "ipad-1")
        let reset = await server.rev("reader.theme")
        try await phone.sync()

        #expect(await server.value("reader.theme") == nil, "the ipad's newer reset was overwritten")
        #expect(await server.rev("reader.theme") == reset)
        #expect(phone.engine.state.pendingChanges().isEmpty)
        phone.engine.applyStaged(reason: .bookOpen)
        #expect(phone.local("reader.theme") == .string(ReaderThemeV2.default.rawValue))
    }

    /// Same, for a key this device never saw at all: a set and reset made after its
    /// last read are news to it, not history, so they win too.
    @Test func aSetAndResetAfterTheLastReadWinOverAnEditOfANeverSeenKey() async throws {
        let server = ShpindexPrefsFakeServer()
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        phone.edit(setTheme(.sepia))  // offline
        await server.serverSet("reader.theme", .string("paper"), device: "ipad-1")
        await server.serverSet("reader.theme", nil, device: "ipad-1")
        try await phone.sync()
        #expect(await server.value("reader.theme") == nil)
        #expect(phone.engine.state.pendingChanges().isEmpty)
    }

    /// Review round 2 of #219: state saved before the read cursor existed cannot tell
    /// history from a reset made since, so the tombstone wins (rule 5), even for a key
    /// this device never saw.
    @Test func afterAnUpgradeWithoutTheReadCursorAResetStillWins() async throws {
        let server = ShpindexPrefsFakeServer()
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        try phone.relaunch(droppingSavedFields: ["listedThroughRev"])
        #expect(phone.engine.state.initialLoadDone)
        #expect(phone.engine.state.listedThroughRev == nil)

        phone.edit(setTheme(.sepia))  // offline
        await server.serverSet("reader.theme", .string("paper"), device: "ipad-1")
        await server.serverSet("reader.theme", nil, device: "ipad-1")
        let reset = await server.rev("reader.theme")
        try await phone.sync()

        #expect(await server.value("reader.theme") == nil, "the ipad's reset was overwritten")
        #expect(await server.rev("reader.theme") == reset)
        #expect(phone.engine.state.pendingChanges().isEmpty)
    }

    @Test func ownEarlierWriteNeverConflicts() async throws {
        let server = ShpindexPrefsFakeServer()
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        phone.edit(setTheme(.sepia))
        try await phone.sync()
        phone.edit(setTheme(.paper))
        try await phone.sync()
        #expect(await server.value("reader.theme") == .string("paper"))
    }

    @Test func editDuringFlightStaysPendingOnTopOfTheAnswer() {
        var state = ShpindexPrefsState()
        let id = ShpindexPrefEntryID(scope: "global", key: "reader.theme")
        state.recordLocal(id, value: .string("sepia"))
        let sent = state.pendingChanges()
        state.recordLocal(id, value: .string("paper"))
        state.applyPatchSuccess(sent: sent, results: [
            ShpindexPulledPref(key: "reader.theme", scope: "global", rev: 7, deleted: false, value: .string("sepia")),
        ])
        let change = try? #require(state.pendingChanges().first)
        #expect(change?.value == .string("paper"))
        #expect(change?.baseRev == 7)
    }

    @Test func conflictKeepsAnEditNewerThanTheRequest() {
        var state = ShpindexPrefsState()
        let id = ShpindexPrefEntryID(scope: "global", key: "reader.theme")
        state.recordLocal(id, value: .string("sepia"))
        let sent = state.pendingChanges()
        state.recordLocal(id, value: .string("paper"))
        state.adoptConflicts([
            ShpindexPulledPref(key: "reader.theme", scope: "global", rev: 9, deleted: false, value: .string("dark")),
        ], sent: sent)
        #expect(state.pendingChanges().first?.value == .string("paper"))
        #expect(state.pendingChanges().first?.baseRev == 9)
        #expect(!state.staged.contains("reader.theme"))
    }

    @Test func epochChangeRebasesAndResends() async throws {
        let server = ShpindexPrefsFakeServer()
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        phone.edit(setTheme(.sepia))
        await server.setEpoch("e2")
        try await phone.sync()
        #expect(await server.value("reader.theme") == .string("sepia"))
        #expect(phone.engine.state.epoch == "e2")
    }

    @Test func oldServerKeepsChangesPending() async throws {
        let server = ShpindexPrefsFakeServer()
        await server.setAdvertisesPrefs(false)
        let phone = PrefsHarness(server: server)
        phone.edit(setTheme(.sepia))
        try await phone.sync()
        #expect(await server.patchCount == 0)
        #expect(phone.engine.state.pendingChanges().count == 1)
    }

    @Test func syncSettingsOffSendsNothing() async throws {
        let server = ShpindexPrefsFakeServer()
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        phone.defaults.set(false, forKey: ShpindexPrefsSync.enabledKey)
        phone.edit(setTheme(.sepia))
        try await phone.sync()
        #expect(await server.patchCount == 0)
        await server.serverSet("reader.theme", .string("dark"))
        await phone.pullFeed()
        #expect(!phone.engine.hasStagedChanges)
    }
}

// MARK: - Never synced

@Suite("Prefs sync — never-synced keys")
@MainActor
struct ShpindexPrefsNeverSyncedTests {
    @Test func catalogHasNoNeverSyncedKey() {
        for descriptor in ShpindexPrefCatalog.all {
            #expect(!ShpindexPrefCatalog.isNeverSynced(descriptor.key), "\(descriptor.key)")
            #expect(!descriptor.defaultsKeys.contains(ReaderSettingsStore.keepScreenAwakeKey))
            #expect(!descriptor.defaultsKeys.contains(ReaderSettingsStore.epubTextBrightnessOffsetKey))
        }
        #expect(ShpindexPrefCatalog.isNeverSynced("reader.keep_awake"))
        #expect(ShpindexPrefCatalog.isNeverSynced("display.screen_brightness"))
        #expect(ShpindexPrefCatalog.isNeverSynced("reader.brightness"))
    }

    @Test func keepAwakeAndBrightnessEditsAreNeverSent() async throws {
        let server = ShpindexPrefsFakeServer()
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        phone.edit { $0.set(KeepAwakeSetting.allCases.last!.rawValue, forKey: ReaderSettingsStore.keepScreenAwakeKey) }
        phone.edit { $0.set(0.3, forKey: ReaderSettingsStore.epubTextBrightnessOffsetKey) }
        phone.edit(setTheme(.sepia))
        try await phone.sync()
        #expect(await server.sentKeys == ["reader.theme"])
    }

    @Test func aNeverSyncedDescriptorIsFilteredEvenIfListed() async throws {
        let bogus = ShpindexPrefDescriptor(
            key: "reader.keep_awake", scopeKind: .global, defaultValue: .bool(false), defaultsKeys: ["bogus"],
            read: { .bool($0.bool(forKey: "bogus")) }, validate: { $0 },
            write: { value, defaults in if case .bool(let flag) = value { defaults.set(flag, forKey: "bogus") } }
        )
        let suite = "never.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let server = ShpindexPrefsFakeServer()
        let engine = ShpindexPrefsSync(prefsDefaults: defaults, stateDefaults: defaults, deviceType: .phone,
                                       descriptors: [bogus], isBookOpen: { false }, observeDefaults: false)
        engine.accountDidSignIn("a")
        let http = ShpindexPrefsHTTP(baseURL: URL(string: "https://p.test")!, token: "t",
                                     transport: ShpindexPrefsFakeTransport(server: server, device: "d"))
        try await engine.syncBeforePull(http)
        defaults.set(true, forKey: "bogus")
        engine.localDefaultsDidChange()
        try await engine.syncBeforePull(http)
        #expect(await server.patchCount == 0)

        var state = ShpindexPrefsState()
        state.recordLocal(ShpindexPrefEntryID(scope: "global", key: "reader.keep_awake"), value: .bool(true))
        #expect(state.pendingChanges().isEmpty)
    }
}

// MARK: - First use and feed rows

@Suite("Prefs sync — first use and feed")
@MainActor
struct ShpindexPrefsFirstUseTests {
    @Test func freshInstallTakesTheServerValues() async throws {
        let server = ShpindexPrefsFakeServer()
        await server.serverSet("reader.theme", .string("sepia"))
        await server.serverSet("library.sort", .string("addedAt"))
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        #expect(await server.patchCount == 0)
        phone.engine.applyStaged(reason: .foreground)
        #expect(phone.local("reader.theme") == .string("sepia"))
        #expect(phone.defaults.string(forKey: LibraryViewModel.sortOrderKey) == "addedAt")
    }

    @Test func emptyServerGetsTheLocalChangedValues() async throws {
        let server = ShpindexPrefsFakeServer()
        let phone = PrefsHarness(server: server, account: nil)
        setTheme(.paper)(phone.defaults)
        setFontSize(25)(phone.defaults)
        phone.engine.accountDidSignIn("acct")
        try await phone.sync()
        #expect(await server.value("reader.theme") == .string("paper"))
        #expect(await server.value("reader.font_size", scope: "device_type:phone") == .int(25))
        // Defaults are not uploaded.
        #expect(await server.value("reader.show_clock") == nil)
        let changes = try #require(try await patchBody(server, last: false)["changes"] as? [[String: Any]])
        #expect(changes.allSatisfy { ($0["base_rev"] as? NSNumber)?.int64Value == 0 })
    }

    @Test func serverValueWinsOverLocalOnFirstUse() async throws {
        let server = ShpindexPrefsFakeServer()
        await server.serverSet("reader.theme", .string("sepia"))
        let phone = PrefsHarness(server: server, account: nil)
        setTheme(.paper)(phone.defaults)
        phone.engine.accountDidSignIn("acct")
        try await phone.sync()
        #expect(await server.value("reader.theme") == .string("sepia"))
        phone.engine.applyStaged(reason: .foreground)
        #expect(phone.local("reader.theme") == .string("sepia"))
    }

    @Test func secondDeviceSeesFirstDevicesChange() async throws {
        let server = ShpindexPrefsFakeServer()
        let phone = PrefsHarness(server: server, device: "phone-1")
        let tablet = PrefsHarness(server: server, device: "ipad-1", deviceType: .tablet)
        try await phone.sync()
        try await tablet.sync()
        phone.edit(setTheme(.sepia))
        phone.edit(setFontSize(28))
        try await phone.sync()
        await tablet.pullFeed()
        tablet.engine.applyStaged(reason: .foreground)
        #expect(tablet.local("reader.theme") == .string("sepia"))
        #expect(tablet.local("reader.font_size") == .int(17))
    }

    @Test func feedRowDecodes() throws {
        let json = """
        {"changes": [
          {"type": "pref", "id": "b4d2", "rev": 3108, "deleted": false,
           "data": {"key": "reader.theme", "scope": "global", "value": "dark", "updated_at": "2026-12-10T09:05:00Z"}},
          {"type": "pref", "id": "77c0", "rev": 3109, "deleted": true,
           "data": {"key": "reader.font_size", "scope": "device_type:phone"}},
          {"type": "book", "id": "x", "rev": 3110, "deleted": false, "data": {}}
        ], "cursor": "c", "epoch": "k3J9", "tenant_id": "t", "has_more": false, "head_rev": 3110}
        """
        let response = try JSONDecoder().decode(ShpindexSyncChangesResponse.self, from: Data(json.utf8))
        let rows = response.changes.compactMap { $0.toPulledPref() }
        #expect(rows == [
            ShpindexPulledPref(key: "reader.theme", scope: "global", rev: 3108, deleted: false, value: .string("dark")),
            ShpindexPulledPref(key: "reader.font_size", scope: "device_type:phone", rev: 3109, deleted: true, value: nil),
        ])
    }

    @Test func oversizedOrMalformedRowsAreDropped() {
        var state = ShpindexPrefsState()
        let big = ShpindexJSONValue.string(String(repeating: "x", count: 5_000))
        let rows = [
            ShpindexPulledPref(key: "reader.theme", scope: "global", rev: 1, deleted: false, value: big),
            ShpindexPulledPref(key: "BAD", scope: "global", rev: 1, deleted: false, value: .int(1)),
            ShpindexPulledPref(key: "reader.theme", scope: "device_type:", rev: 1, deleted: false, value: .int(1)),
            ShpindexPulledPref(key: "reader.theme", scope: "global", rev: 1, deleted: false, value: .null),
        ]
        for row in rows {
            let applied = state.applyPulled(row)
            #expect(!applied)
        }
        #expect(state.entries.isEmpty)
    }

    @Test func stateIsPartitionedPerAccount() async throws {
        let server = ShpindexPrefsFakeServer()
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        phone.edit(setTheme(.sepia))
        phone.engine.setAccount("other")
        #expect(phone.engine.state.pendingChanges().isEmpty)
        phone.engine.setAccount("acct")
        #expect(phone.engine.state.pendingChanges().count == 1)
    }
}

// MARK: - Review #119 fixes

@Suite("Prefs sync — review #119")
@MainActor
struct ShpindexPrefsReviewFixTests {
    @Test(.timeLimit(.minutes(1)))
    func lossyListSkipsUndecodableRowsAndTerminates() throws {
        let json = """
        {"prefs": [
          {"key": "reader.theme", "scope": "global", "rev": 1, "deleted": false, "value": 1e400},
          {"key": "reader.show_clock", "scope": "global", "rev": "two", "deleted": false, "value": true},
          7, "x", null,
          {"key": "reader.show_clock", "scope": "global", "rev": 3, "deleted": false, "value": false}
        ], "epoch": "e", "head_rev": 3}
        """
        // Either the document is refused outright or the bad rows are skipped;
        // what must never happen is an endless loop.
        if let decoded = try? JSONDecoder().decode(ShpindexPrefsGetResponse.self, from: Data(json.utf8)) {
            #expect(decoded.prefs.items.contains { $0.key == "reader.show_clock" && $0.rev == 3 })
            #expect(!decoded.prefs.items.contains { $0.rev == 1 || $0.value == .string("two") })
        }
        let mixed = """
        {"prefs": [7, {"key": "reader.theme", "scope": "global", "rev": 4, "deleted": false, "value": "sepia"}, {"bad": []}]}
        """
        let decoded = try JSONDecoder().decode(ShpindexPrefsGetResponse.self, from: Data(mixed.utf8))
        #expect(decoded.prefs.items.map(\.rev) == [4])
    }

    @Test func accountSwitchNeverUploadsAnotherAccountsValues() async throws {
        let serverA = ShpindexPrefsFakeServer()
        await serverA.serverSet("reader.theme", .string("sepia"))
        await serverA.serverSet("library.sort", .string("addedAt"))
        let phone = PrefsHarness(server: serverA, account: "acct-a")
        try await phone.sync()
        phone.engine.applyStaged(reason: .foreground)
        #expect(phone.local("reader.theme") == .string("sepia"))

        // Sign out of A: A's settings leave with it, and are not recorded as edits.
        phone.engine.accountDidSignOut()
        #expect(phone.local("reader.theme") == .string(ReaderThemeV2.default.rawValue))
        #expect(phone.local("library.sort") == .string(LibrarySortOrder.title.rawValue))
        phone.engine.setAccount("acct-a")
        #expect(phone.engine.state.pendingChanges().isEmpty, "the reset is not an edit of A")
        phone.engine.setAccount(nil)

        // Sign in to B, whose server is empty.
        let serverB = ShpindexPrefsFakeServer()
        let httpB = ShpindexPrefsHTTP(baseURL: URL(string: "https://b.test")!, token: "t",
                                      transport: ShpindexPrefsFakeTransport(server: serverB, device: "phone-1"))
        phone.engine.accountDidSignIn("acct-b")
        try await phone.engine.syncBeforePull(httpB)
        #expect(await serverB.patchCount == 0, "A's applied values must not seed B")
        #expect(await serverB.value("reader.theme") == nil)

        // A real edit while signed in to B still syncs.
        phone.edit(setFontSize(28))
        try await phone.engine.syncBeforePull(httpB)
        #expect(await serverB.sentKeys == ["reader.font_size"])
    }

    @Test func sameAccountMayStillSeedItsOwnValues() async throws {
        let server = ShpindexPrefsFakeServer()
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        // Sync off, a local change, sync back on: first use runs again for the
        // same account, and its own value (never on the server) is uploaded.
        phone.edit { $0.set(false, forKey: ShpindexPrefsSync.enabledKey) }
        phone.edit(setTheme(.sepia))
        phone.edit { $0.set(true, forKey: ShpindexPrefsSync.enabledKey) }
        try await phone.sync()
        #expect(await server.value("reader.theme") == .string("sepia"))
    }

    @Test func unreadableServerValueIsNotOverwrittenOnSignIn() async throws {
        let server = ShpindexPrefsFakeServer()
        await server.serverSet("reader.theme", .string("neon-from-a-newer-app"))
        let phone = PrefsHarness(server: server, account: nil)
        setTheme(.paper)(phone.defaults)
        phone.engine.accountDidSignIn("acct")
        try await phone.sync()
        #expect(await server.value("reader.theme") == .string("neon-from-a-newer-app"))
        #expect(!(await server.sentKeys).contains("reader.theme"))
    }

    @Test func snapshotRemovalResetsAtTheNextApply() async throws {
        let server = ShpindexPrefsFakeServer()
        await server.serverSet("reader.show_clock", .bool(false))
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        phone.engine.applyStaged(reason: .foreground)
        #expect(phone.local("reader.show_clock") == .bool(false))
        // A pruned resync snapshot no longer has the entry.
        phone.engine.receiveSnapshot([], epoch: "e1", epochChanged: false)
        #expect(phone.local("reader.show_clock") == .bool(false), "not applied before the boundary")
        phone.engine.applyStaged(reason: .bookOpen)
        #expect(phone.local("reader.show_clock") == .bool(true))
    }

    @Test func snapshotRemovalFallsBackToGlobal() async throws {
        let server = ShpindexPrefsFakeServer()
        await server.serverSet("reader.font_size", scope: "global", .int(20))
        await server.serverSet("reader.font_size", scope: "device_type:phone", .int(25))
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        phone.engine.applyStaged(reason: .foreground)
        #expect(phone.local("reader.font_size") == .int(25))
        phone.engine.receiveSnapshot([
            ShpindexPulledPref(key: "reader.font_size", scope: "global", rev: await server.rev("reader.font_size")!,
                               deleted: false, value: .int(20)),
        ], epoch: "e1", epochChanged: false)
        phone.engine.applyStaged(reason: .foreground)
        #expect(phone.local("reader.font_size") == .int(20))
    }

    @Test func resetToDefaultSendsNull() async throws {
        let server = ShpindexPrefsFakeServer()
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        phone.edit(setFontSize(25))
        try await phone.sync()
        #expect(await server.value("reader.font_size", scope: "device_type:phone") == .int(25))
        phone.edit(setFontSize(TypographySettings.defaultFontSize))   // the slider's reset
        try await phone.sync()
        let change = try #require((try await patchBody(server))["changes"] as? [[String: Any]]).first
        #expect(change?["value"] is NSNull)
        #expect(await server.value("reader.font_size", scope: "device_type:phone") == nil)
        #expect(await server.rev("reader.font_size", scope: "device_type:phone") != nil, "a tombstone, not nothing")
    }

    @Test func globalKeyReadsOwnDeviceOverrideFirst() async throws {
        let server = ShpindexPrefsFakeServer()
        await server.serverSet("reader.theme", scope: "global", .string("sepia"))
        await server.serverSet("reader.theme", scope: "device_type:phone", .string("paper"))
        await server.serverSet("reader.theme", scope: "device_type:tablet", .string("photo"))
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        phone.engine.applyStaged(reason: .foreground)
        #expect(phone.local("reader.theme") == .string("paper"))
        let tablet = PrefsHarness(server: server, device: "ipad-1", deviceType: .tablet)
        try await tablet.sync()
        tablet.engine.applyStaged(reason: .foreground)
        #expect(tablet.local("reader.theme") == .string("photo"))
    }
}

// MARK: - Review #119 round 2

@Suite("Prefs sync — review #119 round 2")
@MainActor
struct ShpindexPrefsReviewRound2Tests {
    @Test func signInToAnotherAccountResetsThePreviousAccountsValues() async throws {
        let serverA = ShpindexPrefsFakeServer()
        await serverA.serverSet("reader.theme", .string("sepia"))
        let phone = PrefsHarness(server: serverA, account: "acct-a")
        try await phone.sync()
        phone.engine.applyStaged(reason: .foreground)
        phone.edit(setFontSize(28))
        #expect(phone.local("reader.font_size") == .int(28))

        // Rejected token, then a different account signs in (no sign-out step).
        let serverB = ShpindexPrefsFakeServer()
        await serverB.serverSet("library.view_mode", .string("list"))
        let httpB = ShpindexPrefsHTTP(baseURL: URL(string: "https://b.test")!, token: "t",
                                      transport: ShpindexPrefsFakeTransport(server: serverB, device: "phone-1"))
        phone.engine.accountDidSignIn("acct-b")
        #expect(phone.local("reader.theme") == .string(ReaderThemeV2.default.rawValue))
        #expect(phone.local("reader.font_size") == .int(17))
        try await phone.engine.syncBeforePull(httpB)
        #expect(await serverB.patchCount == 0)
        phone.engine.applyStaged(reason: .foreground)
        #expect(phone.local("library.view_mode") == .string("list"), "B's own settings apply")
        #expect(phone.local("reader.theme") == .string(ReaderThemeV2.default.rawValue))
    }

    @Test func signingInAgainToTheSameAccountKeepsItsValues() async throws {
        let server = ShpindexPrefsFakeServer()
        await server.serverSet("reader.theme", .string("sepia"))
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        phone.engine.applyStaged(reason: .foreground)
        phone.engine.accountDidSignIn("acct")
        #expect(phone.local("reader.theme") == .string("sepia"))
    }

    @Test func resetOfADeviceOverrideAppliesTheGlobalFallbackLater() async throws {
        let server = ShpindexPrefsFakeServer()
        await server.serverSet("reader.font_size", scope: "global", .int(20))
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        phone.engine.applyStaged(reason: .foreground)
        #expect(phone.local("reader.font_size") == .int(20))
        phone.edit(setFontSize(25))
        try await phone.sync()
        phone.edit(setFontSize(TypographySettings.defaultFontSize))   // reset the phone override
        try await phone.sync()
        #expect(await server.value("reader.font_size", scope: "device_type:phone") == nil)
        // Not mid-read: the slider shows the reset until the next boundary.
        phone.bookOpen = true
        #expect(!phone.engine.applyStaged(reason: .foreground))
        #expect(phone.local("reader.font_size") == .int(17))
        phone.bookOpen = false
        phone.engine.applyStaged(reason: .bookOpen)
        #expect(phone.local("reader.font_size") == .int(20), "matches what other phones resolve")
        #expect(phone.engine.state.pendingChanges().isEmpty, "applying the fallback is not an edit")
    }

    @Test func tombstonesArePrunedOnceApplied() async throws {
        let server = ShpindexPrefsFakeServer()
        await server.serverSet("reader.show_clock", .bool(false))
        await server.serverSet("reader.show_time_left", .bool(true))
        let phone = PrefsHarness(server: server)
        try await phone.sync()
        phone.engine.applyStaged(reason: .foreground)

        // Removed by a snapshot: tombstone until applied, then gone.
        phone.engine.receiveSnapshot([], epoch: "e1", epochChanged: false)
        #expect(phone.engine.state.entries.count == 2)
        phone.engine.applyStaged(reason: .foreground)
        #expect(phone.local("reader.show_clock") == .bool(true))
        #expect(phone.engine.state.entries.isEmpty)

        // A pulled tombstone is pruned after apply too (the feed cursor moves on).
        var cursor = await server.headRev
        await server.serverSet("reader.show_clock", .bool(false))
        await phone.pullFeed(since: cursor)
        phone.engine.applyStaged(reason: .foreground)
        cursor = await server.headRev
        await server.serverSet("reader.show_clock", nil)
        await phone.pullFeed(since: cursor)
        phone.engine.applyStaged(reason: .foreground)
        #expect(phone.local("reader.show_clock") == .bool(true))
        #expect(phone.engine.state.entries.isEmpty)
    }

    @Test func manySnapshotRemovalsNeverAccumulate() {
        var state = ShpindexPrefsState()
        for round in 0..<5 {
            let rows = (0..<300).map {
                ShpindexPulledPref(key: "x.k\(round)_\($0)", scope: "global", rev: Int64(round * 1000 + $0 + 1),
                                   deleted: false, value: .int(1))
            }
            state.replaceAll(with: rows, epoch: "e")
            state.pruneTombstones(for: state.staged)
            state.staged.removeAll()
        }
        #expect(state.entries.count == 300)
    }
}

// MARK: - Task 0119 review: upgrade seeding and the value-size limit

@Suite("Prefs sync — tts keys (0119)")
@MainActor
struct ShpindexPrefsTTSTests {
    /// Makes the saved state look like the previous release's (no seededKeys).
    fileprivate static func forgetSeededKeys(_ phone: PrefsHarness) throws {
        let stateKey = ShpindexPrefsSync.stateKeyPrefix + "acct"
        let data = try #require(phone.stateDefaults.data(forKey: stateKey))
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["seededKeys"] = nil
        phone.stateDefaults.set(try JSONSerialization.data(withJSONObject: json), forKey: stateKey)
    }

    /// Saved state from before `seededKeys` existed, with local tts values that
    /// were set while the keys were not yet in the catalog.
    @Test func upgradeSeedsNewKeysOnceForAnAccountThatAlreadySynced() async throws {
        let phone = PrefsHarness()
        try await phone.sync()
        phone.defaults.set(Float(0.7), forKey: TTSPreferences.rateKey)
        phone.defaults.set(["en": "voice.a"], forKey: TTSPreferences.voicesKey)
        // Make the saved state look like the previous release's.
        try Self.forgetSeededKeys(phone)
        phone.engine.setAccount(nil)
        phone.engine.setAccount("acct")
        try await phone.sync()
        #expect(await phone.server.value("tts.rate") == .double(0.7))
        #expect(await phone.server.value("tts.voices", scope: "device_type:phone") == .object(["en": .string("voice.a")]))
    }

    @Test func upgradeAdoptsAServerValueInsteadOfOverwritingIt() async throws {
        let phone = PrefsHarness()
        try await phone.sync()
        phone.defaults.set(Float(0.7), forKey: TTSPreferences.rateKey)
        await phone.server.serverSet("tts.rate", .double(0.3))
        try Self.forgetSeededKeys(phone)
        phone.engine.setAccount(nil)
        phone.engine.setAccount("acct")
        try await phone.sync()
        #expect(await phone.server.value("tts.rate") == .double(0.3))
    }

    @Test func upgradeAppliesAServerRowAnOlderAppCachedWithoutApplying() async throws {
        let phone = PrefsHarness()
        try await phone.sync()
        await phone.server.serverSet("tts.rate", .double(0.3))
        await phone.pullFeed()
        phone.engine.applyStaged(reason: .bookOpen)
        // Older app: row cached at its revision, local value never written.
        phone.defaults.set(Float(0.7), forKey: TTSPreferences.rateKey)
        try Self.forgetSeededKeys(phone)
        phone.engine.setAccount(nil)
        phone.engine.setAccount("acct")
        try await phone.sync()
        phone.engine.applyStaged(reason: .bookOpen)
        #expect(phone.defaults.float(forKey: TTSPreferences.rateKey) == 0.3)
        #expect(await phone.server.value("tts.rate") == .double(0.3))
    }

    @Test func oversizedLocalVoiceMapIsTrimmedForTheWireButKeptLocally() throws {
        let defaults = UserDefaults(suiteName: "tts.\(UUID().uuidString)")!
        let voices = try #require(ShpindexPrefCatalog.descriptor(for: "tts.voices"))
        let long = String(repeating: "x", count: 256)
        let local = Dictionary(uniqueKeysWithValues: (0..<20).map { (String(format: "l%02d", $0), long) })
        defaults.set(local, forKey: TTSPreferences.voicesKey)
        let wire = voices.read(defaults)
        #expect(wire.encodedSize <= ShpindexPrefsState.maxValueBytes)
        guard case .object(let fields) = wire else { Issue.record("not an object"); return }
        #expect(!fields.isEmpty && fields.count < 20)
        #expect(voices.validate(wire) != nil)
        #expect((defaults.dictionary(forKey: TTSPreferences.voicesKey) as? [String: String])?.count == 20)
    }

    @Test func voiceMapAtTheLimitIsAcceptedAndOneOverIsRejected() throws {
        let voices = try #require(ShpindexPrefCatalog.descriptor(for: "tts.voices"))
        let long = String(repeating: "x", count: 256)
        var fields: [String: ShpindexJSONValue] = [:]
        var index = 0
        while true {
            fields[String(format: "l%02d", index)] = .string(long)
            if ShpindexJSONValue.object(fields).encodedSize > ShpindexPrefsState.maxValueBytes { break }
            index += 1
        }
        #expect(voices.validate(.object(fields)) == nil)
        fields[String(format: "l%02d", index)] = nil
        #expect(voices.validate(.object(fields)) != nil)
    }
}
