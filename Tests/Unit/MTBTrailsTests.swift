import Foundation
import Testing
@testable import Velix

/// MTB's Best (Filippo, 12 Dec): no tram-rails rule, no time cap; the most off-road, signed trail and car-free riding.
struct MTBTrailsTests {
    /// A straight line east from `start`, `meters` long, sampled every 10 m.
    private func east(from start: LatLon, meters: Double) -> [LatLon] {
        let perMeter = 1 / (111_000 * cos(start.lat * .pi / 180))
        return stride(from: 0.0, through: meters, by: 10).map { LatLon(lat: start.lat, lon: start.lon + $0 * perMeter) }
    }

    private let start = LatLon(lat: 45.55, lon: 9.10)

    @Test func countsOnlyTheStretchAlongATrail() {
        let trail = east(from: start, meters: 1000)
        let trails = MTBTrails([TrailLine(pieces: [trail], line: trail)])
        // A route along the trail, 10 m to its side, then 1 km further on where there is none.
        let route = east(from: LatLon(lat: start.lat + 10 / 111_000.0, lon: start.lon), meters: 2000)
        let m = trails.meters(along: route)
        #expect(abs(m - 1000) < 30)
    }

    @Test func aParallelRoadFarAwayDoesNotCount() {
        let trail = east(from: start, meters: 1000)
        let trails = MTBTrails([TrailLine(pieces: [trail], line: trail)])
        let route = east(from: LatLon(lat: start.lat + 60 / 111_000.0, lon: start.lon), meters: 1000)
        #expect(trails.meters(along: route) == 0)
    }

    @Test func viasFollowTheTrailFromNearestToNearest() {
        let trail = east(from: start, meters: 6000)
        let origin = LatLon(lat: start.lat - 0.005, lon: start.lon)
        let destination = LatLon(lat: start.lat - 0.005, lon: trail.last!.lon)
        let vias = MTBTrails.vias(along: trail, from: origin, to: destination)
        #expect(vias.first == trail.first)
        #expect(vias.last == trail.last)
        #expect(vias.count <= MTBTrails.maxVias)
        #expect(vias.count >= 3)
        // A trail stretch too short to be worth it gives nothing.
        #expect(MTBTrails.vias(along: Array(trail.prefix(50)), from: origin, to: origin).isEmpty)
    }

    @Test func aLoopGoesTheShorterWayRound() {
        // A 1.5 km square, anticlockwise from its south-west corner: east, north, west, south.
        let k = 1500.0, dLat = k / 111_000, dLon = k / (111_000 * cos(start.lat * .pi / 180))
        let corners = [start, LatLon(lat: start.lat, lon: start.lon + dLon), LatLon(lat: start.lat + dLat, lon: start.lon + dLon),
                       LatLon(lat: start.lat + dLat, lon: start.lon), LatLon(lat: start.lat + 0.00001, lon: start.lon)]
        let loop = zip(corners, corners.dropFirst()).flatMap { MTBTrails.densified([$0.0, $0.1]).dropLast() } + [corners.last!]
        // From just south of the start to just west of the north-west corner: the west side (1.5 km), not 4.5 km round.
        let vias = MTBTrails.vias(along: loop, from: LatLon(lat: start.lat - 0.001, lon: start.lon),
                                  to: LatLon(lat: start.lat + dLat, lon: start.lon - 0.001))
        #expect(!vias.isEmpty)
        #expect(Geo.length(vias) < 2000)
    }

