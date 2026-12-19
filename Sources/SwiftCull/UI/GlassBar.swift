import SwiftUI

/// Press feedback for controls inside the shared floating glass bars, matching native button highlighting.
struct GlassPressButtonStyle<S: Shape>: ButtonStyle {
    let shape: S

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color.primary.opacity(0.22) : Color.clear, in: shape)
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

/// 32×32 icon control shared by comparison, slideshow and export preview bars.
struct GlassBarIconButton: View {
    let title: String
    let systemImage: String
    let help: String
    var tint: Color = .primary
    var isActive = false
    let action: () -> Void
    @ViewState private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title3.weight(.medium))
                .foregroundStyle(isActive ? Color.white : tint)
                .frame(width: 32, height: 32)
                .background(isActive ? Color.accentColor
                                      : (hovering && isEnabled ? Color.primary.opacity(0.12) : Color.clear),
                            in: Circle())
                .contentShape(.circle)
        }
        .buttonStyle(GlassPressButtonStyle(shape: Circle()))
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

/// Text or text+icon control with the same 32pt height as the icon buttons.
struct GlassBarTextButton: View {
    let title: String
    var systemImage: String? = nil
    var isActive = false
    let action: () -> Void
    @ViewState private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage { Image(systemName: systemImage) }
                Text(title)
            }
            .font(.callout.weight(.semibold))
            .foregroundStyle(isActive ? Color.white : Color.primary)
            .padding(.horizontal, 8)
            .frame(minHeight: 32)
            .background(isActive ? Color.accentColor
                                  : (hovering && isEnabled ? Color.primary.opacity(0.12) : Color.clear),
                        in: Capsule())
            .contentShape(.capsule)
        }
        .buttonStyle(GlassPressButtonStyle(shape: Capsule()))
        .onHover { hovering = $0 }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

/// Thin separator used between controls inside the shared glass bars.
struct GlassBarDivider: View {
    var body: some View {
        Divider()
            .frame(height: 22)
            .overlay(Color.primary.opacity(0.25))
    }
}

/// One continuous Liquid Glass capsule, matching the comparison bar styling.
struct GlassBarSurface<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 4) { content }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .glassEffect(.regular, in: Capsule())
            .environment(\.colorScheme, .dark)
    }
}
