import Foundation
import Observation

/// S3 Route options: plans Best + Fastest for one destination and turns the result into what the sheet shows.
@MainActor
@Observable
final class RouteOptionsModel {
    enum State {
        case computing
        case options(RouteOptions)
        /// Cargo / kids (strict): no way meets every rule (S3f). `closest` is the planner's nearest miss, which Start rides
        /// with `remaining` named on the card (critique §2.3, Filippo 19 Dec).
        case blocked(rule: Rule, rideType: RideType, closest: RouteOption?, remaining: [RuleViolation] = [])
        case noRoute
        /// No location fix and no start picked (S1f): the From row picks one.
        case needsLocation
        case failed(String)
    }

    private(set) var destination: Place
    /// S3 "From": where the route starts (nil: the phone's position, with its heading).
    let origin: Place?
    private(set) var state: State = .computing
    var isComputing: Bool { if case .computing = state { true } else { false } }
    /// Ride this route (P7 S7d): the cycle route, joined at its nearer end; one card, no Fastest, no transit.
    let follow: CycleRoute?
    private(set) var followLeg: RouteRide.Leg?
    private(set) var followVias: [LatLon] = []
    private(set) var approachMeters = 0.0
    /// Dark where the ride goes when the routes were planned (``Daylight``).
    var isDark = false
    var fastestSelected = false
    /// Why this route open: the map shows the avoided roads too; closing it lets go of a focused road.
    var whyExpanded = false { didSet { if !whyExpanded { focusedAvoided = nil } } }
    /// The avoided road tapped in Why this route (index in `avoidedRows`): the map flies to it (13 Dec critique §3.1).
    var focusedAvoided: Int?
    /// Bike + transit (M8): the first run still caught and the next ones of the same pair, when a trigger fires.
    private(set) var transit: [TransitPlan] = []
    var transitSelected = false
    var departureIndex = 0

    /// Back steps out of the transit card (S3e → S3d) before it leaves route options. True when it stayed here.
    func back() -> Bool {
        guard transitSelected else { return false }
        transitSelected = false
        return true
    }

    init(destination: Place, origin: Place? = nil, state: State = .computing, transit: [TransitPlan] = []) {
        self.destination = destination
        self.origin = origin
        self.state = state
        self.transit = transit
        follow = nil
    }

    /// S7d from S7c's Ride this route.
    init(follow route: CycleRoute, state: State = .computing, approachMeters: Double = 0, leg: RouteRide.Leg? = nil) {
        follow = route
        origin = nil
        let end = leg?.line.last ?? route.line.last ?? LatLon(lat: 0, lon: 0)
        destination = Place(id: "route-\(route.id)", name: route.name, subtitle: "", kind: .poi, lat: end.lat, lon: end.lon)
        self.state = state
        self.approachMeters = approachMeters
        followLeg = leg
    }

    func plan(app: AppModel) async {
        // A picked start has no heading: the rider isn't there yet.
        guard let origin = self.origin?.location ?? app.location.coordinate else { state = .needsLocation; return }
        let heading = self.origin == nil ? app.location.travelHeading : nil
        state = .computing
        fastestSelected = false
        isDark = Daylight.isDark(at: AppClock.now, origin)
        if let follow { return await planFollow(follow, app: app, from: origin) }
        do {
            let planner = try await app.engine.planner(covering: [origin, destination.location])
            switch try await planner.plan(from: origin, to: destination.location, heading: heading, rules: app.rules) {
            case let .options(o):
                #if DEBUG
                NSLog("[plan] %@: Best %@ %d min, Fastest %d min, %d ms (%@)", destination.name, Format.km(o.best.meters),
                      Int(o.best.seconds / 60), Int(o.fastestSeconds / 60), Int(o.milliseconds), RegionPack.active)
                #endif
                state = .options(o)
                await planTransit(app: app, from: origin, bike: o)
            case let .noRouteMeetsRules(rule, type, closest, remaining):
                state = .blocked(rule: rule, rideType: type, closest: closest, remaining: remaining)
            case .noRoute: state = .noRoute
            }
        } catch EngineHost.Failure.noPack {
            state = .failed("Routes start when the \(app.pack.regionName) download is done.")
        } catch EngineHost.Failure.acrossRegions {
            state = .failed(Self.acrossRegions(app: app, from: origin, to: destination.location))
        } catch {
            state = .failed("Velix couldn’t plan this route.")
        }
        #if DEBUG
        if case .options = state {} else { NSLog("[plan] %@: %@", destination.name, String(describing: state)) }
        #endif
    }

