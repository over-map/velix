import SwiftUI

/// S4 Riding (P5): the ride on the Velix map, following the rider, with the controls and the one-thing-at-a-time
/// cards. Reads the ride from ``RideSession``; ``RidingScreen`` draws it (and the snapshot tests).
struct RidingView: View {
    @Bindable var session: RideSession
    @Bindable var app: AppModel
    /// Bike + transit (P6): the stages on top of the ride.
    var transit: TransitRide?
    @State private var camera = RideCamera()
    @State private var motion = MapCameraMotion.track
    /// The camera while panned: held so the map stays where the rider put it.
    @State private var held: MapCamera?
    /// Bumped on every return from a pan (Recenter, or the 10 s resume): stopped, the follow camera equals the held
    /// one and the map would stay put (``MapCamera/revision``).
    @State private var returns = 0
    /// Start (Filippo, 7 Nov): the map opens on the trip as route options showed it, then flies into follow.
    @State private var intro = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let state = screen
        RidingScreen(state: state, camera: camera, voice: session.voice.mode, mapStyle: MapStyleKind(app.mapStyle),
                     bikeLanes: app.bikeLanes, transitLines: app.transitLines, target: target(state), motion: motion,
                     intro: intro,
                     onVoice: { session.voice.cycle() },
                     onView: { change { camera.cycleView() } },
                     onOverview: { change { camera.toggleOverview(at: Date()) } },
                     onRecenter: { change { camera.recenter(); returns += 1 } },
                     onPan: { if !camera.isPanned { held = target(state) }; camera.userPanned(at: Date()) },
                     onEnd: { if let transit { transit.end() } else { session.end() } })
            .onAppear { AppDelegate.allowLandscape(true) }
            .onDisappear { AppDelegate.allowLandscape(false) }
            .onChange(of: session.here) { motion = .track }
            .onChange(of: camera.view) { _, v in session.noteView("\(v)") }
            #if DEBUG
            // `-ride-3d`: start the ride in 3D (measurements).
            .onAppear { if ProcessInfo.processInfo.arguments.contains("-ride-3d"), camera.view == .twoD { camera.cycleView() } }
            #endif
            .task {
                // The trip for a moment, then one flight into the follow camera (a cut with Reduce Motion).
                try? await Task.sleep(for: .seconds(Self.introSeconds))
                change { intro = false }
                // Overview and pan go back to follow after 10 s (P5 S4d, S4j).
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    var next = camera
                    if next.tick(at: Date()) { change { if camera.isPanned && !next.isPanned { returns += 1 }; camera = next } }
                }
            }
    }

    /// The ride, with the bike + transit stages on top when it is one (P6).
    private var screen: RideScreenState {
        #if DEBUG
        let t0 = CACurrentMediaTime()
        defer { Perf.add("screen", CACurrentMediaTime() - t0) }
        #endif
        var state = session.screen(chevron: camera.drawsRider && !intro, now: AppClock.now)
        transit?.decorate(&state)
        return state
    }

    /// How long Start shows the trip before flying into follow.
    static let introSeconds = 0.35

    /// A tap on a control: the camera moves at the view-change pace (a cut with Reduce Motion), then tracks again.
    private func change(_ update: () -> Void) {
        motion = .viewMode(reduceMotion: reduceMotion)
        update()
    }

    private func target(_ state: RideScreenState) -> MapCamera {
        if camera.isPanned, let held { return held }
        guard let rider = state.rider else { return MapCamera(center: session.destination.location, zoom: 15) }
        var c = camera.follow(at: rider, course: state.course)
        c.revision = returns
        return c
    }
}

/// The S4 screen for a ``RideScreenState`` (P5 frames: banner, control stack, hazard card or notice, ETA bar).
struct RidingScreen: View {
    let state: RideScreenState
    let camera: RideCamera
    let voice: VoiceMode
    var mapStyle: MapStyleKind = .standard
    var bikeLanes = false
    var transitLines = false
    var target: MapCamera?
    var motion: MapCameraMotion = .track
    /// The first moments of a ride: the trip fitted as in route options, before the follow camera.
    var intro = false
    var onVoice: () -> Void = {}
    var onView: () -> Void = {}
    var onOverview: () -> Void = {}
    var onRecenter: () -> Void = {}
    var onPan: () -> Void = {}
    var onEnd: () -> Void = {}

