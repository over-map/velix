import CoreLocation
@preconcurrency import FerrostarCore
@preconcurrency import FerrostarCoreFFI
import Foundation
import Testing
@testable import Velix

struct ReroutePolicyTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    @Test func needsThreeOffRouteFixesOrEightSeconds() {
        var p = ReroutePolicy()
        p.fix(offRoute: true, at: at(0))
        p.fix(offRoute: true, at: at(1))
        #expect(!p.shouldReroute(at: at(1)))
        p.fix(offRoute: true, at: at(2))
        #expect(p.shouldReroute(at: at(2)))

        var slow = ReroutePolicy()          // weak GPS: one fix every 5 s
        slow.fix(offRoute: true, at: at(0))
        slow.fix(offRoute: true, at: at(9))
        #expect(slow.isOffRoute)
        #expect(slow.shouldReroute(at: at(9)))
    }

    @Test func backOnTheRouteResetsTheCount() {
        var p = ReroutePolicy()
        p.fix(offRoute: true, at: at(0))
        p.fix(offRoute: true, at: at(1))
        p.fix(offRoute: false, at: at(2))
        p.fix(offRoute: true, at: at(3))
        #expect(!p.isOffRoute)
    }

    @Test func reroutesAreSpacedAndBackOffWhenTheRiderKeepsLeaving() {
        var p = ReroutePolicy()
        for s in 0 ... 2 { p.fix(offRoute: true, at: at(Double(s))) }
        p.requested(at: at(2))
        #expect(!p.shouldReroute(at: at(3)))       // in flight
        p.succeeded(at: at(3))
        // Riding their own way: off the new route at once (M1: 9–10 reroutes 7–10 s apart).
        for s in 4 ... 6 { p.fix(offRoute: true, at: at(Double(s))) }
        #expect(!p.shouldReroute(at: at(10)))      // 15 s since the last request
        #expect(p.shouldReroute(at: at(17)))
        p.requested(at: at(17))
        #expect(p.wait == 30)
        p.succeeded(at: at(18))
        for s in 19 ... 21 { p.fix(offRoute: true, at: at(Double(s))) }
        #expect(!p.shouldReroute(at: at(40)))
        #expect(p.shouldReroute(at: at(48)))
        p.requested(at: at(48))
        #expect(p.wait == 60)
    }

    @Test func calmOnTheRouteResetsTheWait() {
        var p = ReroutePolicy()
        for s in 0 ... 2 { p.fix(offRoute: true, at: at(Double(s))) }
        p.requested(at: at(2)); p.succeeded(at: at(3))
        for s in 4 ... 6 { p.fix(offRoute: true, at: at(Double(s))) }
        p.requested(at: at(20)); p.succeeded(at: at(21))
        #expect(p.wait == 30)
        p.fix(offRoute: false, at: at(22))
        p.fix(offRoute: false, at: at(22 + ReroutePolicy.calmAfter))
        #expect(p.wait == ReroutePolicy.baseWait)
    }

    @Test func aFailedRerouteIsRetriedStandingStillAndShownAfterThree() {
        var p = ReroutePolicy()
        for s in 0 ... 2 { p.fix(offRoute: true, at: at(Double(s))) }
        for i in 0 ..< 3 {
            let t = 2 + Double(i) * 15
            #expect(p.shouldReroute(at: at(t)))
            p.requested(at: at(t))
            p.failed(at: at(t + 1))
            p.fix(offRoute: true, at: at(t + 2))     // same place: standing still
        }
        #expect(p.cannotFindRoute)
        #expect(p.shouldReroute(at: at(47)))
    }
}

struct RideLocationTests {
    private func fix(_ lat: Double, _ lon: Double, acc: Double = 5, at t: Date) -> CLLocation {
        CLLocation(coordinate: .init(latitude: lat, longitude: lon), altitude: 120, horizontalAccuracy: acc,
                   verticalAccuracy: 5, course: 0, speed: 5, timestamp: t)
    }

