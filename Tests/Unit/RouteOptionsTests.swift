import Foundation
import Testing
@testable import Velix

@MainActor
struct RouteOptionsTests {
    @Test func differenceLinesGetTheirBoldLead() {
        let nb = "\u{00A0}"
        #expect(DifferenceCopy.markup("+5 min · avoids 300 m cobbles") == "**+5\(nb)min** · avoids 300\(nb)m cobbles")
        #expect(DifferenceCopy.markup("5 min quicker · busy Corso Buenos Aires") == "**5\(nb)min quicker** · busy Corso Buenos Aires")
        #expect(DifferenceCopy.markup("Fastest is only 30 s quicker, with rails. So there’s one route.")
                == "Fastest is **only 30\(nb)s quicker**, with rails. So there’s one route.")
        #expect(DifferenceCopy.markup("It’s also the quickest way.") == "It’s also the quickest way.")
        #expect(DifferenceCopy.markup("Also the quickest way · no busy roads") == "**Also the quickest way** · no busy roads")
    }

    /// §3.6: only in the dark, with the switch off, on a route with unlit stretches.
    @Test func litStreetsHint() {
        func model(unlit: Double, dark: Bool) -> RouteOptionsModel {
            let m = RouteOptionsModel(destination: AppSamples.politecnico, state: .options(AppSamples.options(unlitMeters: unlit)))
            m.isDark = dark
            return m
        }
        let m = model(unlit: 600, dark: true)
        #expect(m.hintsLitStreets(litStreetsOnly: false))
        #expect(!m.hintsLitStreets(litStreetsOnly: true))
        m.fastestSelected = true
        #expect(!m.hintsLitStreets(litStreetsOnly: false))   // Fastest is lit all the way
        m.fastestSelected = false
        m.transitSelected = true
        #expect(!m.hintsLitStreets(litStreetsOnly: false))
        #expect(!model(unlit: 600, dark: false).hintsLitStreets(litStreetsOnly: false))
        #expect(!model(unlit: 80, dark: true).hintsLitStreets(litStreetsOnly: false))
        let computing = RouteOptionsModel(destination: AppSamples.politecnico)
        computing.isDark = true
        #expect(!computing.hintsLitStreets(litStreetsOnly: false))
    }

    /// A number never ends a line without its unit ("130⏎m cobbles", 13 Dec); words that start with a unit letter stay.
    @Test func numbersKeepTheirUnits() {
        let nb = "\u{00A0}"
        #expect(DifferenceCopy.keepUnits("avoids 1.2 km on busy SP130 and 130 m cobbles")
                == "avoids 1.2\(nb)km on busy SP130 and 130\(nb)m cobbles")
        #expect(DifferenceCopy.keepUnits("+9 min · 4 minutes, 3 more") == "+9\(nb)min · 4 minutes, 3 more")
    }

    @Test func cardsFromOptions() {
        let m = RouteOptionsModel(destination: AppSamples.politecnico, state: .options(AppSamples.options()))
        let cards = m.cards
        #expect(cards.map(\.name) == ["Calmest for city", "Fastest"])
        #expect(cards[0].minutes == 23 && cards[0].distance == "5.4 km" && cards[0].selected)
        #expect(cards[0].line == "**+5\u{00A0}min** · avoids 300\u{00A0}m cobbles and busy Corso Buenos Aires")
        m.fastestSelected = true
        #expect(m.cards[1].selected && !m.cards[0].selected)
        #expect(m.chosen?.seconds == Double(18 * 60))
    }

    @Test func singleCardHasNoFastest() {
        let m = RouteOptionsModel(destination: AppSamples.politecnico, state: .options(AppSamples.options(single: true)))
        #expect(m.cards.map(\.name) == ["Calmest for city"])   // the type's name, not "Best and fastest" (13 Dec)
        #expect(m.avoidedRows.isEmpty)
        m.fastestSelected = true
        #expect(m.chosen?.seconds == Double(13 * 60))   // nothing else to ride
    }

    @Test func whyThisRouteListsTheAvoidedRoads() {
        let m = RouteOptionsModel(destination: AppSamples.politecnico, state: .options(AppSamples.options()))
        #expect(m.avoidedRows.map(\.name) == ["Viale Piave", "Via Morgagni"])
    }

    /// §3.1: Why open shows the avoided roads too; a tapped road fills the map, with room around it; closing lets go.
    @Test func mapFitsTheAvoidedRoads() {
        let o = AppSamples.options()
        let m = RouteOptionsModel(destination: AppSamples.politecnico, state: .options(o))
        let piave = o.avoided[0].shape
        #expect(!m.fitPoints.contains(piave[0]))
        m.whyExpanded = true
        #expect(m.fitPoints.contains(piave[0]) && m.fitPoints.contains(o.avoided[1].shape[1]))
        m.focusedAvoided = 0
        let fit = m.fitPoints
        #expect(Array(fit.prefix(2)) == piave && fit.count == 4)
        let span = (fit.map(\.lat).max()! - fit.map(\.lat).min()!) * 111_320
        #expect(span >= RouteOptionsModel.focusSpan - 1)
        m.whyExpanded = false
        #expect(m.focusedAvoided == nil && !m.fitPoints.contains(piave[0]))
    }

    @Test func blockedCopy() {
        let (why, rule) = RouteOptionsModel.blockedMessage(rule: .noCobbles, rideType: .city, destination: "Piazza del Duomo")
        #expect(why == "Every street into Piazza del Duomo has cobbles.")
        #expect(rule == "**No cobbles** is on for City.")
    }

    @Test func liveActivityContentBeforeTheFirstFix() {
        let s = RideSession.content(nil, destination: AppSamples.politecnico, fallbackMeters: 2400)
        #expect(s.distanceLeft == "2.4 km")
        #expect(s.street == "Politecnico")
        #expect(RideSession.distance(184) == "180 m")
        #expect(RideSession.distance(1240) == "1.2 km")
    }

    // MARK: Critique §2.3: a blocked plan offers its closest route

    @Test func blockedPlanStartsTheClosestRoute() {
        let m = RouteOptionsModel(destination: AppSamples.duomo, state: AppSamples.blockedDuomo())
        #expect(m.chosen?.meters == 2200)
        #expect(m.isClosest)
        #expect(m.mapRoute?.best.count == 4)
        let none = RouteOptionsModel(destination: AppSamples.duomo, state: .blocked(rule: .noCobbles, rideType: .city, closest: nil))
        #expect(none.chosen == nil)
        #expect(!none.isClosest)
    }

    @Test func closestRouteNamesWhatItBreaks() throws {
        guard case let .blocked(rule, _, closest?, remaining) = AppSamples.blockedDuomo() else { Issue.record("not blocked"); return }
        #expect(RouteOptionsModel.closestTitle(closest) == "Closest route · 11 min · 2.2 km")
        #expect(RouteOptionsModel.exceptionLine(blocking: rule, remaining: remaining, analysis: closest.analysis)
                == "60 m of cobbles on Via Mercanti · 420 m off bike lanes · 90 m on foot")
        // The blocking rule goes first and alone gets its street; kilometres past 1 km.
        let lanesFirst = RouteOptionsModel.exceptionLine(
            blocking: .bikeLanesOnly,
            remaining: [RuleViolation(rule: .noCobbles, meters: 60, exclusions: [LatLon(lat: 45.4650, lon: 9.1910)]),
                        RuleViolation(rule: .bikeLanesOnly, meters: 1425, exclusions: [LatLon(lat: 45.4678, lon: 9.1948)])],
            analysis: closest.analysis)
        #expect(lanesFirst == "1.4 km off bike lanes on Via Dante · 60 m of cobbles")
    }

    @Test func exceptionPhrasesForEveryRule() throws {
        guard case let .blocked(_, _, closest?, _) = AppSamples.blockedDuomo() else { return }
        func line(_ rule: Rule, _ m: Double) -> String {
            RouteOptionsModel.exceptionLine(blocking: .noCobbles, remaining: [RuleViolation(rule: rule, meters: m, exclusions: [])],
                                            analysis: closest.analysis)
        }
        #expect(line(.neverAlongTramRails, 80) == "80 m along tram rails")
        #expect(line(.pavedOnly, 120) == "120 m of unpaved")
        #expect(line(.maxGrade6, 625) == "630 m steeper than 6%")
        #expect(line(.litStreetsOnly, 200) == "200 m of unlit path")
        #expect(line(.noStepsOrGaps, 12) == "10 m of steps")  // no narrow gaps on this route: metres of steps
        var a = closest.analysis
        a.hazards += [RouteHazard(type: .gap, distanceAlong: 900, lengthM: 0, street: "Via Dante", detail: "cycle_barrier", osm: "n1"),
                      RouteHazard(type: .gap, distanceAlong: 1500, lengthM: 0, street: "Via Dante", detail: "cycle_barrier", osm: "n2")]
        let gaps = RouteOptionsModel.exceptionLine(blocking: .noStepsOrGaps,
                                                   remaining: [RuleViolation(rule: .noStepsOrGaps, meters: 2, exclusions: [])], analysis: a)
        #expect(gaps == "2 narrow gaps")
    }
}

