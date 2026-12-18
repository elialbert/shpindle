// Purpose: Slide-up settings panel for reader theme and typography controls.
// Provides theme picker, font size slider, line spacing slider,
// font family picker, CJK spacing toggle, and live-preview text.
//
// Re-skinned for feature #60 visual-identity v2 (WI-10): wrapped in the
// shared `ReaderSheetChrome` ("Display" title bar + theme-tinted
// surface) instead of a `NavigationStack`. The panel has no push
// destinations — every control is inline — so the design's `Sheet`
// title bar cleanly replaces the nav bar. Every existing section,
// control, binding, gate, `.onChange`, and the background-picker alert
// are preserved unchanged.
//
// Key decisions:
// - Presented as a sheet from the reader bottom chrome's Display button.
// - All changes apply immediately (no "save" button needed).
// - Preview text updates live as settings change.
// - Theme picker (feature #60 WI-11) shows all 4 `ReaderThemeV2`
//   themes (Paper / Sepia / Dark / Photo) as rounded-square
//   swatches per `shpindle-panels.jsx`'s `ReaderSettingsSheet`.
// - Compact layout suitable for half-sheet presentation.
//
// @coordinates-with: ReaderSettingsStore.swift, ReaderContainerView.swift,
//   ReaderSheetChrome.swift, SheetSectionContract.swift, ReaderThemeV2.swift

import PhotosUI
import SwiftUI
import QuartzCore

/// Settings panel for reader appearance.
struct ReaderSettingsPanel: View {
    /// Sheet dismissal — drives the `ReaderSheetChrome` close button
    /// (feature #60 WI-10). The system swipe-down dismiss still works
    /// too; this is the design `Sheet`'s explicit close affordance.
    @Environment(\.dismiss) private var dismiss
    @Bindable var store: ReaderSettingsStore
    /// Fingerprint key for the currently open book (nil if no per-book support).
    var bookFingerprintKey: String?
    /// Base URL for per-book settings storage.
    var perBookBaseURL: URL?
    /// Capabilities of the current book's format. Used to gate settings whose
    /// effect depends on the active rendering path. When nil, the panel falls
    /// back to "available everywhere" — preserves backward compat for callers
    /// (and tests/previews) that don't supply the value.
    var formatCapabilities: FormatCapabilities? = nil
    /// The book's format identity. Gates the format-specific sections.
    var bookFormat: BookFormat? = nil
    /// Task 0110: true when pushed inside the app Settings (global defaults,
    /// no book open). Drops the sheet chrome, shows the EPUB-only sections, and
    /// adds a footer saying per-book settings stay in force.
    var embedded = false
    /// Whether per-book settings are currently enabled for this book.
    @State private var isPerBookEnabled = false
    @State private var fontSizeDraft = DebouncedSliderValue()
    @State private var lineSpacingDraft = DebouncedSliderValue()
    private var screenBrightness: Double { ScreenBrightness.shared.level }
    @Environment(\.colorScheme) private var lowLightColorScheme
    /// Photo picker state for theme background (feature #32).
    @State private var backgroundPickerItem: PhotosPickerItem?
    /// Bug #134: surface theme-background load/save/remove failures.
    @State private var backgroundErrorMessage: String?

    /// The design theme for the sheet chrome — the reader's current
    /// `ReaderThemeV2` so the Display sheet's surface tint follows the
    /// book's theme. (Feature #60 WI-11: `store.theme` is now
    /// `ReaderThemeV2`, so no `asV2` projection is needed.)
    private var sheetTheme: ReaderThemeV2 { store.theme }

