// Purpose: "Recent searches" list shown in place of results while the
// search field is empty. Swipe a row to delete; "Clear" removes all.
//
// @coordinates-with: SearchView.swift, SearchViewModel.swift

import SwiftUI

struct SearchHistoryList: View {
    let entries: [String]
    let theme: ReaderThemeV2
    let onSelect: (String) -> Void
    let onDelete: (String) -> Void
    let onClear: () -> Void

    var body: some View {
        List {
            Section {
                ForEach(entries, id: \.self) { entry in
                    Button { onSelect(entry) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "clock.arrow.circlepath")
                                .foregroundStyle(Color(theme.subColor))
                            Text(entry)
                                .foregroundStyle(Color(theme.inkColor))
                                .lineLimit(1)
                            Spacer()
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Recent search: \(entry)")
                    .accessibilityHint("Searches again")
                    .accessibilityIdentifier("searchHistoryRow")
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) { onDelete(entry) } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .accessibilityAction(named: "Delete") { onDelete(entry) }
                    .listRowBackground(Color.clear)
                }
            } header: {
                HStack {
                    Text("Recent searches")
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Clear", action: onClear)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color(theme.accentColor))
                        .accessibilityLabel("Clear recent searches")
                        .accessibilityIdentifier("searchHistoryClearButton")
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .accessibilityIdentifier("searchHistoryList")
    }
}