/// Critique §3.2: the long-trip line on the selected card.
struct TripSummaryTests {
    private func route(km: Double, climb: Double, carFree: Double = 0, gravel: Double = 0) -> RouteAnalysis {
        var a = RouteAnalysis()
        a.lengthM = km * 1000
        a.climbM = climb
        a.mix = [.protected: carFree, .unpaved: gravel, .quiet: km * 1000 - carFree - gravel]
        return a
    }

    @Test func shortTripsHaveNoLine() {
        #expect(RouteOptionsModel.tripSummary(route(km: 8, climb: 100, carFree: 4000)) == nil)
    }

    @Test func climbCarFreeAndGravel() {
        let s = RouteOptionsModel.tripSummary(route(km: 24, climb: 41.4, carFree: 14_880, gravel: 3000))
        #expect(s?.text == "+41 m climb · 62% car-free · 3.0 km gravel")
        #expect(s?.spoken == "41 metres of climbing, 62 percent car-free, 3.0 kilometres of gravel")
    }

    @Test func flatRoadsOnly() {
        let s = RouteOptionsModel.tripSummary(route(km: 12, climb: 19, carFree: 500, gravel: 499))
        #expect(s?.text == "Flat")
        #expect(s?.spoken == "flat")
    }

    @MainActor @Test func theCardReadsTheLineAloud() {
        let s = RouteOptionsModel.tripSummary(route(km: 20, climb: 0, carFree: 10_000))
        #expect(s?.text == "Flat · 50% car-free")
        let card = RouteCard.Model(name: "Calmest for city", distance: "20 km", minutes: 70, line: nil, selected: true,
                                   summary: s?.text, summarySpoken: s?.spoken)
        #expect(card.spoken == "Calmest for city. 70 minutes, 20 kilometres. Flat, 50 percent car-free.")
    }
}