    /// To the nearer end of the route, then along all of it, as one route through vias (``RouteRide``).
    private func planFollow(_ route: CycleRoute, app: AppModel, from origin: LatLon) async {
        guard let leg = RouteRide.leg(route, from: origin), let end = leg.line.last else { state = .noRoute; return }
        followLeg = leg
        destination = Place(id: "route-\(route.id)", name: route.name, subtitle: leg.to, kind: .poi, lat: end.lat, lon: end.lon)
        followVias = RouteRide.vias(leg.line)
        do {
            let planner = try await app.engine.planner(covering: [origin, end])
            guard let option = try await planner.follow(from: origin, through: followVias, to: end, heading: app.location.travelHeading,
                                                        rules: app.rules) else { state = .noRoute; return }
            approachMeters = RouteRide.approachMeters(option, join: leg.line[0])
            state = .options(Self.followOptions(option, rules: app.rules, leg: leg, approachMeters: approachMeters))
        } catch EngineHost.Failure.noPack {
            state = .failed("Routes start when the \(app.pack.regionName) download is done.")
        } catch EngineHost.Failure.acrossRegions {
            state = .failed(Self.acrossRegions(app: app, from: origin, to: destination.location))
        } catch {
            state = .failed("Velix couldn’t plan this route.")
        }
    }

    static let followName = "To the route and along it"

    /// No one region covers the trip: the destination's (or a picked start's) region still to download, or a trip
    /// across two regions.
    static func acrossRegions(app: AppModel, from origin: LatLon, to p: LatLon) -> String {
        if let r = app.pack.offer(at: p) ?? app.pack.offer(at: origin) { return "Download \(r.name) to plan routes there." }
        return "Routes between two regions come in a later version. Velix plans them up to 10 km past a region’s border."
    }

    static func followOptions(_ option: RouteOption, rules: RuleSet, leg: RouteRide.Leg, approachMeters: Double) -> RouteOptions {
        let approachSeconds = option.meters > 0 ? option.seconds * approachMeters / option.meters : 0
        return RouteOptions(rules: rules, best: option, fastest: nil, fastestAnalysis: option.analysis, fastestSeconds: option.seconds,
                            bestName: followName, bestLine: RouteRide.line(approachSeconds: approachSeconds, leg: leg), fastestLine: nil,
                            litLine: nil, avoided: [], unavoidable: [], rounds: 0, milliseconds: 0)
    }

    /// In the background, after the bike routes are on screen: one direct connection, kept only when a trigger
    /// fires (BRIEF §8: a suggestion, never a third card).
    private func planTransit(app: AppModel, from origin: LatLon, bike: RouteOptions) async {
        transit = []
        transitSelected = false
        departureIndex = 0
        // Online only (Transitous), one request per plan, and only when a train could matter (never under 5 km).
        guard Self.asksTransit(online: app.pack.isOnline, bikeMeters: bike.best.meters),
              let planner = try? await app.engine.transitPlanner() else { return }
        let plans = await planner.plans(from: origin, to: destination.location, rules: app.rules, at: AppClock.now)
        #if DEBUG
        NSLog("[plan] transit: %@", plans.first.map { "\($0.departure.name) \($0.departure.board.name) → \($0.departure.alight.name), " +
              "\(Int($0.seconds / 60)) min" } ?? "no direct connection")
        #endif
        guard let first = plans.first else { return }
        let outside = app.engine.cityArea.map { !$0.contains(destination.location) } ?? false
        let b = bike.best
        if TransitTrigger.shows(bike: .init(seconds: b.seconds, meters: b.meters, climb: b.analysis.climbM), transit: first,
                                destinationOutsideCity: outside) {
            transit = plans
        }
    }

