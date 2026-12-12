import Foundation
import Testing
@testable import Velix

/// MTB's Best (Filippo, 12 Dec): no tram-rails rule, most off-road and most signed trail within +50 %.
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

    @Test func offRoadAndTrailMetresLowerTheScore() {
        let rules = RuleSet.defaults(for: .mtb)
        var road = RouteAnalysis()
        road.edges = [RouteEdge(wayId: 1, lengthKm: 5)]
        var trail = RouteAnalysis()
        trail.edges = [RouteEdge(wayId: 2, lengthKm: 2, use: "track", unpaved: true), RouteEdge(wayId: 3, lengthKm: 3)]
        // 2 km off-road buys up to 20 min of detour.
        #expect(RoutePlanner.offRoadMeters(trail) == 2000)
        #expect(RoutePlanner.score(seconds: 1800 + 1100, analysis: trail, rules: rules)
                < RoutePlanner.score(seconds: 1800, analysis: road, rules: rules))
        #expect(RoutePlanner.score(seconds: 1800 + 1300, analysis: trail, rules: rules)
                > RoutePlanner.score(seconds: 1800, analysis: road, rules: rules))
        var signed = trail
        signed.trailMeters = 2000
        #expect(RoutePlanner.score(seconds: 1800 + 1300, analysis: signed, rules: rules)
                < RoutePlanner.score(seconds: 1800, analysis: road, rules: rules))
        // A paved cycleway isn't off-road; other types ignore the credit.
        var cycleway = RouteAnalysis()
        cycleway.edges = [RouteEdge(wayId: 4, lengthKm: 2, use: "cycleway")]
        #expect(RoutePlanner.offRoadMeters(cycleway) == 0)
        #expect(RoutePlanner.score(seconds: 100, analysis: signed, rules: .defaults(for: .gravel)) == 100)
    }

    @Test func offRoadTypesHaveNoTramRailsRule() {
        #expect(!RideType.mtb.ruleDefaults.map(\.0).contains(.neverAlongTramRails))
        #expect(!RideType.gravel.ruleDefaults.map(\.0).contains(.neverAlongTramRails))
        #expect(RuleSet.defaults(for: .mtb).enabledCount == 0)
    }

    @Test func theDifferenceLineNamesSignedTrails() {
        var best = RouteAnalysis(), fastest = RouteAnalysis()
        best.trailMeters = 2400
        let line = DifferenceCopy.line(best: best, bestSeconds: 2400, fastest: fastest, fastestSeconds: 1800, rules: .defaults(for: .mtb))
        #expect(line == "+10 min · 2.4 km on signed MTB trails")
        fastest.trailMeters = 2000
        #expect(!DifferenceCopy.line(best: best, bestSeconds: 2400, fastest: fastest, fastestSeconds: 1800, rules: .defaults(for: .mtb))
            .contains("signed"))
    }
}
