@preconcurrency import FerrostarCore
@preconcurrency import FerrostarCoreFFI
import Foundation

/// The turn ahead and what is left of the trip, from Ferrostar's navigation state (fixtures in snapshot tests).
struct RideTurn: Equatable, Sendable {
    struct Then: Equatable, Sendable {
        var maneuver: Maneuver
        var street: String
        /// From this maneuver to that one (the next step's length); nil when unknown.
        var gap: Double?
        /// An unnamed way's kind, "the path" (``RideTurn/wayKind(_:)``), filled from the route's edges.
        var kind: String? = nil
        /// The chip's "Then" text: the street, else "onto the path", else nothing.
        var label: String { street.isEmpty ? kind.map { "onto \($0)" } ?? "" : street }
    }
    var maneuver: Maneuver
    /// To the maneuver.
    var meters: Double
    var street: String
    var then: Then?
    var secondsLeft: Double
    var metersLeft: Double
    /// Where the maneuver is, in metres from the route's start (the current step's end, ``StepSync``): fixed for the
    /// whole step, unlike `meters`, which follows each fix.
    var along: Double?
    /// An unnamed way's kind ("the path"), shown "Path" instead of repeating the maneuver.
    var kind: String? = nil
    /// The street line: the name, else the way's kind ("Path"), else the maneuver ("Turn right").
    var label: String { kind.map { $0.dropFirst(4).prefix(1).uppercased() + $0.dropFirst(5) } ?? street }
    /// Where the maneuver is along the route: its step's end, else guessed from the rider's position.
    func at(from position: Double) -> Double { along ?? position + meters }

    /// The riding chip names the following turn only when it comes this soon after (Filippo, 9 Dec: map first).
    static let thenWithin: Double = 150
    /// The following turn when it comes within `thenWithin`, for the riding chip.
    var thenSoon: Then? { then.flatMap { ($0.gap ?? .infinity) <= Self.thenWithin ? $0 : nil } }

    init(maneuver: Maneuver, meters: Double, street: String, then: Then? = nil, secondsLeft: Double, metersLeft: Double) {
        self.maneuver = maneuver; self.meters = meters; self.street = street; self.then = then
        self.secondsLeft = secondsLeft; self.metersLeft = metersLeft
    }

    /// Off route Ferrostar has no instruction: nil.
    init?(_ nav: NavigationState?) {
        guard let nav, let p = nav.currentProgress, let i = nav.currentVisualInstruction?.primaryContent else { return nil }
        maneuver = Maneuver(type: i.maneuverType, modifier: i.maneuverModifier)
        meters = p.distanceToNextManeuver
        street = Self.street(i.text) ?? maneuver.spoken
        secondsLeft = p.durationRemaining
        metersLeft = p.distanceRemaining
        // The step after the current one carries the following maneuver (P5 "Then").
        if let steps = nav.remainingSteps, steps.count > 1, let n = steps[1].visualInstructions.first?.primaryContent {
            then = Then(maneuver: Maneuver(type: n.maneuverType, modifier: n.maneuverModifier), street: Self.street(n.text) ?? "",
                        gap: steps[1].distance)
        }
    }

    /// On an unnamed way Valhalla's banner text is the instruction itself ("Turn right."): no street to show.
    static func street(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespaces)
        return t.isEmpty || t.hasSuffix(".") ? nil : t
    }

    /// An unnamed way, by Valhalla's `use` (Filippo, 21 Dec: "Then ↗" alone read as cut off). New copy.
    static func wayKind(_ edge: RouteEdge) -> String {
        switch edge.use {
        case "cycleway", "mountain_bike": "the cycleway"
        case "footway", "pedestrian", "sidewalk": "the footpath"
        case "path": "the path"
        case "track": "the track"
        case "service_road", "driveway", "alley", "parking_aisle": "the service road"
        case "living_street": "the side street"
        default: "the road"
        }
    }

    /// Names unnamed ways by their kind, from the route's edges just past each turn.
    mutating func nameWays(_ a: RouteAnalysis, position: Double) {
        guard maneuver != .arrive else { return }
        let at = at(from: position)
        if street == maneuver.spoken, let e = RideScreenState.edge(a, past: at) { kind = Self.wayKind(e) }
        if let t = then, t.street.isEmpty, t.maneuver != .arrive, let gap = t.gap, let e = RideScreenState.edge(a, past: at + gap) {
            then?.kind = Self.wayKind(e)
        }
    }
}

