import Foundation

/// A Foundation-only 8-bit-per-channel RGB color value. Channels are
/// clamped into `0...255` at construction.
struct RGBComponents: Equatable, Sendable {
    let r: Int
    let g: Int
    let b: Int

    init(r: Int, g: Int, b: Int) {
        self.r = Self.clampByte(r)
        self.g = Self.clampByte(g)
        self.b = Self.clampByte(b)
    }

    private static func clampByte(_ value: Int) -> Int {
        min(255, max(0, value))
    }
}

/// One Settings-sheet row's design data — its SF Symbol name + the
/// brand color filling its 30pt icon tile.
struct SettingsRowSpec: Equatable, Sendable {
    /// A stable identifier for the row — used by the `SettingsView`
    /// `rowPaletteKeysForTesting` composition seam (WI-4).
    let paletteKey: String

    /// The SF Symbol token rendered inside the icon tile.
    let symbolName: String

    /// The icon tile's fill color, as a design-bundle RGB triple.
    let background: RGBComponents
}

/// The design's per-row symbol + color data for the Settings sheet.
/// Pure namespace — static members only, no instances.
enum SettingsRowPalette {

    /// Version — the design's `Icons.Note` glyph, `#999` → `#999999`.
    static let version = SettingsRowSpec(
        paletteKey: "version",
        symbolName: "note.text",
        background: RGBComponents(r: 0x99, g: 0x99, b: 0x99)
    )

    /// Diagnostics — the design's steel tile `#5b6770` with the `DiagPulseIcon`
    /// waveform glyph (`shpindle-diagnostics.jsx`). `waveform.path.ecg` is the
    /// faithful SF Symbol for the design's single-pulse line.
    static let diagnostics = SettingsRowSpec(
        paletteKey: "diagnostics",
        symbolName: "waveform.path.ecg",
        background: RGBComponents(r: 0x5b, g: 0x67, b: 0x70)
    )

    /// Third-Party Notices — warm slate tile `#6a6258` with a document glyph
    /// (`doc.text`) surfacing bundled font and library licenses (Task 0004).
    static let thirdPartyNotices = SettingsRowSpec(
        paletteKey: "thirdPartyNotices",
        symbolName: "doc.text",
        background: RGBComponents(r: 0x6a, g: 0x62, b: 0x58)
    )
}
