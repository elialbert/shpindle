// Purpose: Task 0096 — OLED detection table + Dark palette resolution +
// stored "oled" migration.

#if canImport(UIKit)
import Testing
import Foundation
import UIKit
@testable import Shpindle

@Suite("DisplayTechnology — Task 0096")
struct DisplayTechnologyTests {

    @Test(arguments: [
        "iPhone10,3", "iPhone10,6",              // X
        "iPhone11,2", "iPhone11,4", "iPhone11,6", // XS / XS Max
        "iPhone12,3", "iPhone12,5",              // 11 Pro
        "iPhone13,1", "iPhone13,4",              // 12 family
        "iPhone14,5", "iPhone14,7", "iPhone15,2", // 13 / 14 / 14 Pro
        "iPhone16,2", "iPhone17,3", "iPhone17,5", // 15 Pro Max / 16 / 16e
        "iPhone18,1", "iPhone99,9",              // future → OLED
        "iPad16,3", "iPad16,6", "iPad17,2",      // iPad Pro M4 / M5
    ])
    func oledModels(_ id: String) {
        #expect(DisplayTechnology.isOLED(modelIdentifier: id))
    }

    @Test(arguments: [
        "iPhone8,1", "iPhone9,3", "iPhone10,1", "iPhone10,5", // up to 8 Plus
        "iPhone11,8", "iPhone12,1", "iPhone12,8", "iPhone14,6", // XR, 11, SE2, SE3
        "iPad13,4", "iPad14,3", "iPad16,1", "iPad99,1",       // iPads incl. unknown
        "iPod9,1", "arm64", "x86_64", "",
    ])
    func lcdModels(_ id: String) {
        #expect(!DisplayTechnology.isOLED(modelIdentifier: id))
    }

    @Test func simulatorEnvironmentWinsOverMachine() {
        let id = DisplayTechnology.currentModelIdentifier(
            environment: ["SIMULATOR_MODEL_IDENTIFIER": "iPhone14,6"])
        #expect(id == "iPhone14,6")
        #expect(!DisplayTechnology.isOLED(modelIdentifier: id))
    }

    @Test func realMachineIdentifierIsNonEmpty() {
        #expect(!DisplayTechnology.currentModelIdentifier(environment: [:]).isEmpty)
    }

    // MARK: - Palette resolution (explicit-device overloads; no global state)

    private func rgb(_ c: UIColor) -> [Int] {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        return [r, g, b].map { Int(($0 * 255).rounded()) }
    }

    @Test func darkOnOLEDUsesTrueBlackPalette() {
        #expect(rgb(ReaderThemeV2.dark.backgroundColor(onOLED: true)) == [0, 0, 0])
        #expect(rgb(ReaderThemeV2.dark.inkColor(onOLED: true)) == [0xd0, 0xd0, 0xd0])
    }

    @Test func darkOnLCDUsesWarmPalette() {
        #expect(rgb(ReaderThemeV2.dark.backgroundColor(onOLED: false)) == [0x1a, 0x18, 0x15])
        #expect(rgb(ReaderThemeV2.dark.inkColor(onOLED: false)) == [0xe4, 0xde, 0xd2])
    }

    @Test(arguments: [ReaderThemeV2.paper, .sepia, .photo])
    func otherThemesIgnoreDisplayType(_ theme: ReaderThemeV2) {
        #expect(theme.backgroundColor(onOLED: true) == theme.backgroundColor(onOLED: false))
        #expect(theme.inkColor(onOLED: true) == theme.inkColor(onOLED: false))
    }

    // MARK: - Override + migration

    @Test(arguments: [true, false])
    func overrideWinsOverDetection(detected: Bool) {
        // Pure precedence check: never touches the process-wide override, so
        // it cannot race other suites that read `DisplayTechnology.isOLED`.
        #expect(DisplayTechnology.resolve(forced: !detected, detected: detected) == !detected)
        #expect(DisplayTechnology.resolve(forced: nil, detected: detected) == detected)
    }

    @Test func storedOLEDMapsToDark() throws {
        #expect(ReaderThemeV2(legacyOrNew: "oled") == .dark)
        #expect(ReaderThemeV2(recognized: "oled") == .dark)
        let decoded = try JSONDecoder().decode(ReaderThemeV2.self, from: Data("\"oled\"".utf8))
        #expect(decoded == .dark)
    }

    @Test func otherStoredValuesUnchanged() {
        #expect(ReaderThemeV2(recognized: "photo") == .photo)
        #expect(ReaderThemeV2(recognized: "sepia") == .sepia)
        #expect(ReaderThemeV2(recognized: "light") == .paper)
        #expect(ReaderThemeV2(recognized: "bogus") == nil)
    }
}
#endif
