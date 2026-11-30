import Foundation

/// A metro line's colour family (design/velix-tokens.json mapRules, P3 `VX.metroFamily`): the feed's line colour
/// snapped in OKLCH to one of the 12 Velix families, so a badge takes the family the map's overlay gives the same
/// line (`pipeline/stages/metro_colors.py`; the tests pin the two to the same outputs). M11 PR 5: any city's lines,
/// not only Milan's.
enum MetroFamily {
    static let all = ["red", "orange", "yellow", "olive", "green", "cyan", "lightblue", "blue", "purple", "pink", "brown", "grey"]

    /// The family of a GTFS `route_color` (six hex digits, with or without a leading hash); nil when it isn't a hex colour.
    static func from(hex: String) -> String? {
        guard let (L, C, H) = oklch(hex) else { return nil }
        if C < 0.04 { return "grey" }
        if H >= 30, H < 95, L < 0.6, C < 0.16 { return "brown" }
        if H < 15 || H >= 330 {
            if L >= 0.68 { return "pink" }
            if H >= 330, H < 350 { return "purple" }
            if H >= 350, L < 0.5 { return "purple" }
            return "red"
        }
        if H < 30 { return "red" }
        if H < 70 { return "orange" }
        if H < 100 { return L > 0.66 ? "yellow" : "olive" }
        if H < 130 { return L > 0.82 ? "yellow" : "olive" }
        if H < 165 { return "green" }
        if H < 215 { return "cyan" }
        if H < 275 { return L > 0.64 ? "lightblue" : "blue" }
        return "purple"
    }

    /// sRGB hex → (L 0–1, C, H degrees).
    static func oklch(_ hex: String) -> (Double, Double, Double)? {
        var h = hex.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        func lin(_ c: UInt32) -> Double {
            let x = Double(c) / 255
            return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        let r = lin(v >> 16 & 0xFF), g = lin(v >> 8 & 0xFF), b = lin(v & 0xFF)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        let L = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        let a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let bb = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        var H = atan2(bb, a) * 180 / .pi
        H = H.truncatingRemainder(dividingBy: 360)
        if H < 0 { H += 360 }
        return (L, hypot(a, bb), H)
    }
}
