import Foundation
import Testing
@testable import Velix

/// M11 PR 5, the app for Europe: each region's clock, search across the regions on offer, the first download where
/// the rider is, and metro colours from any city's feed.
struct EuropeTests {
    private static func manifest(_ pack: String, bbox: [Double], timezone: String?) -> RegionPackManifest {
        var m = RegionPackManifest(schema: 1, pack: pack, name: pack.capitalized, version: "2026.12", built: "2026-12-01",
                                   valhalla: "3.9.0", bbox: bbox, files: [], downloadBytes: 1, unpackedBytes: 1,
                                   budgetBytes: 1, sources: [])
        m.timezone = timezone
        return m
    }

    private static let catalogJSON = #"""
    {"schema":2,"mirrors":[],"regions":[
     {"id":"munich-and-around","name":"Munich and around","country":"DE","timezone":"Europe/Berlin","tag":"t","version":"2026.12",
      "bbox":[10.7,47.4,12.9,48.9],"polygon":null,"download_bytes":1,"manifest":"https://example.invalid/m.json"},
     {"id":"paris-and-around","name":"Paris and around","country":"FR","tag":"t","version":"2026.11",
      "bbox":[1.4,48.1,3.6,49.3],"polygon":null,"download_bytes":1,"manifest":"https://example.invalid/m.json"}]}
    """#

    @Test func theCatalogueAndTheManifestCarryTheRegionsTimeZone() throws {
        let c = try RegionCatalog.decode(Data(Self.catalogJSON.utf8))
        #expect(c.region("munich-and-around")?.timezone == "Europe/Berlin")
        #expect(c.region("paris-and-around")?.timezone == nil)          // an entry from before 30 Nov
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let m = try encoder.encode(Self.manifest("munich-and-around", bbox: [10.7, 47.4, 12.9, 48.9], timezone: "Europe/Berlin"))
        #expect(try RegionPackManifest.decode(m).timezone == "Europe/Berlin")
    }

    @Test func theClockIsTheRegionsWhereTheRiderIs() {
        let munich = Self.manifest("munich-and-around", bbox: [10.7, 47.4, 12.9, 48.9], timezone: "Europe/Berlin")
        let lisbon = Self.manifest("lisbon", bbox: [-9.6, 38.4, -8.6, 39.2], timezone: "Europe/Lisbon")
        let old = Self.manifest("lombardy", bbox: [8.5, 44.7, 11.4, 46.6], timezone: nil)
        let phone = TimeZone(identifier: "Asia/Tokyo")!
        #expect(AppClock.zone(at: LatLon(lat: 38.72, lon: -9.14), among: [munich, lisbon], phone: phone).identifier == "Europe/Lisbon")
        #expect(AppClock.zone(at: nil, among: [munich, lisbon], phone: phone).identifier == "Europe/Berlin")   // the first one
        #expect(AppClock.zone(at: LatLon(lat: 45.46, lon: 9.19), among: [old], phone: phone) == phone)         // no zone yet
        #expect(AppClock.zone(at: nil, among: [], phone: phone) == phone)
    }

    @Test func aFakeTimeReadsInTheRegionsZone() throws {
        let berlin = TimeZone(identifier: "Europe/Berlin")!, lisbon = TimeZone(identifier: "Europe/Lisbon")!
        let b = try #require(AppClock.parse("2026-12-03T08:05", today: Date(), zone: berlin))
        let l = try #require(AppClock.parse("2026-12-03T08:05", today: Date(), zone: lisbon))
        #expect(l.timeIntervalSince(b) == 3600)
        #expect(AppClock.parse("2026-12-03T08:05", today: Date()) == b)     // Rome = Berlin in December (the default)
    }

    @Test func searchLooksAroundEveryRegionOnOffer() throws {
        let area = SearchArea()
        #expect(area.bbox == SearchArea.europe)          // before the catalogue arrives
        #expect(PhotonSearch(area: area).bbox == SearchArea.europe)
        area.use(try RegionCatalog.decode(Data(Self.catalogJSON.utf8)))
        #expect(area.bbox == [1.4, 47.4, 12.9, 49.3])
        area.use(RegionCatalog(schema: 2, regions: []))  // an empty catalogue keeps the last area
        #expect(area.bbox == [1.4, 47.4, 12.9, 49.3])
    }

    @Test func theFirstDownloadIsTheRegionWhereTheRiderIs() throws {
        let c = try RegionCatalog.decode(Data(Self.catalogJSON.utf8))
        #expect(PackService.firstRegion(at: LatLon(lat: 48.14, lon: 11.58), catalog: c) == "munich-and-around")
        #expect(PackService.firstRegion(at: LatLon(lat: 45.46, lon: 9.19), catalog: c) == nil)   // not a region on offer
        #expect(PackService.firstRegion(at: nil, catalog: c) == nil)                              // no location: none (Lombardy before)
    }

    @Test @MainActor func withoutALocationNothingDownloads() {
        let dir = FileManager.default.temporaryDirectory.appending(path: "velix-europe-\(UUID().uuidString)")
        let pack = PackService(base: dir, catalog: { RegionCatalog(schema: 2, regions: []) })
        #expect(!pack.installFirstRegion(at: nil))
        #expect(pack.downloading == nil)
    }

    /// The same outputs as `pipeline/tests/test_metro_colors.py` (VX.metroFamily in design/p3v3/palettes.js).
    @Test func metroFamiliesMatchThePipeline() {
        let js = ["#C8102E": "red", "#F08A00": "orange", "#F5C400": "yellow", "#9C9A2E": "olive", "#0F9158": "green",
                  "#1AA6C4": "lightblue", "#5AAEE6": "lightblue", "#1F5FB5": "blue", "#9A3A92": "purple", "#E46FA8": "pink",
                  "#8A5A2B": "brown", "#8C9196": "grey", "#E2001A": "red", "#EE2E26": "red", "#FFCD00": "yellow",
                  "#CF009E": "purple", "#0098D4": "lightblue", "#B36305": "brown", "#9B2E8F": "purple", "#95CDBA": "cyan",
                  "#000000": "grey"]
        for (hex, family) in js { #expect(MetroFamily.from(hex: hex) == family, "\(hex)") }
        // Milan's OSM colours, as GTFS gives them (no "#").
        let milan = ["EB2A28": "red", "2BA14B": "green", "FCBE00": "yellow", "0A56A0": "blue", "9B6BB0": "purple"]
        for (hex, family) in milan { #expect(MetroFamily.from(hex: hex) == family, "\(hex)") }
        #expect(MetroFamily.from(hex: "not a colour") == nil)
    }

    @Test func aBadgeTakesTheFeedsColourElseMilansLineElseGrey() {
        func route(_ name: String, _ color: String?) -> TransitRoute {
            TransitRoute(id: name, feed: "x", shortName: name, longName: "", mode: .metro, color: color)
        }
        #expect(TransitCopy.metroFamily(route("U3", "F36E31")) == "orange")      // Munich U3
        #expect(TransitCopy.metroFamily(route("1", "FFCD00")) == "yellow")       // Paris 1
        #expect(TransitCopy.metroFamily(route("M2", nil)) == "green")            // Milan, no colour in the feed
        #expect(TransitCopy.metroFamily(route("U9", nil)) == "grey")
    }
}
