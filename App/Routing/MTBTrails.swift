import Foundation

/// A signed trail as the planner uses it: an OSM `route=mtb`, or a cycle route at least half unpaved (what Routes →
/// "Fits MTB" lists, e.g. the Dorsale Sesto Calende–Pavia; 13 Dec). The pieces to match against, and the chained line
/// to lay vias along.
struct TrailLine: Sendable, Equatable {
    var pieces: [[LatLon]]
    var line: [LatLon]
}

/// Where the planner finds signed trails (the pack's `routes.sqlite`). Optional: without it MTB plans as before.
protocol TrailSource: Sendable {
    /// Signed trails meeting the box (minLat, minLon, maxLat, maxLon), nearest to `center` first.
    func mtbTrails(in box: (Double, Double, Double, Double), near center: LatLon, limit: Int) -> [TrailLine]
}

extension RouteStore: TrailSource {
    func mtbTrails(in box: (Double, Double, Double, Double), near center: LatLon, limit: Int) -> [TrailLine] {
        routes(in: box, near: center, filter: .fits(.mtb), limit: limit).map { TrailLine(pieces: $0.pieces, line: $0.line) }
    }
}

/// MTB's "panoramic" measure (Filippo, 12 Dec): metres of a route on signed trails. A route stretch counts when
/// its midpoint lies within ``near`` metres of a trail (trails are densified every ``step`` metres and bucketed on a
/// small grid, so a lookup is a handful of distance checks).
struct MTBTrails: Sendable {
    static let near = 18.0
    static let step = 8.0
    /// Grid cell, degrees (≈ 22 m of latitude): a point within ``near`` lies in its own or a neighbouring cell.
    static let cell = 0.0002

    let lines: [TrailLine]
    private var grid: [Key: [LatLon]] = [:]

    private struct Key: Hashable { let x: Int, y: Int }

    init(_ lines: [TrailLine]) {
        self.lines = lines
        for line in lines {
            for piece in line.pieces { for p in Self.densified(piece) { grid[Self.key(p), default: []].append(p) } }
        }
    }

    var isEmpty: Bool { grid.isEmpty }

    /// Metres of `shape` on a trail.
    func meters(along shape: [LatLon]) -> Double {
        guard !grid.isEmpty, shape.count > 1 else { return 0 }
        var total = 0.0
        for (a, b) in zip(shape, shape.dropFirst()) {
            let d = Geo.distance(a, b)
            guard d > 0 else { continue }
            // Long segments are checked at several points so a trail crossing one doesn't count it whole.
            let n = max(1, Int((d / Self.step).rounded(.up)))
            for i in 0..<n {
                let t = (Double(i) + 0.5) / Double(n)
                if isNear(LatLon(lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t)) { total += d / Double(n) }
            }
        }
        return total
    }

    func isNear(_ p: LatLon) -> Bool {
        let k = Self.key(p)
        for dx in -1...1 {
            for dy in -1...1 where grid[Key(x: k.x + dx, y: k.y + dy)]?.contains(where: { Geo.distance($0, p) <= Self.near }) == true {
                return true
            }
        }
        return false
    }

    private static func key(_ p: LatLon) -> Key { Key(x: Int((p.lon / cell).rounded(.down)), y: Int((p.lat / cell).rounded(.down))) }

    static func densified(_ piece: [LatLon]) -> [LatLon] {
        guard let first = piece.first else { return [] }
        var out = [first]
        for (a, b) in zip(piece, piece.dropFirst()) {
            let n = max(1, Int((Geo.distance(a, b) / step).rounded(.up)))
            for i in 1...n {
                let t = Double(i) / Double(n)
                out.append(LatLon(lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t))
            }
        }
        return out
    }

    /// Vias that make Valhalla follow `line` from the point nearest `origin` to the point nearest `destination`:
    /// the entry, points every ``viaSpacing`` metres, and the exit (at most ``maxVias``). Empty when the trail
    /// stretch between them is shorter than ``minStretch``.
    static let viaSpacing = 1500.0
    /// Long trails (the Dorsale: 52 km from Pavia to Abbiategrasso) need many vias, or Valhalla cuts across between them.
    static let maxVias = 20
    static let minStretch = 1000.0
    /// A line whose ends are this close is a loop.
    static let loopGap = 300.0

