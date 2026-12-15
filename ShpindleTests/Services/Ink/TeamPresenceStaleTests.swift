// Purpose: Task 0220 — teammate badges stale or missing. Payloads are shaped
// like prod's answers for The Broken Earth on 2026-12-14 (ids shortened).

import Foundation
import os
import Testing
@testable import Shpindle

@MainActor
@Suite("Team presence stale (task 0220)")
struct TeamPresenceStaleTests {
    nonisolated static let eliId = "6f1c2d3e-0000-4000-8000-00000000e011"
    nonisolated static let saraId = "0a9b8c7d-0000-4000-8000-00000000500a"

    /// `GET /v1/team` as Sara's phone gets it.
    nonisolated static let rosterForSara = #"""
    {"tenant_id":"t","name":"home","members":[
     {"id":"\#(eliId)","username":"eli","initial":"E","color_slot":3,"current":false},
     {"id":"\#(saraId)","username":"sara","initial":"S","color_slot":5,"current":true}]}
    """#

    /// Eli's prod row: the locator has `position` and `totalProgression` but no `progression`.
    nonisolated static let positionsForSara = #"""
    {"book_id":"8469df4e-6c96-4568-a453-627d362fa040","positions":[
     {"user_id":"\#(eliId)","locator":{"href":"c02_chapter007.xhtml","type":"application/xhtml+xml",
      "title":"6","locations":{"position":451,"totalProgression":0.4257}},
      "total_progression":0.4257,"file_sha256":"423a5123","updated_at":"2026-12-12T12:14:05Z"}]}
    """#

    nonisolated static func source(roster: String, positions: @escaping @Sendable () -> String) -> ShpindexTeamPresenceModel.Source {
        .init(
            members: { try #require(ShpindexTeamWire.members(from: Data(roster.utf8))) },
            positions: { try #require(ShpindexTeamWire.positions(from: Data(positions().utf8))) })
    }

    @Test func teammateWithoutLocatorProgressionStillGetsABadge() async {
        let model = ShpindexTeamPresenceModel(source: Self.source(roster: Self.rosterForSara) { Self.positionsForSara })
        await model.pollOnce()
        let markers = TeammatePlacement.markers(for: model.snapshot, enabled: true)
        #expect(markers.map(\.label) == ["E"])
        #expect(markers.first?.fraction == 0.4257)
    }

    /// Eli's phone: Sara's badge must follow her server position from one poll to the next.
    @Test func staleBadgeMovesOnTheNextPoll() async {
        let rosterForEli = Self.rosterForSara
            .replacingOccurrences(of: #""current":false"#, with: #""current":"x""#)
            .replacingOccurrences(of: #""current":true"#, with: #""current":false"#)
            .replacingOccurrences(of: #""current":"x""#, with: #""current":true"#)
        let total = Box(0.41)
        let model = ShpindexTeamPresenceModel(source: Self.source(roster: rosterForEli) {
            Self.row(user: Self.saraId, total: total.value)
        })
        await model.pollOnce()
        #expect(TeammatePlacement.markers(for: model.snapshot, enabled: true).map(\.fraction) == [0.41])
        total.value = 0.4548
        await model.pollOnce()
        let markers = TeammatePlacement.markers(for: model.snapshot, enabled: true)
        #expect(markers.map(\.label) == ["S"])
        #expect(markers.map(\.fraction) == [0.4548])
    }

    /// A teammate whose first position lands after the first fetch shows on the next poll,
    /// and one missing from the first roster is picked up by refetching it.
    @Test func teammateAppearingAfterTheFirstFetchGetsABadge() async {
        let rosterCalls = Box(0)
        let eliPresent = Box(false)
        let model = ShpindexTeamPresenceModel(source: .init(
            members: {
                rosterCalls.value += 1
                // The first roster predates Eli joining the team.
                let roster = rosterCalls.value == 1
                    ? #"{"members":[{"id":"\#(Self.saraId)","initial":"S","color_slot":5,"current":true},{"id":"m","initial":"M","color_slot":1}]}"#
                    : Self.rosterForSara
                return try #require(ShpindexTeamWire.members(from: Data(roster.utf8)))
            },
            positions: {
                let json = eliPresent.value ? Self.positionsForSara : #"{"positions":[]}"#
                return try #require(ShpindexTeamWire.positions(from: Data(json.utf8)))
            }))
        await model.pollOnce()
        #expect(TeammatePlacement.markers(for: model.snapshot, enabled: true).isEmpty)
        eliPresent.value = true
        await model.pollOnce()  // Eli's row names a user the roster lacks: roster is refetched next.
        await model.pollOnce()
        #expect(rosterCalls.value == 2)
        #expect(TeammatePlacement.markers(for: model.snapshot, enabled: true).map(\.label) == ["E"])
    }

    /// Offline: the last known badge stays; nothing is cleared.
    @Test func offlineKeepsTheLastBadge() async {
        let offline = Box(false)
        let model = ShpindexTeamPresenceModel(source: .init(
            members: { try #require(ShpindexTeamWire.members(from: Data(Self.rosterForSara.utf8))) },
            positions: {
                if offline.value { throw URLError(.notConnectedToInternet) }
                return try #require(ShpindexTeamWire.positions(from: Data(Self.positionsForSara.utf8)))
            }))
        await model.pollOnce()
        offline.value = true
        await model.pollOnce()
        #expect(TeammatePlacement.markers(for: model.snapshot, enabled: true).map(\.label) == ["E"])
    }

    nonisolated static func row(user: String, total: Double) -> String {
        #"{"positions":[{"user_id":"\#(user)","locator":{"href":"c02_chapter009.xhtml","locations":{"totalProgression":\#(total)}},"total_progression":\#(total)}]}"#
    }
}

/// Mutable test state shared with the model's `@Sendable` source closures.
private final class Box<Value: Sendable>: Sendable {
    private let lock: OSAllocatedUnfairLock<Value>
    init(_ value: Value) { lock = OSAllocatedUnfairLock(initialState: value) }
    var value: Value {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }
}
