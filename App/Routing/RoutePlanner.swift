import Foundation
@preconcurrency import FerrostarCore
@preconcurrency import FerrostarCoreFFI

/// The two calls the planner needs from Valhalla. ``ValhallaOnDeviceProvider`` implements them.
protocol RoutingEngine: Sendable {
    func route(rawRequest json: String) async throws -> String
    func traceAttributes(rawRequest json: String) async throws -> String
}

extension ValhallaOnDeviceProvider: RoutingEngine {}

/// One computed route with everything S3 needs about it.
struct RouteOption: Sendable {
    let costing: RoutingProfile
    /// Valhalla OSRM-format response: Ferrostar builds the navigation `Route` from it on Start.
    let osrmJSON: String
    let seconds: Double
    let meters: Double
    var analysis: RouteAnalysis
    let exclusions: [[[Double]]]
    /// Segments left out (Valhalla `exclude_locations`): the rule rounds' exclusions.
    var excludedPoints: [LatLon] = []
    /// Milliseconds spent in route / trace / analysis (golden report, performance budget).
    var timings: [String: Double] = [:]
}

/// A road Fastest uses and Best doesn't, with the reason (AvoidedRow: dashed lilac on the map + tag).
struct AvoidedRoad: Equatable, Sendable {
    let name: String
    let meters: Double
    /// Tag text, design/tools/p4gen.js: "Rails along lane", "Cobbles 300 m", …
    let reason: String
    let shape: [LatLon]
}

struct RouteOptions: Sendable {
    let rules: RuleSet
    let best: RouteOption
    /// nil when one card is shown (Fastest takes the same way, or is barely quicker with nothing to name).
    let fastest: RouteOption?
    let fastestAnalysis: RouteAnalysis
    /// Fastest's time, also when its card is hidden (it may then be slower than Best).
    var fastestSeconds: Double = 0
    let bestName: String
    let bestLine: String
    let fastestLine: String?
    let litLine: String?
    let avoided: [AvoidedRoad]
    /// Rule pieces Best could not avoid (within the soft tolerance), shown on the route.
    let unavoidable: [RuleViolation]
    let rounds: Int
    let milliseconds: Double
}

enum RoutePlan: Sendable {
    case options(RouteOptions)
    /// "No route meets your <type> rules" + "<Rule> is on for <type>." `closest` is the attempt that came nearest
    /// (the design's map shows the approach with the blocking stretch tagged).
    case noRouteMeetsRules(Rule, RideType, closest: RouteOption?, remaining: [RuleViolation])
    case noRoute
}

/// Best (ride type costing + rules) vs Fastest (permissive), compared by difference. See docs/DECISIONS.md (M3).
struct RoutePlanner: Sendable {
    let engine: RoutingEngine
    let hazards: HazardSource
    /// Exclusion rounds after the first route (cobbled, railed, stepped… segments left out and routed again).
    var maxRounds = 5
    /// Valhalla's default `max_exclude_locations` is 50.
    var maxExcludedPoints = 50
    /// No new exclusion round starts after this (seconds since the plan started).
    var roundBudget = 1.2
    /// Soft ride types only try to remove rule-breaking worth more than this (seconds of penalty).
    var minPenaltyWorthARound = 60.0
    /// Signed MTB routes (the pack's `routes.sqlite`): MTB's Best seeks them (Filippo, 12 Dec). nil: MTB plans on
    /// off-road metres alone.
    var trails: TrailSource?

    func plan(from origin: LatLon, to destination: LatLon, heading: Double? = nil, rules: RuleSet) async throws -> RoutePlan {
        let profile = try RideProfile.load(rules.rideType).adjusted(for: rules)
        let fastest = try await compute(profile.fastest, from: origin, to: destination, heading: heading, exclusions: [],
                                        phase: "fastest")
        let free = try await planOnce(from: origin, to: destination, heading: heading, rules: rules, fastest: fastest)
        guard !rules.respectOneways, needsOnewayCheck(free, rules: rules) else { return free }
        // One-ways ridden both ways (switch off in You) can lead Best into rule-breaking stretches the rounds don't clear:
        // plan once more following one-ways for Best and keep the better (never worse than before the setting
        // existed). Fastest stays the free one: pure fastest, whatever Best needed (south Milan → Ripamonti, 20 Oct).
        var strictRules = rules
        strictRules.respectOneways = true
        let strict = try await planOnce(from: origin, to: destination, heading: heading, rules: strictRules, fastest: fastest,
                                        fewerLights: false)  // planning time: the re-plan only rescues Best
        return better(free, strict, rules: rules)
    }

    /// The free plan still breaks a rule enough to matter, or found nothing.
    private func needsOnewayCheck(_ plan: RoutePlan, rules: RuleSet) -> Bool {
        switch plan {
        case let .options(o):
            let v = RuleChecker.violations(of: rules.active, in: o.best.analysis)
            return rules.rideType == .cargo ? !RuleChecker.hardViolations(v, rideType: .cargo).isEmpty
                : penalty(RuleChecker.hardViolations(v, rideType: rules.rideType)) > minPenaltyWorthARound
        case .noRouteMeetsRules, .noRoute:
            return true
        }
    }

    private func better(_ a: RoutePlan, _ b: RoutePlan, rules: RuleSet) -> RoutePlan {
        switch (a, b) {
        case let (.options(x), .options(y)):
            let sx = Self.score(seconds: x.best.seconds, analysis: x.best.analysis, rules: rules)
            let sy = Self.score(seconds: y.best.seconds, analysis: y.best.analysis, rules: rules)
            return sy < sx ? b : a
        case (.options, _): return a
        case (_, .options): return b
        case (.noRouteMeetsRules, _): return a
        default: return b
        }
    }

