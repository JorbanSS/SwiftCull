import SwiftUI

struct QuickSwipeHints: View {
    let progress: CGFloat

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 0) {
                hint("左滑删除", icon: "arrow.left", tint: .red, iconFirst: true)
                Spacer(minLength: 12)
                hint("右滑保留", icon: "arrow.right", tint: .green, iconFirst: false)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .opacity(max(0, 1 - abs(progress) * 3))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func hint(_ text: String, icon: String, tint: Color, iconFirst: Bool) -> some View {
        HStack(spacing: 6) {
            if iconFirst { Image(systemName: icon).foregroundStyle(tint) }
            Text(text).foregroundStyle(.primary)
            if !iconFirst { Image(systemName: icon).foregroundStyle(tint) }
        }
        .font(.callout.weight(.semibold))
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .glassEffect(.regular.tint(tint.opacity(0.28)), in: .capsule)
    }
}
