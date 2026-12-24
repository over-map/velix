import Foundation
import Testing
@testable import Velix

struct DaylightTests {
    private let milan = LatLon(lat: 45.4642, lon: 9.19)
    private func at(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    /// Milan, 21 Dec 2026: sunset 16:42, civil dusk 17:15 (Rome time, UTC+1). 21 Jun: sunset 21:15, dusk 21:50 (UTC+2).
    @Test func milanGetsDarkAfterTwilight() {
        #expect(!Daylight.isDark(at: at("2026-12-21T15:45:00Z"), milan))   // just after sunset: still light
        #expect(Daylight.isDark(at: at("2026-12-21T16:30:00Z"), milan))
        #expect(Daylight.isDark(at: at("2026-12-21T05:30:00Z"), milan))    // before dawn
        #expect(!Daylight.isDark(at: at("2026-12-21T11:00:00Z"), milan))
        #expect(!Daylight.isDark(at: at("2026-06-21T19:30:00Z"), milan))
        #expect(Daylight.isDark(at: at("2026-06-21T20:15:00Z"), milan))
    }

    /// Noon height is 90 - latitude + the sun's declination: 21.1° in Milan at the winter solstice.
    @Test func noonHeight() {
        #expect(abs(Daylight.sunElevation(at: at("2026-12-21T11:21:00Z"), milan) - 21.1) < 0.3)
    }

    /// Follows the place, not the phone's clock: at the same moment Lisbon still has light, Sofia doesn't.
    @Test func dependsOnThePlace() {
        let t = at("2026-12-21T17:00:00Z")
        #expect(!Daylight.isDark(at: t, LatLon(lat: 38.72, lon: -9.14)))
        #expect(Daylight.isDark(at: t, LatLon(lat: 42.70, lon: 23.32)))
    }
}
