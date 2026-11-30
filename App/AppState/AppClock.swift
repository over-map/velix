import Foundation

/// The time the app plans with (timetables, late / missed). Debug builds take `-fake-time 08:05` (today, in the
/// region's time zone, ``zone``) or `-fake-time 2026-11-05T08:05`, and run on from there, so the Monza scenario can be tried at any hour;
/// `-time-scale 4` runs the clock (and the simulated ride, ``RideLocationProvider``) four times as fast.
enum AppClock {
    static var now: Date { launch.addingTimeInterval(offset + Date().timeIntervalSince(launch) * scale) }

    private static let launch = Date()

    static let scale: Double = {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-time-scale"), i + 1 < args.count, let s = Double(args[i + 1]), s > 0 { return s }
        #endif
        return 1
    }()

    private static let offset: TimeInterval = {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-fake-time"), i + 1 < args.count, let fake = parse(args[i + 1], today: Date(), zone: zone) {
            return fake.timeIntervalSince(launch)
        }
        #endif
        return 0
    }()

    /// Real time, not `-fake-time` or `-time-scale` (live data only makes sense on the real clock).
    static var isReal: Bool { offset == 0 && scale == 1 }

    static let rome = TimeZone(identifier: "Europe/Rome")!

    /// The region's clock (M11 PR 5): the time zone of the installed region where the rider is (debug: at
    /// `-fake-location`), else of the first installed region, else the phone's. Timetable times carry their own zone.
    static let zone: TimeZone = zone(at: fakeLocation, among: RegionPack.installed().map(\.manifest))

    static func zone(at p: LatLon?, among packs: [RegionPackManifest], phone: TimeZone = .current) -> TimeZone {
        let pack = p.flatMap { p in packs.first { $0.contains(p) } } ?? packs.first
        return pack?.timezone.flatMap(TimeZone.init(identifier:)) ?? phone
    }

    /// Debug `-fake-location lat,lon` (as ``LocationService`` reads it).
    private static var fakeLocation: LatLon? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-fake-location"), i + 1 < args.count else { return nil }
        let parts = args[i + 1].split(separator: ",").compactMap { Double($0) }
        return parts.count == 2 ? LatLon(lat: parts[0], lon: parts[1]) : nil
        #else
        return nil
        #endif
    }

    /// "08:05" (today) or "2026-11-05T08:05", in `zone` (Rome: the Milan samples and tests).
    static func parse(_ s: String, today: Date, zone: TimeZone = rome) -> Date? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let parts = s.split(separator: "T")
        let hm = (parts.last ?? "").split(separator: ":").compactMap { Int($0) }
        guard hm.count == 2 else { return nil }
        var day = cal.dateComponents([.year, .month, .day], from: today)
        if parts.count == 2 {
            let ymd = parts[0].split(separator: "-").compactMap { Int($0) }
            guard ymd.count == 3 else { return nil }
            day = DateComponents(year: ymd[0], month: ymd[1], day: ymd[2])
        }
        day.hour = hm[0]
        day.minute = hm[1]
        return cal.date(from: day)
    }
}
