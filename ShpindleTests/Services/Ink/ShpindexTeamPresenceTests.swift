import Foundation
import Testing
@testable import Shpindle

@Suite("Teammate presence (task 0016)")
struct ShpindexTeamPresenceTests {
    static let sara = TeamMember(id: "b", initial: "S", colorSlot: 4)
    static let max = TeamMember(id: "c", initial: "M", colorSlot: 1)

    static func snapshot(_ rows: [(TeamMember, Double, String?, Double?)]) -> TeamPresenceSnapshot {
        TeamPresenceSnapshot(
            members: rows.map(\.0),
            positions: rows.map { TeammatePosition(userId: $0.0.id, href: $0.2, progression: $0.3, totalProgression: $0.1) })
    }

    @Test func parsesTeamDroppingCurrentUser() throws {
        let json = #"{"members":[{"id":"a","username":"eli","initial":"E","color_slot":1,"current":true},{"id":"b","username":"sarah","initial":"S","color_slot":4,"current":false}]}"#
        let members = try #require(ShpindexTeamWire.members(from: Data(json.utf8)))
        #expect(members == [TeamMember(id: "b", initial: "S", colorSlot: 4, username: "sarah")])
    }

    /// Task 0105: the username is kept (bounded) for the card header; blank is nil.
    @Test func usernameIsBoundedAndOptional() throws {
        let long = String(repeating: "n", count: 300)
        let json = #"{"members":[{"id":"b","username":"  \#(long) ","initial":"N","color_slot":2},{"id":"c","username":" ","initial":"C","color_slot":3},{"id":"d","initial":"D","color_slot":3}]}"#
        let members = try #require(ShpindexTeamWire.members(from: Data(json.utf8)))
        #expect(members.map(\.username) == [String(repeating: "n", count: TeamMember.maxUsernameLength), nil, nil])
        // A team cache written before the field existed still decodes.
        let old = try JSONDecoder().decode(TeamMember.self, from: Data(#"{"id":"b","initial":"S","colorSlot":4}"#.utf8))
        #expect(old == TeamMember(id: "b", initial: "S", colorSlot: 4))
    }

    @Test func soloTeamIsEmpty() throws {
        let json = #"{"members":[{"id":"a","username":"eli","initial":"E","color_slot":1,"current":true}]}"#
        #expect(try #require(ShpindexTeamWire.members(from: Data(json.utf8))).isEmpty)
    }

    @Test func parsesPositionsAndRejectsBadProgression() throws {
        let json = #"{"positions":[{"user_id":"b","locator":{"href":"c5.xhtml","locations":{"progression":0.18}},"total_progression":0.274},{"user_id":"c","total_progression":7}]}"#
        let rows = try #require(ShpindexTeamWire.positions(from: Data(json.utf8)))
        #expect(rows.count == 1)
        #expect(rows[0].totalProgression == 0.274 && rows[0].href == "c5.xhtml" && rows[0].progression == 0.18)
        #expect(ShpindexTeamWire.positions(from: Data("garbage".utf8)) == nil)
    }

    @Test func colorSlotFallsBack() {
        #expect(TeammateColor.hex(forSlot: 4) == 0x9333EA)
        #expect(TeammateColor.hex(forSlot: 99) == TeammateColor.fallbackHex)
        #expect(TeammateColor.hex(forSlot: -1) == TeammateColor.fallbackHex)
    }

    @Test func markerPlacementAndCollapse() {
        let snap = Self.snapshot([(Self.sara, 0.30, nil, nil), (Self.max, 0.31, nil, nil)])
        let far = Self.snapshot([(Self.sara, 0.30, nil, nil), (Self.max, 0.80, nil, nil)])
        let collapsed = TeammatePlacement.markers(for: snap, enabled: true)
        #expect(collapsed.count == 1 && collapsed[0].label == "S+1" && collapsed[0].fraction == 0.30)
        let apart = TeammatePlacement.markers(for: far, enabled: true)
        #expect(apart.map(\.label) == ["S", "M"] && apart.map(\.fraction) == [0.30, 0.80])
    }

    @Test func collapsedChipKeepsEachTeammatesExactTick() {
        let snap = Self.snapshot([(Self.sara, 0.60, nil, nil), (Self.max, 0.62, nil, nil)])
        let markers = TeammatePlacement.markers(for: snap, enabled: true)
        #expect(markers.count == 1 && markers[0].label == "S+1")
        #expect(markers[0].ticks.map(\.fraction) == [0.60, 0.62])
        #expect(markers[0].ticks.map(\.colorSlot) == [4, 1])
        // Each tick lands at its own exact x on a 300pt bar.
        let xs = markers[0].ticks.map { TeammateTrackGeometry.tickX(fraction: $0.fraction, width: 300) }
        #expect(abs(xs[0] - 180) <= 1 && abs(xs[1] - 186) <= 1)
    }

    @Test func unknownUserHasNoMarker() {
        let snap = TeamPresenceSnapshot(
            members: [Self.sara],
            positions: [TeammatePosition(userId: "zz", href: nil, progression: nil, totalProgression: 0.5)])
        #expect(TeammatePlacement.markers(for: snap, enabled: true).isEmpty)
    }

    @Test func sameChapterPageDetection() {
        let snap = Self.snapshot([(Self.sara, 0.27, "c5.xhtml", 0.50)])
        let visible = ["c5.xhtml": 0.48...0.52]
        #expect(TeammatePlacement.onCurrentPage(snapshot: snap, enabled: true, currentHref: "c5.xhtml",
            currentTotalProgression: 0.27, visible: visible).count == 1)
        #expect(TeammatePlacement.onCurrentPage(snapshot: snap, enabled: true, currentHref: "c5.xhtml",
            currentTotalProgression: 0.27, visible: ["c5.xhtml": 0.10...0.14]).isEmpty)
        #expect(TeammatePlacement.onCurrentPage(snapshot: snap, enabled: true, currentHref: "c6.xhtml",
            currentTotalProgression: 0.27, visible: ["c6.xhtml": 0.0...1.0]).isEmpty)
    }

    @Test func sameWithoutVisibleRangeFallsBackToTotalDistance() {
        let snap = Self.snapshot([(Self.sara, 0.270, nil, nil)])
        #expect(TeammatePlacement.onCurrentPage(snapshot: snap, enabled: true, currentHref: nil,
            currentTotalProgression: 0.272, visible: nil).count == 1)
        #expect(TeammatePlacement.onCurrentPage(snapshot: snap, enabled: true, currentHref: nil,
            currentTotalProgression: 0.30, visible: nil).isEmpty)
    }

    @Test func settingOffHidesEverything() {
        let snap = Self.snapshot([(Self.sara, 0.27, "c5.xhtml", 0.5)])
        #expect(TeammatePlacement.markers(for: snap, enabled: false).isEmpty)
        #expect(TeammatePlacement.onCurrentPage(snapshot: snap, enabled: false, currentHref: "c5.xhtml",
            currentTotalProgression: 0.27, visible: ["c5.xhtml": 0.4...0.6]).isEmpty)
    }

    @MainActor @Test func controllerHonoursSettingAndStartsAbsent() {
        let defaults = UserDefaults(suiteName: "team-presence-\(UUID())")!
        #expect(TeamPresenceController.isEnabled(defaults))
        defaults.set(false, forKey: TeamPresenceController.enabledKey)
        #expect(!TeamPresenceController.isEnabled(defaults))
        #expect(TeamPresenceController().chromeState(totalProgression: 0.1, visible: nil, defaults: defaults).isEmpty)
    }
}