    private func planOnce(from origin: LatLon, to destination: LatLon, heading: Double?, rules: RuleSet,
                          fastest: RouteOption?, fewerLights: Bool = true) async throws -> RoutePlan {
        let started = Date()
        let profile = try RideProfile.load(rules.rideType).adjusted(for: rules)
        let tag = rules.respectOneways ? "strict." : ""
        let trails = rules.rideType == .mtb ? mtbTrails(from: origin, to: destination) : nil
        var fastest = fastest
        if let trails, let shape = fastest?.analysis.shape { fastest?.analysis.trailMeters = trails.meters(along: shape) }
        guard let firstBest = try await compute(profile.best, from: origin, to: destination, heading: heading, exclusions: [],
                                                phase: tag + "best") else {
            return fastest == nil ? .noRoute
                : .noRouteMeetsRules(rules.active.first ?? .noCobbles, rules.rideType, closest: fastest, remaining: [])
        }

        // Candidates: the plain Best, then reactive rounds that box out whatever still breaks a rule (few, small
        // polygons: Valhalla in valhalla-mobile slows down sharply with many). Cobbles are mostly avoided by the
        // costing itself (pack retags them, see pipeline/stages/prepare_routing.py). Then choose (see `choose`).
        var candidates = [firstBest]
        let firstViolations = Self.roundTargets(RuleChecker.violations(of: rules.active, in: firstBest.analysis), rules: rules)
        var rounds = 0
        let worthTrying = rules.rideType == .cargo ? !firstViolations.isEmpty : penalty(firstViolations) > minPenaltyWorthARound
        if worthTrying {
            var current = firstBest
            var currentPenalty = penalty(firstViolations)
            // Cargo / kids is strict, so it gets two more rounds to find a way that meets every rule.
            let roundsAllowed = rules.rideType == .cargo ? maxRounds + 2 : maxRounds
            let budget = rules.rideType == .cargo ? roundBudget * 2 : roundBudget
            while rounds < roundsAllowed, Date().timeIntervalSince(started) < budget {
                let remaining = Self.roundTargets(RuleChecker.violations(of: rules.active, in: current.analysis), rules: rules)
                    .sorted { Self.weight($0.rule) * $0.meters > Self.weight($1.rule) * $1.meters }
                // The worst stretches first, a point per offending segment (`exclude_locations`, ≈ 1 ms each; boxes
                // cost 11–35 ms each, 20 Oct golden trace), at most `maxExcludedPoints` per request.
                let room = maxExcludedPoints - current.excludedPoints.count
                let more = Array(remaining.flatMap(\.exclusions).prefix(max(room, 0)))
                guard !more.isEmpty else { break }
                rounds += 1
                var next = try await compute(profile.best, from: origin, to: destination, heading: heading,
                                             exclusions: [], points: current.excludedPoints + more, phase: tag + "round\(rounds)")
                if next == nil {
                    // Valhalla refuses a request whose start or destination is excluded: keep the ends free.
                    let clear = (current.excludedPoints + more).filter {
                        Geo.distance($0, origin) > Self.endsFree && Geo.distance($0, destination) > Self.endsFree
                    }
                    // Nothing left to leave out, or nothing near the ends: the same request again would change nothing.
                    if !clear.isEmpty, clear.count < current.excludedPoints.count + more.count {
                        next = try await compute(profile.best, from: origin, to: destination, heading: heading,
                                                 exclusions: [], points: clear, phase: tag + "round\(rounds)-ends")
                    }
                }
                guard let next else { break }
                candidates.append(next)
                let nextPenalty = penalty(RuleChecker.violations(of: rules.active, in: next.analysis))
                // A round that only led onto another stretch still keeps its points: the next round adds the new
                // stretch too (rounds are cheap with points, ≈ 70 ms). `choose` picks among all candidates.
                if nextPenalty < currentPenalty || (nextPenalty == currentPenalty && rules.rideType == .cargo) {
                    currentPenalty = nextPenalty
                }
                current = next
            }
        }
        // Points leave out one segment each; where the route only slid onto the next cobbled or railed street, one
        // round of boxes (which also take the short links at nearby junctions) finishes the job. Boxes cost 11–35 ms
        // each, so only here and at most `maxFinishingBoxes` (trip 4 Centrale → Brera: 84 → 0 m of cobbles).
        let afterPoints = choose(candidates, rules: rules, fastest: fastest).option
        let leftover = RuleChecker.violations(of: rules.active, in: afterPoints.analysis)
        if penalty(rules.rideType == .cargo ? RuleChecker.hardViolations(leftover, rideType: .cargo)
                   : RuleChecker.hardViolations(leftover, rideType: rules.rideType)) > minPenaltyWorthARound {
            let worst = leftover.sorted { Self.weight($0.rule) * $0.meters > Self.weight($1.rule) * $1.meters }
            let boxes = worst.flatMap(\.exclusions)
                .filter { Geo.distance($0, origin) > Self.endsFree && Geo.distance($0, destination) > Self.endsFree }
                .prefix(Self.maxFinishingBoxes).map { Geo.box(around: [$0], padding: Self.finishingBoxPadding) }
            if !boxes.isEmpty, let next = try await compute(profile.best, from: origin, to: destination, heading: heading,
                                                            exclusions: Array(boxes), points: afterPoints.excludedPoints,
                                                            phase: tag + "boxes") {
                candidates.append(next)
            }
        }
        // Fewer lights: Valhalla prefers lanes across busy signalised junctions over quiet streets that cross fewer.
        // Box out the lights of the leading candidate that Fastest doesn't also cross (those are on the direct line)
        // away from both ends; `choose` keeps it only if it's quicker once the waits count.
        let lead = choose(candidates, rules: rules, fastest: fastest).option
        let shared = fastest?.analysis.signalStops.map(\.location) ?? []
        let avoidable = lead.analysis.signalStops.filter { s in
            s.distanceAlong > Self.lightsEndMargin && s.distanceAlong < lead.analysis.lengthM - Self.lightsEndMargin
                && !shared.contains { Geo.distance($0, s.location) < RouteAnalyzer.junctionSpan }
        }
        // Valhalla slows down sharply with many polygons (≈ 1.2 s a request after a few rule rounds): skip it then.
        if fewerLights, !avoidable.isEmpty {
            let lights = avoidable.prefix(Self.maxLightBoxes).map(\.location)
            if let next = try await compute(profile.best, from: origin, to: destination, heading: heading, exclusions: [],
                                            points: Array((lead.excludedPoints + lights).suffix(maxExcludedPoints)),
                                            phase: tag + "lights") {
                candidates.append(next)
            }
        }
        // City: the same costing with main roads allowed (`mainRoadsUseRoads`), its rule-breaking stretches left out.
        // Valhalla's City costing (use_roads 0.15) keeps off main roads even where a back-street zig-zag is slower and
        // twistier; `score` decides between them in Filippo's order (turns, lights, lanes; 25 and 26 Nov).
        if rules.rideType == .city {
            var options = profile.best.costingOptions
            options["use_roads"] = .number(Self.mainRoadsUseRoads)
            let costing = RoutingProfile(costing: profile.best.costing, costingOptions: options)
            if let main = try await compute(costing, from: origin, to: destination, heading: heading, exclusions: [],
                                            phase: tag + "main-roads") {
                candidates.append(main)
                // Leaving stretches out only adds time: skip it when even a clean `main` couldn't beat the lead (planning time).
                let lead = candidates.map { Self.score(seconds: $0.seconds, analysis: $0.analysis, rules: rules) }.min() ?? .infinity
                if Self.scoreFloor(seconds: main.seconds, analysis: main.analysis, rules: rules) < lead {
                    candidates += try await cleaned(main, costing: costing, from: origin, to: destination, heading: heading,
                                                    rules: rules, phase: tag + "main-roads-clean")
                }
            }
        }
        // Road: its costing (use_roads 0.5) still takes long stretches of busy road where a quieter paved way costs a
        // few minutes (trip 13 Pavia → Abbiategrasso, 14 Dec): one request with roads avoided more, only when the lead is busy.
        if rules.rideType == .road,
           choose(candidates, rules: rules, fastest: fastest).option.analysis.busyMeters > Self.roadQuietTrigger {
            var options = profile.best.costingOptions
            options["use_roads"] = .number(Self.roadQuietUseRoads)
            let costing = RoutingProfile(costing: profile.best.costing, costingOptions: options)
            if let quiet = try await compute(costing, from: origin, to: destination, heading: heading, exclusions: [],
                                             phase: tag + "quiet") {
                candidates.append(quiet)
            }
        }
        // MTB: a costing that keeps off roads entirely, and one along each nearby signed MTB trail (Filippo, 12 Dec:
        // "maximise the off-road and panoramic parts"). `score` credits off-road and signed-trail metres.
        if rules.rideType == .mtb {
            candidates += try await mtbCandidates(profile: profile, from: origin, to: destination, heading: heading,
                                                  trails: trails, fastest: fastest, phase: tag)
            if let trails {
                for i in candidates.indices {
                    let shape = candidates[i].analysis.shape
                    candidates[i].analysis.trailMeters = trails.meters(along: shape)
                }
            }
        }
        // Fastest is a candidate too for the soft types: Best is never worse than Fastest on the same score.
        if let fastest, rules.rideType != .cargo { candidates.append(fastest) }
        let choice = choose(candidates, rules: rules, fastest: fastest)
        if let blocking = choice.blocking {
            return .noRouteMeetsRules(blocking, rules.rideType, closest: choice.option,
                                      remaining: RuleChecker.violations(of: rules.active, in: choice.option.analysis))
        }
        let best = choice.option
        let remaining = RuleChecker.violations(of: rules.active, in: best.analysis)

        let fastestOption = fastest ?? best
        let same = fastest == nil || sameRoute(best.analysis, fastestOption.analysis)
        let avoided = Self.avoidedRoads(best: best.analysis, fastest: fastestOption.analysis, rideType: rules.rideType)
        let differs = DifferenceCopy.differs(best: best.analysis, fastest: fastestOption.analysis, rideType: rules.rideType,
                                             avoidedRoads: avoided.count)
        let single = DifferenceCopy.showsSingleCard(bestSeconds: best.seconds, fastestSeconds: fastestOption.seconds,
                                                    sameRoute: same, differs: differs)
        let bestLine = single
            ? DifferenceCopy.singleCardLine(best: best.analysis, bestSeconds: best.seconds, fastest: fastestOption.analysis,
                                            fastestSeconds: fastestOption.seconds, rideType: rules.rideType)
            : DifferenceCopy.line(best: best.analysis, bestSeconds: best.seconds, fastest: fastestOption.analysis,
                                  fastestSeconds: fastestOption.seconds, rules: rules)
        let fastestLine = single ? nil
            : DifferenceCopy.fastestLine(best: best.analysis, bestSeconds: best.seconds, fastest: fastestOption.analysis,
                                         fastestSeconds: fastestOption.seconds, rideType: rules.rideType)
        var litLine: String?
        if rules.litStreetsOnly, firstBest.analysis.unlitPaths > best.analysis.unlitPaths {
            litLine = DifferenceCopy.litLine(unlitPathsAvoided: firstBest.analysis.unlitPaths - best.analysis.unlitPaths,
                                             extraSeconds: best.seconds - firstBest.seconds)
        }
        return .options(RouteOptions(
            rules: rules, best: best, fastest: single ? nil : fastestOption, fastestAnalysis: fastestOption.analysis,
            fastestSeconds: fastestOption.seconds,
            // The ride type's name either way: the card says which kind of Best planned it (13 Dec critique).
            bestName: rules.rideType.bestName, bestLine: bestLine,
            fastestLine: fastestLine, litLine: litLine,
            // One card says "the same way": nothing is listed as avoided under it.
            avoided: single ? [] : avoided,
            unavoidable: remaining, rounds: rounds, milliseconds: Date().timeIntervalSince(started) * 1000))
    }


