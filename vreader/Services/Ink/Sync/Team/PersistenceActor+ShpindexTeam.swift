// Purpose: Resolves a local book to its Shpindex server book id (task 0016), for
// the teammate endpoints. Read-only.

import Foundation
import SwiftData

extension PersistenceActor {
    /// Server book id of the live synced book matching `fingerprintKey` or file hash.
    func shpindexServerBookId(fingerprintKey: String, fileSha256: String) -> String? {
        let context = ModelContext(modelContainer)
        let byKey = FetchDescriptor<ShpindexSyncedBook>(predicate: #Predicate { $0.fingerprintKey == fingerprintKey })
        if let match = try? context.fetch(byKey).first(where: { !$0.purged && !$0.removed }) { return match.bookId }
        guard !fileSha256.isEmpty else { return nil }
        let bySha = FetchDescriptor<ShpindexSyncedBook>(predicate: #Predicate { $0.fileSha256 == fileSha256 })
        return (try? context.fetch(bySha).first(where: { !$0.purged && !$0.removed }))?.bookId
    }
}