    @Test func theRouteOutweighsTheTime() {
        let rules = RuleSet.defaults(for: .mtb)
        var road = RouteAnalysis()
        road.edges = [RouteEdge(wayId: 1, lengthKm: 5)]
        var trail = RouteAnalysis()
        trail.edges = [RouteEdge(wayId: 2, lengthKm: 2, use: "track", unpaved: true), RouteEdge(wayId: 3, lengthKm: 3)]
        #expect(RoutePlanner.offRoadMeters(trail) == 2000)
        #expect(RoutePlanner.carMeters(road) == 5000)
        #expect(RoutePlanner.carMeters(trail) == 3000)
        // Moving 2 km off the road onto a trail is worth a 30-min detour (0.6 + 0.3 s a metre), no time cap.
        #expect(RoutePlanner.score(seconds: 1800 + 1700, analysis: trail, rules: rules)
                < RoutePlanner.score(seconds: 1800, analysis: road, rules: rules))
        #expect(RoutePlanner.score(seconds: 1800 + 1900, analysis: trail, rules: rules)
                > RoutePlanner.score(seconds: 1800, analysis: road, rules: rules))
        // A signed trail adds 0.4 s a metre.
        var signed = trail
        signed.trailMeters = 2000
        #expect(RoutePlanner.score(seconds: 1800 + 2500, analysis: signed, rules: rules)
                < RoutePlanner.score(seconds: 1800, analysis: road, rules: rules))
        // A paved cycleway is car-free but not off-road; signed trails count only for MTB.
        var cycleway = RouteAnalysis()
        cycleway.edges = [RouteEdge(wayId: 4, lengthKm: 2, use: "cycleway")]
        #expect(RoutePlanner.offRoadMeters(cycleway) == 0)
        #expect(RoutePlanner.carMeters(cycleway) == 0)
        #expect(RoutePlanner.score(seconds: 100, analysis: signed, rules: .defaults(for: .cargo)) == 100)
        #expect(RideType.mtb.bestTimeCap == nil)
    }

    @Test func offRoadTypesHaveNoTramRailsRule() {
        #expect(!RideType.mtb.ruleDefaults.map(\.0).contains(.neverAlongTramRails))
        #expect(!RideType.gravel.ruleDefaults.map(\.0).contains(.neverAlongTramRails))
        #expect(RuleSet.defaults(for: .mtb).enabledCount == 0)
        // Gravel gets Road's Bike lanes only, MTB Off-road only; both off by default.
        #expect(RideType.gravel.ruleDefaults.map(\.0) == [.bikeLanesOnly, .maxGrade6])
        #expect(RideType.mtb.ruleDefaults.map(\.0) == [.offRoadOnly, .maxGrade6])
        #expect(Rule.offRoadOnly.title == "Off-road only")
    }

    @Test func offRoadOnlyCountsRoadsAndWeighsInTheScore() {
        // 100 m of road at each end (the doorstep doesn't count), 2 km of track, 1 km of paved cycleway.
        let p = { (m: Double) in LatLon(lat: 45.55, lon: 9.10 + m / (111_000 * cos(45.55 * .pi / 180))) }
        var a = RouteAnalysis()
        a.shape = [p(0), p(100), p(2100), p(3100), p(3200)]
        a.lengthM = 3200
        a.edges = [RouteEdge(wayId: 1, lengthKm: 0.1, beginShapeIndex: 0, endShapeIndex: 1),
                   RouteEdge(wayId: 2, lengthKm: 2, use: "track", unpaved: true, beginShapeIndex: 1, endShapeIndex: 2),
                   RouteEdge(wayId: 3, lengthKm: 1, use: "cycleway", beginShapeIndex: 2, endShapeIndex: 3),
                   RouteEdge(wayId: 4, lengthKm: 0.1, beginShapeIndex: 3, endShapeIndex: 4)]
        let v = RuleChecker.violation(of: .offRoadOnly, in: a)
        #expect(v != nil && abs(v!.meters - 1200) < 1)
        var on = RuleSet.defaults(for: .mtb)
        on.enabled.insert(.offRoadOnly)
        #expect(RoutePlanner.score(seconds: 600, analysis: a, rules: on)
                > RoutePlanner.score(seconds: 600, analysis: a, rules: .defaults(for: .mtb)))
        // Never a reason to re-plan or leave road links out.
        #expect(RuleChecker.hardViolations([v!], rideType: .mtb).isEmpty)
        #expect(RoutePlanner.roundTargets([v!], rules: on).isEmpty)
    }

    @Test func theDifferenceLineNamesSignedTrails() {
        var best = RouteAnalysis(), fastest = RouteAnalysis()
        best.trailMeters = 2400
        let line = DifferenceCopy.line(best: best, bestSeconds: 2400, fastest: fastest, fastestSeconds: 1800, rules: .defaults(for: .mtb))
        #expect(line == "+10 min · 2.4 km on signed trails")
        fastest.trailMeters = 2000
        #expect(!DifferenceCopy.line(best: best, bestSeconds: 2400, fastest: fastest, fastestSeconds: 1800, rules: .defaults(for: .mtb))
            .contains("signed"))
    }

    @Test func findsAStretchRiddenTwice() {
        // 1 km east, then 500 m back the same way, then 500 m north: 500 m ridden twice.
        let out = east(from: start, meters: 1000)
        let back = Array(out.reversed().dropFirst().prefix(50))
        let turn = back.last!
        let north = stride(from: 10.0, through: 500, by: 10).map { LatLon(lat: turn.lat + $0 / 111_000, lon: turn.lon) }
        let shape = out + back + north
        let b = MTBTrails.backtrack(shape)
        // The last 300 m before the turn don't count: they are the stretch just ridden.
        #expect(b.meters > 150 && b.meters < 520)
        #expect(MTBTrails.backtrack(out).meters == 0)
        // A via at the far end of the out-and-back goes; one on the way north stays.
        let far = out.last!, ahead = north.last!
        #expect(MTBTrails.dropping([far, ahead], near: b.points) == [ahead])
    }

    @Test func aLoopIsNotRiddenTwice() {
        // 400 m east, 400 m north, 400 m west, 300 m south: comes near the start but doesn't ride it again.
        let e = east(from: start, meters: 400)
        let c1 = e.last!
        let n = stride(from: 10.0, through: 400, by: 10).map { LatLon(lat: c1.lat + $0 / 111_000, lon: c1.lon) }
        let w = east(from: LatLon(lat: n.last!.lat, lon: start.lon), meters: 400).reversed()
        let s = stride(from: 10.0, through: 300, by: 10).map { LatLon(lat: n.last!.lat - $0 / 111_000, lon: start.lon) }
        #expect(MTBTrails.backtrack(e + n + Array(w) + s).meters <= MTBTrails.maxBacktrack)
    }

    @Test func gravelTradesTimeForQuietRoads() {
        // Trip 7 (golden, 13 Dec): the same time, 20 km less busy road. The quiet one must win; within the 35 % cap,
        // a few minutes more for kilometres off busy roads too.
        let rules = RuleSet.defaults(for: .gravel)
        var busy = RouteAnalysis(), quiet = RouteAnalysis()
        busy.busyMeters = 20_600
        quiet.busyMeters = 550
        #expect(RoutePlanner.score(seconds: 4600, analysis: quiet, rules: rules)
                < RoutePlanner.score(seconds: 4600, analysis: busy, rules: rules))
        busy.busyMeters = 9_000
        #expect(RoutePlanner.score(seconds: 3900, analysis: quiet, rules: rules)
                < RoutePlanner.score(seconds: 3360, analysis: busy, rules: rules))
        // 1 km less busy road isn't worth 10 more minutes.
        busy.busyMeters = 1_550
        #expect(RoutePlanner.score(seconds: 4200, analysis: quiet, rules: rules)
                > RoutePlanner.score(seconds: 3600, analysis: busy, rules: rules))
    }

    @Test func roadTradesTimeForQuietSmoothRoads() {
        // Trip 8 (golden, 13 Dec): 3.8 km busy for 2822 s against Fastest's 10.2 km for 2648 s. The quieter one must win.
        let rules = RuleSet.defaults(for: .road)
        var busy = RouteAnalysis(), quiet = RouteAnalysis()
        busy.busyMeters = 10_225
        quiet.busyMeters = 3_805
        #expect(RoutePlanner.score(seconds: 2822, analysis: quiet, rules: rules)
                < RoutePlanner.score(seconds: 2648, analysis: busy, rules: rules))
        // 300 m of cobbles costs more than 2 minutes.
        var cobbled = RouteAnalysis()
        cobbled.mix[.cobbles] = 300
        #expect(RoutePlanner.score(seconds: 1320, analysis: RouteAnalysis(), rules: rules)
                < RoutePlanner.score(seconds: 1200, analysis: cobbled, rules: rules))
        // 1 km less busy road isn't worth 10 more minutes.
        busy.busyMeters = 1_000
        #expect(RoutePlanner.score(seconds: 3000, analysis: RouteAnalysis(), rules: rules)
                > RoutePlanner.score(seconds: 2400, analysis: busy, rules: rules))
    }

    @Test func ebikeTradesTimeForCalmRoads() {
        // Trip 8 (golden, 14 Dec): 2.1 km busy for 3180 s against Fastest's 9.1 km for 2862 s. The calmer one must win.
        let rules = RuleSet.defaults(for: .ebike)
        var busy = RouteAnalysis(), calm = RouteAnalysis()
        busy.busyMeters = 9_149
        calm.busyMeters = 2_126
        #expect(RoutePlanner.score(seconds: 3180, analysis: calm, rules: rules)
                < RoutePlanner.score(seconds: 2862, analysis: busy, rules: rules))
        // 100 m of big cobbles costs more than a minute.
        var cobbled = RouteAnalysis()
        cobbled.bigCobbleMeters = 100
        #expect(RoutePlanner.score(seconds: 1260, analysis: RouteAnalysis(), rules: rules)
                < RoutePlanner.score(seconds: 1200, analysis: cobbled, rules: rules))
        // Turns don't count for an e-bike (it pulls away easily).
        var twisty = RouteAnalysis()
        twisty.turns = 20
        #expect(RoutePlanner.score(seconds: 1200, analysis: twisty, rules: rules)
                == RoutePlanner.score(seconds: 1200, analysis: RouteAnalysis(), rules: rules))
        // 1 km less busy road isn't worth 10 more minutes.
        busy.busyMeters = 1_000
        #expect(RoutePlanner.score(seconds: 3000, analysis: RouteAnalysis(), rules: rules)
                > RoutePlanner.score(seconds: 2400, analysis: busy, rules: rules))
    }
}