    // MARK: Bike + transit (P4 S3d, S3e)

    /// Transitous is asked only online and when a train could matter (the trigger's 5 km floor): one request a plan.
    nonisolated static func asksTransit(online: Bool, bikeMeters: Double) -> Bool { online && bikeMeters >= TransitTrigger.minimumTrip }

    var transitPlan: TransitPlan? { transit.indices.contains(departureIndex) ? transit[departureIndex] : transit.first }

    var transitRow: (mode: TransitMode, title: String, subtitle: String)? {
        guard let p = transit.first, let o = options else { return nil }
        return (Self.mode(p), TransitCopy.rowTitle(p), TransitCopy.rowSubtitle(p, bikeSeconds: o.best.seconds, destination: destination))
    }

    var transitCard: TransitCard.Model? {
        guard let p = transitPlan else { return nil }
        let ticket = TransitCopy.ticket(p)
        return TransitCard.Model(title: TransitCopy.cardTitle(p), subtitle: TransitCopy.cardSubtitle(p),
                                 minutes: TransitCopy.minutes(p.seconds), segments: TransitCopy.segments(p),
                                 departures: transit.map { TransitCopy.clock($0.departure.departs, $0.departure.timeZone) },
                                 train: TransitCopy.trainLine(p), detail: TransitCopy.detail(p, destination: destination),
                                 ticketsLabel: ticket?.label, footnote: TransitCopy.footnote(p))
    }

    var bikeOnlyText: String? {
        options.map { TransitCopy.bikeOnly(best: $0.best.seconds, fastest: $0.fastest?.seconds) }
    }

    static func mode(_ p: TransitPlan) -> TransitMode {
        p.departure.route.mode == .metro
            ? .metro(MetroBadge.family(TransitCopy.metroFamily(p.departure.route), name: p.departure.route.shortName)) : .train
    }

    // MARK: What the sheet shows

    var options: RouteOptions? { if case let .options(o) = state { o } else { nil } }

    /// Start rides the closest route of a blocked plan (critique §2.3).
    var isClosest: Bool { if case .blocked(_, _, _?, _) = state { true } else { false } }

    /// 13 Dec critique §3.6: it's dark, Lit streets only is off, and the chosen bike route has unlit stretches the
    /// switch would try to avoid. A pointer to the switch in You, not a second switch.
    func hintsLitStreets(litStreetsOnly: Bool) -> Bool {
        guard isDark, !litStreetsOnly, !transitSelected, follow == nil, options != nil, let a = chosen?.analysis else { return false }
        return a.unlitMeters > 100     // the rule's own tolerance (``RuleChecker``)
    }

    /// The route Start rides: Best, Fastest when its card is selected, or a blocked plan's closest route.
    var chosen: RouteOption? {
        if case let .blocked(_, _, closest, _) = state { return closest }
        guard let o = options else { return nil }
        return fastestSelected ? (o.fastest ?? o.best) : o.best
    }

    var cards: [RouteCard.Model] {
        guard let o = options else { return [] }
        if let follow {
            // S7d: "3.8 km + 33 km", "2 h 20".
            return [RouteCard.Model(name: o.bestName, distance: "\(Format.km(approachMeters)) + \(Format.km(follow.meters))",
                                    minutes: max(1, Int((o.best.seconds / 60).rounded())),
                                    line: o.bestLine, selected: true, time: RouteRide.duration(o.best.seconds))]
        }
        let type = o.rules.rideType
        var out = [Self.card(name: o.bestName, option: o.best, line: o.bestLine, selected: !fastestSelected, type: type)]
        if let f = o.fastest {
            out.append(Self.card(name: "Fastest", option: f, line: o.fastestLine, selected: fastestSelected, type: type))
        }
        return out
    }

