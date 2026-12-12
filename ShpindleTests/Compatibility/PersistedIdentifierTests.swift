// Purpose: Task 0117 (rebrand) — pins the identifiers that an installed copy of
// the app has already written, so the rebrand cannot rename them and lose
// data on upgrade: Keychain service/account, the UserDefaults flag prefix, the
// SwiftData column, the Shpindex `client_data` key, and unqualified entity
// names (the Swift module changed from `vreader` to `Shpindle`).

import Foundation
import SwiftData
import Testing
@testable import Shpindle

@Suite("Persisted identifiers kept across the rebrand")
struct PersistedIdentifierTests {

    @Test func keychainServiceIsUnchanged() {
        #expect(KeychainService().serviceIdentifier == "com.vreader.keychain")
    }

    @Test func deviceIdLivesUnderTheOriginalAccount() throws {
        let service = KeychainService(serviceIdentifier: "com.shpindle.test.\(UUID().uuidString)")
        defer { try? service.resetDeviceId() }
        let id = try service.deviceId()
        #expect(try service.readString(forAccount: "com.vreader.deviceId") == id)
    }

    @Test func featureFlagDefaultsPrefixIsUnchanged() {
        #expect(FeatureFlags.persistenceKeyPrefix == "com.vreader.featureFlags.")
    }

    @Test func shpindexClientDataKeyIsUnchanged() throws {
        let anchor = AnnotationAnchor.text(sourceUnitId: "u1", startUTF16: 0, endUTF16: 5)
        let object = try #require(ShpindexAnnotationLocator.clientData(anchor: anchor) as? [String: Any])
        #expect(Array(object.keys) == ["vreader"])
        // An annotation already on the server (written before the rebrand) still restores.
        let anchorJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(anchor))
        #expect(ShpindexAnnotationLocator.anchor(fromClientData: ["vreader": ["anchor": anchorJSON]]) == anchor)
    }

    @Test func storeKeepsLocatorColumnAndUnqualifiedEntityNames() {
        let schema = Schema(SchemaV16.models)
        let names = schema.entities.map(\.name)
        #expect(names.contains("Book"))
        #expect(names.contains("ReadingPosition"))
        #expect(!names.contains { $0.contains(".") })
        let position = schema.entities.first { $0.name == "ReadingPosition" }
        #expect(position?.attributes.map(\.name).contains("vreaderLocatorData") == true)
    }
}