    @Test func dropsStaleFixesAndJumps() {
        let now = Date()
        let a = fix(45.47, 9.20, at: now.addingTimeInterval(-1))
        #expect(!RideLocationProvider.accepts(fix(45.47, 9.20, at: now.addingTimeInterval(-30)), after: nil, now: now))
        #expect(RideLocationProvider.accepts(a, after: nil, now: now))
        // 300 m in 1 s: a GPS jump.
        #expect(!RideLocationProvider.accepts(fix(45.4727, 9.20, at: now), after: a, now: now))
        // 5 m in 1 s: riding.
        #expect(RideLocationProvider.accepts(fix(45.47005, 9.20, at: now), after: a, now: now))
        // A weak fix may wander.
        #expect(RideLocationProvider.accepts(fix(45.4727, 9.20, acc: 60, at: now), after: a, now: now))
        #expect(RideLocationProvider.quality(of: fix(45.47, 9.2, acc: 60, at: now)) == .weak)
    }
}

struct RouteTrackTests {
    // 1 km east, then 1 km north.
    private let shape = [LatLon(lat: 45.47, lon: 9.20), LatLon(lat: 45.47, lon: 9.2128), LatLon(lat: 45.479, lon: 9.2128)]

    @Test func followsTheRiderAndTrimsWhatIsBehind() {
        var t = RouteTrack(shape: shape)
        t.update(LatLon(lat: 45.4701, lon: 9.2064))          // 500 m along, a few metres off the line
        #expect(abs(t.position - 500) < 15)
        #expect(t.ahead.count == 3)
        t.update(LatLon(lat: 45.4745, lon: 9.2129))          // 1.5 km along
        #expect(abs(t.position - 1500) < 15)
        #expect(t.ahead.count == 2)
        #expect(abs(t.remaining - 500) < 20)
    }

    @Test func theNextStreetSitsJustPastTheTurn() throws {
        var t = RouteTrack(shape: shape)
        t.update(LatLon(lat: 45.4701, lon: 9.2064))          // 500 m along: the left turn 500 m ahead
        let turn = RideTurn(maneuver: .left, meters: 500, street: "Via Pacini", secondsLeft: 300, metersLeft: 1500)
        let s = try #require(RideScreenState.street(turn, position: t.position, track: t))
        #expect(s.name == "Via Pacini")
        #expect(s.side == .left)                              // a left turn: the tag reaches right, off the line
        #expect(s.at.lon > 9.2127 && s.at.lat > 45.4701)     // on the new street, north of the corner
        #expect(abs(Geo.distance(s.at, shape[1]) - RideScreenState.streetPast) < 15)
        // No name ("Turn left." on an unnamed way), straight on, arriving: no tag.
        let unnamed = RideTurn(maneuver: .left, meters: 500, street: Maneuver.left.spoken, secondsLeft: 300, metersLeft: 1500)
        #expect(RideScreenState.street(unnamed, position: t.position, track: t) == nil)
        let arrive = RideTurn(maneuver: .arrive, meters: 1500, street: "Politecnico", secondsLeft: 300, metersLeft: 1500)
        #expect(RideScreenState.street(arrive, position: t.position, track: t) == nil)
        // A merge or a name change is not a turn: its "street" is the one being ridden (Filippo, 23 Nov: the tag sat
        // before the real turn, naming the street he was on). Nor once the turn is reached: the rider is on it.
        let merge = RideTurn(maneuver: .merge, meters: 500, street: "Via Pacini", secondsLeft: 300, metersLeft: 1500)
        #expect(RideScreenState.street(merge, position: t.position, track: t) == nil)
        let reached = RideTurn(maneuver: .left, meters: 5, street: "Via Pacini", secondsLeft: 300, metersLeft: 1500)
        #expect(RideScreenState.street(reached, position: t.position, track: t) == nil)
    }

    /// Filippo, 8 Dec: the tag flickered. Position + metres to the turn wobbles by a few metres from fix to fix, and
    /// rounding it to 10 m flipped the tag between two places. The turn sits on a shape vertex: snap to it.
    @Test func theStreetTagHoldsStillAsTheFixesWobble() throws {
        var t = RouteTrack(shape: shape)
        t.update(LatLon(lat: 45.4701, lon: 9.2064))
        let turnAt = t.along[1]
        var places = Set<String>()
        for wobble in stride(from: -6.0, through: 6.0, by: 1.5) {
            let turn = RideTurn(maneuver: .left, meters: turnAt - t.position + wobble, street: "Via Pacini",
                                secondsLeft: 300, metersLeft: 1500)
            let s = try #require(RideScreenState.street(turn, position: t.position, track: t))
            places.insert("\(s.at.lat),\(s.at.lon)")
        }
        #expect(places.count == 1)
        // With its step's end known, the tag sits there whatever the distance says (two updates per fix disagreed).
        var stepped = RideTurn(maneuver: .left, meters: 480, street: "Via Pacini", secondsLeft: 300, metersLeft: 1500)
        stepped.along = turnAt
        let a = try #require(RideScreenState.street(stepped, position: t.position, track: t))
        stepped.meters = 520
        let b = try #require(RideScreenState.street(stepped, position: t.position + 3, track: t))
        #expect(a.at == b.at)
        #expect(abs(Geo.distance(a.at, t.point(at: turnAt + RideScreenState.streetPast))) < 0.01)
    }

