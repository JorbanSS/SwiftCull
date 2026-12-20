import SwiftUI

struct StarRating: View {
    let stars: Int
    let choose: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(1...5, id: \.self) { n in
                Button {
                    choose(n)
                } label: {
                    Image(systemName: n <= stars ? "star.fill" : "star")
                        .foregroundStyle(n <= stars ? Color.orange : Color.secondary)
                        .frame(width: 21, height: 24).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(n) 星")
                .accessibilityAddTraits(n == stars ? .isSelected : [])
            }
        }
    }
}


extension PhotoColorLabel {
    var swatch: Color {
        switch self {
        case .red: .red
        case .yellow: .yellow
        case .green: .green
        case .blue: .blue
        case .purple: .purple
        }
    }

    /// Muted label tint with the same brightness as the neutral thumbnail backdrop.
    func background(selected: Bool, grid: Bool = false) -> Color {
        let hue: Double = switch self {
        case .red: 0.0
        case .yellow: 0.14
        case .green: 0.38
        case .blue: 0.60
        case .purple: 0.78
        }
        let brightness = grid ? (selected ? 202.0 : 146.0) : (selected ? 203.0 : 157.0)
        return Color(hue: hue, saturation: 0.32, brightness: brightness / 255)
    }
}
