import SwiftUI

/// System-style trailing shortcut hint: subdued secondary text aligned to the right edge.
struct ShortcutHint: View {
    let keys: String

    var body: some View {
        Text(keys)
            .font(.callout.monospacedDigit())
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.trailing)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityHidden(true)
    }
}

/// A label paired with a right-aligned shortcut hint, matching macOS menu item layout.
struct ShortcutRow: View {
    let title: String
    var systemImage: String? = nil
    let keys: String?

    var body: some View {
        HStack(spacing: 8) {
            if let systemImage { Image(systemName: systemImage) }
            Text(title)
            Spacer(minLength: 16)
            if let keys { ShortcutHint(keys: keys) }
        }
        .frame(minWidth: 190, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(keys.map { "\(title)，快捷键 \($0)" } ?? title)
    }
}