    @Test func theStreetTagStandsOnTheTurnsSide() {
        #expect([Maneuver.left, .slightLeft, .sharpLeft, .uTurn].allSatisfy { RideScreenState.side(of: $0) == .left })
        #expect([Maneuver.right, .slightRight, .sharpRight, .roundabout].allSatisfy { RideScreenState.side(of: $0) == .right })
        // One image per name and side: a street turned into from either side gets its own tag.
        let at = LatLon(lat: 45.47, lon: 9.2)
        #expect(MapRouteModel.Street(at: at, name: "Via Pacini", side: .left).id
                != MapRouteModel.Street(at: at, name: "Via Pacini", side: .right).id)
    }

    @Test func offRouteFixesDoNotMoveIt() {
        var t = RouteTrack(shape: shape)
        t.update(LatLon(lat: 45.4701, lon: 9.2064))
        let p = t.position
        t.update(LatLon(lat: 45.475, lon: 9.2064))           // 550 m north of the line
        #expect(t.position == p)
    }
}

struct HazardTrackerTests {
    private let all = Set(HazardType.allCases)

    private func h(_ type: HazardType, _ at: Double, length: Double = 0, detail: String = "") -> RouteHazard {
        RouteHazard(type: type, distanceAlong: at, lengthM: length, street: nil, detail: detail, osm: "w1")
    }

    @Test func oneCardAtATimeAndOneAlertEach() {
        var t = HazardTracker(hazards: [h(.cobbles, 400, length: 120), h(.steps, 160)], types: all)
        #expect(t.next(at: 0)?.hazard.type == .steps)
        #expect(t.next(at: 0)?.approaching == false)
        #expect(t.alert(at: 100) == nil)
        #expect(t.alert(at: 115)?.type == .steps)             // 45 m before
        #expect(t.alert(at: 130) == nil)                     // once
        #expect(t.next(at: 170)?.hazard.type == .cobbles)    // passed the steps
        #expect(t.next(at: 600) == nil)
    }

    @Test func aRerouteDoesNotRepeatAnAlert() {
        var t = HazardTracker(hazards: [h(.steps, 60)], types: all)
        #expect(t.alert(at: 20)?.type == .steps)
        var after = HazardTracker(hazards: [h(.steps, 30)], alerted: t.alerted, types: all)   // the same steps on the new route
        #expect(after.alert(at: 0) == nil)
    }

    @Test func nothingIsShownOnARouteByDefault() {
        // Hazards steer routing; on a route they are neither drawn nor announced (29 Oct).
        let hs = [h(.tram, 100), h(.along, 200, length: 300), h(.steps, 600), h(.cobbles, 800, length: 100)]
        #expect(HazardTracker(hazards: hs).hazards.isEmpty)
        let line = [LatLon(lat: 45.47, lon: 9.20), LatLon(lat: 45.47, lon: 9.22)]
        #expect(MapRouteModel(best: line, hazards: hs).hazards.isEmpty)
        #expect(MapRouteModel(best: line, hazards: hs).tubes.isEmpty)
    }

    @Test func weakGPSAlertsEarlier() {
        var t = HazardTracker(hazards: [h(.steps, 160)], types: all)
        #expect(t.alert(at: 95) == nil)
        #expect(t.alert(at: 95, gps: .weak)?.type == .steps)  // 65 m before
    }

    @Test func onlyNarrowGapsAlert() {
        let t = HazardTracker(hazards: [h(.gap, 100, detail: "gate"), h(.gap, 200, detail: "cycle_barrier")], types: all)
        #expect(t.hazards.count == 1)
        #expect(t.next(at: 0)?.hazard.detail == "cycle_barrier")
    }