/// Counts calls for the polling model.
actor PresenceCalls {
    var members = 0, positions = 0
    var fail = false
    func memberCall() { members += 1 }
    func positionCall() { positions += 1 }
    func setFail(_ value: Bool) { fail = value }
}

@MainActor
@Suite("Teammate polling")
struct ShpindexTeamPresenceModelTests {
    nonisolated static let sara = TeamMember(id: "b", initial: "S", colorSlot: 4)

    func model(_ calls: PresenceCalls, members: [TeamMember]) -> ShpindexTeamPresenceModel {
        ShpindexTeamPresenceModel(source: .init(
            members: { await calls.memberCall(); return members },
            positions: {
                await calls.positionCall()
                if await calls.fail { throw ShpindexSyncError.invalidHTTPResponse }
                return [TeammatePosition(userId: "b", href: nil, progression: nil, totalProgression: 0.4)]
            }))
    }

    @Test func soloUserNeverPollsPositions() async {
        let calls = PresenceCalls()
        let model = model(calls, members: [])
        await model.pollOnce()
        await model.pollOnce()
        #expect(await calls.positions == 0)
        #expect(model.snapshot == .empty)
        #expect(model.nextInterval() == ShpindexTeamPresenceModel.soloRecheckInterval)
    }

    @Test func teammateSnapshotAndActiveInterval() async {
        let calls = PresenceCalls()
        let model = model(calls, members: [Self.sara])
        await model.pollOnce()
        #expect(model.snapshot.positions.count == 1)
        #expect(await calls.members == 1)
        #expect(model.nextInterval() == ShpindexTeamPresenceModel.activeInterval)
    }

    @Test func offlineKeepsLastKnownWithoutClearing() async {
        let calls = PresenceCalls()
        let model = model(calls, members: [Self.sara])
        await model.pollOnce()
        await calls.setFail(true)
        await model.pollOnce()
        #expect(model.snapshot.positions.count == 1)
    }

    @Test func failedFirstTeamCallDoesNotBackOffAsSolo() async {
        let m = ShpindexTeamPresenceModel(source: .init(
            members: { throw ShpindexSyncError.invalidHTTPResponse },
            positions: { [] }))
        await m.pollOnce()
        #expect(m.nextInterval() == ShpindexTeamPresenceModel.activeInterval)
    }

    @Test func newTeammateDetectionDoesNotBackOffAsSolo() async {
        let m = ShpindexTeamPresenceModel(source: .init(
            members: { [Self.sara] },
            positions: { [TeammatePosition(userId: "z", href: nil, progression: nil, totalProgression: 0.2)] }))
        await m.pollOnce()
        #expect(m.nextInterval() == ShpindexTeamPresenceModel.activeInterval)
    }

    @Test func loopPollsUntilStopped() async throws {
        let calls = PresenceCalls()
        let ticks = AsyncStream<Void>.makeStream()
        let m = ShpindexTeamPresenceModel(
            source: .init(members: { [Self.sara] }, positions: { await calls.positionCall(); return [] }),
            delay: { _ in try await Task.sleep(for: .milliseconds(5)); ticks.continuation.yield() })
        m.start()
        #expect(m.isPolling)
        var seen = 0
        for await _ in ticks.stream { seen += 1; if seen == 3 { break } }
        m.stop()
        #expect(!m.isPolling)
        #expect(await calls.positions >= 3)
    }
}
