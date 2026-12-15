import Foundation
import Testing
@testable import Velix

/// A route built from legs (bearing in degrees, metres), one edge per leg, a shape point every 5 m.
func legsRoute(_ legs: [(bearing: Double, meters: Double)], edit: (Int, inout RouteEdge) -> Void = { _, _ in })
    -> (shape: [LatLon], edges: [RouteEdge]) {
    var shape = [LatLon(lat: 45.47, lon: 9.20)]
    var edges: [RouteEdge] = []
    for (i, leg) in legs.enumerated() {
        let begin = shape.count - 1
        let steps = max(1, Int((leg.meters / 5).rounded()))
        let r = leg.bearing * .pi / 180
        for _ in 0 ..< steps {
            let p = shape.last!
            let d = leg.meters / Double(steps)
            shape.append(LatLon(lat: p.lat + d * cos(r) / 111_320, lon: p.lon + d * sin(r) / (111_320 * cos(p.lat * .pi / 180))))
        }
        var e = RouteEdge(wayId: Int64(i + 1), lengthKm: leg.meters / 1000, beginShapeIndex: begin, endShapeIndex: shape.count - 1)
        edit(i, &e)
        edges.append(e)
    }
    return (shape, edges)
}

struct TurnCountTests {
    private func turns(_ legs: [(bearing: Double, meters: Double)]) -> Int {
        let (shape, edges) = legsRoute(legs)
        return RouteAnalyzer.analyze(shape: shape, edges: edges, hazards: FakeHazards()).turns
    }

    @Test func straightRouteHasNoTurns() {
        #expect(turns([(90, 200), (90, 200), (92, 300)]) == 0)
    }

    @Test func gentleBendIsNotATurn() {
        #expect(turns([(90, 200), (120, 200)]) == 0)
    }

    @Test func rightAngleIsOneTurn() {
        #expect(turns([(90, 200), (90, 200), (0, 200), (0, 200)]) == 1)
    }

    @Test func turnThroughAShortLinkCountsOnce() {
        #expect(turns([(90, 200), (45, 8), (0, 200)]) == 1)
    }

    @Test func zigZagCountsEveryTurn() {
        #expect(turns([(90, 150), (0, 150), (90, 150), (0, 150), (90, 150)]) == 4)
    }
}

struct RouteChoiceTests {
    @Test func busyMetresLeaveOutLanesAndQuietStreets() {
        let (shape, edges) = legsRoute([(90, 100), (90, 100), (90, 100), (90, 100)]) { i, e in
            e = RouteEdge(wayId: e.wayId, lengthKm: e.lengthKm, cycleLane: i == 1 ? "dedicated" : "none",
                          roadClass: i == 2 ? "residential" : (i == 3 ? "secondary" : "primary"),
                          speed: 50, beginShapeIndex: e.beginShapeIndex, endShapeIndex: e.endShapeIndex)
        }
        let a = RouteAnalyzer.analyze(shape: shape, edges: edges, hazards: FakeHazards())
        #expect(abs(a.busyMeters - 200) < 1)  // the lane-less primary and secondary; not the lane, not the residential
    }

    @Test func cityPrefersAMainRoadWithALaneOverAZigZag() {
        let lane = legsRoute([(0, 1000), (0, 1000)]) { _, e in
            e = RouteEdge(wayId: e.wayId, lengthKm: e.lengthKm, cycleLane: "dedicated", roadClass: "primary",
                          beginShapeIndex: e.beginShapeIndex, endShapeIndex: e.endShapeIndex)
        }
        let zig = legsRoute((0 ..< 10).map { (($0 % 2 == 0) ? 0 : 90, 200) })
        let a = RouteAnalyzer.analyze(shape: lane.shape, edges: lane.edges, hazards: FakeHazards())
        let b = RouteAnalyzer.analyze(shape: zig.shape, edges: zig.edges, hazards: FakeHazards())
        let rules = RuleSet.defaults(for: .city)
        #expect(RoutePlanner.score(seconds: 600, analysis: a, rules: rules) < RoutePlanner.score(seconds: 600, analysis: b, rules: rules))
    }

    @Test func cityStillWeighsLanelessMainRoadsLightly() {
        let busy = legsRoute([(0, 1000)]) { _, e in
            e = RouteEdge(wayId: e.wayId, lengthKm: e.lengthKm, roadClass: "primary",
                          beginShapeIndex: e.beginShapeIndex, endShapeIndex: e.endShapeIndex)
        }
        let a = RouteAnalyzer.analyze(shape: busy.shape, edges: busy.edges, hazards: FakeHazards())
        let rules = RuleSet.defaults(for: .city)
        let extra = RoutePlanner.score(seconds: 0, analysis: a, rules: rules)
        #expect(extra > 0)
        #expect(extra < 120)  // a lane-less kilometre is worth less than a 2-min detour
    }

