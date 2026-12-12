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
    /// Last-known teammate annotations, kept on disk per book.
    @ObservationIgnored var cache: TeamAnnotationCache = .standard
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
        let source = Self.source(
            sync: sync, bookId: bookId, isPDF: fingerprint.format == .pdf, cache: cache)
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

    /// Task 0099: what the reader paints as teammate annotations. Empty when the
    /// setting is off, the user is solo or nothing is known.
    func annotationDisplays(defaults: UserDefaults = .standard) -> [TeammateAnnotationDisplay] {
        #if DEBUG
        // Task 0135: the render harness paints fixed teammate quotes (no server).
        if ProcessInfo.processInfo.arguments.contains("--render-teammate-quotes") {
            let member = TeamMember(id: "render-teammate", initial: "T", colorSlot: 0)
            // Task 0164: `--render-teammate-cover` gives the first quote a note to open.
            let noted = ProcessInfo.processInfo.arguments.contains("--render-teammate-cover")
            return TestSeeder.renderTeammateQuotes.enumerated().map { index, row in
                TeammateAnnotationDisplay(
                    annotation: TeammateAnnotation(
                        id: row.id, userId: member.id, kind: .highlight, quote: row.quote,
                        note: row.note ?? (noted && index == 0 ? "Teammate note on the shared line" : nil),
                        href: "OEBPS/chapter1.xhtml", progression: nil, totalProgression: nil, page: nil,
                        textBefore: row.before, textAfter: row.after),
                    member: member)
            }
        }
        #endif
        guard let model else { return [] }
        return TeammateAnnotationPolicy.displays(for: model.snapshot, enabled: Self.isEnabled(defaults))
    }

    private static func source(
        sync: ShpindexSyncCoordinator, bookId: String, isPDF: Bool, cache: TeamAnnotationCache
    ) -> ShpindexTeamPresenceModel.Source {
        @Sendable func get(_ path: String, query: [URLQueryItem] = []) async throws -> Data {
            let session = await sync.librarySession
            let response = try await sync.readLibrary(session: session, path: path, query: query)
            guard response.statusCode == 200, response.body.count <= 1_048_576 else {
                throw ShpindexSyncError.httpError(statusCode: response.statusCode, message: "")
            }
            return response.body
        }
        let encodedId = bookId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? bookId
        return .init(
            members: {
                guard let list = ShpindexTeamWire.members(from: try await get("/v1/team")) else {
                    throw ShpindexSyncError.decodingError("team")
                }
                return list
            },
            positions: {
                let path = "/v1/books/\(encodedId)/team/positions"
                guard let list = ShpindexTeamWire.positions(from: try await get(path)) else {
                    throw ShpindexSyncError.decodingError("positions")
                }
                return list
            },
            annotations: {
                try await ShpindexTeamWire.collectAnnotations { kind, token in
                    let path = "/v1/books/\(encodedId)/team/annotations"
                    var query = [URLQueryItem(name: "kind", value: kind), URLQueryItem(name: "limit", value: "100")]
                    if let token { query.append(URLQueryItem(name: "page_token", value: token)) }
                    guard let page = ShpindexTeamWire.annotations(from: try await get(path, query: query), fingerprintIsPDF: isPDF) else {
                        throw ShpindexSyncError.decodingError("team annotations")
                    }
                    return page
                }
            },
            loadCache: { cache.load(bookId: bookId) },
            saveCache: { cache.save($0, bookId: bookId) },
            clearCache: { cache.clear(bookId: bookId) })
    }
}
