// Purpose: Task 0180 — the reading-status row of Book Details: Want to read /
// Reading / Finished / Did not finish (or none), with the started and finished
// dates. Changes go through the recorder's ordered writes to `ReadingStatsStore`
// and push as `book_state/update` (shpindex §24.3).
//
// Key decisions:
// - Loads the status when shown; a load that lands after the user already
//   picked never overwrites the pick (`picked`).
//
// @coordinates-with: BookDetailsSheet.swift, ReadingStatsStore.swift

#if canImport(UIKit)
import SwiftUI

struct ReadingStatusPicker: View {
    let fingerprintKey: String
    let theme: ReaderThemeV2
    let recorder: ReadingSessionRecorder

    @State private var info = ReadingStatusInfo()
    @State private var loaded = false
    @State private var picked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Status")
                    .font(.system(size: 14))
                    .foregroundStyle(Color(theme.subColor))
                Spacer()
                Menu {
                    Picker("Status", selection: selection) {
                        Text("None").tag(ReadingStatus?.none)
                        ForEach(ReadingStatus.allCases) { status in
                            Text(status.label).tag(ReadingStatus?.some(status))
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(info.status?.label ?? "None")
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 11))
                    }
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color(theme.inkColor))
                }
                .disabled(!loaded)
                .accessibilityLabel("Reading status")
                .accessibilityValue(info.status?.label ?? "None")
                .accessibilityIdentifier("bookDetails.readingStatus")
            }
            if let dates = datesLine {
                Text(dates)
                    .font(.system(size: 12))
                    .foregroundStyle(Color(theme.subColor))
                    .accessibilityIdentifier("bookDetails.readingDates")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .task {
            let current = await recorder.statusInfo(fingerprintKey: fingerprintKey)
            if !picked { info = current }
            loaded = true
        }
    }

    private var selection: Binding<ReadingStatus?> {
        Binding(
            get: { info.status },
            set: { status in
                picked = true
                info.status = status
                let key = fingerprintKey
                Task {
                    let updated = await recorder.setStatus(status, fingerprintKey: key)
                    // A later pick wins over an earlier write's answer.
                    if info.status == updated.status { info = updated }
                }
            }
        )
    }

    private var datesLine: String? {
        var parts: [String] = []
        if let started = info.startedAt { parts.append("Started \(ReadingStatusDate.display(started))") }
        if let finished = info.finishedAt { parts.append("Finished \(ReadingStatusDate.display(finished))") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
#endif
