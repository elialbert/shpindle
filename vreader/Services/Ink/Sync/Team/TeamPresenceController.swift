// Purpose: Per-reader owner of teammate presence (task 0016). Resolves the
// book's server id, builds the polling model over the signed-in account and
// turns the model's snapshot into what the bottom chrome draws. Honours the
// local "Show teammate presence" setting.
//
// @coordinates-with: ShpindexTeamPresenceModel.swift, TeamPresenceLifecycle.swift

import Foundation
import Observation

@MainActor
@Observable
final class TeamPresenceController {
    /// Local display setting. Absent means on.
    static let enabledKey = "shpindex.showTeammatePresence"

    static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? true
    }

    private(set) var model: ShpindexTeamPresenceModel?
    @ObservationIgnored private(set) var currentHref: String?
    @ObservationIgnored private var attachedKey: String?

    func noteLocation(href: String) {
        currentHref = href
        model?.noteActivity()
    }

    /// Wires polling for `fingerprint` when signed in and the book is on the server.
    func attach(sync: ShpindexSyncCoordinator?, store: PersistenceActor?, fingerprint: DocumentFingerprint) async {
        guard let sync, let store, sync.libraryAccount != nil else { detach(); return }
        let key = fingerprint.canonicalKey
        if attachedKey == key, model != nil { return }
        guard let bookId = await store.shpindexServerBookId(
            fingerprintKey: key, fileSha256: fingerprint.contentSHA256) else { detach(); return }
        let source = Self.source(sync: sync, bookId: bookId)
        model?.stop()
        model = ShpindexTeamPresenceModel(source: source)
        attachedKey = key
    }

    func detach() {
        model?.stop()
        model = nil
        attachedKey = nil
    }

    /// Run or pause polling. Never polls when the setting is off.
    func setActive(_ active: Bool, defaults: UserDefaults = .standard) {
        if active, Self.isEnabled(defaults) { model?.start() } else { model?.stop() }
    }

    func chromeState(
        totalProgression: Double, visible: [String: ClosedRange<Double>]?, defaults: UserDefaults = .standard
    ) -> TeammateChromeState {
        guard let model else { return TeammateChromeState() }
        let enabled = Self.isEnabled(defaults)
        return TeammateChromeState(
            markers: TeammatePlacement.markers(for: model.snapshot, enabled: enabled),
            onPage: TeammatePlacement.onCurrentPage(
                snapshot: model.snapshot, enabled: enabled, currentHref: currentHref,
                currentTotalProgression: totalProgression, visible: visible))
    }

    private static func source(sync: ShpindexSyncCoordinator, bookId: String) -> ShpindexTeamPresenceModel.Source {
        @Sendable func get(_ path: String) async throws -> Data {
            let session = await sync.librarySession
            let response = try await sync.readLibrary(session: session, path: path)
            guard response.statusCode == 200, response.body.count <= 1_048_576 else {
                throw ShpindexSyncError.httpError(statusCode: response.statusCode, message: "")
            }
            return response.body
        }
        return .init(
            members: {
                guard let list = ShpindexTeamWire.members(from: try await get("/v1/team")) else {
                    throw ShpindexSyncError.decodingError("team")
                }
                return list
            },
            positions: {
                let path = "/v1/books/\(bookId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? bookId)/team/positions"
                guard let list = ShpindexTeamWire.positions(from: try await get(path)) else {
                    throw ShpindexSyncError.decodingError("positions")
                }
                return list
            })
    }
}
