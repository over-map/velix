import SwiftUI

/// ManeuverBanner (P2 §08, S4/S5): the next turn in big type and the following turn underneath. No road-type pill:
/// riding warns about nothing (Filippo, 21 Dec); the selected route card says what's left at planning.
struct ManeuverBanner: View {
    let maneuver: Maneuver
    /// "200 m"
    let distance: String
    let street: String
    /// "the path" when `street` is an unnamed way's kind ("Path"), for VoiceOver.
    var spokenStreet: String? = nil
    /// The following turn; its street may be "onto the path" for an unnamed way.
    var then: (maneuver: Maneuver, street: String)?
    /// Bike + transit (P6): the stage strip on top of the banner.
    var stage: StageStrip?
    /// Metres to the maneuver, for the VoiceOver announcements at 100 m and 30 m (P8); nil in snapshots.
    var meters: Double?
    /// The riding chip (Filippo, 9 Dec, layout A "corner chips": map first): a smaller tile and type, as wide as its
    /// content; no street line except on arrival (21 Dec: the map's street tag names it). The caller passes `then` only when that turn comes soon after.
    var compact = false
    /// The chip spans the width it is given (the landscape column, as wide as the ETA pill).
    var fill = false
    @State private var announced: Int?

    var body: some View {
        Group { if compact { chip } else { banner } }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilityText)
            .accessibilityAddTraits(.updatesFrequently)
            // P8: re-announced at 100 m and at 30 m only (a new maneuver starts over).
            .onChange(of: street + "\(maneuver)") { announced = nil }
            .onChange(of: meters) { _, m in
                guard let m, let band = Self.band(m), band != announced else { return }
                announced = band
                AccessibilityNotification.Announcement(accessibilityText).post()
            }
    }

    private var chip: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let stage { stage }
            HStack(spacing: 14) {
                // As tall as the two lines beside it (36 + 2 + 22).
                maneuver.icon(size: 36)
                    .foregroundStyle(Color.velix.accentInk)
                    .frame(width: 60, height: 60)
                    .background(Color.velix.accent, in: RidingChrome.innerShape)
                // The street is on the map, by the turn (StreetTag), so the chip names it only on arrival (Filippo,
                // 21 Dec: the name showed twice). VoiceOver still reads it.
                VStack(alignment: .leading, spacing: 2) {
                    Text(distance).velixType(.ridingNumber).lineLimit(1)
                    if maneuver == .arrive {
                        Text(street).velixType(.ridingLabel).lineLimit(1).truncationMode(.tail)
                    }
                }
                .foregroundStyle(Color.velix.ink)
            }
            if let then {
                HStack(spacing: 6) {
                    Text("Then")
                    then.maneuver.icon(size: 18)
                    if !then.street.isEmpty { Text(then.street).lineLimit(1) }
                }
                .velixType(VelixType.ridingLabel.sized(15, lineHeight: 19))
                .foregroundStyle(Color.velix.ink2)
            }
        }
        .frame(maxWidth: fill ? .infinity : nil, alignment: .leading)
        .padding(RidingChrome.padding)
        .ridingPanel()
    }

    private var banner: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let stage { stage }
            HStack(spacing: 14) {
                maneuver.icon(size: 48)
                    .foregroundStyle(Color.velix.accentInk)
                    .frame(width: 72, height: 72)
                    .background(Color.velix.accent, in: RoundedRectangle(cornerRadius: 18))
                VStack(alignment: .leading, spacing: 4) {
                    Text(distance).velixType(.ridingBigNumber).lineLimit(1).minimumScaleFactor(0.7)
                    Text(street).velixType(VelixType.ridingStreet.sized(24, lineHeight: 28)).lineLimit(1).truncationMode(.tail)
                }
                .foregroundStyle(Color.velix.ink)
                Spacer(minLength: 0)
            }
            if then != nil {
                thenRow
                .padding(.top, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .top) { Rectangle().fill(Color.velix.line).frame(height: 1) }
            }
        }
        .padding(.horizontal, CGFloat.velix.m).padding(.vertical, 14)
        .background(Color.velix.surface, in: RoundedRectangle(cornerRadius: 24))
        .velixElevation(VelixElevations.e1, in: RoundedRectangle(cornerRadius: 24))
    }

    /// The announcement band a distance falls in: 100 (30–100 m), 30 (under 30 m), or none further out.
    nonisolated static func band(_ meters: Double) -> Int? { meters <= 30 ? 30 : meters <= 100 ? 100 : nil }

    @ViewBuilder private var thenRow: some View {
        if let then {
            HStack(spacing: 6) {
                Text("Then")
                then.maneuver.icon(size: 20)
                if !then.street.isEmpty { Text(then.street).lineLimit(1) }
            }
            .velixType(VelixType.ridingLabel.sized(17, lineHeight: 21))
            .foregroundStyle(Color.velix.ink2)
            .fixedSize()
        }
    }

    /// P8: "Turn left in 160 metres onto Via Nino Bixio. Then turn right onto Piazza Adelaide. Quiet street."
    private var accessibilityText: String {
        let spokenDistance = distance.replacingOccurrences(of: " km", with: " kilometres").replacingOccurrences(of: " m", with: " metres")
        var t = maneuver == .arrive ? "Arrive in \(spokenDistance), \(street)." : "\(maneuver.spoken) in \(spokenDistance) onto \(spokenStreet ?? street)."
        if let then {
            let onto = then.street.isEmpty ? "" : then.street.hasPrefix("onto ") ? " \(then.street)" : " onto \(then.street)"
            t += " Then \(then.maneuver.spoken.lowercased())\(onto)."
        }
        return t
    }
}

