// Purpose: Wire types for Shpindex device-library management (task 0107,
// sync-protocol.md §21.4–§21.5): the desired-state pull
// (`GET /v1/devices/{id}/library/desired`) and device reports
// (`POST /v1/devices/{id}/library/report`).
//
// Key decisions:
// - Server JSON is untrusted: unknown `desired.state` values decode as unset
//   (§14 "ignore unknown enum values"), items with a non-UUID `book_id` are
//   dropped, and pages are bounded (§21.4 D4: at most 500 items).
// - Reports are encoded with every field present, `null` included, because
//   §21.4 makes all report fields required.
//
// @coordinates-with: ShpindexDeviceLibrary.swift, ShpindexDeviceLibraryState.swift

import Foundation

/// A §21.1 residency intent. `nil` state means unset.
enum ShpindexDesiredState: String, Codable, Sendable, Equatable {
    case pinned
    case evicted
}

/// One stored intent from the desired pull.
struct ShpindexDesiredIntent: Codable, Sendable, Equatable {
    var state: ShpindexDesiredState?
    var rev: Int64
    /// The server book is soft-removed (§21.6 step 5: a pin reports `failed/book_removed`).
    var removed: Bool
}

/// One page of `GET …/library/desired`.
struct ShpindexDesiredPage: Decodable, Sendable {
    /// Largest page the client accepts (§21.4 D4 max).
    static let maxItems = 500

    struct Item: Sendable {
        let bookID: String
        let intent: ShpindexDesiredIntent
    }

    let deviceID: String
    let tenantID: String
    let epoch: String
    let headRev: Int64
    let items: [Item]
    let nextPageToken: String?

    private enum CodingKeys: String, CodingKey {
        case items, epoch
        case deviceID = "device_id"
        case tenantID = "tenant_id"
        case headRev = "head_rev"
        case nextPageToken = "next_page_token"
    }

    private struct RawItem: Decodable {
        struct Desired: Decodable {
            let state: String?
            let rev: Int64
        }

        let bookID: String
        let removed: Bool?
        let desired: Desired

        private enum CodingKeys: String, CodingKey {
            case removed, desired
            case bookID = "book_id"
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = try container.decode(String.self, forKey: .deviceID)
        tenantID = try container.decode(String.self, forKey: .tenantID)
        epoch = try container.decode(String.self, forKey: .epoch)
        headRev = try container.decode(Int64.self, forKey: .headRev)
        nextPageToken = try container.decodeIfPresent(String.self, forKey: .nextPageToken)
        let raw = try container.decode([RawItem].self, forKey: .items)
        guard raw.count <= Self.maxItems, headRev >= 0, !epoch.isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .items, in: container, debugDescription: "Desired page out of bounds"
            )
        }
        items = raw.compactMap { item in
            guard let id = UUID(uuidString: item.bookID), item.desired.rev >= 0 else { return nil }
            let state = item.desired.state.flatMap(ShpindexDesiredState.init(rawValue:))
            return Item(
                bookID: id.uuidString.lowercased(),
                intent: ShpindexDesiredIntent(state: state, rev: item.desired.rev, removed: item.removed ?? false)
            )
        }
    }
}

/// §21.5 report outcomes.
enum ShpindexReportOutcome: String, Codable, Sendable, Equatable {
    case downloaded, evicted, failed, skipped, observed
}

/// §21.5 D7 reason codes for `failed` and `skipped`.
enum ShpindexReportReason: String, Codable, Sendable, Equatable {
    // failed
    case networkError = "network_error"
    case storageFull = "storage_full"
    case checksumMismatch = "checksum_mismatch"
    case bookRemoved = "book_removed"
    case fileUnavailable = "file_unavailable"
    case ioError = "io_error"
    // skipped
    case localOnly = "local_only"
    case unsyncedData = "unsynced_data"
    case bookInUse = "book_in_use"
    case intentChanged = "intent_changed"
}

/// One observation in a report. `opID` and `observationSeq` are fixed when the
/// item enters the outbox, so a retry resends it unchanged (§21.6 step 7).
struct ShpindexReportItem: Codable, Sendable, Equatable {
    let opID: UUID
    let bookID: String
    let observationSeq: Int64
    let present: Bool
    let fileSHA256: String?
    let desiredRev: Int64
    let outcome: ShpindexReportOutcome
    let reason: ShpindexReportReason?

    private enum CodingKeys: String, CodingKey {
        case present, outcome, reason
        case opID = "op_id"
        case bookID = "book_id"
        case observationSeq = "observation_seq"
        case fileSHA256 = "file_sha256"
        case desiredRev = "desired_rev"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(opID.uuidString.lowercased(), forKey: .opID)
        try container.encode(bookID, forKey: .bookID)
        try container.encode(observationSeq, forKey: .observationSeq)
        try container.encode(present, forKey: .present)
        try container.encode(fileSHA256, forKey: .fileSHA256)
        try container.encode(desiredRev, forKey: .desiredRev)
        try container.encode(outcome, forKey: .outcome)
        try container.encode(reason, forKey: .reason)
    }
}

/// The write context a report is bound to (§21.4: epoch and tenant of a completed read).
struct ShpindexLibraryContext: Codable, Sendable, Equatable {
    let epoch: String
    let tenantID: String
}

struct ShpindexReportRequest: Encodable {
    let epoch: String
    let tenantID: String
    let items: [ShpindexReportItem]

    private enum CodingKeys: String, CodingKey {
        case epoch, items
        case tenantID = "tenant_id"
    }
}

struct ShpindexReportResponse: Decodable {
    struct Result: Decodable {
        let opID: String?
        let status: String
        let observationSeq: Int64?
        let error: ShpindexProblemBody?

        private enum CodingKeys: String, CodingKey {
            case status, error
            case opID = "op_id"
            case observationSeq = "observation_seq"
        }
    }

    let results: [Result]
}