    /// What Best's rounds box out. Cargo / kids leaves out mixed traffic within ``RuleChecker/bikeLanesTolerance``:
    /// its points used up the request's budget and pushed the route onto cobbles and rails (golden trips 6 and 8,
    /// 25 Nov). `choose` still prefers less of it.
    static func roundTargets(_ violations: [RuleViolation], rules: RuleSet) -> [RuleViolation] {
        // Off-road only would leave out every road link: it weighs in `score`, and MTB's off-road costing covers it.
        let violations = violations.filter { $0.rule != .offRoadOnly }
        guard rules.rideType == .cargo else { return violations }
        return violations.filter { $0.rule != .bikeLanesOnly || $0.meters > RuleChecker.bikeLanesTolerance }
    }

    /// Cargo / kids: the quickest candidate that meets every rule, or the rule that blocks.
    /// Every other type keeps only the candidates at most its ``RideType/bestTimeCap`` slower than Fastest (Fastest
    /// alone if none fits). City: among those, the lowest `score` (see there).
    /// Other ride types: the lowest time + penalty (seconds per metre that breaks a rule); never blocked, and what
    /// remains is shown on the route (the design's City Best keeps 70 m of cobbles with "No cobbles" on).
    private func choose(_ candidates: [RouteOption], rules: RuleSet, fastest: RouteOption?) -> (option: RouteOption, blocking: Rule?) {
        var candidates = candidates
        if let fastest, let cap = rules.rideType.bestTimeCap {
            let within = candidates.filter { $0.seconds <= Self.bestLimit(fastestSeconds: fastest.seconds, cap: cap) }
            candidates = within.isEmpty ? [fastest] : within
        }
        let scored = candidates.map { c in (c, RuleChecker.violations(of: rules.active, in: c.analysis)) }
        if rules.rideType == .cargo {
            if let ok = scored.filter({ RuleChecker.hardViolations($0.1, rideType: .cargo).isEmpty })
                .min(by: { $0.0.seconds + penalty($0.1) < $1.0.seconds + penalty($1.1) }) {
                return (ok.0, nil)
            }
            let closest = scored.min { penalty($0.1) < penalty($1.1) }!
            let broken = Set(closest.1.map(\.rule))
            return (closest.0, rules.active.first(where: broken.contains))
        }
        #if DEBUG
        for (c, v) in scored {
            Self.trace?("score\t\(Int(Self.score(seconds: c.seconds, analysis: c.analysis, rules: rules)))\ttime \(Int(c.seconds))"
                        + "\trules \(Int(penalty(v)))\toff-road \(Int(Self.offRoadMeters(c.analysis))) m\ttrail \(Int(c.analysis.trailMeters)) m\tturns \(c.analysis.turns)\tbusy \(Int(c.analysis.busyMeters)) m\t\(Int(c.meters)) m")
        }
        #endif
        return (scored.min { Self.score(seconds: $0.0.seconds, analysis: $0.0.analysis, rules: rules)
            < Self.score(seconds: $1.0.seconds, analysis: $1.0.analysis, rules: rules) }!.0, nil)
    }