    static func card(name: String, option: RouteOption, line: String?, selected: Bool, type: RideType) -> RouteCard.Model {
        let summary = selected ? tripSummary(option.analysis) : nil
        let includes = selected ? Self.includes(option.analysis, type: type) : nil
        return RouteCard.Model(name: name, distance: Format.km(option.meters), minutes: max(1, Int((option.seconds / 60).rounded())),
                               line: line.map(DifferenceCopy.markup), selected: selected,
                               includes: includes?.text, includesSpoken: includes?.spoken,
                               summary: summary?.text, summarySpoken: summary?.spoken)
    }

    /// The road a ride type doesn't want, by how its Best is chosen: busy roads for every type, cobbles unless the
    /// type rides off-road, unpaved ways for Road.
    nonisolated static func unwanted(_ type: RideType) -> [(category: MixCategory, text: String, spoken: String)] {
        var out: [(MixCategory, String, String)] = [(.mixed, "busy roads", "busy roads")]
        if type != .offroad { out.append((.cobbles, "cobbles", "cobbles")) }
        if type == .road { out.append((.unpaved, "unpaved", "unpaved ways")) }
        return out
    }

    /// Filippo, 21 Dec: riding warns about nothing, so the selected card says at planning what unwanted road is left
    /// on the route. "Includes 1.2 km busy roads · 300 m cobbles"; each part from 100 m; nil when there's none.
    nonisolated static func includes(_ a: RouteAnalysis, type: RideType) -> (text: String, spoken: String)? {
        let parts = unwanted(type).compactMap { u -> (String, String)? in
            let m = a.meters(u.category)
            guard m >= 100 else { return nil }
            let d = DifferenceCopy.distance(m)     // as the difference line: "300 m", "1.2 km"
            return ("\(d) \(u.text)", "\(Format.spoken(d)) of \(u.spoken)")
        }
        guard !parts.isEmpty else { return nil }
        return ("Includes " + parts.map(\.0).joined(separator: " · "), "Includes " + parts.map(\.1).joined(separator: ", "))
    }

    /// Critique §3.2: what a long trip is like, in the Routes detail's words. Over 8 km only, so the commute card
    /// doesn't grow. "+41 m climb · 62% car-free · 3.0 km gravel"; "Flat" under 20 m; car-free (paved paths and
    /// separated lanes, the Routes legend's "Car-free paved") left out under 5%; gravel left out under 0.5 km.
    nonisolated static func tripSummary(_ a: RouteAnalysis) -> (text: String, spoken: String)? {
        guard a.lengthM > 8_000 else { return nil }
        var text: [String] = [], spoken: [String] = []
        let climb = Int(a.climbM.rounded())
        if climb < 20 {
            text.append("Flat"); spoken.append("flat")
        } else {
            text.append("+\(climb) m climb"); spoken.append("\(climb) metres of climbing")
        }
        let carFree = Int((a.meters(.protected) / a.lengthM * 100).rounded())
        if carFree >= 5 { text.append("\(carFree)% car-free"); spoken.append("\(carFree) percent car-free") }
        let gravel = a.meters(.unpaved)
        if gravel >= 500 {
            text.append("\(Format.km(gravel)) gravel"); spoken.append("\(Format.spoken(Format.km(gravel))) of gravel")
        }
        return (text.joined(separator: " · "), spoken.joined(separator: ", "))
    }

    /// WhyThisRoute "Avoided": roads Fastest uses and Best doesn't.
    var avoidedRows: [WhyThisRoute.Avoided] {
        (options?.avoided ?? []).map { .init(name: $0.name, reason: $0.reason) }
    }

