// Purpose: Describes whether a Book row's file bytes are available locally.
// Persisted on Book as a raw String (matching the Book.format pattern); typed
// at the API surface.
//
// Key decisions:
// - Stored as raw String on @Model Book — SwiftData's enum encoding is
//   brittle; raw String matches existing patterns and migrations.
// - The app only ever writes `.local` now. The other cases remain so rows
//   persisted by older builds still decode; they show as missing their file.
//
// @coordinates-with: Book.swift (raw String column), BookImporter.swift,
//   BookRowView.swift, LibraryView.swift

import Foundation

/// File-presence state for a Book row in the library.
public enum BookFileState: String, Sendable, Codable, CaseIterable, Equatable, Hashable {
    /// Bytes are present at the sandbox URL; fingerprint was verified at import.
    case local

    /// Legacy: the row was restored without its file.
    case remoteOnly

    /// Legacy: a download was in flight when an older build last ran.
    case downloading

    /// Legacy: the last download attempt failed.
    case failed

    /// Legacy: the backup server no longer had the file.
    case missingRemote

    /// True when the book's file is on this device and can be opened.
    public var isReadable: Bool {
        self == .local
    }

    /// Chip text for a book whose file is not on this device.
    var unavailableBadgeText: String {
        self == .remoteOnly ? "Not downloaded" : "Missing"
    }

    /// Chip symbol for a book whose file is not on this device: a cloud for a book the server can
    /// serve again (task 0128), a warning for the legacy states.
    var unavailableBadgeSymbol: String {
        self == .remoteOnly ? "icloud.and.arrow.down" : "exclamationmark.triangle"
    }
}