    /// Up to `cleanRounds` rounds leaving out the stretches of `option` that break a rule, with its own costing.
    private func cleaned(_ option: RouteOption, costing: RoutingProfile, from origin: LatLon, to destination: LatLon,
                         heading: Double?, rules: RuleSet, phase: String) async throws -> [RouteOption] {
        var out: [RouteOption] = []
        var current = option
        for round in 1 ... Self.cleanRounds {
            let remaining = RuleChecker.violations(of: rules.active, in: current.analysis)  // what `score` counts
            guard penalty(remaining) > minPenaltyWorthARound else { break }
            let more = remaining.sorted { Self.weight($0.rule) * $0.meters > Self.weight($1.rule) * $1.meters }
                .flatMap(\.exclusions)
            let points = Array((current.excludedPoints + more).prefix(maxExcludedPoints))
            guard points.count > current.excludedPoints.count else { break }
            var next = try await compute(costing, from: origin, to: destination, heading: heading, exclusions: [],
                                         points: points, phase: phase + "\(round)")
            if next == nil {  // Valhalla refuses an excluded start or destination: keep the ends free (as the rounds do)
                let clear = points.filter { Geo.distance($0, origin) > Self.endsFree && Geo.distance($0, destination) > Self.endsFree }
                if clear.count > current.excludedPoints.count, clear.count < points.count {
                    next = try await compute(costing, from: origin, to: destination, heading: heading, exclusions: [],
                                             points: clear, phase: phase + "\(round)-ends")
                }
            }
            guard let next else { break }
            out.append(next)
            current = next
        }
        return out
    }

    static let cleanRounds = 1
    /// City's main-roads candidate: Valhalla `use_roads` (City's own is 0.15; 0.5 still zig-zags through back streets).
    static let mainRoadsUseRoads = 0.75