    @Environment(\.colorScheme) private var scheme
    @Environment(\.mapAppearance) private var mapAppearance
    @Environment(\.liveMap) private var liveMap
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Compact height: the phone on its side (landscape, backlog item 7).
    @Environment(\.verticalSizeClass) private var verticalSize
    @State private var confirmEnd = false
    /// Measured: how much the on-train sheet and the ETA bar cover (the fit and the map's ⓘ follow them).
    @State private var trainCard: CGFloat?
    @State private var etaBar: CGFloat?
    @State private var etaTop: CGFloat?
    /// Measured: the banner's bottom edge (the map area left free starts there), and the screen's bottom edge (the
    /// riding screen's own, not the device's: snapshot tests render at a fixed size).
    @State private var bannerBottom: CGFloat?
    @State private var screenBottom: CGFloat?
    /// Landscape, measured: the screen's width, and the right edge of the cards' column (the map left free starts there).
    @State private var screenWidth: CGFloat?
    @State private var columnRight: CGFloat?
    /// Landscape: the left edge of the docked controls (the map left free ends there).
    @State private var controlsLeft: CGFloat?
    /// The safe area's frame (the status bar, notch and home indicator outside it), for the panels' margins.
    @State private var safeFrame: CGRect?
    /// Landscape: the notch is on the left (the phone turned anticlockwise; also snapshot tests, which have no scene).
    /// Turning from one side straight to the other keeps the screen's size, so it follows the device's orientation.
    @State private var notchLeading = RidingScreen.interfaceNotchLeading

    private var landscape: Bool { verticalSize == .compact }
    /// Landscape: the banner and the ETA bar in one column on the left, the map to its right.
    static let column: CGFloat = 340
    /// Landscape riding: the chip and pill column's widest (the ETA pill needs about 350, the transit chip's stage
    /// strip about 370).
    static let sideColumn: CGFloat = 380
    /// Landscape: what the docked controls cover of the right edge.
    private var rightCover: CGFloat { (screenWidth ?? 0) - (controlsLeft ?? (screenWidth ?? 0) - 120) }

    /// The overview fits the rest of the trip between the banner and the ETA bar (design/p4/maps.js rOver: 250 / 120,
    /// plus 20 so the ends clear them; VelixMap adds 40 all round).
    static let overviewInsets = UIEdgeInsets(top: 230, left: 0, bottom: 100, right: 0)
    /// P6 S5d map: top 110, bottom 470 (VelixMap adds 40).
    static let trainInsets = UIEdgeInsets(top: 70, left: 0, bottom: 430, right: 0)
    /// The follow camera with the rider placed in the map area the banner and the ETA bar leave free (Filippo,
    /// 30 Oct): 2D and North up at its centre, 3D a tenth of its height above its bottom edge. Until both are
    /// measured, the camera's own anchor.
    private var placed: MapCamera? {
        if landscape {
            // The map right of the column, full height: 2D in its middle, 3D low as in portrait.
            guard var t = target, camera.isFollowing, let left = columnRight, let w = screenWidth, w - rightCover > left
            else { return target }
            t.anchor = t.pitch > 0 ? 0.9 : 0.5
            t.anchorX = (left + w - rightCover) / 2 / w
            return t
        }
        guard var t = target, camera.isFollowing, let top = bannerBottom, let etaTop = etaTop, let h = screenBottom else { return target }
        let bottom = h - etaTop
        let area = max(1, h - bottom - top)
        t.anchor = (top + area * (t.pitch > 0 ? 0.9 : 0.5)) / h
        return t
    }

    /// The trip between the strip and the sheet, the sheet as tall as it is now (P6 S5d's 430 until measured).
    private var trainInsets: UIEdgeInsets {
        if landscape { return sideInsets }
        var i = Self.trainInsets
        if let trainCard { i.bottom = trainCard }
        return i
    }

    /// Landscape: what the column (and the controls on the right) cover, for the overview and the train's fits.
    private var sideInsets: UIEdgeInsets {
        UIEdgeInsets(top: 0, left: columnRight ?? Self.column + 69, bottom: 0, right: rightCover)
    }

    /// The weak-GPS halo around the rider (P5 S4h).
    static let haloSize: CGFloat = 116

    var body: some View {
        // One map under every layout, so turning the phone or boarding the train keeps it (no reload, no jump).
        ZStack {
            map
                // The whole width, safe areas included (measured inside `ignoresSafeArea`).
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { screenWidth = $0 }
                .ignoresSafeArea()
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { screenBottom = $0 }
            Color.clear.allowsHitTesting(false)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { safeFrame = $0 }
            if state.onTrain == nil { rider.ignoresSafeArea().allowsHitTesting(false) }
            if let train = state.onTrain {
                if landscape { onTrainSide(train) } else { onTrain(train) }
            } else if landscape {
                ridingSide
            } else {
                riding
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.velixRidingCap)
        .environment(\.ridingChrome, true)
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            // Device landscapeLeft: the top (notch) on the left. Face up or down keeps the last side.
            switch UIDevice.current.orientation {
            case .landscapeLeft: notchLeading = true
            case .landscapeRight: notchLeading = false
            default: break
            }
        }
        .confirmationDialog("End this ride?", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("End ride", role: .destructive, action: onEnd)
            Button("Keep riding", role: .cancel) {}
        }
    }

