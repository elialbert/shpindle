// Purpose: Which books the reader is showing right now (task 0107). The
// device-library reconciler must never remove the file of an open book
// (§21.6 step 6: defer as `skipped/book_in_use`).

import SwiftUI

@MainActor
enum ReaderOpenBooks {
    private static var counts: [String: Int] = [:]

    static func isOpen(_ fingerprintKey: String) -> Bool {
        counts[fingerprintKey, default: 0] > 0
    }

    /// Task 0111: pulled preferences never apply while any book is on screen.
    static var isAnyOpen: Bool { !counts.isEmpty }

    static func opened(_ fingerprintKey: String) {
        counts[fingerprintKey, default: 0] += 1
    }

    static func closed(_ fingerprintKey: String) {
        guard let count = counts[fingerprintKey] else { return }
        counts[fingerprintKey] = count > 1 ? count - 1 : nil
    }
}

extension View {
    /// Marks `fingerprintKey` open while this view is on screen.
    func marksBookOpen(_ fingerprintKey: String) -> some View {
        onAppear { ReaderOpenBooks.opened(fingerprintKey) }
            .onDisappear { ReaderOpenBooks.closed(fingerprintKey) }
    }
}
