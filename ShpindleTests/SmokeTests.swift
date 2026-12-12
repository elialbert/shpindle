import Testing
import Foundation

@Test func smokeTest() {
    #expect(true, "Test infrastructure is working")
}

@Test func bundleIdentifierIsCorrect() {
    let bundleId = Bundle.main.bundleIdentifier ?? ""
    #expect(bundleId == "com.elialbert.shpindle")
}