    // City's Best (Filippo, 26 Nov): at most 20 % (``RideType/bestTimeCap``) slower than Fastest; within that, the fewest big cobbles,
    // then the fewest turns (60° and more) and traffic lights ("more important than tram rails"), then the fewest
    // tram rails along the way, then the most bike lane, in this order of weight. Riding time only breaks ties.

    /// The slowest Best may be: Fastest plus the ride type's cap (and a second of rounding).
    static func bestLimit(fastestSeconds: Double, cap: Double) -> Double { fastestSeconds * (1 + cap) + 1 }
    /// City: a metre of big cobbles (rank 1).
    static let bigCobbleWeight = 3.0
    /// City: a turn of 60° or more at a junction (rank 2).
    static let turnWeight = 25.0
    /// City: a junction with traffic lights (rank 3).
    static let lightWeight = 15.0
    /// City: a metre of tram rails along the way (rank 4; 100 m = 12, under a light).
    static let railsAlongWeight = 0.12
    /// City: a metre not on a bike lane or path (rank 5; 1 km ≈ 2 turns).
    static let offLaneWeight = 0.05
    /// City: what a second of riding time is worth within the cap (a minute = 12, under a light).
    static let cityTimeWeight = 0.2

    /// MTB: seconds of riding a metre off-road is worth (1 km of trail ≈ a 10-min detour). MTB has no time cap
    /// (Filippo, 12 Dec): these weights alone trade the route against time.
    static let offRoadCredit = 0.6
    /// MTB: seconds a metre on a signed MTB trail is worth, on top of ``offRoadCredit`` ("panoramic", 12 Dec).
    static let trailCredit = 0.4
    /// MTB: seconds a metre shared with cars costs ("no cars", 12 Dec; 1 km of road ≈ 5 min). With
    /// ``offRoadCredit``, moving 1 km from a road onto a trail is worth a 15-min detour.
    static let carWeight = 0.3
    /// Gravel (14 Dec, critique §1): seconds a metre on a busy road costs (1 km ≈ 3½ min), within the 35 % cap.
    /// Trip 7's own-costing candidate rode 0.55 km busy against Fastest's 20.6 km for the same time, and lost on seconds.
    static let gravelBusyWeight = 0.2
    /// Gravel: seconds of riding a metre off-road is worth (1 km ≈ 1½ min; MTB's is 0.6).
    static let gravelOffRoadCredit = 0.1
    /// Road (14 Dec, critique §1): seconds a metre on a busy road costs (1 km ≈ 4 min), within the 20 % cap. Trips 8 and
    /// 13's own-costing candidates rode a third of Fastest's busy metres for 3–7 % more time, and lost on seconds.
    static let roadBusyWeight = 0.25
    /// Road: seconds a metre of cobbles or sett costs, mild or not (100 m ≈ 1 min): "Smoothest asphalt".
    static let roadCobbleWeight = 0.6
    /// Road: seconds a metre unpaved costs (100 m ≈ 1 min).
    static let roadUnpavedWeight = 0.6
    /// Road: seconds a junction with traffic lights costs, on top of the wait already in the time.
    static let roadLightWeight = 10.0
    /// Road's quieter candidate: Valhalla `use_roads` (Road's own is 0.5), asked for only when the lead rides more
    /// than ``roadQuietTrigger`` metres on busy roads.
    static let roadQuietUseRoads = 0.15
    static let roadQuietTrigger = 1000.0
    /// E-bike (14 Dec, critique §1): City's calm without its turns (an e-bike pulls away easily), in seconds, within
    /// the 20 % cap. Seconds a metre on a busy road costs (1 km ≈ 3½ min). Trip 8's own-costing candidate rode
    /// 1.9 km busy against Fastest's 9.1 km for 4 min more, and lost on seconds.
    static let ebikeBusyWeight = 0.2
    /// E-bike: seconds a metre of big cobbles costs (100 m ≈ 1½ min).
    static let ebikeBigCobbleWeight = 0.9
    /// E-bike: seconds a junction with traffic lights costs, on top of the wait already in the time.
    static let ebikeLightWeight = 10.0
    /// E-bike: seconds a metre of tram rails along the way costs (100 m ≈ 30 s).
    static let ebikeRailsAlongWeight = 0.3
    /// E-bike: seconds a metre off a bike lane or path costs (1 km ≈ 1 min).
    static let ebikeOffLaneWeight = 0.06
    /// Uses that count as off-road for MTB, paved or not (paved cycleways and footways don't).
    static let offRoadUses: Set<String> = ["path", "mountain_bike", "track", "bridleway"]
    /// Car-free uses that aren't off-road: paved cycleways, footways, pedestrian streets, steps.
    static let carFreeUses: Set<String> = ["cycleway", "footway", "sidewalk", "pedestrian", "steps"]

    /// MTB: metres shared with cars (neither off-road nor on a car-free way).
    static func carMeters(_ a: RouteAnalysis) -> Double {
        a.edges.filter { !$0.unpaved && !offRoadUses.contains($0.use) && !carFreeUses.contains($0.use) }
            .reduce(0) { $0 + $1.lengthKm * 1000 }
    }

    /// MTB: metres unpaved or on paths and tracks.
    static func offRoadMeters(_ a: RouteAnalysis) -> Double {
        a.edges.filter { $0.unpaved || offRoadUses.contains($0.use) }.reduce(0) { $0 + $1.lengthKm * 1000 }
    }

