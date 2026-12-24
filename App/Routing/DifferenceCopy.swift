import Foundation

/// The one line that explains Best against Fastest (HANDOFF: "Fastest is compared by difference, never ranked").
/// Copy patterns from design/tools/p4gen.js:
///   "+5 min · avoids 300 m cobbles and busy Corso Buenos Aires"
///   "+7 min · avoids 3.6 km on busy Viale Fulvio Testi"
///   "+9 min · bike lanes all the way, no steps, no cobbles"
///   Single card: "Fastest is only 30 s quicker, with rails along Corso Buenos Aires. So there's one route."
enum DifferenceCopy {
    /// Fastest must be at least this much quicker to get its own card.
    static let singleCardThreshold = 0.05

    enum Reason: Equatable, Sendable {
        case railsAlong(String?)
        case cobbles(Double)
        case busy(String, Double)
        case steps(Int)
        case unpaved(Double)
        case climb(Double)
        case moreOffRoad(Double)
        case parkPath(Double)
        case mtbTrail(Double)

        var text: String {
            switch self {
            case let .railsAlong(street): street.map { "rails along \($0)" } ?? "rails along the lane"
            case let .cobbles(m): "\(DifferenceCopy.distance(m)) cobbles"
            case let .busy(name, m): m >= 1000 ? "\(DifferenceCopy.distance(m)) on busy \(name)" : "busy \(name)"
            case let .steps(n): n == 1 ? "1 flight of steps" : "\(n) flights of steps"
            case let .unpaved(m): "\(DifferenceCopy.distance(m)) unpaved"
            case let .climb(m): "\(Int(m.rounded())) m of climbing"
            case let .moreOffRoad(m): "\(DifferenceCopy.distance(m)) more off-road"
            case let .parkPath(m): "\(DifferenceCopy.distance(m)) of park path"
            case let .mtbTrail(m): "\(DifferenceCopy.distance(m)) on signed trails"
            }
        }
    }

    /// One card when Fastest takes the same way, or when it's under 5 % quicker *and* has nothing to name: no road
    /// Best avoids, nothing on it Best avoids, nothing Best gains (Gravel, MTB). Otherwise the comparison is what Velix
    /// shows, however small the time gap (13 Dec critique: "one route" above a list of 6.9 km of SS494 avoided).
    /// Best as quick as Fastest (or quicker: Fastest's costing doesn't count lights and cobbles as Best's does) is
    /// the quickest way itself: one card, "It's also the quickest way".
    static func showsSingleCard(bestSeconds: Double, fastestSeconds: Double, sameRoute: Bool, differs: Bool = false) -> Bool {
        let gap = bestSeconds - fastestSeconds
        return sameRoute || gap < asQuick || (!differs && gap < singleCardThreshold * bestSeconds)
    }

    /// Best this close to Fastest's time counts as just as quick.
    static let asQuick = 15.0

    /// Fastest has something Best avoids, or Best gains something Fastest lacks: reasons for two cards.
    static func differs(best: RouteAnalysis, fastest: RouteAnalysis, rideType: RideType, avoidedRoads: Int) -> Bool {
        avoidedRoads > 0 || !avoidedReasons(best: best, fastest: fastest, rideType: rideType).isEmpty
            || (rideType.seeksUnpaved && !gainedReasons(best: best, fastest: fastest).isEmpty)
    }

    /// What Fastest has that Best avoids (for City, E-bike, Road, Cargo), most important first.
    static func avoidedReasons(best: RouteAnalysis, fastest: RouteAnalysis, rideType: RideType) -> [Reason] {
        var out: [Reason] = []
        let alongExtra = fastest.hazardMeters(.along) - best.hazardMeters(.along)
        // Off-road types have no tram rails rule (12 Dec): rails aren't a reason for them.
        if alongExtra >= 30, !rideType.seeksUnpaved {
            let street = fastest.hazards.filter { $0.type == .along }.max { $0.lengthM < $1.lengthM }?.street
            out.append(.railsAlong(street))
        }
        let cobbles = fastest.meters(.cobbles) - best.meters(.cobbles)
        if cobbles >= 30 { out.append(.cobbles(cobbles)) }
        if let (name, m) = fastest.busyByName.map({ ($0.key, $0.value - (best.busyByName[$0.key] ?? 0)) }).max(by: { $0.1 < $1.1 }),
           m >= 150 {
            out.append(.busy(name, m))
        }
        let steps = fastest.hazardCount(.steps) - best.hazardCount(.steps)
        if steps > 0 { out.append(.steps(steps)) }
        let unpaved = fastest.meters(.unpaved) - best.meters(.unpaved)
        if !rideType.seeksUnpaved, unpaved >= 200 { out.append(.unpaved(unpaved)) }
        let climb = fastest.climbM - best.climbM
        if climb >= 30 { out.append(.climb(climb)) }
        return out
    }

    /// What Best gains, for Gravel and MTB (they look for unpaved and paths).
    static func gainedReasons(best: RouteAnalysis, fastest: RouteAnalysis) -> [Reason] {
        var out: [Reason] = []
        let offRoad = best.meters(.unpaved) - fastest.meters(.unpaved)
        if offRoad >= 300 { out.append(.moreOffRoad(offRoad)) }
        // MTB only (trailMeters is 0 for the other types): the "panoramic" part, 12 Dec. New copy, Filippo's OK pending.
        let trail = best.trailMeters - fastest.trailMeters
        if trail >= 500 { out.append(.mtbTrail(trail)) }
        let park = best.pathMeters - fastest.pathMeters
        if park >= 300 { out.append(.parkPath(park)) }
        return out
    }

