import SwiftUI

/// AvoidChips (You, Filippo 22–23 Dec; no design reference, see DECISIONS): what Best avoids on every ride, one chip
/// each. Tap to tick or untick; unticked, Velix doesn't mind it. Weights are fixed and per ride type.
struct AvoidChips: View {
    var items: [Avoid] = Avoid.allCases
    @Binding var avoided: Set<Avoid>

    var body: some View {
        ChipFlow(spacing: CGFloat.velix.xs) {
            ForEach(items, id: \.self) { item in chip(item) }
        }
        .padding(.vertical, CGFloat.velix.s)
    }

    private func chip(_ item: Avoid) -> some View {
        let on = avoided.contains(item)
        return Button {
            if on { avoided.remove(item) } else { avoided.insert(item) }
        } label: {
            HStack(spacing: 4) {
                if on { VelixIconView(.check, size: 16) }
                Text(item.title).velixType(.label)
            }
            .foregroundStyle(on ? Color.velix.surface : Color.velix.ink2)
            .padding(.horizontal, 12).frame(minHeight: 36)
            .background(on ? Color.velix.ink : Color.velix.surface, in: Capsule())
            .overlay { if !on { Capsule().strokeBorder(Color.velix.line, lineWidth: 1) } }
            .frame(minHeight: CGFloat.velix.touch.min)
            .contentShape(Rectangle())
        }
        .buttonStyle(VelixPressStyle())
        .accessibilityLabel(item.title)
        .accessibilityValue(on ? "Preferred" : "Don't mind")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityHint("Double-tap to \(on ? "stop preferring it" : "prefer it").")
    }
}

/// Lays chips out left to right, wrapping onto new lines.
struct ChipFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for i in row.indices {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [(indices: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(indices: [Int], width: CGFloat, height: CGFloat)] = []
        for (i, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            if let last = rows.last, last.width + spacing + size.width <= width {
                rows[rows.count - 1].indices.append(i)
                rows[rows.count - 1].width += spacing + size.width
                rows[rows.count - 1].height = max(last.height, size.height)
            } else {
                rows.append(([i], size.width, size.height))
            }
        }
        return rows
    }
}
