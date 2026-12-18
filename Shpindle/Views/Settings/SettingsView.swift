import SwiftUI
import UIKit

/// App settings presented from the library.
struct SettingsView: View {
    @Environment(\.shpindexSync) private var shpindexSync
    @Environment(\.dismiss) private var dismiss

    @AppStorage(ReaderSettingsStore.keepScreenAwakeKey) private var keepScreenAwake = KeepAwakeSetting.default
    /// Task 0134: hold-and-slide brightness on the page's right edge.
    @AppStorage(EdgeBrightnessGesture.enabledKey) private var brightnessGesture = true
    /// Task 0111: sync reader and library settings with Shpindex. On by default.
    @AppStorage(ShpindexPrefsSync.enabledKey) private var syncSettings = true
    /// Task 0219: which update-center categories record entries. All on by default.
    @AppStorage(UpdateCategory.sharedBooks.defaultsKey) private var updatesSharedBooks = true
    @AppStorage(UpdateCategory.myDevices.defaultsKey) private var updatesMyDevices = true
    @AppStorage(UpdateCategory.syncProblems.defaultsKey) private var updatesSyncProblems = true
    @AppStorage(UpdateCategory.teammates.defaultsKey) private var updatesTeammates = true
    /// Task 0110: UserDefaults-backed, like the reader's own store, so edits made
    /// here are what the Display sheet and the next opened book read.
    @State private var displayStore = ReaderSettingsStore()
    /// Task 0115: standalone service, used only for voice choice + previews here.
    @State private var ttsService = TTSService()
    @State private var isCopyingLogs = false
    @State private var logsCopy = LogCopyFeedback.idle
    @State private var performanceLogCopy = LogCopyFeedback.idle
    @State private var reportModel: ReportProblemModel?
    @State private var logsReset = CopyResetTimer()
    @State private var performanceReset = CopyResetTimer()

    /// Task 0144: follows the stored reader theme live. The environment colour
    /// scheme did not reach an already-presented sheet until it was reopened.
    private var theme: ReaderThemeV2 { Self.chromeTheme(forReaderTheme: displayStore.theme) }

