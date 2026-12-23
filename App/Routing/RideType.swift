import Foundation

/// The four ride types (Filippo, 23 Dec: six merged into four; Gravel and MTB are Off-road, Cargo / kids is City with
/// Gentle climbs and No steps or gaps ticked). A type is the bike: its speed, what it can ride and how much each avoided
/// thing costs it. What the rider avoids is one global ``Avoid`` set, not a setting per type.
enum RideType: String, CaseIterable, Sendable {
    case city, ebike, road, offroad

    /// A stored ride type, old names included: gravel and mtb are Off-road, cargo is City (23 Dec).
    init?(stored raw: String) {
        switch raw {
        case "gravel", "mtb": self = .offroad
        case "cargo": self = .city
        default: self.init(rawValue: raw)
        }
    }

    /// Copy from design/tools/p4gen.js and p7gen.js; "Off-road" is new (23 Dec).
    var name: String {
        switch self {
        case .city: "City"
        case .ebike: "E-bike"
        case .road: "Road"
        case .offroad: "Off-road"
        }
    }

    /// Name of the Best route card for this ride type.
    var bestName: String {
        switch self {
        case .city: "Calmest for city"
        case .ebike: "Calmest for e-bike"
        case .road: "Smoothest asphalt"
        case .offroad: "Most off-road"
        }
    }

    /// How much slower than Fastest this type's Best may be (Filippo, 26 Nov for City; 8 Dec for the others).
    /// Off-road seeks unpaved ways on purpose, so it gets more room (Gravel's 35 %).
    var bestTimeCap: Double { self == .offroad ? 0.35 : 0.20 }

    /// Off-road turns the difference line around: unpaved is what it looks for, not what it avoids.
    var seeksUnpaved: Bool { self == .offroad }

    /// Limits that come with the bike, not with the rider: a road bike keeps to paved roads.
    var fixedLimits: [Rule] { self == .road ? [.pavedOnly] : [] }

    /// The avoided things this bike feels. E-bike doesn't mind climbs; Road rides without bike lanes and outside the
    /// city (no tram rails); Off-road seeks the unpaved and the car-free, so cobbles, lanes, rails and lights don't count.
    var feels: Set<Avoid> {
        switch self {
        case .city: Set(Avoid.allCases)
        case .ebike: Set(Avoid.allCases).subtracting([.climbs])
        case .road: Set(Avoid.allCases).subtracting([.offLane, .rails])
        case .offroad: [.busy, .climbs, .steps, .walking, .oneways]
        }
    }
}

extension RideType: Codable {
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let type = RideType(stored: raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown ride type \(raw)"))
        }
        self = type
    }
}

/// Something Best avoids: one row of chips in You for every ride (Filippo, 22–23 Dec), in place of the rule switches
/// each ride type had. Ticked = avoided; the titles say what the rider prefers ("Prefer", 23 Dec), since nothing is strict. Ordered by how reliable the data is: signals and road classes first,
/// surface tags (cobbles) after, then what the rider can or wants to do.
enum Avoid: String, CaseIterable, Codable, Sendable {
    case lights, busy, rails, offLane, cobbles, climbs, steps, walking, oneways

    var title: String {
        switch self {
        case .lights: "Fewer traffic lights"
        case .busy: "Quiet roads"
        case .rails: "Away from tram rails"
        case .offLane: "Bike lanes"
        case .cobbles: "Smooth surfaces"
        case .climbs: "Gentle climbs"
        case .steps: "No steps or gaps"
        case .walking: "No walking"
        case .oneways: "Follow one-ways"
        }
    }

    /// Avoided by default: everything but steep climbs (Max grade 6 % was off for every type but Cargo / kids).
    static let defaults: Set<Avoid> = Set(allCases).subtracting([.climbs])

    /// The rule whose stretches Best's rounds leave out for this item; nil for items weighed only in `score`
    /// (lights, busy roads, metres off a lane: as before 22 Dec) or handled by the costing (one-ways).
    var rule: Rule? {
        switch self {
        case .cobbles: .noCobbles
        case .rails: .neverAlongTramRails
        case .climbs: .maxGrade6
        case .steps: .noStepsOrGaps
        case .walking: .noWalking
        case .lights, .busy, .offLane, .oneways: nil
        }
    }

    /// Steps and walking stretches are limits, weighed heavily (`RoutePlanner.weight`); the rest are preferences.
    var isLimit: Bool { self == .steps || self == .walking }
}

enum Rule: String, CaseIterable, Codable, Sendable {
    case noCobbles, neverAlongTramRails, bikeLanesOnly, noStepsOrGaps, pavedOnly, maxGrade6, litStreetsOnly, noWalking

    var title: String {
        switch self {
        case .noCobbles: "No cobbles"
        case .neverAlongTramRails: "Never along tram rails"
        case .bikeLanesOnly: "Bike lanes only"
        case .noStepsOrGaps: "No steps or narrow gaps"
        case .pavedOnly: "Paved roads only"
        case .maxGrade6: "Max grade 6%"
        case .litStreetsOnly: "Lit streets only"
        case .noWalking: "No walking stretches"
        }
    }
}

/// The rules in force for one route request: the ride type, what the rider avoids, and the session-only lit streets.
struct RuleSet: Equatable, Sendable {
    let rideType: RideType
    /// What the rider avoids (You), the same for every ride type.
    var avoid: Set<Avoid>
    /// Session only: switches off when the ride ends (HANDOFF decision 12, confirmed by Filippo 11 Oct).
    var litStreetsOnly = false

    init(rideType: RideType, avoid: Set<Avoid> = Avoid.defaults, litStreetsOnly: Bool = false) {
        self.rideType = rideType
        self.avoid = avoid
        self.litStreetsOnly = litStreetsOnly
    }

    static func defaults(for type: RideType) -> RuleSet { RuleSet(rideType: type) }

    /// Follow one-way restrictions (Filippo, 16 Dec: on by default). Unticked, one-way streets are routed both ways,
    /// for riders who know their contraflow streets where OSM lacks oneway:bicycle=no.
    var respectOneways: Bool { avoid.contains(.oneways) }

    /// Short pedestrian passages (bicycle=yes in the tiles, listed in walk_ways) may be ridden slowly.
    var allowsWalking: Bool { !avoids(.walking) }

    /// Avoided by the rider and felt by this bike.
    func avoids(_ item: Avoid) -> Bool { avoid.contains(item) && rideType.feels.contains(item) }

    /// Limits, in the order used to name what's left on a route: the bike's own, steps, walking, lit streets.
    var hard: [Rule] {
        rideType.fixedLimits + Avoid.allCases.filter { $0.isLimit && avoids($0) }.compactMap(\.rule)
            + (litStreetsOnly ? [.litStreetsOnly] : [])
    }

    /// Rules whose stretches Best leaves out: the limits, then the avoided items that have stretches. Nothing blocks
    /// a route: what's left weighs in `score` and the card says what remains.
    var active: [Rule] { hard + Avoid.allCases.filter { !$0.isLimit && avoids($0) }.compactMap(\.rule) }

    /// 1 for an item this ride avoids, 0 otherwise.
    func multiplier(_ item: Avoid) -> Double { avoids(item) ? 1 : 0 }

    /// The multiplier of the item a rule belongs to; 1 for rules that aren't items (the bike's limits, lit streets).
    func multiplier(_ rule: Rule) -> Double {
        guard let item = Avoid.allCases.first(where: { $0.rule == rule }) else { return 1 }
        return multiplier(item)
    }
}
