import SwiftUI

/// RouteCard (P2 §08, S3): Best selected, Fastest unselected, Best alone (one route), computing. No score (HANDOFF), and no
/// comfort mix bar (Filippo, 26 Nov: the colours meant nothing on a card; the difference line says it in words).
struct RouteCard: View {
    struct Model: Equatable {
        var name: String
        var distance: String
        var minutes: Int
        /// DifferenceLine text with `**bold**` lead; nil on an unselected Fastest card.
        var line: String?
        var selected: Bool
        /// Long rides (S7d): "2 h 20" instead of minutes.
        var time: String?
        /// Selected card only (Filippo, 21 Dec): the unwanted road left on the route, "Includes 1.2 km busy roads".
        var includes: String? = nil
        /// Read aloud: "Includes 1.2 kilometres of busy roads, 300 metres of cobbles".
        var includesSpoken: String? = nil
        /// Trips over 8 km, selected card only (critique §3.2): "+41 m climb · 62% car-free · 3 km gravel".
        var summary: String? = nil
        /// The summary read aloud: "41 metres of climbing, 62 percent car-free, 3 kilometres of gravel".
        var summarySpoken: String? = nil
    }

    let model: Model
    var action: () -> Void = {}

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(model.name).velixType(.cardTitle).foregroundStyle(Color.velix.ink)
                        Text(model.distance).velixType(.footnote).foregroundStyle(Color.velix.ink3)
                    }
                    Spacer(minLength: CGFloat.velix.xs)
                    Text(model.time ?? "\(model.minutes) min")
                        .velixType(model.selected ? .numberL : .numberM)
                        .foregroundStyle(Color.velix.ink)
                        .lineLimit(1)
                }
                if let line = model.line { DifferenceLine(text: line) }
                if let includes = model.includes {
                    Text(includes).velixType(.footnote).foregroundStyle(Color.velix.ink2)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                if let summary = model.summary {
                    Text(summary).velixType(.footnote).foregroundStyle(Color.velix.ink2)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, CGFloat.velix.s)
            .background(Color.velix.surface, in: RoundedRectangle(cornerRadius: CGFloat.velix.radius.card))
            .overlay(RoundedRectangle(cornerRadius: CGFloat.velix.radius.card)
                .strokeBorder(model.selected ? Color.velix.ink : Color.velix.line, lineWidth: model.selected ? 2 : 1))
            .velixElevation(model.selected ? VelixElevations.e2 : VelixElevations.e0)
        }
        .buttonStyle(VelixPressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(model.spoken)
        .accessibilityAddTraits(model.selected ? [.isSelected, .isButton] : .isButton)
    }
}

extension RouteCard.Model {
    /// P8: "Calmest for city. 23 minutes, 5.4 kilometres. 5 minutes slower than fastest: avoids …" (no mix: the card has none)
    var spoken: String {
        let time = time.map(Format.spoken) ?? "\(minutes) minutes"
        var parts = ["\(name).", "\(time), \(Format.spoken(distance))."]
        if let line {
            let plain = Format.spoken(line.replacingOccurrences(of: "**", with: ""))
            parts.append(plain.hasSuffix(".") ? plain : plain + ".")
        }
        if let includesSpoken { parts.append(includesSpoken + ".") }
        if let summarySpoken { parts.append(summarySpoken.prefix(1).uppercased() + summarySpoken.dropFirst() + ".") }
        return parts.joined(separator: " ")
    }
}

/// RouteCard while routes are computing: skeleton bars.
struct RouteCardSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                bar(150, 16)
                Spacer()
                bar(70, 24)
            }
            bar(nil, 12)
        }
        .padding(14)
        .overlay(RoundedRectangle(cornerRadius: CGFloat.velix.radius.card).strokeBorder(Color.velix.line, lineWidth: 1))
        .accessibilityLabel("Finding routes")
    }

    private func bar(_ width: CGFloat?, _ height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 4).fill(Color.velix.surface2).frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
    }
}

extension RouteCard.Model {
    /// Sample data from P2 (illustrative).
    static let sampleBest = RouteCard.Model(name: "Calmest for city", distance: "5.4 km", minutes: 23,
                                            line: "**+5 min** · avoids 420 m cobbles, 3 rail crossings", selected: true)
    static let sampleFastest = RouteCard.Model(name: "Fastest", distance: "4.6 km", minutes: 18,
                                               line: nil, selected: false)
    static let sampleLong = RouteCard.Model(name: "Calmest for city", distance: "24 km", minutes: 99,
                                            line: "**+6 min** · avoids 1.2 km cobbles, Viale Monza", selected: true,
                                            time: "1 h 39", summary: "+41 m climb · 62% car-free · 3.0 km gravel",
                                            summarySpoken: "41 metres of climbing, 62 percent car-free, 3.0 kilometres of gravel")
    static let sampleIncludes = RouteCard.Model(name: "Calmest for city", distance: "5.4 km", minutes: 23,
                                                line: "**+5 min** · avoids 420 m cobbles, 3 rail crossings", selected: true,
                                                includes: "Includes 350 m busy roads · 120 m cobbles",
                                                includesSpoken: "Includes 350 metres of busy roads, 120 metres of cobbles")
    static let sampleSingle = RouteCard.Model(name: "Calmest for city", distance: "3.1 km", minutes: 12,
                                              line: "**Also the quickest way** · bike lanes all the way, no busy roads", selected: true)
}

#Preview {
    VStack(spacing: 16) {
        RouteCard(model: .sampleBest)
        RouteCard(model: .sampleFastest)
        RouteCard(model: .sampleSingle)
        RouteCard(model: .sampleLong)
        RouteCardSkeleton()
    }
    .padding().background(Color.velix.canvas)
}