    /// P6 S5d: the strip on top, the countdown sheet at the bottom, the whole trip on the map.
    private func onTrain(_ card: OnTrainCard) -> some View {
        ZStack {
            VStack(spacing: 0) {
                if let stage = state.stage {
                    stage.padding(12)
                        .background(Color.velix.surface, in: RoundedRectangle(cornerRadius: 20))
                        .velixElevation(VelixElevations.e1, in: RoundedRectangle(cornerRadius: 20))
                        .padding(.horizontal, 10)
                }
                Spacer()
            }
            VStack(spacing: 0) {
                Spacer()
                // End inside the sheet, as in the ETA bar (Filippo, 30 Oct).
                card.environment(\.rideEnd, RideEndAction { confirmEnd = true })
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { trainCard = VelixMap.covered(fromTop: $0) }
            }
            .ignoresSafeArea(edges: .bottom)
        }
    }

    /// The controls on the right edge (P5), and Recenter under them after a pan.
    private var controls: some View {
        VStack(spacing: 12) {
            MapControlStack(voice: voice.control, view: camera.view, overview: camera.isOverview,
                            onVoice: onVoice, onView: onView, onOverview: onOverview)
            if camera.isPanned { RecenterButton(riding: true, action: onRecenter) }
        }
    }

    /// Layout A "corner chips" (Filippo, 9 Dec: map first): the turn chip top left, the controls top right, the card
    /// and the ETA pill (the full width) at the bottom.
    private var riding: some View {
        VStack(alignment: .leading, spacing: RidingChrome.margin) {
            HStack(alignment: .top, spacing: RidingChrome.margin) {
                CappedWidth(max: Self.column) { top }
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { bannerBottom = $0 }
                Spacer(minLength: 0)
                controls
            }
            Spacer(minLength: 0)
            bottomCard
            eta(fill: true).onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: {
                etaTop = $0; etaBar = VelixMap.covered(fromTop: $0)
            }
        }
        .padding(margins)
        .ignoresSafeArea()
    }

    /// From the screen's edges: `RidingChrome.margin`, or the safe area where the status bar, the home indicator (portrait)
    /// or the notch (landscape, on its side only) would be in the way.
    private var margins: EdgeInsets {
        let m = RidingChrome.margin
        guard let safe = safeFrame, let w = screenWidth, let h = screenBottom else { return EdgeInsets(top: m, leading: m, bottom: m, trailing: m) }
        let inset = EdgeInsets(top: safe.minY, leading: safe.minX, bottom: h - safe.maxY, trailing: w - safe.maxX)
        if !landscape { return EdgeInsets(top: max(m, inset.top), leading: m, bottom: max(m, inset.bottom), trailing: m) }
        // On its side the home indicator's strip stays clear of the corner panels; only the notch's side keeps its inset.
        return EdgeInsets(top: m, leading: notchLeading ? max(m, inset.leading) : m, bottom: m,
                          trailing: notchLeading ? m : max(m, inset.trailing))
    }

    private static var interfaceNotchLeading: Bool {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return scene?.effectiveGeometry.interfaceOrientation != .landscapeLeft
    }

    private func eta(fill: Bool = false) -> some View {
        EtaBar(state: state.eta, onEnd: { confirmEnd = true }, compact: true, fill: fill)
    }

    // MARK: Landscape

