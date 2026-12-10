import SwiftUI
import UIKit

/// App settings presented from the library.
struct SettingsView: View {
    @Environment(\.shpindexSync) private var shpindexSync
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @AppStorage(ReaderSettingsStore.epubLayoutKey) private var epubLayout = EPUBLayoutPreference.scroll
    @AppStorage(ReaderSettingsStore.showMarginPercentKey) private var showMarginPercent = true
    @AppStorage(ReaderSettingsStore.showMarginClockKey) private var showMarginClock = true
    @AppStorage(ReaderSettingsStore.keepScreenAwakeKey) private var keepScreenAwake = KeepAwakeSetting.default
    @State private var isCopyingLogs = false
    @State private var logsCopy = LogCopyFeedback.idle
    @State private var performanceLogCopy = LogCopyFeedback.idle

    private var theme: ReaderThemeV2 { .chromeTheme(for: colorScheme) }

    var body: some View {
        ReaderSheetChrome(
            theme: theme,
            title: ReaderSheetKind.appSettings.designTitle,
            trailing: {
                Button("Done") { dismiss() }
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color(theme.accentColor))
                    .accessibilityIdentifier("settingsDoneButton")
            }
        ) {
            NavigationStack {
                Form {
                    accountSection
                    readingSection
                    aboutSection
                }
                .scrollContentBackground(.hidden)
                .background(Color(theme.sheetSurfaceColor))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(.hidden, for: .navigationBar)
            }
        }
        .accessibilityIdentifier("settingsView")
    }

    private var accountSection: some View {
        Section {
            if let shpindexSync {
                NavigationLink {
                    ShpindexAccountView(coordinator: shpindexSync)
                } label: {
                    Label("Shpindex Account", systemImage: "person.crop.circle")
                }
                .accessibilityIdentifier("settingsShpindexAccount")
            }
        } header: {
            SettingsSectionHeader(theme: theme, title: "Account")
        }
        .listRowBackground(Color(theme.sheetCardSurfaceColor))
    }

    private var readingSection: some View {
        Section {
            Picker("EPUB layout", selection: $epubLayout) {
                Text("Scrolling").tag(EPUBLayoutPreference.scroll)
                Text("Paged").tag(EPUBLayoutPreference.paged)
            }
            Toggle("Show EPUB progress", isOn: $showMarginPercent)
            Toggle("Show EPUB clock", isOn: $showMarginClock)
            Picker("Keep screen awake", selection: $keepScreenAwake) {
                ForEach(KeepAwakeSetting.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("keepScreenAwakePicker")
        } header: {
            SettingsSectionHeader(theme: theme, title: "Reading")
        }
        .listRowBackground(Color(theme.sheetCardSurfaceColor))
    }

    private var aboutSection: some View {
        Section {
            SettingsIconRow(
                theme: theme,
                icon: Image(systemName: SettingsRowPalette.version.symbolName),
                iconBackground: SettingsRowPalette.version.background.color,
                title: "Version",
                trailingValue: Self.appVersion,
                showsChevron: false
            )
            .accessibilityIdentifier("settingsVersion")
            NavigationLink {
                ThirdPartyNoticesView(theme: theme)
            } label: {
                SettingsIconRow(
                    theme: theme,
                    icon: Image(systemName: SettingsRowPalette.thirdPartyNotices.symbolName),
                    iconBackground: SettingsRowPalette.thirdPartyNotices.background.color,
                    title: "Third-Party Notices",
                    showsChevron: false
                )
            }
            .accessibilityIdentifier("settingsThirdPartyNotices")
            Button {
                isCopyingLogs = true
                Task {
                    let store = DiagnosticsLogStore()
                    await store.load()
                    logsCopy = LogCopyFeedback.copy(
                        store.exportText(), hasLines: !store.entries.isEmpty
                    ) { UIPasteboard.general.string = $0 }
                    isCopyingLogs = false
                }
            } label: {
                SettingsIconRow(
                    theme: theme,
                    icon: Image(systemName: "doc.on.doc"),
                    iconBackground: SettingsRowPalette.diagnostics.background.color,
                    title: logsCopy.title(idle: "Copy Logs", copied: "Logs Copied"),
                    showsChevron: false
                )
            }
            .disabled(isCopyingLogs)
            .accessibilityIdentifier("settingsCopyLogs")
            Button {
                let text = ReaderPerformance.exportText()
                performanceLogCopy = LogCopyFeedback.copy(text, hasLines: !text.isEmpty) {
                    UIPasteboard.general.string = $0
                }
            } label: {
                SettingsIconRow(
                    theme: theme,
                    icon: Image(systemName: "doc.on.doc"),
                    iconBackground: SettingsRowPalette.diagnostics.background.color,
                    title: performanceLogCopy.title(
                        idle: "Copy performance log", copied: "Performance Log Copied"),
                    showsChevron: false
                )
            }
            .accessibilityIdentifier("settingsCopyPerformanceLog")
        } header: {
            SettingsSectionHeader(theme: theme, title: "About")
        }
        .listRowBackground(Color(theme.sheetCardSurfaceColor))
    }

    private static var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? version : "\(version) (\(build))"
    }
}
