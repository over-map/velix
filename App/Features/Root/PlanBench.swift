#if DEBUG
import Foundation

/// `-plan-bench [types]`: plans the golden trips (docs/TEST_TRIPS.md) for every ride type, or the listed ones
/// (`city,road`), with the installed pack and the rider's rules, and logs one `[bench]` line per plan: total time,
/// Valhalla requests, and the time in routing, trace and analysis. Phone timings for critique §3.7, read with
/// `devicectl … launch --console`.
enum PlanBench {
    static var requested: [RideType]? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-plan-bench") else { return nil }
        guard i + 1 < args.count, !args[i + 1].hasPrefix("-") else { return RideType.allCases }
        let types = args[i + 1].split(separator: ",").compactMap { RideType(rawValue: String($0)) }
        return types.isEmpty ? RideType.allCases : types
    }

    private struct Trip { let id: Int; let from: LatLon; let to: LatLon }

    /// The golden trips (Tests/Golden/GoldenRouteTests.swift), without their names.
    private static let trips: [Trip] = [
        .init(id: 1, from: .init(lat: 45.4746, lon: 9.2050), to: .init(lat: 45.4781, lon: 9.2272)),
        .init(id: 2, from: .init(lat: 45.4642, lon: 9.1900), to: .init(lat: 45.5140, lon: 9.2110)),
        .init(id: 3, from: .init(lat: 45.4520, lon: 9.1757), to: .init(lat: 45.4760, lon: 9.2350)),
        .init(id: 4, from: .init(lat: 45.4855, lon: 9.2035), to: .init(lat: 45.4720, lon: 9.1865)),
        .init(id: 5, from: .init(lat: 45.4520, lon: 9.2030), to: .init(lat: 45.4757, lon: 9.1725)),
        .init(id: 6, from: .init(lat: 45.4781, lon: 9.1240), to: .init(lat: 45.4642, lon: 9.1900)),
        .init(id: 7, from: .init(lat: 45.4520, lon: 9.1757), to: .init(lat: 45.3986, lon: 8.9188)),
        .init(id: 8, from: .init(lat: 45.4855, lon: 9.2035), to: .init(lat: 45.5885, lon: 9.2740)),
        .init(id: 9, from: .init(lat: 45.5020, lon: 9.1590), to: .init(lat: 45.5300, lon: 9.1960)),
        .init(id: 10, from: .init(lat: 45.6905, lon: 9.6750), to: .init(lat: 45.7037, lon: 9.6625)),
        .init(id: 11, from: .init(lat: 45.447767, lon: 9.1963936), to: .init(lat: 45.5845, lon: 9.2744)),
        .init(id: 12, from: .init(lat: 45.5855, lon: 9.2090), to: .init(lat: 45.5858, lon: 9.1690)),
        .init(id: 13, from: .init(lat: 45.1886, lon: 9.1446), to: .init(lat: 45.3986, lon: 8.9188)),
    ]

    @MainActor
    static func run(_ types: [RideType], app: AppModel) async {
        let lines = Lines()
        RoutePlanner.trace = { lines.append($0) }
        defer { RoutePlanner.trace = nil }
        var totals: [RideType: [Double]] = [:]
        // Warm-up: engine, tiles and hazards open before the first timed plan.
        if let t = trips.first {
            let start = Date()
            if let p = try? await app.engine.planner(covering: [t.from, t.to]) {
                let opened = Date().timeIntervalSince(start) * 1000
                _ = try? await p.plan(from: t.from, to: t.to, rules: app.state.ruleSet(for: .city))
                NSLog("[bench] cold: engine %.0f ms, first plan (city 1) %.0f ms", opened, Date().timeIntervalSince(start) * 1000 - opened)
            }
        }
        NSLog("[bench] start: %@", types.map(\.rawValue).joined(separator: ","))
        for type in types {
            let rules = app.state.ruleSet(for: type)
            for trip in trips {
                lines.reset()
                let start = Date()
                var outcome = "error"
                do {
                    let planner = try await app.engine.planner(covering: [trip.from, trip.to])
                    switch try await planner.plan(from: trip.from, to: trip.to, rules: rules) {
                    case let .options(o): outcome = "\(o.fastest == nil ? "one" : "two") card(s), rounds \(o.rounds), \(Int(o.best.meters)) m"
                    case .noRouteMeetsRules: outcome = "blocked"
                    case .noRoute: outcome = "none"
                    }
                } catch { outcome = "error \(error)" }
                let ms = Date().timeIntervalSince(start) * 1000
                totals[type, default: []].append(ms)
                let s = lines.summary()
                NSLog("[bench] %@\t%d\t%.0f ms\treq %d\troute %d\ttrace %d\tanalyze %d\t%@", type.rawValue, trip.id, ms,
                      s.requests, s.route, s.trace, s.analyze, outcome)
            }
        }
        for type in types {
            let t = (totals[type] ?? []).sorted()
            guard !t.isEmpty else { continue }
            NSLog("[bench] %@ median %.0f ms, max %.0f ms, over 2 s: %d of %d", type.rawValue, t[t.count / 2],
                  t.last ?? 0, t.filter { $0 > 2000 }.count, t.count)
        }
        NSLog("[bench] done")
    }

    /// Trace lines of the current plan (the planner calls back from its own tasks).
    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        func append(_ s: String) { lock.withLock { all.append(s) } }
        func reset() { lock.withLock { all = [] } }
        func summary() -> (requests: Int, route: Int, trace: Int, analyze: Int) {
            lock.withLock {
                var r = (requests: 0, route: 0, trace: 0, analyze: 0)
                for line in all where !line.hasPrefix("score") {
                    r.requests += 1
                    for field in line.split(separator: "\t") {
                        let parts = field.split(separator: " ")
                        guard parts.count == 2, let v = Int(parts[1]) else { continue }
                        switch parts[0] {
                        case "route": r.route += v
                        case "trace": r.trace += v
                        case "analyze": r.analyze += v
                        default: break
                        }
                    }
                }
                return r
            }
        }
    }
}
#endif
