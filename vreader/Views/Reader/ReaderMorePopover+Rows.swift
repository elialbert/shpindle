// Purpose: Row rendering for `ReaderMorePopover` — the per-row button
// (icon chip + label + sub-detail + trailing accessory). Split from
// ReaderMorePopover.swift for the ~300-line file budget.
//
// @coordinates-with: ReaderMorePopover.swift, ReaderMoreMenuRow.swift,
//   ReaderThemeV2.swift

#if canImport(UIKit)
import SwiftUI

extension ReaderMorePopover {

    // MARK: - Rows

    func rowButton(_ row: ReaderMoreMenuRow) -> some View {
        let active = row.isActive(
            ttsPlaying: ttsPlaying,
            autoTurnOn: autoTurnOn
        )
        let sub = row.subDetail(
            ttsPlaying: ttsPlaying,
            autoTurnOn: autoTurnOn,
            autoTurnInterval: autoTurnInterval
        )
        return Button {
            // Post first, then dismiss — the host's notification
            // observer and the popover teardown are independent.
            NotificationCenter.default.post(name: row.notification, object: nil)
            onClose()
        } label: {
            HStack(spacing: 12) {
                iconChip(for: row, active: active)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.label)
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(Color(theme.inkColor))
                        .lineLimit(1)
                    if let sub {
                        Text(sub)
                            .font(.system(size: 11))
                            .foregroundStyle(Color(theme.subColor))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                trailingAccessory(for: row)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(row.accessibilityIdentifier)
    }

    /// 28×28 rounded icon chip. Per the design, an active row lifts
    /// the chip to a faint accent tint; otherwise it's a neutral
    /// low-contrast fill.
    func iconChip(
        for row: ReaderMoreMenuRow,
        active: Bool
    ) -> some View {
        let accent = Color(theme.accentColor)
        let chipFill: Color = active
            ? accent.opacity(theme.isDark ? 0.20 : 0.10)
            : (theme.isDark
                ? Color.white.opacity(0.05)
                : Color.black.opacity(0.04))
        return RoundedRectangle(cornerRadius: 8)
            .fill(chipFill)
            .frame(width: 28, height: 28)
            .overlay(
                Image(systemName: row.systemImage)
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(active ? accent : Color(theme.inkColor))
            )
    }

    /// Trailing accessory — driven by `ReaderMoreMenuRow.trailingControl`:
    /// an inline toggle switch for the toggle rows (Auto-turn), a
    /// chevron for tap rows. `.none` renders no trailing accessory; no row currently uses it, but
    /// the variant is preserved so the design's "no trailing control"
    /// possibility remains expressible.
    @ViewBuilder
    func trailingAccessory(for row: ReaderMoreMenuRow) -> some View {
        switch row.trailingControl(autoTurnOn: autoTurnOn) {
        case .toggle(let on):
            ReaderMoreToggle(isOn: on, theme: theme)
        case .chevron:
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Color(theme.subColor))
        case .none:
            EmptyView()
        }
    }
}
#endif
