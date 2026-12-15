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
        #expect(DifferenceCopy.markup("Fastest takes the same way. So there’s one route.")
                == "Fastest takes the same way. So there’s one route.")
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
        let (why, rule) = RouteOptionsModel.blockedMessage(rule: .noCobbles, rideType: .cargo, destination: "Piazza del Duomo")
        #expect(why == "Every street into Piazza del Duomo has cobbles.")
        #expect(rule == "**No cobbles** is on for Cargo / kids.")
    }

    @Test func liveActivityContentBeforeTheFirstFix() {
        let s = RideSession.content(nil, destination: AppSamples.politecnico, fallbackMeters: 2400)
        #expect(s.distanceLeft == "2.4 km")
        #expect(s.street == "Politecnico")
        #expect(RideSession.distance(184) == "180 m")
        #expect(RideSession.distance(1240) == "1.2 km")
    }
}
