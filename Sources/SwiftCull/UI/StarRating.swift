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
}