    @Test func promptsFollowTheDesign() {
        #expect(HazardPrompt.voice(h(.tram, 0)) == "Tram rails ahead. Cross straight.")
        #expect(HazardPrompt.voice(h(.cobbles, 0, length: 287)) == "Cobbles for 300 metres.")
        #expect(HazardPrompt.advice(h(.dismount, 0, length: 38)) == "Walk your bike for 40 m")
        #expect(HazardPrompt.advice(h(.steps, 0, detail: "12")) == "Carry your bike up 12 steps")
        #expect(HazardPrompt.advice(h(.descent, 0, detail: "−9% for 200 m")) == "−9% for 200 m, brake early")
        #expect(HazardPrompt.title(h(.tram, 0)) == "Tram rails")
        for type in HazardType.allCases {
            let words = HazardPrompt.voice(h(type, 0, length: 300)).split(separator: " ").count
            #expect(words <= 6, "\(type): \(HazardPrompt.voice(h(type, 0, length: 300)))")
        }
    }
}

struct RideRulesTests {
    @Test func endsAtTheDoorNotOnTheWay() {
        // 2 km route: near the destination only after most of it (a loop passes close to the door early).
        #expect(!RideSession.hasArrived(remaining: 1500, position: 500, length: 2000, toDestination: 20))
        #expect(RideSession.hasArrived(remaining: 40, position: 1960, length: 2000, toDestination: 25))
        #expect(!RideSession.hasArrived(remaining: 40, position: 1960, length: 2000, toDestination: 60))
        #expect(RideSession.hasArrived(remaining: 3, position: 1997, length: 2000, toDestination: 45))
    }

    @Test func voiceModesCycle() {
        #expect(VoiceMode.all.next == .alerts)
        #expect(VoiceMode.alerts.next == .mute)
        #expect(VoiceMode.mute.next == .all)
        #expect(VoiceMode.alerts.speaksHazards && !VoiceMode.alerts.speaksTurns)
        #expect(!VoiceMode.mute.speaksHazards)
    }

    @Test func statsCountMovingTimeAndClimb() {
        var s = RideStats()
        let t0 = Date()
        func f(_ i: Int, lat: Double, alt: Double) -> CLLocation {
            CLLocation(coordinate: .init(latitude: lat, longitude: 9.2), altitude: alt, horizontalAccuracy: 5,
                       verticalAccuracy: 5, course: 0, speed: 5, timestamp: t0.addingTimeInterval(Double(i)))
        }
        s.add(f(0, lat: 45.4700, alt: 120))
        s.add(f(1, lat: 45.47005, alt: 121))        // 5.6 m/s, +1 m (noise)
        s.add(f(2, lat: 45.4701, alt: 123))         // +3 m from 120 → counts
        s.add(f(12, lat: 45.4701, alt: 123))        // stopped 10 s at a light
        #expect(abs(s.meters - 11) < 1)
        #expect(s.movingSeconds == 2)
        #expect(s.climb == 3)
    }
}

struct PlannedRouteProviderTests {
    @Test func picksTheRidersCardAndTheClosestWhenRulesBlock() throws {
        let options = AppSamples.options()
        let best = options.best
        let fast = try #require(options.fastest)
        #expect(PlannedRouteProvider.pick(.options(options), choice: .best)?.meters == best.meters)
        #expect(PlannedRouteProvider.pick(.options(options), choice: .fastest)?.meters == fast.meters)
        #expect(best.meters != fast.meters)
        #expect(PlannedRouteProvider.pick(.noRouteMeetsRules(.noCobbles, .cargo, closest: best, remaining: []), choice: .best)?.meters == best.meters)
        #expect(PlannedRouteProvider.pick(.noRoute, choice: .best) == nil)
    }

    @Test func aFailedPlanIsReportedAndThrown() async {
        final class Flag: @unchecked Sendable { var set = false }
        let flag = Flag()
        let provider = PlannedRouteProvider(choice: .best) { _, _, _ in .noRoute }
        provider.onFailure = { flag.set = true }
        let here = UserLocation(clCoordinateLocation2D: .init(latitude: 45.47, longitude: 9.2))
        let to = Waypoint(coordinate: GeographicCoordinate(lat: 45.48, lng: 9.22), kind: .break)
        await #expect(throws: (any Error).self) { try await provider.getRoutes(userLocation: here, waypoints: [to]) }
        #expect(flag.set)
    }
}

