import SwiftUI

/// WhyThisRoute (P2 §08, S3): collapsed link; expanded list of the roads Best avoids.
/// Same roads as the map's dashed lilac lines, so they have an accessible twin. The "On your route" hazard rows
/// were removed (Filippo, 10 Dec 2026): hazards steer routing but aren't shown on a route.
struct WhyThisRoute: View {
    struct Avoided: Hashable { var name: String; var reason: String }

    @Binding var expanded: Bool
    var avoided: [Avoided] = []
    /// The row whose road the map shows (13 Dec critique §3.1); nil: the whole route.
    var focused: Int?
    /// A row tapped: the map flies to its road. nil keeps the rows plain text.
    var onSelect: ((Int) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 4) {
                    Text("Why this route").velixType(.label)
                    VelixIconView(expanded ? .chevronDown : .chevronRight, size: 18)
                }
                .foregroundStyle(Color.velix.ink)
                .frame(minHeight: CGFloat.velix.touch.min)
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .onChange(of: expanded) { _, open in AccessibilityNotification.Announcement(open ? "Expanded" : "Collapsed").post() }
            if expanded {
                SectionLabel("Avoided")
                ForEach(Array(avoided.enumerated()), id: \.offset) { i, road in
                    if let onSelect {
                        Button { onSelect(i) } label: { AvoidedRow(avoided: road, focused: focused == i, tappable: true) }
                            .buttonStyle(.plain)
                            .accessibilityHint(focused == i ? "Double-tap to show the whole route." : "Double-tap to show it on the map.")
                    } else {
                        AvoidedRow(avoided: road)
                    }
                }
            }
        }
    }
}

/// AvoidedRow: dashed lilac line, street name, the reason it was avoided.
struct AvoidedRow: View {
    let avoided: WhyThisRoute.Avoided
    /// Its road is the one on the map: the selected ink outline of RouteCard.
    var focused = false
    /// A row of a list the map follows (WhyThisRoute with `onSelect`).
    var tappable = false
    var body: some View {
        HStack(spacing: CGFloat.velix.s) {
            AvoidedLineGlyph().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 0) {
                Text(avoided.name).velixType(.rowTitle).foregroundStyle(Color.velix.ink)
                Text("✕ \(avoided.reason)").velixType(VelixType.rowSubtitle).fontWeight(.bold).foregroundStyle(Color.velix.avoidedInk)
            }
            Spacer(minLength: 0)
        }
        // Tappable rows keep the outline inside the scrolling list (it clips): an inset, the same focused or not.
        .padding(.horizontal, tappable ? CGFloat.velix.xs : 0)
        .padding(.vertical, CGFloat.velix.s)
        .frame(minHeight: 64)
        .contentShape(Rectangle())
        .overlay(alignment: .top) { Rectangle().fill(Color.velix.line).frame(height: 1) }
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: CGFloat.velix.radius.card).strokeBorder(Color.velix.ink, lineWidth: 2)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Avoided: \(avoided.name), \(avoided.reason)")
        .accessibilityAddTraits(focused ? [.isStaticText, .isSelected] : .isStaticText)
    }
}

/// The avoided-road key: dashed lilac, as drawn in the P2 rows.
struct AvoidedLineGlyph: View {
    var body: some View {
        Canvas { ctx, size in
            // Three short dashes, as the P2 row key.
            for i in 0 ..< 3 {
                let x = 2 + Double(i) * 10
                ctx.fill(Path(CGRect(x: x, y: size.height / 2 - 1.5, width: 6, height: 3)), with: .color(Color.velix.avoided))
            }
        }
        .accessibilityHidden(true)
    }
}

#Preview {
    VStack(alignment: .leading) {
        WhyThisRoute(expanded: .constant(false))
        WhyThisRoute(expanded: .constant(true),
                     avoided: [.init(name: "Corso Buenos Aires", reason: "Rails along lane"), .init(name: "Via Plinio", reason: "Cobbles 300 m")])
    }
    .padding().background(Color.velix.canvas)
}