    /// "+N min · …" for the Best card when Fastest has its own card.
    static func line(best: RouteAnalysis, bestSeconds: Double, fastest: RouteAnalysis, fastestSeconds: Double,
                     rules: RuleSet) -> String {
        let delta = "+\(max(1, Int(((bestSeconds - fastestSeconds) / 60).rounded()))) min"
        if rules.rideType.seeksUnpaved {
            let gained = gainedReasons(best: best, fastest: fastest).prefix(2).map(\.text)
            if !gained.isEmpty { return "\(delta) · " + join(gained) }
        }
        if best.laneShare >= 0.9 {
            var parts = ["bike lanes all the way"]
            if rules.hard.contains(.noStepsOrGaps), best.hazardCount(.steps) == 0 { parts.append("no steps") }
            if rules.multiplier(.cobbles) > 0, best.meters(.cobbles) == 0 { parts.append("no cobbles") }
            return "\(delta) · " + parts.joined(separator: ", ")
        }
        let avoided = avoidedReasons(best: best, fastest: fastest, rideType: rules.rideType).prefix(2).map(\.text)
        if avoided.isEmpty { return "\(delta) · calmer streets" }
        return "\(delta) · avoids " + join(avoided)
    }

    /// "5 min quicker · 300 m cobbles on Via Morgagni, busy Corso Buenos Aires" for the Fastest card.
    static func fastestLine(best: RouteAnalysis, bestSeconds: Double, fastest: RouteAnalysis, fastestSeconds: Double,
                            rideType: RideType) -> String {
        let delta = "\(max(1, Int(((bestSeconds - fastestSeconds) / 60).rounded()))) min quicker"
        let parts = avoidedReasons(best: best, fastest: fastest, rideType: rideType).prefix(2).map { reason -> String in
            switch reason {
            case let .cobbles(m):
                let street = fastest.hazards.filter { $0.type == .cobbles }.max { $0.lengthM < $1.lengthM }?.street
                return street.map { "\(distance(m)) cobbles on \($0)" } ?? reason.text
            case let .busy(name, m) where m >= 1000: return "\(distance(m)) on \(name)"
            default: return reason.text
            }
        }
        return parts.isEmpty ? delta : "\(delta) · " + parts.joined(separator: ", ")
    }

    /// The one line under a single "Best and fastest" card.
    static func singleCardLine(best: RouteAnalysis, bestSeconds: Double, fastest: RouteAnalysis,
                               fastestSeconds: Double, rideType: RideType) -> String {
        let gap = bestSeconds - fastestSeconds
        guard gap >= 5 else {
            // The same way as Fastest, or one no slower once lights and cobbles count: say what the route is like
            // instead (13 Dec critique §4).
            let good = highlights(best, rideType: rideType)
            return good.isEmpty ? "It’s also the quickest way." : "Also the quickest way · " + good.joined(separator: ", ")
        }
        let quicker = gap < 90 ? "\(Int((gap / 10).rounded() * 10)) s" : "\(Int((gap / 60).rounded())) min"
        if let reason = avoidedReasons(best: best, fastest: fastest, rideType: rideType).first {
            return "Fastest is only \(quicker) quicker, with \(reason.text). So there’s one route."
        }
        return "Fastest is only \(quicker) quicker. So there’s one route."
    }

    /// What's good about a route on its own, at most two: bike lanes and no busy roads, or the unpaved share off-road.
    /// Nothing about cobbles: OSM's surface tags are too unreliable for a promise (22 Dec). "No busy roads" by the
    /// same metres and 100 m as the card's "Includes … busy roads", so the two never disagree.
    static func highlights(_ a: RouteAnalysis, rideType: RideType) -> [String] {
        guard a.lengthM > 0 else { return [] }
        var out: [String] = []
        if rideType.seeksUnpaved {
            if a.meters(.unpaved) >= 300 { out.append("\(distance(a.meters(.unpaved))) off-road") }
        } else if a.laneShare >= 0.9 {
            out.append("bike lanes all the way")
        } else if a.laneShare >= 0.3 {
            out.append("bike lanes for \(Int((a.laneShare * 10).rounded()) * 10)%")
        }
        if a.meters(.mixed) < 100 { out.append("no busy roads") }
        return out
    }

    /// "Lit streets only: avoids 2 dark park paths, +2 min"
    static func litLine(unlitPathsAvoided: Int, extraSeconds: Double) -> String {
        let paths = unlitPathsAvoided == 1 ? "1 dark park path" : "\(unlitPathsAvoided) dark park paths"
        return "Lit streets only: avoids \(paths), +\(max(1, Int((extraSeconds / 60).rounded()))) min"
    }

    static func distance(_ m: Double) -> String {
        if m < 1000 { return "\(Int((m / 10).rounded() * 10)) m" }
        let km = (m / 100).rounded() / 10
        return km == km.rounded() ? "\(Int(km)) km" : String(format: "%.1f km", km)
    }

    private static func join(_ parts: [String]) -> String {
        parts.count > 1 ? parts.dropLast().joined(separator: ", ") + " and " + parts.last! : parts.first ?? ""
    }
}
