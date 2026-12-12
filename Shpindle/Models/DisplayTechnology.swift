// Purpose: Task 0096 — decide whether this device has an OLED display so the
// single "Dark" theme can render true black there and the warm LCD palette
// elsewhere. Pure lookup on the hardware model identifier (`utsname.machine`,
// or `SIMULATOR_MODEL_IDENTIFIER` in the simulator).
//
// Key decisions:
// - iPhone: OLED from iPhone X on, except the LCD models (XR, 11, SE 2/3).
//   Unknown/future iPhone identifiers default to OLED.
// - iPad: only iPad Pro M4 and later are OLED. Unknown iPad identifiers
//   default to LCD.
// - Anything else (iPod, Mac, unparseable) is LCD.
// - A forced override (tests, DEBUG env `SHPINDLE_FORCE_PALETTE=oled|lcd`)
//   wins over detection.
//
// @coordinates-with: ReaderThemeV2.swift (Dark palette resolution)

import Foundation
import os

enum DisplayTechnology {
    /// iPhone identifiers (major, minor) that are NOT OLED, beyond everything
    /// before the iPhone X (major < 10, or iPhone10,1/2/4/5 = 8/8 Plus).
    private static let lcdPhones: Set<String> = [
        "iPhone11,8",  // XR
        "iPhone12,1",  // 11
        "iPhone12,8",  // SE (2nd gen)
        "iPhone14,6",  // SE (3rd gen)
        "iPhone10,1", "iPhone10,2", "iPhone10,4", "iPhone10,5",  // 8 / 8 Plus
    ]

    /// iPad Pro M4 (iPad16,3-6) and M5 (iPad17,1-4) — Ultra Retina XDR tandem OLED.
    /// No iPad Air or iPad mini ships an OLED panel yet (Air M2/M3 and mini A17
    /// Pro are LCD), so none are listed. When Apple ships one, add its
    /// identifier here; unknown iPad identifiers deliberately default to LCD.
    private static let oledPads: Set<String> = [
        "iPad16,3", "iPad16,4", "iPad16,5", "iPad16,6",
        "iPad17,1", "iPad17,2", "iPad17,3", "iPad17,4",
    ]

    /// True when the model identifier names an OLED device.
    static func isOLED(modelIdentifier id: String) -> Bool {
        if id.hasPrefix("iPhone") {
            guard let major = majorNumber(of: id, prefix: "iPhone") else { return true }
            if major < 10 { return false }
            return !lcdPhones.contains(id)
        }
        if id.hasPrefix("iPad") {
            return oledPads.contains(id)
        }
        return false
    }

    private static func majorNumber(of id: String, prefix: String) -> Int? {
        let rest = id.dropFirst(prefix.count)
        return Int(rest.prefix { $0.isNumber })
    }

    // MARK: - Current device

    /// Model identifier of the running device (simulator-aware).
    static func currentModelIdentifier(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        if let sim = environment["SIMULATOR_MODEL_IDENTIFIER"], !sim.isEmpty { return sim }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    private static let forced = OSAllocatedUnfairLock<Bool?>(initialState: nil)

    /// Test/DebugBridge override. `nil` restores detection.
    static func setOverride(_ value: Bool?) { forced.withLock { $0 = value } }

    private static let detected: Bool = {
        #if DEBUG
        switch ProcessInfo.processInfo.environment["SHPINDLE_FORCE_PALETTE"] {
        case "oled": return true
        case "lcd": return false
        default: break
        }
        #endif
        return isOLED(modelIdentifier: currentModelIdentifier())
    }()

    /// Whether the Dark theme should use the true-black palette right now.
    static var isOLED: Bool { resolve(forced: forced.withLock { $0 }, detected: detected) }

    /// An explicit override wins over detection. Pure, so tests can cover the
    /// precedence without mutating the process-wide override.
    static func resolve(forced: Bool?, detected: Bool) -> Bool { forced ?? detected }
}