struct RideCameraTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    @Test func viewCyclesAndSetsTheFollowCamera() {
        var c = RideCamera()
        let here = LatLon(lat: 45.47, lon: 9.2)
        #expect(c.follow(at: here, course: 90) == MapCamera(center: here, zoom: 16.6, bearing: 90, anchor: 0.62))
        c.cycleView()
        #expect(c.view == .threeD)
        #expect(c.follow(at: here, course: 90).pitch == 50)
        c.cycleView()
        #expect(c.view == .north)
        #expect(c.follow(at: here, course: 90).bearing == 0)
        #expect(!c.showsChevron && c.drawsRider)       // North up: the dot and cone, on screen too
        c.cycleView()
        #expect(c.view == .twoD && c.showsChevron)
    }

    @Test func overviewGoesBackToFollowAfterTenSecondsOrASecondTap() {
        var c = RideCamera()
        c.toggleOverview(at: at(0))
        #expect(c.isOverview && !c.isFollowing)
        let early = c.tick(at: at(9))
        #expect(!early)
        let due = c.tick(at: at(10))
        #expect(due)
        #expect(c.isFollowing)
        c.toggleOverview(at: at(20))
        c.toggleOverview(at: at(21))
        #expect(c.isFollowing)
    }

    @Test func aPanPausesFollowUntilRecenterOrTenSeconds() {
        var c = RideCamera()
        c.cycleView()                                   // 3D
        c.userPanned(at: at(0))
        #expect(c.isPanned && !c.showsChevron && !c.drawsRider)
        c.cycleView()                                   // the view control while panned only resumes
        #expect(c.isFollowing && c.view == .threeD)
        c.userPanned(at: at(5))
        let resumed = c.tick(at: at(15))
        #expect(resumed)
        #expect(c.isFollowing)
        c.userPanned(at: at(20))
        c.recenter()
        #expect(c.isFollowing)
    }
}

struct RideScreenStateTests {
    private func h(_ type: HazardType, _ at: Double, length: Double = 0) -> RouteHazard {
        RouteHazard(type: type, distanceAlong: at, lengthM: length, street: nil, detail: "", osm: "w1")
    }

    @Test func hazardsBehindTheRiderAreDropped() {
        let ahead = RideScreenState.hazardsAhead([h(.tram, 100), h(.cobbles, 150, length: 200), h(.steps, 600)], from: 200)
        #expect(ahead.map(\.type) == [.cobbles, .steps])
        #expect(ahead[0].distanceAlong == 150)                             // the cobbles still under the wheels
        // Just passed (within 4 m) stays a moment longer.
        #expect(RideScreenState.hazardsAhead([h(.tram, 198)], from: 200).count == 1)
    }

    @MainActor @Test func theStretchesNearTheRiderFadeBehindIt() {
        let state = RideScreenState(AppSamples.ride(at: 420))
        // This 200 m step's stretch (400 → 800 m, slot 0) and the last one's (200 → 600 m, slot 1), so a new one is
        // drawn before the old one goes.
        #expect(state.map.nearWindows.map(\.start) == [200, 400])
        #expect(state.map.nearWindows.map(\.slot) == [1, 0])
        #expect(state.map.nearWindows.allSatisfy { abs(Geo.length($0.line) - 400) < 1 })
        let length = Geo.length(AppSamples.rideOption().analysis.shape)
        #expect(abs(Geo.length(state.map.best) - (length - 600)) < 1)       // the rest, from the step after
        #expect(abs((state.map.position ?? 0) - 420) < 1)
        #expect(RideScreenState(AppSamples.ride(at: 590)).map.nearWindows == state.map.nearWindows)
        #expect(RideScreenState(AppSamples.ride(at: 120)).map.nearWindows.map(\.start) == [0])
    }

    @Test func theEdgeJustPastATurn() {
        let shape = [LatLon(lat: 45.47, lon: 9.20), LatLon(lat: 45.47, lon: 9.2064), LatLon(lat: 45.47, lon: 9.2128)]
        var a = RouteAnalysis(shape: shape)
        a.edges = [RouteEdge(wayId: 1, lengthKm: 0.25, roadClass: "residential", beginShapeIndex: 0, endShapeIndex: 1),
                   RouteEdge(wayId: 2, lengthKm: 0.25, roadClass: "secondary", beginShapeIndex: 1, endShapeIndex: 2)]
        #expect(RideScreenState.edge(a, past: 100)?.wayId == 1)
        #expect(RideScreenState.edge(a, past: t(a, 1) - 2)?.wayId == 2)      // a turn at the corner: the way after it
        #expect(RideScreenState.edge(a, past: 2000) == nil)
    }