/// Filippo, 21 Dec: riding warns about nothing, so the selected card says what unwanted road is left on the route.
struct IncludesLineTests {
    private func route(busy: Double = 0, cobbles: Double = 0, unpaved: Double = 0) -> RouteAnalysis {
        var a = RouteAnalysis()
        a.lengthM = 5000
        a.mix = [.mixed: busy, .cobbles: cobbles, .unpaved: unpaved, .quiet: 5000 - busy - cobbles - unpaved]
        return a
    }

    @Test func busyRoadsAndCobblesForCity() {
        let s = RouteOptionsModel.includes(route(busy: 1200, cobbles: 300, unpaved: 900), type: .city)
        #expect(s?.text == "Includes 1.2 km busy roads · 300 m cobbles")
        #expect(s?.spoken == "Includes 1.2 kilometres of busy roads, 300 metres of cobbles")
    }

    @Test func eachTypeItsOwnUnwantedRoad() {
        let a = route(busy: 400, cobbles: 300, unpaved: 900)
        #expect(RouteOptionsModel.includes(a, type: .road)?.text == "Includes 400 m busy roads · 300 m cobbles · 900 m unpaved")
        #expect(RouteOptionsModel.includes(a, type: .offroad)?.text == "Includes 400 m busy roads")
        #expect(RouteOptionsModel.includes(a, type: .ebike)?.text == "Includes 400 m busy roads · 300 m cobbles")
    }

    @Test func nothingUnder100Metres() {
        #expect(RouteOptionsModel.includes(route(busy: 99, cobbles: 60), type: .city) == nil)
        #expect(RouteOptionsModel.includes(route(busy: 100), type: .city)?.text == "Includes 100 m busy roads")
    }

    @Test func theCardReadsItAloud() {
        let card = RouteCard.Model(name: "Calmest for city", distance: "5 km", minutes: 20, line: nil, selected: true,
                                   includes: "Includes 300 m cobbles", includesSpoken: "Includes 300 metres of cobbles")
        #expect(card.spoken == "Calmest for city. 20 minutes, 5 kilometres. Includes 300 metres of cobbles.")
    }
}
