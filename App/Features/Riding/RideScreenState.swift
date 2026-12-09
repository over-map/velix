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
}

/// Everything S4 shows (P5 S4a–S4j), worked out from the ride: the banner, one hazard card, the ETA bar, the GPS
/// notice and the map of the route ahead. Pure, so every state can be snapshot-tested without a ride.
struct RideScreenState: Equatable {
    enum Top: Equatable {
        case turn(RideTurn, pill: RoadTypePill.Kind?, pillDistance: String?)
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

    /// Avoided roads show only this close to the rider (P5 S4f).
    static let avoidedWithin = 300.0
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
        var avoided: [AvoidedRoad] = []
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
                                 secondsLeft: r.turn?.secondsLeft ?? 0, metersLeft: r.track.remaining), pill: nil, pillDistance: nil)
        } else {
            let turn = r.turn ?? RideTurn(maneuver: .straight, meters: r.track.remaining, street: r.destination.name,
                                          secondsLeft: r.option.seconds * r.track.remaining / max(1, r.track.length), metersLeft: r.track.remaining)
            let run = Self.roadType(r.option.analysis, at: r.track.position)
            top = .turn(turn, pill: run.map { .mix($0.category) }, pillDistance: run.map { RideSession.distance($0.meters) })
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
        var map = MapRouteModel(best: full, avoided: Self.avoidedNear(r.rider, r.avoided),
                                hazards: Self.hazardsAhead(r.option.analysis.hazards, from: r.track.position),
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
        // Following, the street of the next turn just past it (not in the overview or a pan: the camera isn't there).
        if r.chevron, !r.rerouting, !r.arriving, let turn = r.turn {
            map.street = Self.street(turn, position: r.track.position, track: r.track)
        }
        self.map = map
    }

    /// How far past the turn the street tag sits: on the new street, clear of the corner.
    static let streetPast = 35.0

    /// Under this distance the turn is reached: the rider is already on its street, so no tag.
    static let streetReached = 10.0

    /// How far from the guessed turn its shape vertex may be.
    static let turnSnap = 20.0

    /// The next turn's street on the route, ``streetPast`` beyond the turn; none on an unnamed way ("Turn right."),
    /// for going straight on, a merge or a name change (the street being ridden, not a turn: Filippo, 23 Nov), once
    /// the turn is reached, or when the route ends first. The turn's place is its step's end (else its shape vertex),
    /// so the tag holds still as the distance to it wobbles from fix to fix (Filippo, 8 Dec: it flickered, twice a second
    /// as two updates per fix disagreed by a few metres).
    static func street(_ turn: RideTurn, position: Double, track: RouteTrack) -> MapRouteModel.Street? {
        guard turn.street != turn.maneuver.spoken, !turn.street.isEmpty, turn.meters >= streetReached,
              ![.arrive, .straight, .merge].contains(turn.maneuver) else { return nil }
        let guess = position + turn.meters
        let at = (turn.along ?? track.vertex(near: guess, within: turnSnap) ?? (guess / 10).rounded() * 10) + streetPast
        guard at < track.length else { return nil }
        return .init(at: track.point(at: at), name: turn.street, side: side(of: turn.maneuver))
    }

    /// The side a turn goes to (a roundabout's exit isn't known: right, as traffic goes round it in most of Europe).
    static func side(of maneuver: Maneuver) -> MapRouteModel.Street.Side {
        [.left, .slightLeft, .sharpLeft, .uTurn].contains(maneuver) ? .left : .right
    }

    /// The near stretches: from 200 m marks, 400 m long, a new one every 200 m (MapLibre's 256-step gradient ramp
    /// then cuts within ≈ 1.6 m, under the chevron).
    static let nearStep = 200.0

    /// The route's hazards not yet passed (until 4 m beyond their end), measured along the whole route.
    static func hazardsAhead(_ hazards: [RouteHazard], from position: Double) -> [RouteHazard] {
        hazards.filter { $0.distanceAlong + max($0.lengthM, 0) > position - hazardsBehind }
    }

    /// Avoided roads within 300 m of the rider, tagged "Skipping Viale Piave: rails" (P5 S4f).
    static func avoidedNear(_ rider: LatLon?, _ roads: [AvoidedRoad]) -> [MapRouteModel.Avoided] {
        guard let rider else { return [] }
        return roads.enumerated().compactMap { i, a in
            let d = a.shape.count == 1 ? Geo.distance(rider, a.shape[0])
                : zip(a.shape, a.shape.dropFirst()).map { Geo.distance(from: rider, toSegment: $0, $1).meters }.min() ?? .infinity
            guard d <= avoidedWithin else { return nil }
            return .init(id: "r\(i)", shape: a.shape, reason: a.ridingTag)
        }
    }

    /// What the rider is on now and how far it goes on (P5 pill "Quiet · 160 m").
    static func roadType(_ a: RouteAnalysis, at position: Double) -> (category: MixCategory, meters: Double)? {
        guard !a.edges.isEmpty, a.shape.count > 1 else { return nil }
        let along = RouteAnalyzer.cumulative(a.shape)
        let cobbleWays = Set(a.hazards.filter { $0.type == .cobbles }.compactMap { Int64($0.osm.dropFirst()) })
        func end(_ e: RouteEdge) -> Double { along[min(max(e.endShapeIndex, 0), along.count - 1)] }
        // An edge ending within 10 m is already behind for the pill: show what comes next.
        guard let i = a.edges.firstIndex(where: { end($0) > position + 10 }) else { return nil }
        let category = RouteAnalyzer.category(of: a.edges[i], cobbleWays: cobbleWays)
        var j = i
        while j + 1 < a.edges.count, RouteAnalyzer.category(of: a.edges[j + 1], cobbleWays: cobbleWays) == category { j += 1 }
        return (category, max(0, end(a.edges[j]) - position))
    }
}

extension AvoidedRoad {
    /// Riding tag (P5 S4f): "Skipping Viale Piave: rails".
    var ridingTag: String {
        let short: String
        if reason.hasPrefix("Rails") { short = "rails" }
        else if reason.hasPrefix("Cobbles") { short = "cobbles" }
        else if reason.hasPrefix("Steps") { short = "steps" }
        else if reason.hasPrefix("Mixed traffic") { short = "traffic" }
        else if reason.hasPrefix("Unpaved") { short = "unpaved" }
        else { short = reason.lowercased() }
        return reason.hasPrefix(name) ? "Skipping \(short)" : "Skipping \(name): \(short)"
    }
}

extension MixCategory {
    /// Riding pill copy (P5 "Quiet · 160 m").
    var ridingLabel: String {
        switch self {
        case .protected: "Protected"
        case .painted: "Painted"
        case .quiet: "Quiet"
        case .mixed: "Mixed"
        case .cobbles: "Cobbles"
        case .unpaved: "Unpaved"
        }
    }
}