    /// Bug #285 / GH #1265: the panel's native `List` chrome (Section
    /// headers, `Toggle` / `Picker` / plain-`Text` labels, footers) was
    /// never theme-tinted — it stayed on the system `label` /
    /// `secondaryLabel` colours, which wash out against the fixed cream
    /// sheet surface in the light-family themes (worst in Sepia). The
    /// committed design `shpindle-panels.jsx` colours every label from
    /// theme tokens (`SectionLabel` → `t.sub`; primary control labels →
    /// `t.ink`). This palette routes the native chrome through the
    /// active theme's tokens to restore that designed colouring.
    ///
    /// Exposed (not private) so `ReaderSettingsPanelContrastTests` can
    /// assert the resolved colours clear the project's two-bar WCAG
    /// convention over the panel surface — the same composition-test
    /// seam as `themePickerThemes`.
    struct ChromeLabelPalette {
        /// Primary row labels (Toggle / Picker / plain-Text) — the
        /// theme's `ink` token (design's primary control colour).
        let primary: UIColor
        /// Section headers + footer captions — the theme's `sub` token
        /// (design's `SectionLabel` / secondary colour).
        let secondary: UIColor
        /// Destructive-action label colour. The list-wide
        /// `.foregroundStyle(primary)` would otherwise repaint the
        /// destructive "Remove Background" button's system red in the
        /// theme ink (Gate-4 round-1 Medium). The design's `SettingsSheet`
        /// renders danger rows as `#c44` (`shpindle-panels.jsx`:
        /// `danger ? '#c44' : t.ink`) — a documented design value that
        /// also clears 4.43:1 over the cream sheet (vs. ~3.35:1 for the
        /// system red it replaces). Theme-independent, matching the design.
        let destructive: UIColor

        init(theme: ReaderThemeV2) {
            self.primary = theme.inkColor
            self.secondary = theme.subColor
            // Design's danger colour `#c44` == `#cc4444`.
            self.destructive = UIColor(
                red: 0xcc / 255, green: 0x44 / 255, blue: 0x44 / 255, alpha: 1
            )
        }
    }

    /// The resolved chrome-label palette for the active sheet theme.
    private var chromePalette: ChromeLabelPalette {
        ChromeLabelPalette(theme: sheetTheme)
    }

    /// SwiftUI `Color` for primary native chrome labels (Toggle / Picker
    /// / plain-Text row labels).
    private var primaryLabelColor: Color { Color(chromePalette.primary) }
    /// SwiftUI `Color` for secondary native chrome (Section headers, footers).
    private var secondaryLabelColor: Color { Color(chromePalette.secondary) }
    /// SwiftUI `Color` for destructive-action labels — keeps the
    /// "Remove Background" affordance red despite the list-wide ink
    /// `.foregroundStyle` (Gate-4 round-1 Medium; design's `#c44`).
    private var destructiveLabelColor: Color { Color(chromePalette.destructive) }

    /// The re-skinned panel's `ReaderSheetChrome` title — exposed for
    /// the WI-10 composition test.
    var sheetChromeTitleForTesting: String? {
        ReaderSheetKind.display.designTitle
    }

    private var panelList: some View {
        List {
            displaySectionList
                .listRowBackground(rowCardBackground)
        }
        // Hide the grouped-List backdrop so the design's sheet
        // surface tint (`ReaderSheetChrome`) shows through.
        .scrollContentBackground(.hidden)
        // Bug #285 / GH #1265: tint the native List chrome from the theme
        // tokens; headers/footers carry explicit `secondaryLabelColor`.
        .foregroundStyle(primaryLabelColor)
        .tint(Color(sheetTheme.accentColor))
        // OFF toggle tracks use the `controlTrack` token (Bug #298 / GH #1329).
        .toggleStyle(ControlTrackToggleStyle(theme: sheetTheme))
    }

    private var layout: some View {
        Group {
            if embedded {
                panelList
                    .background(Color(sheetTheme.sheetSurfaceColor))
                    .navigationTitle(ReaderSheetKind.display.designTitle ?? "Display")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar(.visible, for: .navigationBar)
                    .toolbarColorScheme(sheetTheme.preferredColorScheme, for: .navigationBar)
            } else {
                ReaderSheetChrome(
                    theme: sheetTheme,
                    title: ReaderSheetKind.display.designTitle,
                    onClose: { dismiss() }
                ) { panelList }
            }
        }
    }

