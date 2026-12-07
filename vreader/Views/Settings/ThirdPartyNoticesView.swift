// Purpose: Task 0004/0037 — in-app Third-Party Notices screen listing every
// third-party component that ships in the app, with its licence text.
//
// Key decisions:
// - `THIRD_PARTY_NOTICES.md` is the single source of truth: it is bundled as an
//   app resource and parsed here, so the repo file and the screen cannot drift.
// - Pure value model (`ThirdPartyNotice`) separate from the SwiftUI view so
//   unit tests verify the bundled notices parse completely.
// - Theme-tinted with `ReaderThemeV2` to match `SettingsView` and
//   `DiagnosticsLogView`.
//
// @coordinates-with: SettingsView.swift, SettingsRowPalette.swift,
//   THIRD_PARTY_NOTICES.md, ThirdPartyNoticesTests.swift

import SwiftUI

/// One third-party component, parsed from a `##` section of the notices file.
struct ThirdPartyNotice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let version: String
    let copyright: String
    let licenseName: String
    let upstreamURL: String
    /// The section's note followed by the contents of its code fences.
    let licenseText: String

    /// Components shipped in the app, in the order the notices file lists them.
    static let all: [ThirdPartyNotice] = load()

    static func load(bundle: Bundle = .main) -> [ThirdPartyNotice] {
        guard let url = bundle.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md"),
              let markdown = try? String(contentsOf: url, encoding: .utf8) else {
            return []
        }
        return parse(markdown)
    }

    /// Splits the notices markdown into one notice per `## ` heading. Lines
    /// inside code fences are licence text, even if they look like markdown.
    static func parse(_ markdown: String) -> [ThirdPartyNotice] {
        var sections: [(name: String, fields: [String: String], body: [Substring])] = []
        var inFence = false
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") {
                inFence.toggle()
            } else if !inFence, line.hasPrefix("## ") {
                sections.append((String(line.dropFirst(3)), [:], []))
            } else if !sections.isEmpty {
                if !inFence, let field = parseField(line) {
                    sections[sections.count - 1].fields[field.key] = field.value
                } else {
                    sections[sections.count - 1].body.append(line)
                }
            }
        }
        return sections.map { section in
            ThirdPartyNotice(
                id: section.name.lowercased().replacingOccurrences(of: " ", with: "-"),
                name: section.name,
                version: section.fields["Version"] ?? "",
                copyright: section.fields["Copyright"] ?? "",
                licenseName: section.fields["License"] ?? "",
                upstreamURL: section.fields["Source"] ?? "",
                licenseText: section.body.joined(separator: "\n")
                    .trimmingCharacters(in: .newlines)
            )
        }
    }

    /// Parses a `- **Key:** value` bullet.
    private static func parseField(_ line: Substring) -> (key: String, value: String)? {
        guard line.hasPrefix("- **"), let end = line.range(of: ":** ") else { return nil }
        let key = line[line.index(line.startIndex, offsetBy: 4)..<end.lowerBound]
        return (String(key), String(line[end.upperBound...]))
    }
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
            // Lazy, one Text per paragraph: some licence texts are long enough
            // that a single Text can fail to render.
            LazyVStack(alignment: .leading, spacing: 12) {
                headerBlock
                Divider()
                let paragraphs = notice.licenseText.components(separatedBy: "\n\n")
                ForEach(paragraphs.indices, id: \.self) { index in
                    Text(paragraphs[index])
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Color(theme.inkColor))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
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
