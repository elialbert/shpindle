// Purpose: Task 0004 — in-app Third-Party Notices screen surfacing bundled
// font and open-source library licenses (starting with Literata 3.103 under
// the SIL Open Font License 1.1, alongside Source Serif 4, Inter, and Readium).
//
// Key decisions:
// - Pure value model (`ThirdPartyNotice`) separate from the SwiftUI view so
//   unit tests verify every bundled license resource loads cleanly.
// - Reads bundled font license files (`Literata-LICENSE.txt`,
//   `SourceSerif4-LICENSE.md`, `Inter-LICENSE.txt`) directly from the app
//   bundle so the displayed license text stays in sync with the shipped files.
// - Theme-tinted with `ReaderThemeV2` to match `SettingsView` and
//   `DiagnosticsLogView`.
//
// @coordinates-with: SettingsView.swift, SettingsRowPalette.swift,
//   THIRD_PARTY_NOTICES.md, ThirdPartyNoticesTests.swift

import SwiftUI

/// Metadata and bundled license loader for one third-party component.
struct ThirdPartyNotice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let version: String
    let copyright: String
    let licenseName: String
    let upstreamURL: String
    let bundledLicenseResource: String?
    let bundledLicenseExtension: String?
    let inlineLicenseSummary: String

    /// Loads the full license text from the app bundle when a bundled license
    /// resource is declared, falling back to `inlineLicenseSummary`.
    func loadLicenseText(bundle: Bundle = .main) -> String? {
        if let resource = bundledLicenseResource,
           let ext = bundledLicenseExtension {
            guard let url = bundle.url(forResource: resource, withExtension: ext) else {
                return nil
            }
            return try? String(contentsOf: url, encoding: .utf8)
        }
        return inlineLicenseSummary
    }

    /// Canonical list of third-party components shipped in vreader.
    static let all: [ThirdPartyNotice] = [
        ThirdPartyNotice(
            id: "literata",
            name: "Literata",
            version: "3.103",
            copyright: "Copyright 2017 The Literata Project Authors",
            licenseName: "SIL Open Font License 1.1",
            upstreamURL: "https://github.com/googlefonts/literata",
            bundledLicenseResource: "Literata-LICENSE",
            bundledLicenseExtension: "txt",
            inlineLicenseSummary: "Licensed under the SIL Open Font License, Version 1.1."
        ),
        ThirdPartyNotice(
            id: "source-serif-4",
            name: "Source Serif 4",
            version: "4.005",
            copyright: "Copyright 2014–2023 Adobe",
            licenseName: "SIL Open Font License 1.1",
            upstreamURL: "https://github.com/adobe-fonts/source-serif",
            bundledLicenseResource: "SourceSerif4-LICENSE",
            bundledLicenseExtension: "md",
            inlineLicenseSummary: "Licensed under the SIL Open Font License, Version 1.1."
        ),
        ThirdPartyNotice(
            id: "inter",
            name: "Inter",
            version: "4.1",
            copyright: "Copyright 2020 The Inter Project Authors",
            licenseName: "SIL Open Font License 1.1",
            upstreamURL: "https://github.com/rsms/inter",
            bundledLicenseResource: "Inter-LICENSE",
            bundledLicenseExtension: "txt",
            inlineLicenseSummary: "Licensed under the SIL Open Font License, Version 1.1."
        ),
        ThirdPartyNotice(
            id: "readium-swift-toolkit",
            name: "Readium Swift Toolkit",
            version: "3.9.0",
            copyright: "Copyright 2018–2026 Readium Foundation",
            licenseName: "BSD 3-Clause License",
            upstreamURL: "https://github.com/readium/swift-toolkit",
            bundledLicenseResource: nil,
            bundledLicenseExtension: nil,
            inlineLicenseSummary: "Licensed under the BSD 3-Clause License. See https://github.com/readium/swift-toolkit/blob/main/LICENSE."
        ),
    ]
}

/// Lists third-party fonts and libraries bundled with vreader.
struct ThirdPartyNoticesView: View {
    let theme: ReaderThemeV2

    var body: some View {
        List {
            ForEach(ThirdPartyNotice.all) { notice in
                NavigationLink {
                    ThirdPartyNoticeDetailView(notice: notice, theme: theme)
                } label: {
                    noticeRow(notice)
                }
            }
            .listRowBackground(Color(theme.sheetCardSurfaceColor))
        }
        .scrollContentBackground(.hidden)
        .background(Color(theme.sheetSurfaceColor))
        .navigationTitle("Third-Party Notices")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .accessibilityIdentifier("thirdPartyNoticesView")
    }

    private func noticeRow(_ notice: ThirdPartyNotice) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(notice.name)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color(theme.inkColor))
                Spacer()
                Text(notice.version)
                    .font(.caption)
                    .foregroundStyle(Color(theme.subColor))
            }
            Text(notice.licenseName)
                .font(.caption)
                .foregroundStyle(Color(theme.subColor))
        }
        .padding(.vertical, 2)
    }
}

/// Detail screen showing the full license text for a single notice.
private struct ThirdPartyNoticeDetailView: View {
    let notice: ThirdPartyNotice
    let theme: ReaderThemeV2

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                headerBlock
                Divider()
                Text(notice.loadLicenseText() ?? notice.inlineLicenseSummary)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Color(theme.inkColor))
                    .textSelection(.enabled)
            }
            .padding(16)
        }
        .background(Color(theme.sheetSurfaceColor))
        .navigationTitle(notice.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }

    private var headerBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(notice.name) \(notice.version)")
                .font(.headline)
                .foregroundStyle(Color(theme.inkColor))
            Text(notice.copyright)
                .font(.subheadline)
                .foregroundStyle(Color(theme.subColor))
            Text(notice.licenseName)
                .font(.subheadline)
                .foregroundStyle(Color(theme.subColor))
            Text(notice.upstreamURL)
                .font(.caption)
                .foregroundStyle(Color(theme.accentColor))
                .textSelection(.enabled)
        }
    }
}