    /// The phone on its side, layout A: the turn chip top left and the ETA pill bottom left in one column, the card
    /// beside the chip, the controls on the right; the rider in the middle of the map between the column and them.
    private var ridingSide: some View {
        HStack(alignment: .top, spacing: RidingChrome.margin) {
            // Chip and pill share one width (the wider one's, at most the column's), top and bottom of the column.
            EdgeColumn(maxWidth: Self.sideColumn) {
                chip(fill: true)
                eta(fill: true)
            }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxX } action: { columnRight = $0 }
            // Chip, card and pill don't fit one column in 393 pt: the card goes beside the chip, on the map.
            bottomCard.frame(maxWidth: Self.column, alignment: .topLeading)
            Spacer(minLength: 0)
            controls
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { controlsLeft = $0 }
        }
        .padding(margins)
        .ignoresSafeArea()
    }

    /// P6 S5d on its side: the strip and the countdown sheet in the column, the whole trip to their right. When both
    /// don't fit the height, the column scrolls.
    private func onTrainSide(_ card: OnTrainCard) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ViewThatFits(in: .vertical) {
                trainColumn(card, fill: true)
                ScrollView { trainColumn(card, fill: false) }.scrollIndicators(.hidden)
            }
            .frame(width: Self.column)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxX } action: { columnRight = $0 }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .ignoresSafeArea(edges: .bottom)
    }

    private func trainColumn(_ card: OnTrainCard, fill: Bool) -> some View {
        VStack(spacing: 10) {
            if let stage = state.stage {
                stage.padding(12)
                    .background(Color.velix.surface, in: RoundedRectangle(cornerRadius: 20))
                    .velixElevation(VelixElevations.e1, in: RoundedRectangle(cornerRadius: 20))
            }
            if fill { Spacer(minLength: 0) }
            card.environment(\.rideEnd, RideEndAction { confirmEnd = true })
        }
    }

    // MARK: Map

    @ViewBuilder private var map: some View {
        if liveMap, let target = placed {
            // The overview, and the train stage (P6 S5d: the whole trip between the strip and the sheet), fit the trip.
            let train = state.onTrain != nil
            let trip = camera.isOverview || intro
            VelixMap(style: mapStyle, mode: MapMode(scheme, mapAppearance), bikeLanes: bikeLanes, transitLines: transitLines,
                     route: state.map, camera: target,
                     insets: train ? trainInsets : trip ? (landscape ? sideInsets : Self.overviewInsets) : .zero,
                     fit: (trip || train) && state.ahead.count > 1 ? state.ahead : nil, motion: motion,
                     riding: true, coveredBottom: train || landscape ? nil : etaBar, onUserPan: onPan)
        } else {
            Color.velix.surface2
        }
    }

    /// The rider at the camera's anchor while following: the P3 chevron (2D, 3D) or the dot and cone (North up), and
    /// the weak-GPS halo.
    @ViewBuilder private var rider: some View {
        if camera.isFollowing, !intro, let target = placed {
            GeometryReader { g in
                ZStack {
                    if state.weakGPS {
                        Circle().fill(Color.velix.accent.opacity(0.16))
                            .overlay { Circle().strokeBorder(Color.velix.casing.opacity(0.35), lineWidth: 2) }
                            .frame(width: Self.haloSize, height: Self.haloSize)
                    }
                    // The overview's dot (Filippo, 30 Oct: no chevron). Heading-up views (2D, 3D) turn the map: a plain
                    // dot at twice the size, no cone; North up keeps the cone, which turns.
                    RiderPuck(course: camera.showsChevron ? 0 : state.course, cone: !camera.showsChevron,
                              scale: camera.showsChevron ? 2 : 1)
                        // 3D: lying on the ground, tilted with the map's pitch (30 Oct).
                        .rotation3DEffect(.degrees(target.pitch), axis: (x: 1, y: 0, z: 0), perspective: 0.4)
                }
                .position(x: g.size.width * target.anchorX, y: g.size.height * target.anchor)
            }
        }
    }

    // MARK: Cards

    @ViewBuilder private var top: some View { chip(fill: false) }

    @ViewBuilder private func chip(fill: Bool) -> some View {
        switch state.top {
        case .rerouting:
            RerouteBanner(compact: true, fill: fill)
        case let .turn(turn, _, _):
            // The chip drops the road-type pill (the line shows the way) and names the following turn only when close.
            ManeuverBanner(maneuver: turn.maneuver, distance: RideSession.distance(turn.meters), street: turn.street,
                           then: turn.thenSoon.map { ($0.maneuver, $0.street) }, stage: state.stage, meters: turn.meters,
                           compact: true, fill: fill)
        }
    }

    /// One card above the ETA bar: the weak-GPS notice, else the next hazard (P5 S4h: the card steps aside); none in
/// the overview.
    @ViewBuilder private var bottomCard: some View {
        if camera.isOverview {
            EmptyView()     // S4d: the whole trip, every hazard on the map, no card
        } else if let n = state.notice {
            TransitNotice(kind: n.kind, title: n.title, message: n.message)   // P6: the hazard card's slot, for 8 s
        } else if state.weakGPS {
            NoticeBanner.weakGPS()
        } else if let h = state.hazard {
            NextHazardCard(type: h.type, advice: h.advice, distance: h.distance, approaching: h.approaching)
                .animation(VelixMotions.hazardApproach.animation(reduceMotion: reduceMotion), value: h.approaching)
        }
    }
}