    private func t(_ a: RouteAnalysis, _ i: Int) -> Double { RouteAnalyzer.cumulative(a.shape)[i] }

    @Test func ridingShowsNoAvoidedRoads() {
        #expect(RideScreenState(AppSamples.ride()).map.avoided.isEmpty)
    }
}

struct RideTurnTests {
    @Test func unnamedWaysShowNoStreet() {
        #expect(RideTurn.street("Turn right.") == nil)
        #expect(RideTurn.street("Viale Giovanni Brahms") == "Viale Giovanni Brahms")
        #expect(RideTurn.street(" ") == nil)
    }

    @Test func unnamedWaysAreNamedByKind() {
        func edge(_ use: String) -> RouteEdge {
            RouteEdge(wayId: 1, lengthKm: 0.1, use: use, roadClass: "service_other", beginShapeIndex: 0, endShapeIndex: 1)
        }
        #expect(RideTurn.wayKind(edge("cycleway")) == "the cycleway")
        #expect(RideTurn.wayKind(edge("footway")) == "the footpath")
        #expect(RideTurn.wayKind(edge("path")) == "the path")
        #expect(RideTurn.wayKind(edge("track")) == "the track")
        #expect(RideTurn.wayKind(edge("service_road")) == "the service road")
        #expect(RideTurn.wayKind(edge("living_street")) == "the side street")
        #expect(RideTurn.wayKind(edge("road")) == "the road")
    }

    @Test func theChipNamesAnUnnamedWay() {
        let shape = [LatLon(lat: 45.47, lon: 9.20), LatLon(lat: 45.47, lon: 9.2064), LatLon(lat: 45.47, lon: 9.2128)]
        var a = RouteAnalysis(shape: shape)
        a.edges = [RouteEdge(wayId: 1, lengthKm: 0.25, use: "road", roadClass: "residential", beginShapeIndex: 0, endShapeIndex: 1),
                   RouteEdge(wayId: 2, lengthKm: 0.25, use: "path", roadClass: "service_other", beginShapeIndex: 1, endShapeIndex: 2)]
        // At 100 m: a right turn 50 m on (still on way 1, ≈ 500 m long), then a slight right onto way 2 after 400 m.
        var turn = RideTurn(maneuver: .right, meters: 50, street: Maneuver.right.spoken,
                            then: .init(maneuver: .slightRight, street: "", gap: 400), secondsLeft: 60, metersLeft: 800)
        turn.nameWays(a, position: 100)
        #expect(turn.kind == "the road")
        #expect(turn.then?.label == "onto the path")
        // A named way keeps its name.
        var named = RideTurn(maneuver: .right, meters: 50, street: "Via Pacini",
                             then: .init(maneuver: .left, street: "Via Celoria", gap: 150), secondsLeft: 60, metersLeft: 400)
        named.nameWays(a, position: 100)
        #expect(named.kind == nil && named.then?.label == "Via Celoria")
    }
}