    /// The map: both routes, the avoided roads and Best's hazards; the blocked attempt as an alternative.
    var mapRoute: MapRouteModel? {
        var m = baseMapRoute
        // The place itself, with a dotted line from where the route ends (not for Ride this route: its end is the route's).
        if follow == nil, m != nil { m?.place = destination.location }
        return m
    }

    private var baseMapRoute: MapRouteModel? {
        if transitSelected, let p = transitPlan { return MapRouteModel(transit: p, endName: destination.name) }
        switch state {
        case let .options(o):
            if fastestSelected, let f = o.fastest {
                return MapRouteModel(best: f.analysis.shape, alternatives: [o.best.analysis.shape], hazards: f.analysis.hazards,
                                     endName: destination.name)
            }
            return MapRouteModel(options: o, endName: destination.name)
        case let .blocked(_, _, closest?, _):
            // The closest route is the one Start rides: drawn as the route, with its hazards (cobbles, gaps).
            return MapRouteModel(best: closest.analysis.shape, hazards: closest.analysis.hazards, endName: destination.name)
        default:
            return nil
        }
    }

    /// Points to fit the camera on.
    var fitPoints: [LatLon] {
        if transitSelected, let p = transitPlan {
            return p.rideIn.analysis.shape + p.stops.map(\.stop.location) + p.rideOut.analysis.shape + [destination.location]
        }
        switch state {
        case let .options(o):
            if let i = focusedAvoided, o.avoided.indices.contains(i), !o.avoided[i].shape.isEmpty {
                return Self.around(o.avoided[i].shape)
            }
            let avoided = whyExpanded ? o.avoided.flatMap(\.shape) : []
            return o.best.analysis.shape + (o.fastest?.analysis.shape ?? []) + avoided + (follow == nil ? [destination.location] : [])
        case let .blocked(_, _, closest?, _): return closest.analysis.shape
        default: return []
        }
    }

    /// A road and at least ``focusSpan`` around its middle, so a short street shows where it is.
    static func around(_ shape: [LatLon]) -> [LatLon] {
        let lats = shape.map(\.lat), lons = shape.map(\.lon)
        let c = LatLon(lat: (lats.min()! + lats.max()!) / 2, lon: (lons.min()! + lons.max()!) / 2)
        let dLat = focusSpan / 2 / 111_320, dLon = dLat / cos(c.lat * .pi / 180)
        return shape + [LatLon(lat: c.lat - dLat, lon: c.lon - dLon), LatLon(lat: c.lat + dLat, lon: c.lon + dLon)]
    }

    /// Metres shown around a focused avoided road, at the least (about zoom 16 on an iPhone).
    static let focusSpan = 600.0

    /// S3f closest route: "Closest route · 18 min · 3.8 km".
    static func closestTitle(_ option: RouteOption) -> String {
        "Closest route · \(RouteRide.duration(option.seconds)) · \(Format.km(option.meters))"
    }

    /// What the closest route breaks, blocking rule first and named by its street: "26 m of cobbles on Via Gombito ·
    /// 720 m off bike lanes · 370 m on foot" (new copy, Filippo 19 Dec).
    static func exceptionLine(blocking: Rule, remaining: [RuleViolation], analysis a: RouteAnalysis) -> String {
        let ordered = remaining.filter { $0.rule == blocking } + remaining.filter { $0.rule != blocking }
        return ordered.enumerated().compactMap { i, v in
            exception(v, street: i == 0 ? street(at: v.exclusions.first, in: a) : nil, in: a)
        }.joined(separator: " · ")
    }