    /// What `choose` minimises. City: its criteria (`comfort`), the other active rules' penalties, and a little time.
    /// MTB: time and penalties, less credit for off-road and signed-trail metres, plus metres shared with cars.
    /// Gravel: time and penalties, plus busy-road metres, less a little credit for off-road metres.
    /// Road: time and penalties, plus busy-road, cobbled and unpaved metres and traffic lights.
    /// E-bike: time and penalties, plus busy-road, big-cobble, rails-along and off-lane metres and traffic lights.
    /// Other ride types: time plus the rules' penalties (seconds per metre that breaks a rule).
    static func score(seconds: Double, analysis a: RouteAnalysis, rules: RuleSet) -> Double {
        guard rules.rideType == .city else {
            let base = seconds + RuleChecker.violations(of: rules.active, in: a).reduce(0) { $0 + weight($1.rule) * $1.meters }
            switch rules.rideType {
            case .gravel: return base + a.busyMeters * gravelBusyWeight - offRoadMeters(a) * gravelOffRoadCredit
            case .road:
                return base + a.busyMeters * roadBusyWeight + a.meters(.cobbles) * roadCobbleWeight
                    + a.meters(.unpaved) * roadUnpavedWeight + Double(a.signalStops.count) * roadLightWeight
            case .ebike:
                let rails = RuleChecker.violations(of: [.neverAlongTramRails], in: a).reduce(0) { $0 + $1.meters }
                return base + a.busyMeters * ebikeBusyWeight + a.bigCobbleMeters * ebikeBigCobbleWeight
                    + rails * ebikeRailsAlongWeight + offLaneMeters(a) * ebikeOffLaneWeight
                    + Double(a.signalStops.count) * ebikeLightWeight
            case .mtb: break
            default: return base
            }
            return base - offRoadMeters(a) * offRoadCredit - a.trailMeters * trailCredit + carMeters(a) * carWeight
        }
        // Cobbles and rails are City's own criteria (counted in `comfort` whether or not their rule is on).
        let others = RuleChecker.violations(of: rules.active.filter { $0 != .noCobbles && $0 != .neverAlongTramRails }, in: a)
        return seconds * cityTimeWeight + comfort(a, rules: rules) + others.reduce(0) { $0 + weight($1.rule) * $1.meters }
    }

    /// City: big cobbles, turns, lights, rails along and metres off a lane, in score points. 0 for the other types.
    static func comfort(_ a: RouteAnalysis, rules: RuleSet) -> Double {
        guard rules.rideType == .city else { return 0 }
        let rails = RuleChecker.violations(of: [.neverAlongTramRails], in: a).reduce(0) { $0 + $1.meters }
        return a.bigCobbleMeters * bigCobbleWeight + Double(a.turns) * turnWeight
            + Double(a.signalStops.count) * lightWeight + rails * railsAlongWeight + offLaneMeters(a) * offLaneWeight
    }

    static func offLaneMeters(_ a: RouteAnalysis) -> Double { max(0, a.lengthM - a.meters(.protected) - a.meters(.painted)) }

    /// The least `score` a route could reach once its rule-breaking stretches are left out (City's main-roads
    /// candidate is cleaned only when this beats the lead; planning time).
    static func scoreFloor(seconds: Double, analysis a: RouteAnalysis, rules: RuleSet) -> Double {
        guard rules.rideType == .city else { return seconds }
        return seconds * cityTimeWeight + Double(a.turns) * turnWeight + Double(a.signalStops.count) * lightWeight
            + offLaneMeters(a) * offLaneWeight
    }

    /// Signed MTB routes this many metres or more around the trip's box are looked at (and at least a quarter of the
    /// trip's length).
    static let trailMargin = 2000.0
    /// Signed trails fetched around a trip (ranked by ``MTBTrails/coverage(of:from:to:)``; the first two usable are tried).
    static let maxTrails = 6
    /// A signed-trail candidate's straight-line path may be at most this many times Fastest's length.
    static let maxTrailDetour = 2.5

    private func mtbTrails(from origin: LatLon, to destination: LatLon) -> MTBTrails? {
        guard let trails else { return nil }
        let pad = max(Self.trailMargin, Geo.distance(origin, destination) / 4)
        let dLat = pad / 111_000, dLon = pad / (111_000 * cos(min(origin.lat, destination.lat) * .pi / 180))
        let box = (min(origin.lat, destination.lat) - dLat, min(origin.lon, destination.lon) - dLon,
                   max(origin.lat, destination.lat) + dLat, max(origin.lon, destination.lon) + dLon)
        let mid = LatLon(lat: (origin.lat + destination.lat) / 2, lon: (origin.lon + destination.lon) / 2)
        let found = MTBTrails(trails.mtbTrails(in: box, near: mid, limit: Self.maxTrails))
        return found.isEmpty ? nil : found
    }

