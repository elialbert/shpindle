// Purpose: Non-interactive reader-chrome labels are small (11-14 pt text), and
// the accessibility audit flags any element under 44 pt as a too-small hit
// area. This gives the label a 44 × 44 pt minimum accessibility frame without
// changing layout (the extra height is cancelled by negative padding).

import SwiftUI

extension View {
    /// Presents the view as one accessibility element at least 44 × 44 pt minimum,
    /// with no change to its laid-out size.
    func auditSafeLabel(_ label: String, traits: AccessibilityTraits = []) -> some View {
        modifier(MinimumHitHeight(wrapsAccessibilityElement: true, label: label, traits: traits))
    }

    /// Makes the view's hit area (and accessibility frame) at least 44 × 44 pt minimum
    /// without changing its laid-out size.
    func minimumHitHeight() -> some View {
        modifier(MinimumHitHeight(wrapsAccessibilityElement: false, label: "", traits: []))
    }
}

private struct MinimumHitHeight: ViewModifier {
    let wrapsAccessibilityElement: Bool
    let label: String
    let traits: AccessibilityTraits
    private static let minimum: CGFloat = 44

    @State private var size: CGSize = .zero

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .frame(minWidth: Self.minimum, minHeight: Self.minimum)
            .contentShape(Rectangle())
            .modifier(OptionalLabelElement(enabled: wrapsAccessibilityElement, label: label, traits: traits))
            .padding(.vertical, -max(0, (Self.minimum - size.height) / 2))
            .padding(.horizontal, -max(0, (Self.minimum - size.width) / 2))
    }
}

private struct OptionalLabelElement: ViewModifier {
    let enabled: Bool
    let label: String
    let traits: AccessibilityTraits

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
                .accessibilityAddTraits(traits)
        } else {
            content
        }
    }
}