    static func chromeTheme(forReaderTheme readerTheme: ReaderThemeV2) -> ReaderThemeV2 {
        .chromeTheme(for: readerTheme.preferredColorScheme)
    }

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
                    if shpindexSync != nil { accountSection }
                    if shpindexSync != nil { updatesSection }
                    displaySection
                    readingSection
                    aboutSection
                }
                .scrollContentBackground(.hidden)
                .background(Color(theme.sheetSurfaceColor))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(.hidden, for: .navigationBar)
            }
        }
        .preferredColorScheme(displayStore.theme.preferredColorScheme)
        .accessibilityIdentifier("settingsView")
        .sheet(item: $reportModel) { ReportProblemSheet(model: $0) }
    }

    /// Returns a copy-log row to its idle title after a couple of seconds.
    /// A second tap restarts the row's timer, so it gets its own full 2 s.
    private func scheduleCopyReset(
        _ state: Binding<LogCopyFeedback>, timer: CopyResetTimer
    ) {
        timer.restart(after: state.wrappedValue.resetDelay) { state.wrappedValue = .idle }
    }

    private var accountSection: some View {
        Section {
            if let shpindexSync {
                NavigationLink {
                    ShpindexAccountView(coordinator: shpindexSync)
                } label: {
                    Label(shpindexSync.settingsRowTitle, systemImage: "person.crop.circle")
                }
                .accessibilityIdentifier("settingsShpindexAccount")
                // Task 0218: a quiet line while changes wait for the server; no alert.
                if let pending = shpindexSync.pendingStatusText {
                    Text(pending)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("settingsSyncPendingStatus")
                }
                if shpindexSync.account != nil, !shpindexSync.requiresSignIn {
                    SettingsToggleRow(
                        theme: theme,
                        icon: Image(systemName: "arrow.triangle.2.circlepath"),
                        iconBackground: SettingsRowPalette.version.background.color,
                        title: "Sync settings",
                        detail: "Theme, fonts, layout and library view on all your devices. Keep screen awake and brightness stay on this one.",
                        isOn: $syncSettings,
                        toggleAccessibilityIdentifier: "settingsSyncSettingsToggle"
                    )
                }
            }
        } header: {
            SettingsSectionHeader(theme: theme, title: "Account")
        }
        .listRowBackground(Color(theme.sheetCardSurfaceColor))
        .task { await shpindexSync?.refreshPendingChanges() }
    }

    private var updatesSection: some View {
        Section {
            Toggle("Shared books", isOn: $updatesSharedBooks)
                .accessibilityIdentifier("updatesSharedBooksToggle")
            Toggle("My devices", isOn: $updatesMyDevices)
                .accessibilityIdentifier("updatesMyDevicesToggle")
            Toggle("Teammates", isOn: $updatesTeammates)
                .accessibilityIdentifier("updatesTeammatesToggle")
            Toggle("Sync problems", isOn: $updatesSyncProblems)
                .accessibilityIdentifier("updatesSyncProblemsToggle")
        } header: {
            SettingsSectionHeader(theme: theme, title: "Updates")
        } footer: {
            Text("Choose what the bell in the library lists: new books in the shared library, reading progress and highlights from your other devices, teammates' new notes and highlights, and sync problems.")
        }
        .listRowBackground(Color(theme.sheetCardSurfaceColor))
    }

    private var displaySection: some View {
        Section {
            NavigationLink {
                ReaderSettingsPanel(store: displayStore, embedded: true)
            } label: {
                SettingsIconRow(
                    theme: theme,
                    icon: Image(systemName: "textformat.size"),
                    iconBackground: SettingsRowPalette.version.background.color,
                    title: "Display",
                    showsChevron: false
                )
            }
            .accessibilityIdentifier("settingsDisplay")
        } header: {
            SettingsSectionHeader(theme: theme, title: "Appearance")
        } footer: {
            Text("Theme, font and spacing for all books.")
        }
        .listRowBackground(Color(theme.sheetCardSurfaceColor))
    }

    private var readingSection: some View {
        Section {
            Picker("Keep screen awake", selection: $keepScreenAwake) {
                ForEach(KeepAwakeSetting.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("keepScreenAwakePicker")
            Toggle("Brightness gesture", isOn: $brightnessGesture)
                .accessibilityIdentifier("brightnessGestureToggle")
            NavigationLink {
                TTSVoicePickerView(ttsService: ttsService, language: TTSService.deviceLanguageCode)
            } label: {
                HStack {
                    Text("Read aloud")
                    Spacer()
                    Text(ttsService.effectiveVoice(forLanguage: TTSService.deviceLanguageCode)?.name ?? "System")
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("settingsReadAloud")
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
            if let diagnostics = shpindexSync?.diagnostics {
                SettingsIconRow(
                    theme: theme,
                    icon: Image(systemName: "arrow.up.doc"),
                    iconBackground: SettingsRowPalette.diagnostics.background.color,
                    title: diagnostics.statusLine,
                    showsChevron: false
                )
                .accessibilityIdentifier("settingsDiagnosticsUpload")
            }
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
                let diagnostics = shpindexSync?.diagnostics
                reportModel = ReportProblemModel(context: .settings) { note, context in
                    await diagnostics?.submitReport(note: note, context: context) ?? .signedOut
                }
            } label: {
                SettingsIconRow(
                    theme: theme,
                    icon: Image(systemName: "exclamationmark.bubble"),
                    iconBackground: SettingsRowPalette.diagnostics.background.color,
                    title: "Report a problem",
                    showsChevron: true
                )
            }
            .accessibilityIdentifier("settingsReportProblem")
            Button {
                guard !isCopyingLogs else { return }
                isCopyingLogs = true
                logsReset.cancel()
                logsCopy = .copying
                Task {
                    logsCopy = await CopyLogsAction.run(store: DiagnosticsLogStore()) {
                        UIPasteboard.general.string = $0
                    }
                    isCopyingLogs = false
                    scheduleCopyReset($logsCopy, timer: logsReset)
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
            .accessibilityIdentifier("settingsCopyLogs")
            Button {
                let text = ReaderPerformance.exportText()
                performanceLogCopy = LogCopyFeedback.copy(
                    text, lineCount: text.split(separator: "\n").count) {
                    UIPasteboard.general.string = $0
                }
                scheduleCopyReset($performanceLogCopy, timer: performanceReset)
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
