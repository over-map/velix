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
        let shape = Bubble(lift: Self.lift, radius: CGFloat.velix.radius.chip, toRight: side == .right)
        Text(name)
            .velixType(VelixType.label.sized(15, lineHeight: 19))
            .lineLimit(1)
            .foregroundStyle(Color.velix.accentInk)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .padding(.bottom, Self.lift)
            .background {
                shape.fill(Color.velix.accent)
                    .overlay { shape.stroke(Color.velix.casing, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round)) }
            }
            .padding(Self.inset)
            .accessibilityHidden(true)   // the maneuver banner says the street
    }

    /// Room for the outline's outer half: the tip stays inside the image, a hair from its bottom corner (the anchor).
    static let inset: CGFloat = 1

    /// The pill and its pointer as one outline (8 Dec: a separate dark wedge read as broken). The pointer continues the
    /// pill's side down to the image's bottom corner, on the turn's side, and slants back to the pill's bottom edge.
    struct Bubble: Shape {
        let lift: CGFloat
        let radius: CGFloat
        let toRight: Bool
        /// The pointer's base on the pill's bottom edge.
        static let base: CGFloat = 12
        /// The rounded tip (it ends about 4 pt above the point) and the soft join where the pointer meets the pill.
        static let tipRadius: CGFloat = 3
        static let joinRadius: CGFloat = 6

        func path(in rect: CGRect) -> Path {
            let w = rect.width, h = rect.height - lift, r = min(radius, h / 2)
            var p = Path()
            p.move(to: CGPoint(x: r, y: 0))
            p.addLine(to: CGPoint(x: w - r, y: 0))
            p.addArc(tangent1End: CGPoint(x: w, y: 0), tangent2End: CGPoint(x: w, y: r), radius: r)
            // The pill's edge runs straight down into the pointer; the tip and the join back into the pill are
            // rounded (Filippo, 9 Dec: the sharp pointer didn't match the UI's rounded corners).
            p.addArc(tangent1End: CGPoint(x: w, y: h + lift), tangent2End: CGPoint(x: w - r - Self.base, y: h),
                     radius: Self.tipRadius)                       // the tip, under the pill's right edge
            p.addArc(tangent1End: CGPoint(x: w - r - Self.base, y: h), tangent2End: CGPoint(x: r, y: h),
                     radius: Self.joinRadius)
            p.addLine(to: CGPoint(x: r, y: h))
            p.addArc(tangent1End: CGPoint(x: 0, y: h), tangent2End: CGPoint(x: 0, y: h - r), radius: r)
            p.addLine(to: CGPoint(x: 0, y: r))
            p.addArc(tangent1End: CGPoint(x: 0, y: 0), tangent2End: CGPoint(x: r, y: 0), radius: r)
            p.closeSubpath()
            let mirrored = toRight ? p : p.applying(CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -w, y: 0))
            return mirrored.offsetBy(dx: rect.minX, dy: rect.minY)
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