    /// Filippo, 26 Nov: City Best is at most 20 % slower than Fastest; within that, the fewest big cobbles, turns,
    /// lights, rails along, and the most bike lane, in that order.
    @Test func cityWeighsItsCriteriaInFilipposOrder() {
        func comfort(_ edit: (inout RouteAnalysis) -> Void) -> Double {
            var a = RouteAnalysis(shape: [], edges: [])
            edit(&a)
            return RoutePlanner.comfort(a, rules: .defaults(for: .city))
        }
        let stop = SignalStop(distanceAlong: 0, location: LatLon(lat: 45.47, lon: 9.2))
        #expect(comfort { $0.bigCobbleMeters = 10 } > comfort { $0.turns = 1 })  // 1 big cobbles over 2 turns
        #expect(comfort { $0.turns = 1 } > comfort { $0.signalStops = [stop] })  // 2 turns over 3 lights
        #expect(comfort { $0.signalStops = [stop] } > RoutePlanner.railsAlongWeight * 100)  // 3 lights over 4 rails
        #expect(RoutePlanner.railsAlongWeight * 100 > comfort { $0.lengthM = 100 })  // 4 rails over 5 off a lane
        #expect(comfort { $0.lengthM = 200; $0.mix = [.painted: 200] } == 0)  // on a lane all the way
        // Riding time breaks ties only: a minute is worth less than a light.
        #expect(RoutePlanner.cityTimeWeight * 60 < RoutePlanner.lightWeight)
    }

    @Test func everyBestButCargoAndMTBIsCappedAgainstFastest() {
        // Filippo, 8 Dec: no long Best detours for any ride type; Gravel gets more room. 12 Dec: none for MTB, whose
        // route matters more than the time.
        let limits = RideType.allCases.map { t in t.bestTimeCap.map { RoutePlanner.bestLimit(fastestSeconds: 600, cap: $0) } }
        #expect(limits == [721, 721, 721, 811, nil, nil])
    }

    @Test func cityBestIsAtMostAFifthSlowerThanFastest() {
        #expect(RoutePlanner.bestLimit(fastestSeconds: 600, cap: RideType.city.bestTimeCap!) == 721)
        // Within the cap, 6 fewer turns win over 100 s.
        var quick = RouteAnalysis(shape: [], edges: []), calm = quick
        quick.turns = 8
        calm.turns = 2
        let rules = RuleSet.defaults(for: .city)
        #expect(RoutePlanner.score(seconds: 700, analysis: calm, rules: rules)
                < RoutePlanner.score(seconds: 600, analysis: quick, rules: rules))
    }

    @Test func onlyBigCobblesCount() {
        let (shape, edges) = legsRoute([(0, 100), (0, 100)])
        func cobbles(way: Int64, detail: String) -> HazardRecord {
            HazardRecord(id: way, type: .cobbles, isLine: true, lat: 0, lon: 0, lengthM: 100, polyline6: "", detail: detail,
                         osm: "w\(way)", heading: nil)
        }
        let hazards = FakeHazards(lines: [cobbles(way: 1, detail: "sett"), cobbles(way: 2, detail: "sett · mild")])
        let a = RouteAnalyzer.analyze(shape: shape, edges: edges, hazards: hazards)
        #expect(abs(a.bigCobbleMeters - 100) < 1)
    }

    @Test func otherRideTypesScoreTimeAndRulesOnly() {
        let zig = legsRoute((0 ..< 10).map { (($0 % 2 == 0) ? 0 : 90, 200) })
        let a = RouteAnalyzer.analyze(shape: zig.shape, edges: zig.edges, hazards: FakeHazards())
        // City and MTB (off-road, trails and cars, 12 Dec) weigh more than time and rules. E-bike (14 Dec) weighs
        // metres off a lane too, but never turns: the ten here cost nothing.
        for type in RideType.allCases where type != .city && type != .mtb {
            let lanes = type == .ebike ? RoutePlanner.offLaneMeters(a) * RoutePlanner.ebikeOffLaneWeight : 0
            #expect(abs(RoutePlanner.score(seconds: 600, analysis: a, rules: .defaults(for: type)) - 600 - lanes) < 0.001)
        }
    }
}