    var body: some View {
        layout
        .onAppear { loadPerBookState() }
        // `onChange` may not fire during teardown, so save explicitly.
        .onDisappear {
            let size = fontSizeDraft.flush()
            let spacing = lineSpacingDraft.flush()
            if size || spacing { syncPerBookIfEnabled() }
        }
        .onChange(of: store.typography.fontSize) { _, _ in syncPerBookIfEnabled() }
        .onChange(of: store.typography.lineSpacing) { _, _ in syncPerBookIfEnabled() }
        .onChange(of: store.typography.fontFamily) { _, _ in syncPerBookIfEnabled() }
        .onChange(of: store.typography.cjkSpacing) { _, _ in syncPerBookIfEnabled() }
        .onChange(of: store.theme) { _, _ in syncPerBookIfEnabled() }
        .onChange(of: backgroundPickerItem) { _, newItem in
            // Bug #134: surface failures instead of silently swallowing.
            guard let item = newItem else { return }
            Task {
                let data: Data
                do {
                    guard let loaded = try await item.loadTransferable(type: Data.self) else {
                        backgroundErrorMessage = "Selected image returned no data."
                        backgroundPickerItem = nil
                        return
                    }
                    data = loaded
                } catch {
                    backgroundErrorMessage = "Could not load image: \(error.localizedDescription)"
                    backgroundPickerItem = nil
                    return
                }
                guard let image = UIImage(data: data) else {
                    backgroundErrorMessage = "Could not decode image — unsupported format?"
                    backgroundPickerItem = nil
                    return
                }
                do {
                    try ThemeBackgroundStore.saveBackground(image, for: store.theme.rawValue)
                    store.useCustomBackground = true
                    // Feature #60 WI-12 (#795): signal cached readers
                    // (EPUB `data:` URL, ThemeBackgroundView) to re-read
                    // the file — `theme` / `useCustomBackground` are
                    // unchanged on a re-pick, so they need this nudge.
                    store.customBackgroundRevision += 1
                } catch {
                    backgroundErrorMessage = "Could not save background: \(error.localizedDescription)"
                }
                backgroundPickerItem = nil
            }
        }
        .alert(
            "Background",
            isPresented: .init(
                get: { backgroundErrorMessage != nil },
                set: { if !$0 { backgroundErrorMessage = nil } }
            )
        ) {
            Button("OK") { backgroundErrorMessage = nil }
        } message: {
            Text(backgroundErrorMessage ?? "")
        }
        // Bug #209 / GH #804: `.accessibilityElement(children: .contain)`
        // makes the panel one container element so the identifier names
        // that single element (resolvable as `app.otherElements`) instead
        // of propagating onto — and duplicating across — the panel's
        // title, Close button, and settings list.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("readerSettingsPanel")
    }

    // MARK: - Theme

    /// The themes the picker offers — Feature #60 WI-11: all
    /// `ReaderThemeV2` cases (Paper / Sepia / Dark / Photo), in
    /// the design bundle's `THEMES` declaration order. Exposed
    /// `static` for the WI-11 composition-contract test.
    static var themePickerThemes: [ReaderThemeV2] { ReaderThemeV2.allCases }

    /// Human label for a theme swatch caption — matches the design
    /// bundle's `name` field (`shpindle-themes.jsx`).
    static func themeDisplayName(_ theme: ReaderThemeV2) -> String {
        switch theme {
        case .paper: return "Paper"
        case .sepia: return "Sepia"
        case .dark:  return "Dark"
        case .photo: return "Photo"
        }
    }

    /// The Display sheet's section list. Extracted from the `List` builder so
    /// the 15-section tuple type is erased behind `some View`: inlining the
    /// builder plus the `.foregroundStyle` / `.tint` / `.toggleStyle` modifier
    /// chain on the `List` exceeded the Swift type-checker's single-expression
    /// budget ("unable to type-check in reasonable time").
    @ViewBuilder
    private var displaySectionList: some View {
        themeSection
        if showsEPUBTextBrightness {
            textBrightnessSection
        }
        themeBackgroundSection
        if Self.showsLayoutPicker(for: bookFormat, embedded: embedded) { layoutSection }
        if embedded || Self.isPagedLayout(store.epubLayout, for: bookFormat) {
            pageTurnSection
            timeLeftSection
            marginInfoSection
        }
        typographySections
    }

    /// Second half of the section list, split out so the builder stays within
    /// the type-checker budget (see `displaySectionList`).
    @ViewBuilder
    private var typographySections: some View {
        fontSizeSection
        lineSpacingSection
        fontFamilySection
        cjkSection
        if bookFingerprintKey != nil { perBookSection }
        previewSection
        if embedded { globalScopeFooter }
    }

