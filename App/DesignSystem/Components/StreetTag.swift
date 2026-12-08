import SwiftUI

/// StreetTag: the street of the next turn, on the route just past it, while riding (Filippo, 7 Nov, after Apple Maps:
/// which street to turn into). Drawn into the map by ``MapImages`` (`street-<id>`).
/// The tag stands beside its point, not over the line (Filippo, 8 Dec): a right turn's street runs right, toward the
/// map controls, so the pill reaches left and its tail drops from its right corner to the point; a left turn mirrors
/// it. The tail lifts the pill ``lift`` above the point, clear of the route line.
struct StreetTag: View {
    let name: String
    var side: MapRouteModel.Street.Side = .right

    /// From the point on the route to the pill's bottom edge.
    static let lift: CGFloat = 18

    var body: some View {
        VStack(alignment: side == .right ? .trailing : .leading, spacing: 0) {
            Text(name)
                .velixType(VelixType.label.sized(15, lineHeight: 19))
                .lineLimit(1)
                .foregroundStyle(Color.velix.accentInk)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Color.velix.accent, in: RoundedRectangle(cornerRadius: CGFloat.velix.radius.chip))
                .overlay { RoundedRectangle(cornerRadius: CGFloat.velix.radius.chip).strokeBorder(Color.velix.casing, lineWidth: 1.5) }
            Tail(toRight: side == .right).fill(Color.velix.casing).frame(width: 10, height: Self.lift)
        }
        .accessibilityHidden(true)   // the maneuver banner says the street
    }

    /// A thin wedge from under the pill's corner down to the point: its tip is the image's bottom corner (the
    /// symbol's anchor), so the tag reads as standing beside the street rather than on it.
    private struct Tail: Shape {
        let toRight: Bool
        func path(in r: CGRect) -> Path {
            var p = Path()
            let tip = CGPoint(x: toRight ? r.maxX : r.minX, y: r.maxY)
            p.move(to: CGPoint(x: toRight ? r.maxX - r.width : r.minX + r.width, y: r.minY))
            p.addLine(to: CGPoint(x: toRight ? r.maxX - 2 : r.minX + 2, y: r.minY))
            p.addLine(to: tip)
            p.closeSubpath()
            return p
        }
    }
}

#Preview {
    VStack(spacing: 16) {
        StreetTag(name: "Via Giovanni Bellezza", side: .right)
        StreetTag(name: "Via Altaguardia", side: .left)
    }
    .padding().background(Color.velix.canvas)
}