struct RideRecordTests {
    @Test func gpxHasTheFixesAndNotTheEvents() {
        let lines = [#"{"t":1791000000,"e":"start","to":"Politecnico","m":4400}"#,
                     #"{"t":1791000001,"lat":45.47,"lon":9.2,"acc":5,"alt":120.4,"v":5,"c":90}"#,
                     #"{"t":1791000002,"lat":45.47005,"lon":9.2,"acc":5,"alt":121,"v":5,"c":90}"#,
                     #"{"t":1791000003,"e":"end","s":"arrived"}"#]
        let gpx = RideLog.gpx(lines: lines, name: "Velix · Politecnico & co")
        #expect(gpx.components(separatedBy: "<trkpt").count - 1 == 2)
        #expect(gpx.contains(#"<trkpt lat="45.47" lon="9.2"><ele>120.4</ele><time>2026-10-03T04:00:01Z</time>"#))
        #expect(gpx.contains("<name>Velix · Politecnico &amp; co</name>"))
    }

    @Test func theLogKeepsWhatTheM7ReviewNeeds() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "velix-log-\(UUID().uuidString)")
        let log = RideLog(directory: dir)
        let ctx = RideLog.Context(app: "1.0 (7)", simulated: true, voice: "all", view: "2D", battery: 0.873, charging: false, lowPower: false)
        log.event(.start(destination: "Politecnico", meters: 4400, type: .city, context: ctx))
        log.event(.route(meters: 4400, maneuvers: 9, hazards: [.init(type: "tram", along: 812.34, at: LatLon(lat: 45.47, lon: 9.2))]))
        log.event(.hazard(type: "tram", distance: 48, at: LatLon(lat: 45.47, lon: 9.2), speed: 4.8, gps: "good", spoken: true))
        log.event(.reroute("accepted", ms: 52.4, meters: 3900))
        log.event(.reroute("failed", reason: "planner: no route"))
        log.event(.voice("finished", text: "Turn left", locked: true, background: true))
        log.event(.app("locked"))
        log.event(.health(battery: 0.86, charging: false, thermal: "fair", memoryMB: 201.37, fixes: 60, fps: 58.44, slowFrames: 3, cpu: 41.26, brightness: 0.734, view: "threeD"))
        log.event(.activity("updates", count: 6))
        log.close()
        let lines = try String(contentsOf: log.url, encoding: .utf8).split(separator: "\n").map(String.init)
        let o = lines.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        #expect(o.count == 9)
        #expect(o[0]["sim"] as? Bool == true && o[0]["app"] as? String == "1.0 (7)" && o[0]["battery"] as? Double == 0.87)
        let hazards = try #require(o[1]["hazards"] as? [[String: Any]])
        #expect(hazards.first?["along"] as? Double == 812.3 && o[1]["steps"] as? Int == 9)
        #expect(o[2]["secs"] as? Double == 10 && o[2]["v"] as? Double == 4.8)
        #expect(o[3]["ms"] as? Int == 52 && o[3]["m"] as? Double == 3900)
        #expect(o[4]["kept"] as? Bool == true && o[4]["reason"] as? String == "planner: no route")
        #expect(o[5]["locked"] as? Bool == true && o[6]["s"] as? String == "locked")
        #expect(o[7]["mb"] as? Double == 201.4 && o[8]["n"] as? Int == 6)
        #expect(o[7]["fps"] as? Double == 58.4 && o[7]["slow"] as? Int == 3 && o[7]["cpu"] as? Double == 41.3)
        #expect(o[7]["bright"] as? Double == 0.73 && o[7]["view"] as? String == "threeD")
        // Simulated rides stay out of the history.
        #expect(RideLog.isSimulated(lines: lines))
        #expect(RideHistory.record(lines: lines, logFile: "x.jsonl") == nil)
    }

    @Test func theLogWritesOffMainInOrderAndFlushesOnClose() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "velix-log-\(UUID().uuidString)")
        let log = RideLog(directory: dir)
        for i in 0 ..< 300 {
            log.fix(CLLocation(coordinate: .init(latitude: 45.47 + Double(i) * 1e-5, longitude: 9.2), altitude: 120,
                               horizontalAccuracy: 5, verticalAccuracy: 5, course: 0, speed: 5,
                               timestamp: Date(timeIntervalSince1970: 1_793_000_000 + Double(i))))
        }
        log.close()
        let lines = try String(contentsOf: log.url, encoding: .utf8).split(separator: "\n")
        let times = lines.compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])?["t"] as? Double }
        #expect(times.count == 300)
        #expect(times == times.sorted())
    }

    @Test func theRiddenTrackKeepsAPointEveryTenMetres() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "velix-log-\(UUID().uuidString)")
        let log = RideLog(directory: dir)
        let t0 = Date()
        for i in 0 ..< 30 {   // 1.1 m apart: 33 m in all
            log.fix(CLLocation(coordinate: .init(latitude: 45.47 + Double(i) * 0.00001, longitude: 9.2), altitude: 120,
                               horizontalAccuracy: 5, verticalAccuracy: 5, course: 0, speed: 5, timestamp: t0.addingTimeInterval(Double(i))))
        }
        log.close()
        #expect(log.ridden.count == 4)
        let url = try log.gpx(name: "test")
        #expect(try String(contentsOf: url, encoding: .utf8).components(separatedBy: "<trkpt").count - 1 == 30)
    }
}