/// Everything S4 shows (P5 S4a–S4j), worked out from the ride: the banner, one hazard card, the ETA bar, the GPS
/// notice and the map of the route ahead. Pure, so every state can be snapshot-tested without a ride.
struct RideScreenState: Equatable {
    enum Top: Equatable {
        case turn(RideTurn)
        case rerouting
    }
    struct Hazard: Equatable {
        var type: HazardType
        var advice: String
        var distance: String
        var approaching: Bool
    }

    var top: Top
    var hazard: Hazard?
    var eta: EtaBar.State
    /// Bike + transit (P6): the stage strip in the banner, a late / missed notice, the on-train sheet.
    var stage: StageStrip? = nil
    var notice: Notice? = nil
    var onTrain: OnTrainCard? = nil
    struct Notice: Equatable { var kind: TransitNotice.Kind; var title: String; var message: String }
    var weakGPS: Bool
    var map: MapRouteModel
    /// The rest of the trip, for the overview (S4d).
    var ahead: [LatLon]
    /// Where the camera follows (on the line while near it) and the course it points along.
    var rider: LatLon?
    var course: Double

    /// Hazards stay on the map until this far behind the rider (P5 maps: `h.d > d − 4`).
    static let hazardsBehind = HazardTracker.passed
    /// Hazard tubes are cut this far behind the rider, under the chevron's tail (the cut jumps fix to fix while the
    /// chevron glides).
    static let tubeBehind = 5.0

    struct Ride {
        var turn: RideTurn?
        var option: RouteOption
        var track: RouteTrack
        var next: HazardTracker.Next?
        var gps: GPSQuality = .good
        var rerouting = false
        var cannotFindRoute = false
        var arriving = false
        var destination: Place
        var rider: LatLon?
        var heading: Double = 0
        /// The chevron overlay stands for the rider (2D / 3D follow): no map puck.
        var chevron = true
        var now = Date()
    }