    private static func exception(_ v: RuleViolation, street: String?, in a: RouteAnalysis) -> String? {
        let d = DifferenceCopy.distance(v.meters)
        let on = street.map { " on \($0)" } ?? ""
        switch v.rule {
        case .noCobbles: return "\(d) of cobbles\(on)"
        case .neverAlongTramRails: return "\(d) along tram rails\(on)"
        case .pavedOnly: return "\(d) of unpaved\(on)"
        case .maxGrade6: return "\(d) steeper than 6%\(on)"
        case .bikeLanesOnly: return "\(d) off bike lanes\(on)"
        case .litStreetsOnly: return "\(d) of unlit path\(on)"
        case .noWalking: return "\(d) on foot\(on)"
        case .noStepsOrGaps:
            // RuleChecker counts each narrow gap as 1 m on top of the metres of steps.
            let tol = RuleChecker.endpointTolerance
            let gaps = a.hazards.filter {
                $0.type == .gap && RuleChecker.isNarrowGap($0.detail) && $0.distanceAlong > tol && $0.distanceAlong < a.lengthM - tol
            }.count
            let gapCount = min(gaps, Int(v.meters.rounded())), steps = v.meters - Double(gapCount)
            var parts: [String] = []
            if steps >= 1 { parts.append("\(DifferenceCopy.distance(steps)) of steps") }
            if gapCount == 1 { parts.append("a narrow gap") } else if gapCount > 1 { parts.append("\(gapCount) narrow gaps") }
            guard !parts.isEmpty else { return nil }
            return parts.joined(separator: " · ") + on
        }
    }

    /// The street under a point of the route (an offending segment's middle, or a barrier).
    static func street(at p: LatLon?, in a: RouteAnalysis) -> String? {
        guard let p, a.shape.count > 1 else { return nil }
        // The nearest segment, then the edge it belongs to (a shape point alone may sit between two streets).
        let k = (0 ..< a.shape.count - 1).min {
            Geo.distance(from: p, toSegment: a.shape[$0], a.shape[$0 + 1]).meters
                < Geo.distance(from: p, toSegment: a.shape[$1], a.shape[$1 + 1]).meters
        }!
        return a.edges.first { $0.beginShapeIndex <= k && k + 1 <= $0.endShapeIndex }?.name.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// S3f copy: "Every street into Piazza del Duomo has cobbles. No cobbles is on for Cargo / kids."
    static func blockedMessage(rule: Rule, rideType: RideType, destination: String) -> (String, String) {
        let why: String = switch rule {
        case .noCobbles: "Every street into \(destination) has cobbles."
        case .neverAlongTramRails: "Every way to \(destination) runs along tram rails."
        case .noStepsOrGaps: "Every way to \(destination) has steps or a narrow gap."
        case .pavedOnly: "Every way to \(destination) has unpaved stretches."
        case .maxGrade6: "Every way to \(destination) climbs more than 6%."
        case .bikeLanesOnly: "Every way to \(destination) leaves the bike lanes."
        case .litStreetsOnly: "Every way to \(destination) uses unlit paths."
        case .noWalking: "Every way to \(destination) has a stretch where you push the bike."
        }
        return (why, "**\(rule.title)** is on for \(rideType.name).")
    }
}

extension DifferenceCopy {
    /// Bold lead for ``DifferenceLine`` (P4): "**+5 min** · avoids …", "**5 min quicker** · …",
    /// "Fastest is **only 30 s quicker**, with …".
    static func markup(_ line: String) -> String {
        keepUnits(bolded(line))
    }

    private static func bolded(_ line: String) -> String {
        if line.hasPrefix("Fastest is "), let comma = line.firstIndex(of: ",") {
            let lead = line[line.index(line.startIndex, offsetBy: 11) ..< comma]
            return "Fastest is **\(lead)**\(line[comma...])"
        }
        if let dot = line.range(of: " · ") {
            return "**\(line[..<dot.lowerBound])**\(line[dot.lowerBound...])"
        }
        return line
    }

    /// A number stays on the line of its unit ("130 m cobbles" wrapped as "130⏎m", 13 Dec critique): a no-break space.
    static func keepUnits(_ line: String) -> String {
        line.replacingOccurrences(of: #"(\d) (km|min|m|s)\b"#, with: "$1\u{00A0}$2", options: .regularExpression)
    }
}