    /// Task 0110: tells the Settings user these are the global defaults.
    private var globalScopeFooter: some View {
        Section {
        } footer: {
            sectionFooter("Applies to all books; books with their own settings keep them.")
        }
    }

    /// Card fill for every Display section row (task 0068): the reader theme's
    /// card surface, so rows never fall through to the system
    /// `secondarySystemGroupedBackground` (white in system-light, which put
    /// cream Dark-theme text on white).
    private var rowCardBackground: Color { Color(sheetTheme.sheetCardSurfaceColor) }

    /// A Section header tinted with the theme's `sub` token (Bug #285 /
    /// GH #1265 — matches the design's `SectionLabel` = `t.sub`). Section
    /// header `Text` ignores the list-wide `.foregroundStyle`, so the
    /// colour is applied explicitly here.
    @ViewBuilder
    private func sectionHeader(_ title: String) -> some View {
        Text(title).foregroundStyle(secondaryLabelColor)
    }

    /// A Section footer caption tinted with the theme's `sub` token
    /// (Bug #285). Footers are secondary text per the design.
    @ViewBuilder
    private func sectionFooter(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(secondaryLabelColor)
    }

    @ViewBuilder
    private var themeSection: some View {
        Section {
            // One row while every name fits; two columns at the largest
            // text sizes, where a fifth of the row cuts names to "P…".
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    ForEach(Self.themePickerThemes, id: \.self) { theme in
                        themeSwatch(theme)
                    }
                }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .top), count: 2), spacing: 16) {
                    ForEach(Self.themePickerThemes, id: \.self) { theme in
                        themeSwatch(theme, maxTileWidth: 72)
                    }
                }
            }
            .padding(.vertical, 8)
        } header: {
            sectionHeader("Theme")
        }
    }

    private var showsEPUBTextBrightness: Bool {
        (bookFormat == .epub || embedded) && store.theme.supportsEPUBTextDimming
    }

    private var textBrightnessSection: some View {
        Section {
            SettingsSliderRow(
                value: Binding(
                    get: { CGFloat(store.epubTextBrightnessOffset) },
                    set: { store.epubTextBrightnessOffset = Double($0) }
                ),
                range: CGFloat(ReaderThemeV2.minEPUBTextBrightnessOffset)...CGFloat(ReaderThemeV2.maxEPUBTextBrightnessOffset),
                step: 0.1,
                leading: .symbol("sun.min"),
                trailing: .symbol("sun.max"),
                accessibilityLabel: "Text brightness adjustment",
                theme: sheetTheme,
                reset: .init(
                    title: "Text Brightness",
                    value: ReaderSettingsStore.defaultEPUBTextBrightnessOffset,
                    buttonTitle: "Reset to Automatic"
                )
            )
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        } footer: {
            sectionFooter("Adjusts text relative to screen brightness.")
        }
    }

    /// The Photo swatch's preview fill — the design renders the Photo
    /// theme's chip as a 135° diagonal gradient (`shpindle-panels.jsx`:
    /// `linear-gradient(135deg, #3a2818, #1a1410)`) rather than a flat
    /// color, since the real Photo theme shows a user image.
    private static let photoSwatchGradient = LinearGradient(
        colors: [
            Color(red: 0x3a / 255, green: 0x28 / 255, blue: 0x18 / 255),
            Color(red: 0x1a / 255, green: 0x14 / 255, blue: 0x10 / 255),
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    /// One theme swatch — the design's rounded-square chip
    /// (`shpindle-panels.jsx` `ReaderSettingsSheet` theme selector):
    /// a 12pt-radius tile filled with the theme background (a diagonal
    /// gradient for the Photo theme), an `Aa` glyph (or a photo glyph
    /// for the Photo theme), the theme name below, and — on the
    /// selected tile — the design's two-ring treatment: a 2.5pt accent
    /// ring hugging the tile plus a 1.5pt outer band in the sheet's
    /// surface color (the design's `0 0 0 2.5px accent, 0 0 0 4px
    /// surface` box-shadow). Per the design the selected ring uses the
    /// *sheet's* accent (`t.accent`) and the caption colour uses the
    /// sheet's `sub` token — consistent across all swatches regardless
    /// of which theme each depicts.
    @ViewBuilder
    private func themeSwatch(_ theme: ReaderThemeV2, maxTileWidth: CGFloat? = nil) -> some View {
        let isSelected = store.theme == theme
        Button {
            if bookFormat == .epub, !isSelected {
                ReaderPerformance.noteAppearance(.theme, inputAt: CACurrentMediaTime())
            }
            store.theme = theme
        } label: {
            VStack(spacing: 6) {
                themeSwatchTile(theme)
                    .aspectRatio(1, contentMode: .fit)
                    // Outer band — the design's second box-shadow ring
                    // in the sheet surface color (`0 0 0 4px surface`).
                    // Only drawn when selected; the 1.5pt padding makes
                    // room for it so the tile size stays constant.
                    .padding(1.5)
                    .overlay {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 13.5)
                                .strokeBorder(
                                    Color(sheetTheme.sheetSurfaceColor),
                                    lineWidth: 1.5
                                )
                        }
                    }
                    .frame(maxWidth: maxTileWidth)

                Text(Self.themeDisplayName(theme))
                    .font(.caption2)
                    .fontWeight(isSelected ? .semibold : .regular)
                    .foregroundStyle(Color(sheetTheme.subColor))
                    // Full width is what `ViewThatFits` measures above.
                    .fixedSize()
                    .accessibilityIdentifier("themeName-\(theme.rawValue)")
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(Self.themeDisplayName(theme)) theme")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    /// The inner tile of a theme swatch — the 12pt-radius filled chip
    /// with the `Aa`/photo glyph and the selected/unselected hairline
    /// ring (the design's first box-shadow: `0 0 0 2.5px accent` when
    /// selected, `inset 0 0 0 0.5px rule` otherwise).
    @ViewBuilder
    private func themeSwatchTile(_ theme: ReaderThemeV2) -> some View {
        let isSelected = store.theme == theme
        RoundedRectangle(cornerRadius: 12)
            .fill(swatchTileShading(theme))
            .overlay {
                if theme.usesBackgroundImage {
                    Image(systemName: "photo")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Color(theme.accentColor))
                } else {
                    Text("Aa")
                        .font(Font(ReaderTypography.body(for: .sourceSerif4, size: 20)))
                        .fontWeight(.semibold)
                        .foregroundStyle(Color(theme.inkColor))
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(
                        isSelected
                            ? Color(sheetTheme.accentColor)
                            : Color(sheetTheme.ruleColor),
                        lineWidth: isSelected ? 2.5 : 0.5
                    )
            }
    }

    /// Fill for a swatch tile — the theme background for the four flat
    /// themes; the design's 135° diagonal gradient for the Photo theme.
    private func swatchTileShading(_ theme: ReaderThemeV2) -> AnyShapeStyle {
        if theme.usesBackgroundImage {
            return AnyShapeStyle(Self.photoSwatchGradient)
        }
        return AnyShapeStyle(Color(theme.backgroundColor))
    }

    // MARK: - Theme Background (A04, feature #32)

    @ViewBuilder
    private var themeBackgroundSection: some View {
        Section {
            Toggle("Custom Background", isOn: $store.useCustomBackground)
                .accessibilityLabel("Custom background")

            if store.useCustomBackground {
                SettingsSliderRow(
                    value: Binding(
                        get: { CGFloat(store.backgroundOpacity) },
                        set: { store.backgroundOpacity = Double($0) }
                    ),
                    range: 0.05...1,
                    step: 0.05,
                    leading: .symbol("circle"),
                    trailing: .symbol("circle.fill"),
                    accessibilityLabel: "Background opacity",
                    theme: sheetTheme,
                    reset: .init(title: "Opacity", value: ReaderSettingsStore.defaultBackgroundOpacity),
                    valueText: store.backgroundOpacity.formatted(.percent.precision(.fractionLength(0)))
                )

                PhotosPicker(selection: $backgroundPickerItem, matching: .images) {
                    Label("Choose Image", systemImage: "photo.on.rectangle")
                }
                .accessibilityLabel("Choose background image")

                Button(role: .destructive) {
                    // Bug #134: surface removeBackground failures.
                    do {
                        try ThemeBackgroundStore.removeBackground(for: store.theme.rawValue)
                        store.useCustomBackground = false
                    } catch {
                        backgroundErrorMessage = "Could not remove background: \(error.localizedDescription)"
                    }
                } label: {
                    Label("Remove Background", systemImage: "trash")
                        // Bug #285 / GH #1265 (Gate-4 Medium): restore the
                        // destructive red the list-wide ink `.foregroundStyle`
                        // would otherwise repaint, using the design's `#c44`.
                        .foregroundStyle(destructiveLabelColor)
                }
                .accessibilityLabel("Remove background image")
            }
        }
    }

    // MARK: - Layout (TXT / MD / PDF / AZW3)

    /// Task 0001: EPUB is paged-only, so the shared Scroll/Paged picker is
    /// hidden for EPUB books. Other formats (PDF) keep their own scroll mode.
    /// Task 0118: the embedded global Settings page has no book, so it never
    /// shows the picker. A nil format outside Settings (previews/tests) keeps it.
    static func showsLayoutPicker(for format: BookFormat?, embedded: Bool = false) -> Bool {
        !embedded && format != .epub
    }

    /// Accessibility label for the layout picker.
    static func layoutPickerLabel(for format: BookFormat?) -> String {
        format == .pdf ? "PDF layout" : "Page layout"
    }

    /// Whether the reader renders paged for this format. EPUB always does
    /// (task 0001), whatever the shared stored preference says; other formats
    /// follow the stored preference.
    static func isPagedLayout(_ layout: EPUBLayoutPreference, for format: BookFormat?) -> Bool {
        format == .epub || layout == .paged
    }

    @ViewBuilder
    private var layoutSection: some View {
        Section {
            ThemedSegmentedPicker(
                options: [("Scroll", EPUBLayoutPreference.scroll),
                          ("Paged", EPUBLayoutPreference.paged)],
                selection: $store.epubLayout,
                theme: sheetTheme,
                accessibilityLabel: Self.layoutPickerLabel(for: bookFormat)
            )
        } footer: {
            sectionFooter("Page layout: Scroll uses continuous vertical scrolling. Paged uses horizontal page turns.")
        }
    }

    // MARK: - Page turn (task 0062)

    private var pageTurnSection: some View {
        Section {
            Toggle("Haptic on page turn", isOn: $store.hapticOnPageTurn)
                .accessibilityIdentifier("pageTurnHapticToggle")
        } header: {
            sectionHeader("Page turns")
        }
    }

    // MARK: - Time left (task 0108)

    @ViewBuilder
    private var timeLeftSection: some View {
        if bookFormat == .epub || embedded {
            Section {
                Toggle("Show time left", isOn: $store.showTimeLeft)
                    .accessibilityIdentifier("showTimeLeftToggle")
            } header: {
                sectionHeader("Progress")
            } footer: {
                sectionFooter("Estimates the time left in the book from how fast you read. Appears after two page turns.")
            }
        }
    }

    // MARK: - Full-screen margin info (task 0007)

    @ViewBuilder
    private var marginInfoSection: some View {
        if bookFormat == .epub || embedded {
            Section {
                Toggle("Percent read", isOn: $store.showMarginPercent)
                    .accessibilityIdentifier("marginPercentToggle")
                Toggle("Time", isOn: $store.showMarginClock)
                    .accessibilityIdentifier("marginClockToggle")
            } header: {
                sectionHeader("Full-screen margins")
            } footer: {
                sectionFooter("Small readouts in the margins when the toolbar is hidden.")
            }
        }
    }

    // MARK: - Font Size

    /// Feature #66 WI-1 + Task 0020: stepped accent-track `SettingsSliderRow`
    /// with visible tick marks at each stop in `TypographySettings.fontSizeStops`
    /// and a light haptic per step. The size is applied once the drag pauses.
    @ViewBuilder
    private var fontSizeSection: some View {
        Section {
            SettingsSliderRow(
                value: Binding(
                    get: { fontSizeDraft.draft ?? store.typography.fontSize },
                    set: { size in
                        let inputAt = CACurrentMediaTime()
                        let isEPUB = bookFormat == .epub
                        fontSizeDraft.set(size) { [store] in
                            if isEPUB, store.typography.fontSize != $0 {
                                ReaderPerformance.noteAppearance(.fontSize, inputAt: inputAt)
                            }
                            store.typography.fontSize = $0
                        }
                    }
                ),
                stops: TypographySettings.fontSizeStops,
                leading: .text("Aa", size: 12),
                trailing: .text("Aa", size: 22),
                accessibilityLabel: "Font size",
                theme: sheetTheme,
                reset: .init(title: "Font Size", value: TypographySettings.defaultFontSize)
            )
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
    }

    // MARK: - Line Spacing

    /// Feature #66 WI-1: `SettingsSliderRow` replaces the native `Slider`.
    /// The design's `lines-tight` / `lines-loose` SVG pictograms map to
    /// the closest stable SF Symbols (dense block vs three spaced lines).
    @ViewBuilder
    private var lineSpacingSection: some View {
        Section {
            SettingsSliderRow(
                value: Binding(
                    // Legacy off-stop values display (and on first change
                    // become) the nearest stop; the stored value is untouched
                    // until the user moves the slider.
                    get: {
                        lineSpacingDraft.draft
                            ?? TypographySettings.nearestLineSpacingStop(to: store.typography.lineSpacing)
                    },
                    set: { spacing in
                        let snapped = TypographySettings.nearestLineSpacingStop(to: spacing)
                        lineSpacingDraft.set(snapped) { [store] in store.typography.lineSpacing = $0 }
                    }
                ),
                stops: TypographySettings.lineSpacingStops,
                leading: .symbol("text.justify"),
                trailing: .symbol("line.3.horizontal"),
                accessibilityLabel: "Line spacing",
                theme: sheetTheme,
                reset: .init(title: "Line Spacing", value: TypographySettings.defaultLineSpacing),
                accessibilityValue: { TypographySettings.lineSpacingAccessibilityValue($0) }
            )
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
    }

    // MARK: - Font Family

    /// Feature #66 WI-2: the design's `TypefacePillToggle`
    /// (`shpindle-panels.jsx` "Font" pill) replaces the native segmented
    /// `Picker`. Behavior-preserving re-skin — it presents the same three
    /// `ReaderFontFamily` options this picker offered (System / Serif /
    /// Monospace), not the design's 2-option reduction (plan §2).
    @ViewBuilder
    private var fontFamilySection: some View {
        Section {
            TypefacePillToggle(
                selection: $store.typography.fontFamily,
                accessibilityLabel: "Font family",
                theme: sheetTheme
            )
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        } header: {
            sectionHeader("Font")
        }
    }

    // MARK: - CJK Spacing

    @ViewBuilder
    private var cjkSection: some View {
        Section {
            Toggle("CJK Character Spacing", isOn: $store.typography.cjkSpacing)
                .accessibilityLabel("CJK character spacing")
        } footer: {
            sectionFooter("Adds extra spacing between CJK characters for improved readability.")
        }
    }

    // MARK: - Per-Book Settings (A05)

    @ViewBuilder
    private var perBookSection: some View {
        Section {
            Toggle("Custom settings for this book", isOn: $isPerBookEnabled)
                .accessibilityLabel("Custom settings for this book")
                .onChange(of: isPerBookEnabled) { _, newValue in
                    if newValue { savePerBookSnapshot() } else { deletePerBookOverride() }
                }
        } footer: {
            sectionFooter(Self.perBookFooter(enabled: isPerBookEnabled))
        }
    }

    /// Task 0231: the per-book toggle's footer. While on it names exactly the
    /// settings the book's override holds (theme and typography: see
    /// `PerBookSettingsStore.saveDisplaySnapshot`) and says the rest of the
    /// panel (text brightness, custom background, layout, page turns, time
    /// left, margin readouts) stays shared by all books.
    static func perBookFooter(enabled: Bool) -> String {
        enabled
            ? "Theme, font size, line spacing, typeface and CJK spacing apply only to this book. "
                + "Text brightness, background, layout, page turns and readouts apply to all books."
            : "All books share the same settings."
    }

    private func loadPerBookState() {
        guard let key = bookFingerprintKey, let baseURL = perBookBaseURL else { return }
        // Task 0231: a file holding only the bottom chrome's readout choice
        // is not "custom settings".
        isPerBookEnabled = PerBookSettingsStore.settings(for: key, baseURL: baseURL)?.hasDisplayOverride ?? false
    }

    /// Task 0231: also marks the live store per-book, so its theme and
    /// typography edits stay out of the global defaults.
    private func savePerBookSnapshot() {
        guard let key = bookFingerprintKey, let baseURL = perBookBaseURL else { return }
        PerBookSettingsStore.saveDisplaySnapshot(of: store, fingerprintKey: key, baseURL: baseURL)
    }

    private func deletePerBookOverride() {
        guard let key = bookFingerprintKey, let baseURL = perBookBaseURL else { return }
        // A pending size belongs to the override just removed.
        fontSizeDraft.discard()
        lineSpacingDraft.discard()
        // Bug #147 / task 0231: drops the override and re-resolves the live
        // store from the global defaults (which the override never touched),
        // so the reader shows them at once.
        PerBookSettingsStore.removeDisplayOverride(from: store, fingerprintKey: key, baseURL: baseURL)
    }

    private func syncPerBookIfEnabled() {
        guard isPerBookEnabled else { return }
        savePerBookSnapshot()
    }

    // MARK: - Preview

    /// The preview's leading: in-drag values win over the stored ones, so it
    /// is live while the book waits out the debounce.
    static func previewSpacingPoints(
        store: ReaderSettingsStore, fontSizeDraft: DebouncedSliderValue, lineSpacingDraft: DebouncedSliderValue
    ) -> CGFloat {
        ReaderSettingsStore.spacingPoints(
            fontSize: fontSizeDraft.draft ?? store.typography.fontSize,
            lineSpacing: lineSpacingDraft.draft ?? store.typography.lineSpacing)
    }

    @ViewBuilder
    private var previewSection: some View {
        Section {
            Text(previewText)
                .font(previewFont)
                .tracking(store.cjkLetterSpacing)
                .lineSpacing(Self.previewSpacingPoints(
                    store: store, fontSizeDraft: fontSizeDraft, lineSpacingDraft: lineSpacingDraft))
                .foregroundStyle(previewInk)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(store.uiBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
        } header: {
            sectionHeader("Preview")
        }
    }

    private var previewInk: Color {
        guard showsEPUBTextBrightness else { return Color(store.uiTextColor) }
        // Task 0152: the sheet itself is dimmed by the low-light overlay (in the
        // reader: Dark theme; in app Settings: dark appearance). Undo that for
        // the sample text so it shows the shade the page really uses.
        let overlayActive = embedded ? lowLightColorScheme == .dark : store.theme.supportsLowLight
        let shade = store.theme.epubTextRGB(
            screenBrightness: screenBrightness, offset: store.epubTextBrightnessOffset).red
        let channel = LowLight.compensated(
            channel: shade, factor: LowLight.factor(isActive: overlayActive, screenBrightness: screenBrightness))
        return Color(.sRGB, white: Double(channel) / 255, opacity: 1)
    }

    private var previewText: String {
        if store.typography.cjkSpacing {
            return "The quick brown fox jumps over the lazy dog.\n\u{6587}\u{5B57}\u{306E}\u{8868}\u{793A}\u{30B5}\u{30F3}\u{30D7}\u{30EB}\u{3067}\u{3059}\u{3002}"
        }
        return "The quick brown fox jumps over the lazy dog. Typography matters for comfortable reading."
    }

    /// SwiftUI Font preview for the settings panel's typography preview.
    /// Per Feature #60 WI-1, resolves via `ReaderTypography.body(...)` for
    /// non-system cases so the dormant `.sourceSerif4` and `.inter`
    /// families show the correct fallback face (Georgia / system sans)
    /// until WI-1b bundles the binaries.
    private var previewFont: Font {
        let size = fontSizeDraft.draft ?? store.typography.fontSize
        switch store.typography.fontFamily {
        case .system:
            return .system(size: size)
        case .monospace:
            return .system(size: size, design: .monospaced)
        case .literata, .serif, .sourceSerif4, .inter:
            return Font(ReaderTypography.body(
                for: store.typography.fontFamily, size: size
            ))
        }
    }
}
