// Purpose: Teammate presence (task 0016): wire types for `GET /v1/team` and
// `GET /v1/books/{id}/team/positions`, the colour-slot palette, progress-marker
// placement and same-page detection. Pure value logic; no I/O.
//
// @coordinates-with: ShpindexTeamPresenceModel.swift, TeammateMarkersView.swift

import Foundation

/// A teammate (never the caller) as shown in the reader.
struct TeamMember: Sendable, Equatable, Identifiable, Codable {
    let id: String
    let initial: String
    let colorSlot: Int
    /// The teammate's `username` from `GET /v1/team` (task 0105), bounded; nil when
    /// absent. Optional so team caches written before it still decode.
    var username: String? = nil

    static let maxUsernameLength = 40
}

/// A teammate's last reported position in one book.
struct TeammatePosition: Sendable, Equatable, Identifiable {
    let userId: String
    let href: String?
    let progression: Double?
    let totalProgression: Double
    var id: String { userId }
}

/// Everything the reader draws for presence. Empty means draw nothing.
struct TeamPresenceSnapshot: Sendable, Equatable {
    var members: [TeamMember] = []
    var positions: [TeammatePosition] = []
    /// Task 0099: teammates' highlights and notes for this book.
    var annotations: [TeammateAnnotation] = []
    static let empty = TeamPresenceSnapshot()

    /// Positions of known teammates only, ordered by user id for stable layout.
    var visiblePositions: [(member: TeamMember, position: TeammatePosition)] {
        let byId = Dictionary(members.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return positions.compactMap { position in
            byId[position.userId].map { ($0, position) }
        }.sorted { $0.member.id < $1.member.id }
    }
}

// MARK: - Wire parsing (untrusted server JSON: bounded, no force unwraps)

enum ShpindexTeamWire {
    static let maxMembers = 64
    static let maxPositions = 64

    /// `GET /v1/team`. Returns teammates only (`current == true` is dropped), and a
    /// solo user (no one else) gives an empty list.
    static func members(from data: Data) -> [TeamMember]? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rows = root["members"] as? [[String: Any]] else { return nil }
        return rows.prefix(maxMembers).compactMap { row in
            guard let id = row["id"] as? String, !id.isEmpty, id.utf8.count <= 128,
                  (row["current"] as? Bool) != true else { return nil }
            let name = row["username"] as? String
            let initial = (row["initial"] as? String).flatMap(firstCharacter)
                ?? name.flatMap(firstCharacter) ?? "?"
            let slot = (row["color_slot"] as? NSNumber)?.intValue ?? -1
            let username = name?.trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(TeamMember.maxUsernameLength)
            return TeamMember(
                id: id, initial: initial, colorSlot: slot,
                username: username.flatMap { $0.isEmpty ? nil : String($0) }
            )
        }
    }

    /// Task 0227: the signed-in user's own row of `GET /v1/team` (`current == true`):
    /// their badge letter and colour, as teammates see them. Nil when absent.
    static func currentMember(from data: Data) -> TeamMember? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rows = root["members"] as? [[String: Any]],
              let row = rows.prefix(maxMembers).first(where: { ($0["current"] as? Bool) == true }),
              let id = row["id"] as? String, !id.isEmpty, id.utf8.count <= 128 else { return nil }
        let name = (row["username"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(TeamMember.maxUsernameLength)
        let initial = (row["initial"] as? String).flatMap(firstCharacter)
            ?? name.flatMap { firstCharacter(String($0)) } ?? AnnotationThreads.fallbackMyInitial
        return TeamMember(
            id: id, initial: initial, colorSlot: (row["color_slot"] as? NSNumber)?.intValue ?? -1,
            username: name.flatMap { $0.isEmpty ? nil : String($0) })
    }

    static func positions(from data: Data) -> [TeammatePosition]? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rows = root["positions"] as? [[String: Any]] else { return nil }
        return rows.prefix(maxPositions).compactMap { row in
            guard let userId = row["user_id"] as? String, !userId.isEmpty else { return nil }
            let locator = row["locator"] as? [String: Any]
            let locations = locator?["locations"] as? [String: Any]
            let total = (row["total_progression"] as? NSNumber)?.doubleValue
                ?? (locations?["totalProgression"] as? NSNumber)?.doubleValue
            guard let total, total.isFinite, (0...1).contains(total) else { return nil }
            var progression = (locations?["progression"] as? NSNumber)?.doubleValue
            if let value = progression, !(value.isFinite && (0...1).contains(value)) { progression = nil }
            return TeammatePosition(
                userId: userId, href: (locator?["href"] as? String).map { String($0.prefix(2048)) },
                progression: progression, totalProgression: total
            )
        }
    }

