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

    /// Off-road (Gravel and MTB merged, 23 Dec): time, a little credit for off-road metres, busy roads, within 35 %.
    @Test func offRoadCreditsOffRoadMetresWithinItsCap() {
        let rules = RuleSet.defaults(for: .offroad)
        var road = RouteAnalysis()
        road.edges = [RouteEdge(wayId: 1, lengthKm: 5)]
        var trail = RouteAnalysis()
        trail.edges = [RouteEdge(wayId: 2, lengthKm: 2, use: "track", unpaved: true), RouteEdge(wayId: 3, lengthKm: 3)]
        #expect(RoutePlanner.offRoadMeters(trail) == 2000)
        #expect(RoutePlanner.score(seconds: 1800 + 150, analysis: trail, rules: rules)
                < RoutePlanner.score(seconds: 1800, analysis: road, rules: rules))
        var cycleway = RouteAnalysis()
        cycleway.edges = [RouteEdge(wayId: 4, lengthKm: 2, use: "cycleway")]
        #expect(RoutePlanner.offRoadMeters(cycleway) == 0)
        #expect(RideType.offroad.bestTimeCap == 0.35)
        #expect(RideType.offroad.seeksUnpaved)
        #expect(!rules.active.contains(.neverAlongTramRails) && !rules.active.contains(.noCobbles))
    }

    @Test func theDifferenceLineNamesSignedTrails() {
        var best = RouteAnalysis(), fastest = RouteAnalysis()
        best.trailMeters = 2400
        let line = DifferenceCopy.line(best: best, bestSeconds: 2400, fastest: fastest, fastestSeconds: 1800, rules: .defaults(for: .offroad))
        #expect(line == "+10 min · 2.4 km on signed trails")
        fastest.trailMeters = 2000
        #expect(!DifferenceCopy.line(best: best, bestSeconds: 2400, fastest: fastest, fastestSeconds: 1800, rules: .defaults(for: .offroad))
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
        let rules = RuleSet.defaults(for: .offroad)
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
        // 300 m of cobbles costs more than a minute (more than 2 until 22 Dec: surface tags weigh least now).
        var cobbled = RouteAnalysis()
        cobbled.mix[.cobbles] = 300
        #expect(RoutePlanner.score(seconds: 1260, analysis: RouteAnalysis(), rules: rules)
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
        // 100 m of big cobbles costs more than 20 s (a minute and a half until 22 Dec).
        var cobbled = RouteAnalysis()
        cobbled.bigCobbleMeters = 100
        #expect(RoutePlanner.score(seconds: 1220, analysis: RouteAnalysis(), rules: rules)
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
