// Purpose: Task 0233 — remembers the highlight colour the user last picked (EPUB or PDF),
// so a highlight made from "Note" (which carries no colour) uses it. Default yellow.
//
// @coordinates-with: ReaderNotifications.swift (resolveHighlightColor),
//   HighlightCoordinator.swift (changeColor), PDFReaderContainerView+Highlights.swift,
//   ReadiumEPUBHost+Annotations.swift

import Foundation

enum LastHighlightColor {
    static let defaultsKey = "vreader.lastHighlightColor"

    /// The stored colour name, or "yellow" when none / unrecognised.
    static func current(_ defaults: UserDefaults = .standard) -> String {
        guard let raw = defaults.string(forKey: defaultsKey),
              NamedHighlightColor.from(storageString: raw) != nil else { return "yellow" }
        return raw
    }

    /// Records a picked colour; ignores names outside the swatch palette.
    static func record(_ name: String, _ defaults: UserDefaults = .standard) {
        guard NamedHighlightColor.from(storageString: name) != nil else { return }
        defaults.set(name, forKey: defaultsKey)
    }
}