@MainActor
struct RideActivityContentTests {
    private func next(_ d: Double, approaching: Bool) -> HazardTracker.Next {
        HazardTracker.Next(index: 0, hazard: RouteHazard(type: .tram, distanceAlong: 0, lengthM: 0, street: nil, detail: "", osm: "n1"),
                           distance: d, approaching: approaching)
    }

    @Test func farHazardsGoInTheFooterAndCloseOnesLead() {
        var far = RideActivityAttributes.ContentState.sampleClear
        RideSession.addHazard(next(160, approaching: false), to: &far)
        #expect(far.hazard == nil)
        #expect(far.nextHazard?.text == "Tram rails in 160 m")      // P5 L1
        var close = RideActivityAttributes.ContentState.sampleClear
        RideSession.addHazard(next(35, approaching: true), to: &close)
        #expect(close.hazard?.advice == "Cross straight")            // P5 L2
        #expect(close.hazard?.longAdvice == "Cross straight, at a right angle")
    }

    @Test func lockScreenAdviceStaysShort() {
        for type in HazardType.allCases {
            let h = RouteHazard(type: type, distanceAlong: 0, lengthM: 300, street: nil, detail: "", osm: "w1")
            #expect(HazardPrompt.short(h).count <= 18, "\(type): \(HazardPrompt.short(h))")
        }
    }
}

@MainActor
struct LockScreenWakeTests {
    private let tram = HazardTracker.Next(index: 0, hazard: RouteHazard(type: .tram, distanceAlong: 0, lengthM: 0, street: nil, detail: "", osm: "n1"),
                                          distance: 35, approaching: true)

    @Test func aCloseHazardWakesTheScreenFirst() {
        var s = RideActivityAttributes.ContentState.sample
        RideSession.addHazard(tram, to: &s)
        let w = RideSession.wake(s, hazard: tram, toTurn: 40, step: 7)
        #expect(w?.key == "hazard-tram-n1")
        #expect(w?.title == "Tram rails" && w?.body == "Cross straight · 40 m")   // distances round to 10 m
    }

    @Test func aTurnWakesItWithin100MetresButStraightOnDoesNot() {
        var s = RideActivityAttributes.ContentState.sample           // left, "160 m", Via Nino Bixio
        #expect(RideSession.wake(s, hazard: nil, toTurn: 160, step: 7) == nil)
        s.distance = "100 m"
        #expect(RideSession.wake(s, hazard: nil, toTurn: 100, step: 7)?.title == "Turn left in 100 m")
        s.maneuver = .straight
        #expect(RideSession.wake(s, hazard: nil, toTurn: 80, step: 7) == nil)
    }
}

struct PassedTubeTests {
    @Test func tubesAreCutBehindTheRider() {
        let shape = [LatLon(lat: 45.47, lon: 9.20), LatLon(lat: 45.47, lon: 9.2128)]   // ≈ 1 km east
        let cobbles = RouteHazard(type: .cobbles, distanceAlong: 100, lengthM: 200, street: nil, detail: "", osm: "w1")
        let all = Set(HazardType.allCases)
        let whole = MapRouteModel(best: shape, hazards: [cobbles], types: all)
        let ridden = MapRouteModel(best: shape, hazards: [cobbles], clipBefore: 250, types: all)
        #expect(abs(Geo.length(whole.tubes[0]) - 200) < 1)
        #expect(abs(Geo.length(ridden.tubes[0]) - 50) < 1)                // 250 → 300 m left
        #expect(MapRouteModel(best: shape, hazards: [cobbles], clipBefore: 320, types: all).tubes.isEmpty)
    }
}

struct RidingChipTests {
    private func turn(gap: Double?) -> RideTurn {
        RideTurn(maneuver: .left, meters: 80, street: "Via Lodi", then: .init(maneuver: .right, street: "Via Piacenza", gap: gap),
                 secondsLeft: 600, metersLeft: 3000)
    }

    @Test func theChipNamesTheFollowingTurnOnlyWhenItIsClose() {
        #expect(turn(gap: 60).thenSoon?.street == "Via Piacenza")
        #expect(turn(gap: 150).thenSoon != nil)
        #expect(turn(gap: 151).thenSoon == nil)
        #expect(turn(gap: nil).thenSoon == nil)
        #expect(RideTurn(maneuver: .left, meters: 80, street: "Via Lodi", secondsLeft: 600, metersLeft: 3000).thenSoon == nil)
    }
}