    static func firstCharacter(_ text: String) -> String? {
        text.first(where: { !$0.isWhitespace }).map { String($0).uppercased() }
    }
}

// MARK: - Colour slots

enum TeammateColor {
    /// Booksync's canonical 8-slot palette (sync-protocol.md, `GET /v1/team`).
    static let slotHex: [UInt32] = [
        0xD97706, 0x2563EB, 0x16A34A, 0xEA580C, 0x9333EA, 0x0D9488, 0xE11D48, 0x4F46E5,
    ]
    /// A fixed secondary shade for a missing or out-of-range slot.
    static let fallbackHex: UInt32 = 0x6B7280

    static func hex(forSlot slot: Int) -> UInt32 {
        slotHex.indices.contains(slot) ? slotHex[slot] : fallbackHex
    }
}

// MARK: - Marker placement and same-page detection

/// One exact-position tick on the progress track.
struct TeammateTick: Equatable {
    let fraction: Double
    let colorSlot: Int
}

/// One chip on the progress track: one or more teammates at nearly the same place.
struct TeammateMarker: Equatable, Identifiable {
    let members: [TeamMember]
    /// 0...1 along the track (position of the first member in the cluster).
    let fraction: Double
    /// Every member's own exact position, so the track can draw one tick each
    /// even when the chips collapse. Defaults to the cluster position.
    let ticks: [TeammateTick]

    init(members: [TeamMember], fraction: Double, ticks: [TeammateTick]? = nil) {
        self.members = members
        self.fraction = fraction
        self.ticks = ticks ?? members.map { TeammateTick(fraction: fraction, colorSlot: $0.colorSlot) }
    }
    var id: String { members.map(\.id).joined(separator: ",") }
    /// "S" for one teammate, "S+2" when markers collapsed.
    var label: String {
        guard let first = members.first else { return "" }
        return members.count > 1 ? "\(first.initial)+\(members.count - 1)" : first.initial
    }
}

enum TeammatePlacement {
    /// Markers closer than this fraction of the track collapse into one chip.
    static let collapseDistance = 0.04

    /// Sorted by position; neighbours within `collapseDistance` collapse into one.
    static func markers(for snapshot: TeamPresenceSnapshot, enabled: Bool) -> [TeammateMarker] {
        guard enabled else { return [] }
        let sorted = snapshot.visiblePositions
            .map { (member: $0.member, fraction: $0.position.totalProgression) }
            .sorted { ($0.fraction, $0.member.id) < ($1.fraction, $1.member.id) }
        var clusters: [(start: Double, members: [TeamMember], ticks: [TeammateTick])] = []
        for item in sorted {
            let tick = TeammateTick(fraction: item.fraction, colorSlot: item.member.colorSlot)
            if let last = clusters.last, item.fraction - last.start < collapseDistance {
                clusters[clusters.count - 1].members.append(item.member)
                clusters[clusters.count - 1].ticks.append(tick)
            } else {
                clusters.append((item.fraction, [item.member], [tick]))
            }
        }
        return clusters.map { TeammateMarker(members: $0.members, fraction: $0.start, ticks: $0.ticks) }
    }

    /// Whole-book fallback tolerance when the page range is unknown (about one page).
    static let samePageTotalTolerance = 0.004
    /// Edge slack for page ranges computed from scroll offsets.
    static let rangeSlack = 0.001

    /// Teammates on the page the reader is showing. `visible` maps resource href to
    /// the visible progression range; without it the whole-book distance decides.
    static func onCurrentPage(
        snapshot: TeamPresenceSnapshot, enabled: Bool, currentHref: String?,
        currentTotalProgression: Double, visible: [String: ClosedRange<Double>]?
    ) -> [TeamMember] {
        guard enabled else { return [] }
        return snapshot.visiblePositions.filter { _, position in
            if let href = position.href, let currentHref, let progression = position.progression,
               let range = visible?[currentHref] {
                return href == currentHref
                    && range.lowerBound - rangeSlack <= progression
                    && progression <= range.upperBound + rangeSlack
            }
            return abs(position.totalProgression - currentTotalProgression) <= samePageTotalTolerance
        }.map(\.member)
    }
}
