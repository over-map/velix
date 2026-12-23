import SwiftUI

/// S3 Route options (P4 §04–05): the routes on the map, Best (+ Fastest) cards, why this route, Start.
struct RouteOptionsView: View {
    @Bindable var app: AppModel
    @State var model: RouteOptionsModel
    var onClose: () -> Void
    var onStart: (RouteOption, RideChoice) -> Void
    /// Start with bike + transit (S3e).
    var onStartTransit: (TransitPlan) -> Void = { _ in }
    /// Ride this route (S7d): the option, the route's far end and the vias reroutes go back through.
    var onStartFollow: (RouteOption, Place, [LatLon]) -> Void = { _, _, _ in }
    var onEditRules: () -> Void
    /// The ride-type line: opens the same picker as Ride's chip (13 Dec critique §3.3). Nil: a plain line.
    var onRideType: (() -> Void)?
    /// Plan when the screen appears (snapshot tests show a fixed state instead).
    var plansOnAppear = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.mapAppearance) private var mapAppearance
    @Environment(\.liveMap) private var liveMap
    @Environment(\.openURL) private var openURL
    @State private var sheetHeight: CGFloat = 480
    /// Where the From/To bar ends, from the top of the screen: the map fits the routes below it.
    @State private var barHeight: CGFloat = Self.barBottom
    /// The From/To bar open on its two rows; folded it is one line, for more map (13 Dec critique §3.1).
    @State private var barOpen = false
    /// The cards' height before Why this route opened: its list scrolls in that space instead of growing the sheet.
    @State private var listHeight: CGFloat = 0
    /// The sheet folded to the destination and Start (tap or drag the grabber): more map for the route.
    @State private var collapsed = false
    /// The top bar's Search: where the route starts, or a new destination.
    @State private var picking: SearchPurpose?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The first plan has run: a later ride-type change plans again.
    @State private var planned = false

    var body: some View {
        ZStack(alignment: .top) {
            map.ignoresSafeArea()
            topBar.padding(.horizontal, CGFloat.velix.m)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { barHeight = $0 + CGFloat.velix.xs }
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                // The map fits the route above the sheet, whatever its height (open, folded, the transit card).
                sheet.onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { sheetHeight = VelixMap.covered(fromTop: $0) }
            }
            .ignoresSafeArea(edges: .bottom)
        }
        // First plan, then again in place whenever the ride type changes (the picker over this screen, §3.3).
        .task(id: app.state.rideType) {
            guard plansOnAppear else { return }
            let first = !planned
            planned = true
            // On appear only a model still computing plans; later, plan() shows computing itself.
            if first, !model.isComputing { return }
            await model.plan(app: app)
            #if DEBUG
            // `-start-ride`: Start on the bike route as soon as it is planned (measurements, recordings).
            if first, ProcessInfo.processInfo.arguments.contains("-start-ride"), let option = model.chosen {
                onStart(option, .best)
            }
            #endif
        }
    }

    // MARK: Map

    @ViewBuilder private var map: some View {
        if liveMap {
            VelixMap(style: MapStyleKind(app.mapStyle), mode: MapMode(scheme, mapAppearance),
                     bikeLanes: app.bikeLanes, transitLines: app.transitLines, route: model.mapRoute,
                     camera: MapCamera(center: model.destination.location, zoom: 14),
                     insets: UIEdgeInsets(top: model.follow == nil ? barHeight : 100, left: 0, bottom: sheetHeight, right: 0),
                     fit: model.fitPoints.isEmpty ? nil : model.fitPoints)
                .simultaneousGesture(TapGesture().onEnded { if barOpen { fold(bar: false) } })
        } else {
            Color.velix.surface2
        }
    }

    // MARK: Sheet

    private var sheet: some View {
        VStack(alignment: .leading, spacing: CGFloat.velix.s) {
            grabber
            header
            if !collapsed {
                ScrollView {
                    VStack(alignment: .leading, spacing: CGFloat.velix.s) { content }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                            if !model.whyExpanded { listHeight = h }
                        }
                }
                .scrollBounceBehavior(.basedOnSize)
                // Why this route scrolls at the height the cards had, so the avoided roads stay in view above (§3.1).
                .frame(maxHeight: model.whyExpanded && listHeight > 0 ? min(520, listHeight) : 520)
                .fixedSize(horizontal: false, vertical: true)
                .transition(.opacity)
            }
            start
        }
        .padding(EdgeInsets(top: CGFloat.velix.xs, leading: CGFloat.velix.m, bottom: 34, trailing: CGFloat.velix.m))
        .background(Color.velix.surface, in: UnevenRoundedRectangle(topLeadingRadius: CGFloat.velix.radius.sheet,
                                                                   topTrailingRadius: CGFloat.velix.radius.sheet))
        .velixElevation(VelixElevations.e3, in: RoundedRectangle(cornerRadius: CGFloat.velix.radius.sheet))
    }

    /// Tap, or drag down / up, to fold or open the sheet; the map refits the route in the space left.
    private var grabber: some View {
        Capsule().fill(Color.velix.line).frame(width: 36, height: 5)
            .frame(maxWidth: .infinity, minHeight: 24)
            // 44 pt to touch (P8), drawn in its 24 pt row: the hit area reaches 10 pt above and below.
            .contentShape(Rectangle().inset(by: -10))
            .onTapGesture { fold(!collapsed) }
            .gesture(DragGesture(minimumDistance: 12).onEnded { g in
                if g.translation.height > 30 { fold(true) } else if g.translation.height < -30 { fold(false) }
            })
            .accessibilityElement()
            .accessibilityLabel(collapsed ? "Show route details" : "Hide route details")
            .accessibilityAddTraits(.isButton)
            .padding(.vertical, -CGFloat.velix.xs)
    }

    private func fold(_ value: Bool) {
        withAnimation(VelixMotions.sheetSnap.animation(reduceMotion: reduceMotion)) { collapsed = value }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.destination.name).velixType(VelixType.title2.sized(24, lineHeight: 28)).foregroundStyle(Color.velix.ink)
                    .lineLimit(2).accessibilityAddTraits(.isHeader)
                rideTypeLine
            }
            Spacer()
            SheetCloseButton(action: onClose)
        }
    }

    /// "City · lit streets only"; with `onRideType` a button (chevron) that opens the ride-type picker (§3.3).
    @ViewBuilder private var rideTypeLine: some View {
        let type = app.state.rideType
        let line = HStack(spacing: 6) {
            VelixIconView(type.glyph, size: 18)
            Text(type.name + (app.litStreetsOnly ? " · lit streets only" : "")).velixType(.label)
            if onRideType != nil { VelixIconView(.chevronDown, size: 16) }
        }
        .foregroundStyle(Color.velix.ink2)
        if let onRideType {
            Button(action: onRideType) {
                line.frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.vertical, -11)   // 44 pt to touch (P8) in the line's own height
            .accessibilityLabel("Ride type: \(type.name)" + (app.litStreetsOnly ? ", lit streets only" : ""))
            .accessibilityHint("Double-tap to change the ride type.")
        } else {
            line
        }
    }

    // MARK: Top bar

    /// Where the bar ends before it is measured (the folded bar: safe area, 48 pt row, margin).
    static let barBottom: CGFloat = 118

    private func fold(bar open: Bool) {
        withAnimation(VelixMotions.sheetSnap.animation(reduceMotion: reduceMotion)) { barOpen = open }
    }

    /// Back, then where the route starts and where it goes (Filippo, 8 Dec, as in Google Maps: change the start once the
    /// routes are shown, and they plan again). Ride this route has a fixed start: Back alone.
    private var topBar: some View {
        HStack(alignment: .top, spacing: CGFloat.velix.xs) {
            // Back leaves the transit card for the bike routes first (Filippo, 9 Nov 2026); ✕ always ends planning.
            Button { if !model.back() { onClose() } } label: {
                VelixIconView(.chevronLeft, size: 22).foregroundStyle(Color.velix.ink)
                    .frame(width: 44, height: 44)
                    .background(Color.velix.surface, in: Circle())
                    .velixElevation(VelixElevations.e1, in: Circle())
            }
            .buttonStyle(VelixPressStyle())
            .accessibilityLabel("Back")
            .accessibilityHint(model.transitSelected ? "Shows the bike routes" : "")
            if model.follow == nil, !barOpen {
                // Folded: one line, "Your location → Abbiategrasso"; a tap opens the two rows (§3.1).
                let start = model.origin?.name ?? Place.yourLocation.name
                Button { fold(bar: true) } label: {
                    HStack(spacing: CGFloat.velix.s) {
                        VelixIconView(model.origin == nil ? .locate : .mapPin, size: 20).foregroundStyle(Color.velix.ink).frame(width: 20)
                        Text(start).velixType(.body).foregroundStyle(Color.velix.ink).lineLimit(1).truncationMode(.middle)
                            .layoutPriority(0)
                        Text("→ \(model.destination.name)").velixType(.body).foregroundStyle(Color.velix.ink).lineLimit(1)
                            .layoutPriority(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, CGFloat.velix.s)
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(Color.velix.surface, in: RoundedRectangle(cornerRadius: CGFloat.velix.radius.card))
                .velixElevation(VelixElevations.e1)
                .accessibilityLabel("From \(start) to \(model.destination.name)")
                .accessibilityHint("Double-tap to change the start or the destination.")
            } else if model.follow == nil {
                VStack(spacing: 0) {
                    let start = model.origin?.name ?? Place.yourLocation.name
                    endRow(model.origin == nil ? .locate : .mapPin, start, label: "Start from \(start)",
                           hint: "Double-tap to pick where the route starts.") { picking = .origin }
                    Rectangle().fill(Color.velix.line).frame(height: 1).padding(.leading, 44)
                    endRow(.flag, model.destination.name, label: "To \(model.destination.name)",
                           hint: "Double-tap to change where you go.") { picking = .destination }
                }
                .background(Color.velix.surface, in: RoundedRectangle(cornerRadius: CGFloat.velix.radius.card))
                .velixElevation(VelixElevations.e1)
            } else {
                Spacer()
            }
        }
        .fullScreenCover(item: $picking) { purpose in
            SearchView(app: app, purpose: purpose) { place in
                picking = nil
                barOpen = false
                guard let place else { return }
                if purpose == .origin {
                    app.origin = place.id == Place.yourLocation.id ? nil : place   // RootView's id plans again
                } else {
                    app.choose(place)                                              // the start stays
                }
            }
        }
    }

    private func endRow(_ icon: VelixIcon, _ text: String, label: String, hint: String,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: CGFloat.velix.s) {
                VelixIconView(icon, size: 20).foregroundStyle(Color.velix.ink).frame(width: 20)
                Text(text).velixType(.body).foregroundStyle(Color.velix.ink).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, CGFloat.velix.s)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityHint(hint)
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .computing:
            RouteCardSkeleton()
            RouteCardSkeleton()
        case .options where model.transitSelected:
            // S3e: the bike routes fold into one row; the transit card takes the space.
            if let text = model.bikeOnlyText { BikeOnlyRow(text: text) { model.transitSelected = false } }
            if let card = model.transitCard, let p = model.transitPlan {
                TransitCard(model: card, selectedDeparture: $model.departureIndex) {
                    guard let ticket = TransitCopy.ticket(p) else { return }
                    // The app when it's installed, else its App Store page (or the operator's site).
                    if let app = ticket.app {
                        openURL(app) { opened in if !opened { openURL(ticket.fallback) } }
                    } else {
                        openURL(ticket.fallback)
                    }
                }
            }
        case let .options(o):
            let cards = model.cards
            if let best = cards.first {
                RouteCard(model: best) { model.fastestSelected = false }
            }
            if let lit = o.litLine, !model.whyExpanded {
                HStack(spacing: CGFloat.velix.xs) {
                    VelixIconView(.lamp, size: 18)
                    Text(DifferenceCopy.keepUnits(lit)).velixType(.detail)
                }
                .foregroundStyle(Color.velix.ink)
                .padding(CGFloat.velix.s)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.velix.surface2, in: RoundedRectangle(cornerRadius: 12))
            }
            if !model.whyExpanded, model.hintsLitStreets(litStreetsOnly: app.litStreetsOnly) { litHint }
            if cards.count > 1, !model.whyExpanded {
                RouteCard(model: cards[1]) { model.fastestSelected = true }
            }
            // S3d: one row under the bike routes when a trigger fires.
            if let row = model.transitRow, !model.whyExpanded {
                TransitSuggestionRow(mode: row.mode, title: row.title, subtitle: row.subtitle) {
                    model.departureIndex = 0
                    model.transitSelected = true
                }
            }
            if !model.avoidedRows.isEmpty {
                WhyThisRoute(expanded: $model.whyExpanded, avoided: model.avoidedRows, focused: model.focusedAvoided) { i in
                    model.focusedAvoided = model.focusedAvoided == i ? nil : i
                }
            }
        case let .blocked(rule, type, closest, remaining):
            blocked(rule: rule, type: type, closest: closest, remaining: remaining)
        case .noRoute:
            message(icon: .routeOff, title: "No route to \(model.destination.name)",
                    text: "Velix couldn’t find a way by bike. Try a nearby street or landmark.")
        case .needsLocation:
            message(icon: .locateOff, title: "Can’t find your location",
                    text: "Turn on Location in Settings, or pick where you start.")
        case let .failed(text):
            message(icon: .routeOff, title: "No routes yet", text: text)
        }
    }

    /// §3.6: after dark, a way to the one switch in You (new copy, Filippo's OK pending).
    private var litHint: some View {
        Button(action: onEditRules) {
            HStack(spacing: CGFloat.velix.xs) {
                VelixIconView(.lamp, size: 18)
                VStack(alignment: .leading, spacing: 0) {
                    Text("It’s dark: Lit streets only is off").velixType(.detail).foregroundStyle(Color.velix.ink)
                    Text("Turn on in You").velixType(.detail).foregroundStyle(Color.velix.ink2)
                }
                Spacer(minLength: 0)
                VelixIconView(.chevronRight, size: 18).foregroundStyle(Color.velix.ink3)
            }
            .foregroundStyle(Color.velix.ink)
            .padding(.horizontal, CGFloat.velix.s).padding(.vertical, CGFloat.velix.xs)
            .frame(maxWidth: .infinity, minHeight: CGFloat.velix.touch.min, alignment: .leading)
            .background(Color.velix.surface2, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(VelixPressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("It’s dark: Lit streets only is off")
        .accessibilityHint("Double-tap to open You and turn it on.")
        .accessibilityAddTraits(.isButton)
    }

    private func blocked(rule: Rule, type: RideType, closest: RouteOption?, remaining: [RuleViolation]) -> some View {
        let (why, ruleLine) = RouteOptionsModel.blockedMessage(rule: rule, rideType: type, destination: model.destination.name)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: CGFloat.velix.s) {
                VelixIconView(.routeOff, size: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text("No route meets your \(type.name) rules").velixType(.rowTitle)
                    Text(why).velixType(.rowSubtitle).foregroundStyle(Color.velix.ink2)
                    Text((try? AttributedString(markdown: ruleLine)) ?? AttributedString(ruleLine))
                        .velixType(.rowSubtitle).foregroundStyle(Color.velix.ink2)
                }
            }
            .padding(.bottom, CGFloat.velix.xs)
            if let closest {
                // Critique §2.3: the nearest miss, with what it breaks; Start rides it.
                Rectangle().fill(Color.velix.line).frame(height: 1)
                let line = RouteOptionsModel.exceptionLine(blocking: rule, remaining: remaining, analysis: closest.analysis)
                VStack(alignment: .leading, spacing: 2) {
                    Text(RouteOptionsModel.closestTitle(closest)).velixType(.rowTitle)
                    if !line.isEmpty {
                        Text(line).velixType(.rowSubtitle).foregroundStyle(Color.velix.ink2)
                    }
                }
                .padding(.leading, 22 + CGFloat.velix.s)
                .padding(.vertical, CGFloat.velix.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Format.spoken([RouteOptionsModel.closestTitle(closest), line].filter { !$0.isEmpty }
                    .joined(separator: ". ")))
            }
            Rectangle().fill(Color.velix.line).frame(height: 1)
            ChevronRow(title: "Change rules in You", action: onEditRules)
        }
        .foregroundStyle(Color.velix.ink)
        .padding(EdgeInsets(top: 12, leading: 12, bottom: 0, trailing: 12))
        .overlay(RoundedRectangle(cornerRadius: CGFloat.velix.radius.card).strokeBorder(Color.velix.line, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }

    private func message(icon: VelixIcon, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: CGFloat.velix.s) {
            VelixIconView(icon, size: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).velixType(.rowTitle)
                Text(text).velixType(.rowSubtitle).foregroundStyle(Color.velix.ink2)
            }
        }
        .foregroundStyle(Color.velix.ink)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: CGFloat.velix.radius.card).strokeBorder(Color.velix.line, lineWidth: 1))
    }

    // MARK: Start (tap 2 of the commute)

    private var start: some View {
        let ready = app.pack.isReady && model.chosen != nil
        return PrimaryButton(title: "Start", icon: .navigation, isEnabled: ready, casing: true) {
            if model.transitSelected, let p = model.transitPlan { return onStartTransit(p) }
            if model.follow != nil, let option = model.chosen { return onStartFollow(option, model.destination, model.followVias) }
            if let option = model.chosen { onStart(option, model.fastestSelected ? .fastest : .best) }
        }
        .accessibilityLabel(ready ? (model.isClosest ? "Start riding the closest route to \(model.destination.name)"
                                                     : "Start riding to \(model.destination.name)")
                                  : app.pack.isReady ? "Start, dimmed" : "Start, dimmed, routes start when the download is done")
    }
}
