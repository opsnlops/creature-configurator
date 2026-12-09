import SwiftUI

/// A row with a chevron that shows or hides its content below it.
///
/// Stands in for `DisclosureGroup`, which doesn't expand inside a grouped `Form` on macOS 27
/// (clicking the chevron or the title does nothing).
struct ExpandableRow<Content: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    @ViewBuilder var content: Content

    var body: some View {
        Button {
            withAnimation(.snappy) { isExpanded.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                Text(title)
                Spacer()
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
        .accessibilityHint(isExpanded ? "Hides the \(title.lowercased())" : "Shows the \(title.lowercased())")

        if isExpanded {
            content
        }
    }
}