    static func vias(along line: [LatLon], from origin: LatLon, to destination: LatLon) -> [LatLon] {
        let stretch = stretch(along: line, from: origin, to: destination)
        guard Geo.length(stretch) >= minStretch else { return [] }
        var out = [stretch[0]]
        var since = 0.0
        for (a, b) in zip(stretch, stretch.dropFirst()) {
            since += Geo.distance(a, b)
            if since >= viaSpacing { out.append(b); since = 0 }
        }
        if out.last != stretch.last { out.append(stretch.last!) }
        guard out.count > maxVias else { return out }
        // Too many: keep the ends and evenly spaced ones between.
        let inner = Array(out.dropFirst().dropLast())
        let keep = (1...(maxVias - 2)).map { inner[$0 * inner.count / (maxVias - 1)] }
        return [out.first!] + keep + [out.last!]
    }

    /// How much of the trip a trail can carry: its stretch between the points nearest the ends, less twice the
    /// straight-line way to and from it (the planner tries the trail that covers most of the trip first).
    static func coverage(of line: [LatLon], from origin: LatLon, to destination: LatLon) -> Double {
        let s = stretch(along: line, from: origin, to: destination)
        guard let first = s.first, let last = s.last else { return -.infinity }
        return Geo.length(s) - 2 * (Geo.distance(origin, first) + Geo.distance(last, destination))
    }

    /// The trail from its point nearest `origin` to its point nearest `destination`, the shorter way round a loop.
    static func stretch(along line: [LatLon], from origin: LatLon, to destination: LatLon) -> [LatLon] {
        guard line.count > 1 else { return [] }
        let i = line.indices.min { Geo.distance(line[$0], origin) < Geo.distance(line[$1], origin) }!
        let j = line.indices.min { Geo.distance(line[$0], destination) < Geo.distance(line[$1], destination) }!
        var stretch = i <= j ? Array(line[i...j]) : Array(line[j...i].reversed())
        // A loop (GruBrìa rings): the other way round may be shorter.
        if Geo.distance(line.first!, line.last!) <= loopGap {
            let around = i <= j ? Array(line[...i].reversed()) + Array(line[j...].reversed())
                                : Array(line[i...]) + Array(line[...j])
            if Geo.length(around) < Geo.length(stretch) { stretch = around }
        }
        return stretch
    }

    // MARK: Out and back

    /// More than this, ridden twice (out to a trail via and back the same way), and the trail route is planned again
    /// without the vias that caused it (13 Dec critique: golden trip 7 rode 1.9 km twice).
    static let maxBacktrack = 100.0
    static let sampleStep = 20.0
    /// A sample this close to an earlier one is the same way ridden again ...
    static let sameWay = 10.0
    /// ... when the earlier one is at least this far back along the route (not the stretch just ridden).
    static let backtrackGap = 300.0

    /// Metres of `shape` that go back over a part already ridden, and the points where they do.
    static func backtrack(_ shape: [LatLon]) -> (meters: Double, points: [LatLon]) {
        guard shape.count > 1 else { return (0, []) }
        // One sample every `sampleStep` metres along the line, however the shape's points are spaced.
        var samples = [shape[0]]
        var toNext = sampleStep
        for (a, b) in zip(shape, shape.dropFirst()) {
            let d = Geo.distance(a, b)
            var at = toNext
            while at <= d {
                let t = at / d
                samples.append(LatLon(lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t))
                at += sampleStep
            }
            toNext = at - d
        }
        let skip = Int(backtrackGap / sampleStep)
        var grid: [Key: [Int]] = [:]
        var doubled: [LatLon] = []
        for (i, p) in samples.enumerated() {
            let k = key(p)
            var again = false
            search: for dx in -1...1 {
                for dy in -1...1 {
                    for j in grid[Key(x: k.x + dx, y: k.y + dy)] ?? [] where i - j > skip && Geo.distance(samples[j], p) <= sameWay {
                        again = true
                        break search
                    }
                }
            }
            if again { doubled.append(p) }
            grid[k, default: []].append(i)
        }
        return (Double(doubled.count) * sampleStep, doubled)
    }

    /// `vias` less those on a stretch ridden twice: a via off the natural way is where the route turns back.
    /// The turn itself is never flagged (its last `backtrackGap / 2` were just ridden), hence the wide radius.
    static func dropping(_ vias: [LatLon], near doubled: [LatLon], within: Double = 200) -> [LatLon] {
        vias.filter { v in !doubled.contains { Geo.distance($0, v) <= within } }
    }
}