    /// MTB's extra candidates: the Best costing with roads avoided as far as Valhalla goes, and one along the signed
    /// trail that covers most of the trip (vias along it) whose straight-line path is at most ``maxTrailDetour`` times
    /// Fastest's length; the next only if that one can't be used (13 Dec: the nearest small loop near Pavia won over
    /// the Dorsale Sesto Calende–Pavia).
    private func mtbCandidates(profile: RideProfile, from origin: LatLon, to destination: LatLon, heading: Double?,
                               trails: MTBTrails?, fastest: RouteOption?, phase: String) async throws -> [RouteOption] {
        var out: [RouteOption] = []
        var options = profile.best.costingOptions
        options["use_roads"] = .number(0)
        options["use_hills"] = .number(0.8)
        let offRoad = RoutingProfile(costing: profile.best.costing, costingOptions: options)
        if let c = try await compute(offRoad, from: origin, to: destination, heading: heading, exclusions: [],
                                     phase: phase + "off-road") {
            out.append(c)
        }
        let direct = Geo.distance(origin, destination)
        let ranked = (trails?.lines ?? []).sorted {
            MTBTrails.coverage(of: $0.line, from: origin, to: destination) > MTBTrails.coverage(of: $1.line, from: origin, to: destination)
        }
        for line in ranked {
            let vias = MTBTrails.vias(along: line.line, from: origin, to: destination)
            guard !vias.isEmpty else { continue }
            let path = [origin] + vias + [destination]
            let crow = zip(path, path.dropFirst()).reduce(0) { $0 + Geo.distance($1.0, $1.1) }
            // Not a time limit: a sanity bound so a ring trail doesn't send a 4 km trip round 20 km of it.
            if let fastest, crow > fastest.meters * Self.maxTrailDetour { continue }
            if fastest == nil, crow > direct * 1.4 * Self.maxTrailDetour { continue }
            guard var c = try await compute(profile.best, from: origin, to: destination, heading: heading, exclusions: [],
                                            vias: vias, phase: phase + "trail") else { continue }
            // Out to a via and back the same way: plan again without the vias on the doubled stretch (13 Dec).
            let back = MTBTrails.backtrack(c.analysis.shape)
            if back.meters > MTBTrails.maxBacktrack {
                let fewer = MTBTrails.dropping(vias, near: back.points)
                guard !fewer.isEmpty, fewer.count < vias.count,
                      let again = try await compute(profile.best, from: origin, to: destination, heading: heading,
                                                    exclusions: [], vias: fewer, phase: phase + "trail-again"),
                      MTBTrails.backtrack(again.analysis.shape).meters <= MTBTrails.maxBacktrack else { continue }
                c = again
            }
            out.append(c)
            break  // planning time: one trail route per plan
        }
        return out
    }

    #if DEBUG
    /// Golden diagnostics: one line per Valhalla request (phase, polygons, milliseconds).
    nonisolated(unsafe) static var trace: ((String) -> Void)?
    #endif

    /// Riding pace on passages (walk stretches), km/h.
    static let passagePace = 10.0
    /// Average wait at a signalised junction: about half the time you arrive on red, then wait ≈ 20 s.
    static let signalWait = 10.0
    /// Lights this close to the start or the destination are left alone by the fewer-lights candidate (metres).
    static let lightsEndMargin = 150.0
    static let maxLightBoxes = 6
    static let maxFinishingBoxes = 12
    static let finishingBoxPadding = 8.0
    /// Excluded points this close to the start or the destination are dropped when Valhalla refuses the request.
    static let endsFree = 150.0
    static let lightBoxPadding = 25.0

    /// Seconds of detour a metre of each broken rule is worth. Cobbles 3 s/m: Filippo takes a longer route to avoid
    /// them more than for anything else (300 m of cobbles ≈ worth a 15-min detour).
    static func weight(_ rule: Rule) -> Double {
        switch rule {
        case .noCobbles: 3.0
        case .neverAlongTramRails: 3.0
        case .noStepsOrGaps: 3.0
        case .pavedOnly: 1.2
        case .maxGrade6: 2.0
        case .offRoadOnly: 1.0  // on top of MTB's own off-road credit: a road km ≈ a 17-min detour more
        case .bikeLanesOnly: 0.5
        case .litStreetsOnly: 0.7
        case .noWalking: 3.0
        case .walkingStretches: 0
        }
    }

    private func penalty(_ violations: [RuleViolation]) -> Double {
        violations.reduce(0) { $0 + Self.weight($1.rule) * $1.meters }
    }

    private func sameRoute(_ a: RouteAnalysis, _ b: RouteAnalysis) -> Bool {
        let shared = a.metersByWay.reduce(0.0) { $0 + min($1.value, b.metersByWay[$1.key] ?? 0) }
        return shared >= 0.95 * max(a.lengthM, b.lengthM)
    }

    // MARK: Valhalla

