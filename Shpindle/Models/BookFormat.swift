// Purpose: Defines the book formats the library knows about.
// `.txt` and `.md` are retired (task 0032): they can't be imported or read, but
// the cases stay so persisted, synced and backed-up rows still decode.
//
// @coordinates-with: FormatCapabilities.swift — `capabilities` convenience property

import Foundation

/// Document formats a library row can carry.
enum BookFormat: String, Codable, Hashable, Sendable, CaseIterable {
    case epub
    case pdf
    case txt
    case md
    case azw3

    /// Formats that can be imported.
    static var importableFormats: [BookFormat] {
        [.epub, .pdf, .azw3]
    }

    /// Whether this format is importable.
    var isImportableV1: Bool {
        Self.importableFormats.contains(self)
    }

    /// True for the extensions of Kindle files, which only Shpindex can read (task 0033).
    static func isKindleExtension(_ ext: String) -> Bool {
        BookFormat.azw3.fileExtensions.contains(ext.lowercased())
    }

    /// Common file extensions for this format.
    var fileExtensions: [String] {
        switch self {
        case .epub: return ["epub"]
        case .pdf: return ["pdf"]
        case .txt: return ["txt", "text"]
        case .md: return ["md", "markdown"]
        case .azw3: return ["azw3", "azw", "mobi", "prc"]
        }
    }

    /// Default capabilities for this format (assumes simple EPUB).
    var capabilities: FormatCapabilities {
        FormatCapabilities.capabilities(for: self)
    }

    /// Whether the given file extension belongs to any importable BookFormat.
    /// Case-insensitive. Leading dots are stripped (so both "epub" and ".epub"
    /// match). Returns false for empty input or any extension we don't handle.
    ///
    /// Used by `FileURLImportRouter` (Feature #59 WI-2) to decide whether an
    /// incoming `file://` URL from the system Share Sheet / "Open in Shpindle"
    /// flow corresponds to a format Shpindle can import.
    static func isSupportedExtension(_ ext: String) -> Bool {
        let normalized = ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !normalized.isEmpty else { return false }
        for format in BookFormat.importableFormats {
            if format.fileExtensions.contains(normalized) {
                return true
            }
        }
        return false
    }
}