/// The banner while rerouting (P5 S4g): no turn, no sound, no red.
struct RerouteBanner: View {
    /// The riding chip (as ManeuverBanner's `compact`): the title only.
    var compact = false
    var fill = false
    var body: some View {
        if compact {
            HStack(spacing: 14) {
                VelixIconView(.loader, size: 36)
                    .frame(width: 60, height: 60)
                    .background(Color.velix.surface2, in: RidingChrome.innerShape)
                Text("Rerouting").velixType(VelixType.ridingStreet.sized(24, lineHeight: 28))
            }
            .frame(maxWidth: fill ? .infinity : nil, alignment: .leading)
            .foregroundStyle(Color.velix.ink)
            .padding(RidingChrome.padding)
            .ridingPanel()
            .accessibilityElement(children: .combine)
        } else {
            full
        }
    }

    private var full: some View {
        HStack(spacing: 14) {
            VelixIconView(.loader, size: 40)
                .foregroundStyle(Color.velix.ink)
                .frame(width: 72, height: 72)
                .background(Color.velix.surface2, in: RoundedRectangle(cornerRadius: 18))
            VStack(alignment: .leading, spacing: 4) {
                Text("Rerouting").velixType(VelixType.ridingStreet.sized(30, lineHeight: 32))
                Text("Keep riding. Back to the calm route in a moment.").velixType(VelixType.ridingLabel.sized(17, lineHeight: 22))
                    .foregroundStyle(Color.velix.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Color.velix.ink)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, CGFloat.velix.m).padding(.vertical, 14)
        .background(Color.velix.surface, in: RoundedRectangle(cornerRadius: 24))
        .velixElevation(VelixElevations.e1, in: RoundedRectangle(cornerRadius: 24))
        .accessibilityElement(children: .combine)
    }
}

/// Turn-type tile (P2 turn types row): 48 pt accent tile with the arrow, label under it.
struct ManeuverTile: View {
    let maneuver: Maneuver
    var body: some View {
        VStack(spacing: 4) {
            maneuver.icon(size: 30)
                .foregroundStyle(Color.velix.accentInk)
                .frame(width: 48, height: 48)
                .background(Color.velix.accent, in: RoundedRectangle(cornerRadius: 12))
            Text(maneuver.label).velixType(VelixType.body.sized(11, lineHeight: 13)).foregroundStyle(Color.velix.ink2)
                .multilineTextAlignment(.center)
        }
        .frame(width: 64)
    }
}

/// StageStrip (P6): the three stages of a bike + transit trip on top of the maneuver banner. Current in accent with
/// the ink casing, done ticked, next outlined. Not tappable: the trip moves on by itself.
struct StageStrip: View, Equatable {
    /// 1, 2 or 3: ride to the station, on the train (or metro), ride.
    let current: Int
    var metro = false

    private var labels: [String] { ["To station", metro ? "Metro" : "Train", "Ride"] }

    var body: some View {
        EqualWidths(spacing: 4) {
            ForEach(Array(labels.enumerated()), id: \.offset) { i, label in
                let stage = i + 1
                HStack(spacing: 5) {
                    if stage < current { VelixIconView(.check, size: 14) }
                    Text(label).velixType(VelixType.ridingLabel.sized(13, lineHeight: 16)).lineLimit(1).minimumScaleFactor(0.8)
                }
                .foregroundStyle(stage == current ? Color.velix.accentInk : stage < current ? Color.velix.ink2 : Color.velix.ink3)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity).frame(height: 30)
                .background(stage == current ? Color.velix.accent : stage < current ? Color.velix.surface2 : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(stage == current ? Color.velix.casing : Color.velix.line,
                                                                   lineWidth: stage == current ? 1.5 : stage > current ? 1 : 0)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        // P8: "Stage 1 of 3, ride to station. Next: on the train." Not a button.
        .accessibilityLabel("Stage \(current) of 3, \(labels[max(0, min(2, current - 1))].lowercased())."
                            + (current < 3 ? " Next: \(labels[current].lowercased())." : ""))
    }
}

#Preview {
    VStack(spacing: 16) {
        ManeuverBanner(maneuver: .right, distance: "200 m", street: "Via Ampère", then: (.left, "Via Celoria"))
        ManeuverBanner(maneuver: .arrive, distance: "80 m", street: "Politecnico, on the right")
        RerouteBanner()
        StageStrip(current: 1)
        StageStrip(current: 3)
    }
    .padding().background(Color.velix.canvas)
}

/// Equal-width columns side by side, ideally as wide as the widest one's content in each, so none truncates when the
/// room is there (an HStack of `maxWidth: .infinity` reports only the sum of its contents).
struct EqualWidths: Layout {
    var spacing: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let gaps = spacing * CGFloat(subviews.count - 1)
        let widest = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let w = proposal.width ?? widest * CGFloat(subviews.count) + gaps
        let each = (w - gaps) / CGFloat(subviews.count)
        let h = subviews.map { $0.sizeThatFits(ProposedViewSize(width: each, height: proposal.height)).height }.max() ?? 0
        return CGSize(width: w, height: h)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let each = (bounds.width - spacing * CGFloat(subviews.count - 1)) / CGFloat(subviews.count)
        for (i, v) in subviews.enumerated() {
            v.place(at: CGPoint(x: bounds.minX + CGFloat(i) * (each + spacing), y: bounds.minY), anchor: .topLeading,
                    proposal: ProposedViewSize(width: each, height: bounds.height))
        }
    }
}
