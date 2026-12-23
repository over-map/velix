import Foundation

/// Whether it's dark somewhere, worked out on the phone (sun's elevation, NOAA's low-precision formula, good to a few
/// minutes): route options then point to Lit streets only (13 Dec critique §3.6).
enum Daylight {
    /// Civil twilight: the sun this far below the horizon, when street lamps are needed to see the road.
    static let darkBelow = -6.0

    static func isDark(at date: Date, _ p: LatLon) -> Bool { sunElevation(at: date, p) < darkBelow }

    /// Degrees above the horizon.
    static func sunElevation(at date: Date, _ p: LatLon) -> Double {
        let rad = Double.pi / 180
        let days = date.timeIntervalSince1970 / 86_400 + 2_440_587.5 - 2_451_545   // since J2000, UTC
        let anomaly = (357.529 + 0.98560028 * days) * rad
        let longitude = (280.459 + 0.98564736 * days + 1.915 * sin(anomaly) + 0.020 * sin(2 * anomaly)) * rad
        let tilt = (23.439 - 0.00000036 * days) * rad
        let rightAscension = atan2(cos(tilt) * sin(longitude), cos(longitude))
        let declination = asin(sin(tilt) * sin(longitude))
        let sidereal = (280.46061837 + 360.98564736629 * days + p.lon) * rad
        let hourAngle = sidereal - rightAscension
        return asin(sin(p.lat * rad) * sin(declination) + cos(p.lat * rad) * cos(declination) * cos(hourAngle)) / rad
    }
}
