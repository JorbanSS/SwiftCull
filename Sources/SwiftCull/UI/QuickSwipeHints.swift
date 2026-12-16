import SwiftUI

struct QuickSwipeHints: View {
    let progress: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            hint("左滑删除", icon: "arrow.left", tint: .red, iconFirst: true)
            Spacer(minLength: 12)
            hint("右滑保留", icon: "arrow.right", tint: .green, iconFirst: false)
        }
        .padding(.horizontal, 38)
        .padding(.bottom, 38)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .opacity(max(0, 1 - abs(progress) * 3))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func hint(_ text: String, icon: String, tint: Color, iconFirst: Bool) -> some View {
        HStack(spacing: 6) {
            if iconFirst { Image(systemName: icon).foregroundStyle(tint) }
            Text(text)
            if !iconFirst { Image(systemName: icon).foregroundStyle(tint) }
        }
        .font(.callout.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.black.opacity(0.68), in: .capsule)
        .overlay(Capsule().stroke(.white.opacity(0.14), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
    }
}
