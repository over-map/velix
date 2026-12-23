import Foundation

/// What Velix remembers between launches (Application Support/state.json). Rides are in SwiftData (``RideHistory``).
struct AppState: Codable, Equatable, Sendable {
    var onboarded = false
    var rideType: RideType = .city
    /// What Best avoids, for every ride type (You; Filippo, 22–23 Dec). Before, each type had rule switches and
    /// one-ways were a switch of their own: ``migratedAvoid(rideType:rules:followOneways:)`` reads them once.
    var avoid: Set<Avoid> = Avoid.defaults
    var home: Place?
    var work: Place?
    /// Newest first.
    var recents: [Place] = []
    var packAutoUpdate = true
    /// You → Offline map: Map without signal. Off by default (Filippo, 24 Nov: routing only, the map online); `nil`
    /// until chosen, see ``offlineMap(stored:mapsInstalled:)``.
    var offlineMap: Bool?
    /// Map sheet: the map's light or dark style (Auto follows the phone).
    var mapAppearance: MapAppearance = .auto

    init() {}

    /// Every field is optional in stored state: a newer app reads an older file without losing it.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        onboarded = try c.decodeIfPresent(Bool.self, forKey: .onboarded) ?? false
        rideType = (try? c.decode(RideType.self, forKey: .rideType)) ?? .city
        if let stored = try? c.decode(Set<Avoid>.self, forKey: .avoid) {
            avoid = stored
        } else {
            let legacy = try? decoder.container(keyedBy: LegacyKeys.self)
            avoid = Self.migratedAvoid(rideType: (try? legacy?.decode(String.self, forKey: .rideType)) ?? nil,
                                       rules: (try? legacy?.decode(LegacyRules.self, forKey: .rules))?.byType ?? [:],
                                       followOneways: (try? legacy?.decodeIfPresent(Bool.self, forKey: .followOneways)) ?? nil)
        }
        home = try? c.decode(Place.self, forKey: .home)
        work = try? c.decode(Place.self, forKey: .work)
        recents = (try? c.decode([Place].self, forKey: .recents)) ?? []
        packAutoUpdate = try c.decodeIfPresent(Bool.self, forKey: .packAutoUpdate) ?? true
        offlineMap = try c.decodeIfPresent(Bool.self, forKey: .offlineMap)
        mapAppearance = (try? c.decode(MapAppearance.self, forKey: .mapAppearance)) ?? .auto
    }

    /// The map switch: the rider's choice, else on for a phone that already has a region's map (installed before the
    /// map was optional: it isn't removed behind the rider's back), else off.
    static func offlineMap(stored: Bool?, mapsInstalled: Bool) -> Bool { stored ?? mapsInstalled }

    static let recentsKept = 20
    static let recentsShown = 5

    func ruleSet(for type: RideType, litStreetsOnly: Bool = false) -> RuleSet {
        RuleSet(rideType: type, avoid: avoid, litStreetsOnly: litStreetsOnly)
    }

    /// The Avoid chips from the settings before 23 Dec: the rule switches of the rider's ride type (cobbles, tram
    /// rails, steps, walking stretches, max grade), Cargo / kids' climbs and steps, and the one-way switch.
    static func migratedAvoid(rideType: String?, rules: [String: Set<String>], followOneways: Bool?) -> Set<Avoid> {
        var set = Avoid.defaults
        if followOneways == false { set.remove(.oneways) }
        if rideType == "cargo" { set.formUnion([.climbs, .steps]) }
        guard let type = rideType, let on = rules[type] else { return set }
        let had: [(Avoid, String, Set<String>)] = [
            (.cobbles, "noCobbles", ["city", "ebike", "road", "cargo"]),
            (.rails, "neverAlongTramRails", ["city", "ebike", "cargo"]),
            (.steps, "noStepsOrGaps", ["city", "cargo"]),
            (.climbs, "maxGrade6", ["gravel", "mtb", "cargo"]),
        ]
        for (item, rule, types) in had where types.contains(type) {
            if on.contains(rule) { set.insert(item) } else { set.remove(item) }
        }
        if on.contains("walkingStretches") { set.remove(.walking) }
        return set
    }

    private enum LegacyKeys: String, CodingKey { case rideType, rules, followOneways }

    /// The old `[RideType: Set<Rule>]`, read as strings: a JSON array alternating type and rules.
    private struct LegacyRules: Decodable {
        var byType: [String: Set<String>] = [:]
        init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            while !c.isAtEnd {
                let type = try c.decode(String.self)
                byType[type] = try c.decode(Set<String>.self)
            }
        }
    }

    mutating func addRecent(_ place: Place) {
        recents.removeAll { $0.isSame(as: place) }
        recents.insert(place, at: 0)
        if recents.count > Self.recentsKept { recents.removeLast(recents.count - Self.recentsKept) }
    }
}

/// Loads and saves ``AppState`` as JSON; a missing or unreadable file starts fresh.
struct AppStore: Sendable {
    let url: URL

    static let live = AppStore(url: URL.applicationSupportDirectory.appending(path: "state.json"))

    func load() -> AppState {
        guard let data = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(AppState.self, from: data) else {
            return AppState()
        }
        return s
    }

    func save(_ state: AppState) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            try enc.encode(state).write(to: url, options: .atomic)
        } catch {
            print("AppStore: \(error)")
        }
    }
}