/// The follow puck (P3 render.js `F.follow`): an accent chevron with a white halo and an ink outline, pointing up.
struct RiderChevron: View {
    var body: some View {
        ZStack {
            Ellipse().fill(Color.black.opacity(0.25)).frame(width: 34, height: 12).offset(y: 10)
            ChevronShape().stroke(Color.white, style: StrokeStyle(lineWidth: 7, lineJoin: .round))
            ChevronShape().stroke(Color.velix.casing, style: StrokeStyle(lineWidth: 3.5, lineJoin: .round))
            ChevronShape().fill(Color.velix.accent)
        }
        .frame(width: 36, height: 40)
        .offset(y: -4)          // P3's origin (the rider) is at y 0 of −24…16, 4 pt below the box's middle
        .accessibilityHidden(true)
    }

    /// (0, −24) → (18, 16) → (0, 7) → (−18, 16), on a 36 × 40 box.
    struct ChevronShape: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.midX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.midX, y: r.minY + r.height * 31 / 40))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            p.closeSubpath()
            return p
        }
    }
}

/// The North-up rider (P3 puck, z16+: cone 46): the dot stays at the anchor and the cone turns with the course,
/// gliding over the fix interval the shortest way round.
struct RiderPuck: View {
    let course: Double
    /// The heading cone (North up); heading-up views don't need it.
    var cone = true
    /// 2 in 2D and 3D (Filippo, 30 Oct).
    var scale: CGFloat = 1
    @State private var angle: Double?

    var body: some View {
        ZStack {
            if cone {
                Cone().fill(Color.velix.accent.opacity(0.42)).frame(width: 92, height: 92)
                    .rotationEffect(.degrees(angle ?? course))
            }
            Circle().fill(Color.white).frame(width: 24 * scale, height: 24 * scale)
            Circle().fill(Color.velix.accent).frame(width: 20 * scale, height: 20 * scale)
                .overlay { Circle().strokeBorder(Color.velix.casing, lineWidth: 3 * (1 + (scale - 1) / 2)) }
            NavigationArrow().fill(Color.velix.accentInk).frame(width: 8 * scale, height: 9 * scale).rotationEffect(.degrees(angle ?? course))
        }
        .accessibilityHidden(true)
        .onChange(of: course) { _, new in
            let from = angle ?? new
            let delta = (new - from).truncatingRemainder(dividingBy: 360)
            let shortest = delta > 180 ? delta - 360 : delta < -180 ? delta + 360 : delta
            withAnimation(.linear(duration: 1)) { angle = from + shortest }
        }
    }

    /// A 57° wedge from the centre, pointing up (MapImages.puck: ±0.5 rad).
    struct Cone: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            let c = CGPoint(x: r.midX, y: r.midY)
            p.move(to: c)
            p.addArc(center: c, radius: r.width / 2, startAngle: .radians(-.pi / 2 - 0.5), endAngle: .radians(-.pi / 2 + 0.5), clockwise: false)
            p.closeSubpath()
            return p
        }
    }
}

extension VoiceMode {
    var control: MapControlStack.Voice {
        switch self { case .all: .all; case .alerts: .alerts; case .mute: .mute }
    }
}

/// Proposes at most `max` wide and takes its content's own width (a `frame(maxWidth:)` would grow to `max`).
struct CappedWidth: Layout {
    let max: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: Swift.min(proposal.width ?? max, max), height: proposal.height)) ?? .zero
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Two panels at the top and the bottom of the height it is given, both as wide as the wider one wants (at most
/// `maxWidth`): the landscape riding column, so the turn chip and the ETA pill line up on both edges.
struct EdgeColumn: Layout {
    let maxWidth: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = width(subviews)
        let h = subviews.map { $0.sizeThatFits(ProposedViewSize(width: w, height: nil)).height }.reduce(0, +)
        return CGSize(width: w, height: proposal.height ?? h)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let p = ProposedViewSize(width: bounds.width, height: nil)
        subviews.first?.place(at: CGPoint(x: bounds.minX, y: bounds.minY), anchor: .topLeading, proposal: p)
        if subviews.count > 1 { subviews.last?.place(at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading, proposal: p) }
    }
    private func width(_ subviews: Subviews) -> CGFloat {
        // Rigid: the card beside the column gives way, never the chip or the pill (they'd stop lining up).
        let ideal = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let w = Swift.min(ideal, maxWidth)
        // A panel may need a little more than its ideal once laid out at `w` (rigid parts, rounding): all take the
        // widest real width, so both edges always line up.
        return subviews.map { $0.sizeThatFits(ProposedViewSize(width: w, height: nil)).width }.max() ?? w
    }
}