    init(_ r: Ride) {
        let ahead = r.track.ahead
        self.ahead = ahead
        rider = r.rider
        course = r.heading
        weakGPS = r.gps == .weak

        if r.rerouting {
            top = .rerouting
        } else if r.arriving {
            // S4i: the door, no "Then", no pill.
            top = .turn(RideTurn(maneuver: .arrive, meters: r.track.remaining, street: r.destination.name,
                                 secondsLeft: r.turn?.secondsLeft ?? 0, metersLeft: r.track.remaining))
        } else {
            let turn = r.turn ?? RideTurn(maneuver: .straight, meters: r.track.remaining, street: r.destination.name,
                                          secondsLeft: r.option.seconds * r.track.remaining / max(1, r.track.length), metersLeft: r.track.remaining)
            var named = turn
            named.nameWays(r.option.analysis, position: r.track.position)
            top = .turn(named)
        }

        // One card, the next hazard; it steps aside for the weak-GPS notice, rerouting and arriving (P5 S4g–S4i).
        if let n = r.next, !r.rerouting, !r.arriving, r.gps == .good {
            hazard = Hazard(type: n.hazard.type, advice: HazardPrompt.advice(n.hazard), distance: RideSession.distance(n.distance),
                            approaching: n.approaching)
        }

        if r.rerouting {
            eta = .rerouting(cannotFind: r.cannotFindRoute)
        } else if r.arriving {
            eta = .arriving
        } else {
            let seconds = r.turn?.secondsLeft ?? r.option.seconds * (r.track.remaining / max(1, r.track.length))
            let meters = r.turn?.metersLeft ?? r.track.remaining
            eta = .normal(arrival: r.now.addingTimeInterval(seconds).formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)),
                          minutes: "\(max(1, Int((seconds / 60).rounded())))",
                          km: String(format: "%.1f", meters / 1000))
        }

        // Placed on the whole route, so the hazards' coordinates stay the same from fix to fix (the map only
        // re-uploads what changed).
        let full = r.track.shape
        var map = MapRouteModel(best: full, hazards: Self.hazardsAhead(r.option.analysis.hazards, from: r.track.position),
                                endName: r.destination.name, clipBefore: r.track.position - Self.tubeBehind)
        // Best stays put between re-cuts every 200 m; the stretches around the rider fade their ridden part at the
        // rider (a paint change per fix, no upload). Two at a time: this 200 m step's and the last one's, each 400 m.
        let step = Int((r.track.position / Self.nearStep).rounded(.down))
        map.nearWindows = [step - 1, step].filter { $0 >= 0 }.compactMap { k in
            let start = Double(k) * Self.nearStep
            let length = min(2 * Self.nearStep, r.track.length - start)
            guard length > 1 else { return nil }
            return .init(slot: k % 2, start: start, length: length, line: RuleChecker.trimmed(full, from: start, to: start + length))
        }
        let restFrom = Double(step + 1) * Self.nearStep
        map.best = restFrom < r.track.length ? RuleChecker.trimmed(full, from: restFrom, to: r.track.length) : []
        map.position = r.track.position
        map.start = nil
        map.end = full.last
        map.place = r.destination.location
        if !r.chevron, let rider = r.rider { map.puck = rider; map.heading = r.heading }
        // Following, the street of the turn after next, while the chip shows it (not in the overview or a pan).
        if r.chevron, !r.rerouting, !r.arriving, let turn = r.turn {
            map.street = Self.street(turn, position: r.track.position, track: r.track)
        }
        self.map = map
    }

    /// How far past the turn the street tag sits: on the new street, clear of the corner.
    static let streetPast = 35.0

    /// How far from the guessed turn its shape vertex may be.
    static let turnSnap = 20.0

    /// The map tag names the street of the turn after next, and only while the chip shows it as "Then" (Filippo,
    /// 21 Dec: the chip already names the next street, so the tag repeated it). Placed ``streetPast`` beyond that turn,
    /// on its side. None for an unnamed way, going straight on, a merge or arriving, or when the route ends first.
    /// The next turn's place is its step's end (else its shape vertex), so the tag holds still as the distance to it
    /// wobbles from fix to fix (Filippo, 8 Dec: it flickered).
    static func street(_ turn: RideTurn, position: Double, track: RouteTrack) -> MapRouteModel.Street? {
        guard let then = turn.thenSoon, let gap = then.gap, !then.street.isEmpty,
              ![.arrive, .straight, .merge].contains(then.maneuver) else { return nil }
        let guess = position + turn.meters
        let next = turn.along ?? track.vertex(near: guess, within: turnSnap) ?? (guess / 10).rounded() * 10
        let at = next + gap + streetPast
        guard at < track.length else { return nil }
        return .init(at: track.point(at: at), name: then.street, side: side(of: then.maneuver))
    }

    /// The side a turn goes to (a roundabout's exit isn't known: right, as traffic goes round it in most of Europe).
    static func side(of maneuver: Maneuver) -> MapRouteModel.Street.Side {
        [.left, .slightLeft, .sharpLeft, .uTurn].contains(maneuver) ? .left : .right
    }

    /// The near stretches: from 200 m marks, 400 m long, a new one every 200 m (MapLibre's 256-step gradient ramp
    /// then cuts within ≈ 1.6 m, under the chevron).
    static let nearStep = 200.0

    /// The edge the route is on just past `position` (5 m on, clear of the turn's corner).
    static func edge(_ a: RouteAnalysis, past position: Double) -> RouteEdge? {
        guard !a.edges.isEmpty, a.shape.count > 1 else { return nil }
        let along = RouteAnalyzer.cumulative(a.shape)
        return a.edges.first { along[min(max($0.endShapeIndex, 0), along.count - 1)] > position + 5 }
    }

    /// The route's hazards not yet passed (until 4 m beyond their end), measured along the whole route.
    static func hazardsAhead(_ hazards: [RouteHazard], from position: Double) -> [RouteHazard] {
        hazards.filter { $0.distanceAlong + max($0.lengthM, 0) > position - hazardsBehind }
    }
}