    func compute(_ costing: RoutingProfile, from origin: LatLon, to destination: LatLon, heading: Double?,
                 exclusions: [[[Double]]], points: [LatLon] = [], vias: [LatLon] = [],
                 phase: String = "") async throws -> RouteOption? {
        var start = UserLocation(clCoordinateLocation2D: .init(latitude: origin.lat, longitude: origin.lon))
        if let heading { start.courseOverGround = CourseOverGround(degrees: UInt16(heading) % 360, accuracy: 30) }
        let request = try ValhallaOnDeviceProvider.requestJSON(
            from: start,
            waypoints: vias.map { Waypoint(coordinate: GeographicCoordinate(lat: $0.lat, lng: $0.lon), kind: .via) }
                + [Waypoint(coordinate: GeographicCoordinate(lat: destination.lat, lng: destination.lon), kind: .break)],
            profile: costing, excludePolygons: exclusions, excludeLocations: points)
        var t = Date()
        var timings: [String: Double] = ["requestKB": Double(request.utf8.count) / 1024]
        func lap(_ key: String) { timings[key] = Date().timeIntervalSince(t) * 1000; t = Date() }
        guard let osrm = try? await engine.route(rawRequest: request),
              let route = try? JSONDecoder().decode(OSRMResponse.self, from: Data(osrm.utf8)).routes.first
        else {
            #if DEBUG
            Self.trace?("\(phase)-FAILED\tpolys \(exclusions.count)+\(points.count)\tKB 0\troute \(Int(Date().timeIntervalSince(t) * 1000))\ttrace 0\tanalyze 0\t0 m")
            #endif
            return nil
        }
        lap("route")
        let trace = try await engine.traceAttributes(rawRequest: Self.traceRequest(polyline: route.geometry, costing: costing))
        lap("trace")
        let attrs = try JSONDecoder().decode(TraceResponse.self, from: Data(trace.utf8))
        let analysis = RouteAnalyzer.analyze(shape: Geo.decodePolyline6(attrs.shape), edges: attrs.edges, hazards: hazards)
        lap("analyze")
        #if DEBUG
        Self.trace?("\(phase)\tpolys \(exclusions.count)+\(points.count)\tKB \(Int(timings["requestKB"] ?? 0))\troute \(Int(timings["route"] ?? 0))"
                    + "\ttrace \(Int(timings["trace"] ?? 0))\tanalyze \(Int(timings["analyze"] ?? 0))\t\(Int(route.distance)) m")
        #endif
        // Valhalla's bicycle costing never waits at traffic lights (a signal even lowers its turn stress): add the
        // average wait per signalised junction, so routes compare as Google's do (Filippo's south-Milan commute, 19 Oct).
        let waits = Double(analysis.signalStops.count) * Self.signalWait
        // Cobbles reach Valhalla as gravel (pack retag, so Best avoids them), which it rides at 40–75 % speed: time
        // them at riding pace (Filippo: pure fastest, cobbles at normal speed); the rules' penalties keep them out of Best.
        let cobbleWays = Set(analysis.hazards.filter { $0.type == .cobbles }.map(\.osm))
        let pace: Double = if case let .number(v) = costing.costingOptions["cycling_speed"] { v } else { 16 }
        let cobbleSaving = analysis.edges.filter { cobbleWays.contains("w\($0.wayId)") && $0.speed > 0 }.reduce(0.0) { sum, e in
            sum + max(0, e.meters / (Double(e.speed) / 3.6) - e.meters / (max(Double(e.speed), pace) / 3.6))
        }
        // Passages (hospital roads, garden paths, pedestrian streets) are ridden slowly (Filippo, 19 Oct): Valhalla times
        // them at full speed because the tiles open them with bicycle=yes.
        let passageExtra = analysis.walkEdges.filter { $0.speed > 0 }.reduce(0.0) { sum, e in
            sum + max(0, e.meters / (min(Double(e.speed), Self.passagePace) / 3.6) - e.meters / (Double(e.speed) / 3.6))
        }
        return RouteOption(costing: costing, osrmJSON: osrm, seconds: route.duration + waits - cobbleSaving + passageExtra,
                           meters: route.distance,
                           analysis: analysis, exclusions: exclusions, excludedPoints: points, timings: timings)
    }

    static func traceRequest(polyline: String, costing: RoutingProfile) throws -> String {
        let attributes = ["edge.way_id", "edge.length", "edge.use", "edge.cycle_lane", "edge.road_class", "edge.surface",
                          "edge.unpaved", "edge.max_upward_grade", "edge.max_downward_grade", "edge.weighted_grade", "edge.mean_elevation",
                          "edge.names", "edge.speed", "edge.speed_limit", "edge.begin_shape_index", "edge.end_shape_index", "shape"]
        let body: JSONValue = .object([
            "encoded_polyline": .string(polyline),
            "costing": .string(costing.costing),
            "costing_options": .object([costing.costing: .object(costing.costingOptions)]),
            // edge_walk is exact for our own route shapes but fails on a few; walk_or_snap falls back to map matching.
            "shape_match": .string("walk_or_snap"),
            "filters": .object(["attributes": .array(attributes.map(JSONValue.string)), "action": .string("include")]),
        ])
        return String(decoding: try JSONEncoder().encode(body), as: UTF8.self)
    }

    // MARK: Why this route

    static func avoidedRoads(best: RouteAnalysis, fastest: RouteAnalysis, rideType: RideType) -> [AvoidedRoad] {
        let cobbleWays = Set(fastest.hazards.filter { $0.type == .cobbles }.map(\.osm))
        let alongWays = Set(fastest.hazards.filter { $0.type == .along }.map(\.osm))
        let stepWays = Set(fastest.hazards.filter { $0.type == .steps }.map(\.osm))
        struct Acc { var meters = 0.0; var reason: String; var shape: [LatLon] = [] }
        var byName: [String: Acc] = [:]
        for e in fastest.edges where best.metersByWay[e.wayId] == nil {
            let osm = "w\(e.wayId)"
            let reason: String
            if alongWays.contains(osm) { reason = "Rails along lane" }
            else if cobbleWays.contains(osm) { reason = "Cobbles" }
            else if stepWays.contains(osm) || e.use == "steps" { reason = "Steps" }
            else if RouteAnalyzer.category(of: e, cobbleWays: []) == .mixed, !RouteAnalyzer.quietClasses.contains(e.roadClass) {
                reason = "Mixed traffic"
            } else if e.unpaved, !rideType.seeksUnpaved { reason = "Unpaved" }
            else { continue }
            let name = e.name ?? reason
            var acc = byName[name] ?? Acc(reason: reason)
            acc.meters += e.meters
            let lo = max(0, min(e.beginShapeIndex, fastest.shape.count - 1))
            let hi = max(lo, min(e.endShapeIndex, fastest.shape.count - 1))
            acc.shape += fastest.shape[lo ... hi]
            byName[name] = acc
        }
        return byName.filter { $0.value.meters >= 100 }
            .map { name, acc in
                let tag = acc.reason == "Cobbles" || acc.reason == "Mixed traffic" || acc.reason == "Unpaved"
                    ? "\(acc.reason) \(DifferenceCopy.distance(acc.meters))" : acc.reason
                return AvoidedRoad(name: name, meters: acc.meters, reason: tag, shape: acc.shape)
            }
            .sorted { $0.meters > $1.meters }
            .prefix(4).map { $0 }
    }
}

struct OSRMResponse: Decodable {
    struct Route: Decodable { let duration: Double; let distance: Double; let geometry: String }
    let routes: [Route]
}

struct TraceResponse: Decodable {
    let shape: String
    let edges: [RouteEdge]
}
