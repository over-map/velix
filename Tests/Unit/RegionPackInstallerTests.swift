import Compression
import CryptoKit
import Foundation
import Testing
@testable import Velix

/// Serves files from a local folder in place of GitHub release assets.
private struct FolderDownloader: PackDownloading {
    let folder: URL
    var failing: Set<String> = []
    var log: DownloadLog?
    /// Hosts that are down (mirror fallback).
    var deadHosts: Set<String> = []

    func download(_ url: URL, to destination: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        if let host = url.host(), deadHosts.contains(host) { throw URLError(.cannotConnectToHost) }
        log?.add(url.lastPathComponent)
        if failing.contains(url.lastPathComponent) { throw URLError(.networkConnectionLost) }
        let source = folder.appending(path: url.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: destination)
        progress(Int64((try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0))
    }
}

final class DownloadLog: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String] = []
    func add(_ n: String) { lock.withLock { names.append(n) } }
    var all: [String] { lock.withLock { names } }
}

/// Signs test releases, as pipeline/stages/sign.sh does with the real key.
let testSigningKey = Curve25519.Signing.PrivateKey()

/// Builds a release folder: manifest.json (+ .sig) + one .xz per file, like pipeline/stages/package.py and sign.sh.
private func makeRelease(version: String, built: String = "2026-10-13", files: [String: Data], in folder: URL,
                         corrupt: String? = nil, signedBy key: Curve25519.Signing.PrivateKey? = testSigningKey) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let roles = ["valhalla_tiles.tar": "routing_tiles", "hazards.sqlite": "hazards", "routes.sqlite": "routes",
                 "transit.sqlite": "transit", "basemap.pmtiles": "basemap", "overlays.pmtiles": "overlays"]
    var entries: [[String: Any]] = []
    for (name, data) in files.sorted(by: { $0.key < $1.key }) {
        var xz = try RegionPackInstaller.compressXZ(data)
        let sha = SHA256.hash(data: xz).hexString
        if name == corrupt { xz.append(0) }
        try xz.write(to: folder.appending(path: "\(name).xz"))
        entries.append(["name": name, "asset": "\(name).xz", "role": roles[name]!, "bytes": xz.count, "sha256": sha,
                        "unpacked_bytes": data.count, "unpacked_sha256": SHA256.hash(data: data).hexString])
    }
    let manifest: [String: Any] = [
        "schema": 1, "pack": "lombardy", "name": "Lombardy", "version": version, "built": built,
        "valhalla": "3.9.0", "bbox": [8.49, 44.67, 11.43, 46.64], "polygon_sha256": String(repeating: "a", count: 64),
        "files": entries, "download_bytes": entries.reduce(0) { $0 + ($1["bytes"] as! Int) },
        "unpacked_bytes": files.values.reduce(0) { $0 + $1.count }, "budget_bytes": 220_000_000,
        "sources": [["id": "osm", "name": "OpenStreetMap", "url": "https://openstreetmap.org", "date": "2026-10-13",
                     "licence": "ODbL-1.0", "attribution": "© OpenStreetMap contributors"]],
        "counts": [:] as [String: Any],
    ]
    let data = try JSONSerialization.data(withJSONObject: manifest, options: .sortedKeys)
    try data.write(to: folder.appending(path: "manifest.json"))
    if let key { try key.signature(for: data).write(to: folder.appending(path: "manifest.json.sig")) }
}

private func samplePack(_ tag: String) -> [String: Data] {
    [
        "valhalla_tiles.tar": Data(String(repeating: "tiles-\(tag) ", count: 5000).utf8),
        "hazards.sqlite": Data("hazards-\(tag)".utf8),
        "routes.sqlite": Data("routes-\(tag)".utf8),
        "transit.sqlite": Data("transit-\(tag)".utf8),
        "basemap.pmtiles": Data(String(repeating: "basemap-\(tag) ", count: 2000).utf8),
        "overlays.pmtiles": Data("overlays-\(tag)".utf8),
    ]
}

struct RegionPackInstallerTests {
    let tmp = FileManager.default.temporaryDirectory.appending(path: "velix-pack-tests-\(UUID().uuidString)")

    private func installer(release: URL, failing: Set<String> = [], log: DownloadLog? = nil,
                           deadHosts: Set<String> = []) -> RegionPackInstaller {
        RegionPackInstaller(root: tmp.appending(path: "RegionPack"),
                            downloader: FolderDownloader(folder: release, failing: failing, log: log, deadHosts: deadHosts),
                            key: testSigningKey.publicKey)
    }

    /// The live URLSession downloader end to end (file URL): byte progress, file in place, and no trap when the
    /// session keeps the progress closure after the download (the 18 Oct device crash).
    @Test func urlSessionDownloaderDownloadsWithProgress() async throws {
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let source = tmp.appending(path: "big.bin")
        let data = Data((0 ..< 3_000_000).map { UInt8($0 % 251) })
        try data.write(to: source)
        let log = DownloadLog()
        let dest = tmp.appending(path: "out.bin")
        try await URLSessionPackDownloader().download(source, to: dest) { bytes in log.add("\(bytes)") }
        #expect(try Data(contentsOf: dest) == data)
        #expect(!log.all.isEmpty)
        // A second download right after: the first session's delegate must not hold anything that traps.
        try await URLSessionPackDownloader().download(source, to: tmp.appending(path: "out2.bin")) { _ in }
    }

    /// Resume data that no longer works (3 Dec: it held GitHub's signed asset link, expired after a pause) must not
    /// cost the launch: the download starts over from the file's own address, and the stale resume file goes.
    @Test func aResumeThatFailsStartsOverFromTheAddress() async throws {
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let source = tmp.appending(path: "map.bin")
        let data = Data((0 ..< 500_000).map { UInt8($0 % 241) })
        try data.write(to: source)
        let dest = tmp.appending(path: "map.out")
        let resume = URL(fileURLWithPath: dest.path + ".resume")
        try Data("not resume data".utf8).write(to: resume)
        try await URLSessionPackDownloader().download(source, to: dest) { _ in }
        #expect(try Data(contentsOf: dest) == data)
        #expect(!FileManager.default.fileExists(atPath: resume.path))
    }

    @Test func xzRoundTripsThroughCompressionFramework() throws {
        let data = Data((0 ..< 200_000).map { UInt8($0 % 251) })
        let xz = try RegionPackInstaller.compressXZ(data)
        #expect(xz.prefix(6) == Data([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]))  // xz magic
        let out = tmp.appending(path: "out.bin")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let input = tmp.appending(path: "in.xz")
        try xz.write(to: input)
        try RegionPackInstaller.decompressXZ(input, to: out)
        #expect(try Data(contentsOf: out) == data)
    }

    @Test func decodesPipelineXZ() throws {
        // Written by `xz -9 -T1` (CRC64 check), the exact settings of pipeline/stages/package.py.
        let fixture = try #require(Bundle(for: BundleToken.self).url(forResource: "pipeline-sample", withExtension: "xz"))
        let out = tmp.appending(path: "sample.txt")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        try RegionPackInstaller.decompressXZ(fixture, to: out)
        #expect(try String(contentsOf: out, encoding: .utf8).hasPrefix("Velix region pack xz fixture"))
    }

    @Test func installsAndPointsCurrentAtTheNewVersion() async throws {
        let release = tmp.appending(path: "release-1")
        try makeRelease(version: "2026.10", files: samplePack("a"), in: release)
        let installed = try await installer(release: release).install(manifest: release.appending(path: "manifest.json"))
        #expect(installed.manifest.version == "2026.10")
        let current = try #require(RegionPackInstaller.current(root: tmp.appending(path: "RegionPack")))
        #expect(current.directory == installed.directory)
        #expect(try Data(contentsOf: current.file(.routingTiles)) == samplePack("a")["valhalla_tiles.tar"])
        #expect(try Data(contentsOf: current.file(.basemap)) == samplePack("a")["basemap.pmtiles"])
        #expect(try Data(contentsOf: current.file(.overlays)) == samplePack("a")["overlays.pmtiles"])
        #expect(!FileManager.default.fileExists(atPath: installed.directory.appending(path: "hazards.sqlite.xz").path))
    }

    @Test func checksumMismatchFailsAndKeepsThePreviousPack() async throws {
        let good = tmp.appending(path: "release-good")
        try makeRelease(version: "2026.10", files: samplePack("a"), in: good)
        _ = try await installer(release: good).install(manifest: good.appending(path: "manifest.json"))

        let bad = tmp.appending(path: "release-bad")
        try makeRelease(version: "2026.11", files: samplePack("b"), in: bad, corrupt: "hazards.sqlite")
        await #expect(throws: RegionPackError.checksumMismatch("hazards.sqlite.xz")) {
            try await installer(release: bad).install(manifest: bad.appending(path: "manifest.json"))
        }
        let current = try #require(RegionPackInstaller.current(root: tmp.appending(path: "RegionPack")))
        #expect(current.manifest.version == "2026.10")
        #expect(try Data(contentsOf: current.file(.hazards)) == samplePack("a")["hazards.sqlite"])
    }

    @Test func failedDownloadResumesWithoutDownloadingFinishedFilesAgain() async throws {
        let release = tmp.appending(path: "release-net")
        try makeRelease(version: "2026.10", files: samplePack("a"), in: release)
        let manifest = release.appending(path: "manifest.json")
        await #expect(throws: URLError.self) {
            try await installer(release: release, failing: ["transit.sqlite.xz"]).install(manifest: manifest)
        }
        let root = tmp.appending(path: "RegionPack")
        #expect(RegionPackInstaller.current(root: root) == nil)
        // Second attempt: only the files not finished before are fetched.
        let log = DownloadLog()
        let installed = try await installer(release: release, log: log).install(manifest: manifest)
        #expect(installed.manifest.version == "2026.10")
        let assets = log.all.filter { $0.hasSuffix(".xz") }
        #expect(!assets.contains("hazards.sqlite.xz"))
        #expect(assets.contains("transit.sqlite.xz"))
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: "staging").path)) ?? []
        #expect(leftovers.isEmpty)
    }

    @Test func aFileTheBackgroundSessionFinishedIsNotDownloadedAgain() async throws {
        let release = tmp.appending(path: "release-bg")
        try makeRelease(version: "2026.10", files: samplePack("a"), in: release)
        // Velix was suspended: the background session put hazards' asset in staging, nobody unpacked it yet.
        let staging = tmp.appending(path: "RegionPack/staging/2026.10-2026-10-13")   // <version>-<built>
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: release.appending(path: "hazards.sqlite.xz"), to: staging.appending(path: "hazards.sqlite.xz"))
        let log = DownloadLog()
        let installed = try await installer(release: release, log: log).install(manifest: release.appending(path: "manifest.json"))
        #expect(!log.all.contains("hazards.sqlite.xz"))
        #expect(log.all.contains("routes.sqlite.xz"))
        #expect(try Data(contentsOf: installed.file(.hazards)) == samplePack("a")["hazards.sqlite"])
    }

    @Test func aBackgroundDownloadKeepsItsDestinationAcrossInstalls() throws {
        let home = "/var/mobile/Containers/Data/Application/AAAA"
        let dest = URL(fileURLWithPath: home + "/Library/RegionPack/lombardy/staging/2026.12/hazards.sqlite.xz")
        let kept = BackgroundPackDownloader.describe(dest, home: home)
        #expect(kept == "~/Library/RegionPack/lombardy/staging/2026.12/hazards.sqlite.xz")
        // After an app update the container can move: the file still goes inside the new one.
        let moved = "/var/mobile/Containers/Data/Application/BBBB"
        #expect(BackgroundPackDownloader.destination(of: kept, home: moved)?.path
                == moved + "/Library/RegionPack/lombardy/staging/2026.12/hazards.sqlite.xz")
        #expect(BackgroundPackDownloader.destination(of: nil) == nil)
    }

    @Test func aFinishedBackgroundDownloadLandsAtItsDestinationButNeverAnErrorPage() throws {
        let home = tmp.path
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        func download(_ status: Int) throws -> (URL, HTTPURLResponse) {
            let file = tmp.appending(path: "dl-\(status)")
            try Data("bytes".utf8).write(to: file)
            return (file, HTTPURLResponse(url: URL(string: "https://example.invalid/a.xz")!, statusCode: status,
                                          httpVersion: nil, headerFields: nil)!)
        }
        let (ok, okResponse) = try download(200)
        #expect(BackgroundPackDownloader.place(ok, response: okResponse, description: "~/staging/2026.12/a.xz", home: home) == nil)
        #expect(try Data(contentsOf: tmp.appending(path: "staging/2026.12/a.xz")) == Data("bytes".utf8))
        let (expired, expiredResponse) = try download(403)
        #expect(BackgroundPackDownloader.place(expired, response: expiredResponse, description: "~/staging/2026.12/b.xz", home: home) != nil)
        #expect(!FileManager.default.fileExists(atPath: tmp.appending(path: "staging/2026.12/b.xz").path))
    }

    @Test func newVersionReplacesTheOldOne() async throws {
        let r1 = tmp.appending(path: "r1"), r2 = tmp.appending(path: "r2")
        try makeRelease(version: "2026.10", files: samplePack("a"), in: r1)
        try makeRelease(version: "2026.11", files: samplePack("b"), in: r2)
        let first = try await installer(release: r1).install(manifest: r1.appending(path: "manifest.json"))
        _ = try await installer(release: r2).install(manifest: r2.appending(path: "manifest.json"))
        let current = try #require(RegionPackInstaller.current(root: tmp.appending(path: "RegionPack")))
        #expect(current.manifest.version == "2026.11")
        #expect(!FileManager.default.fileExists(atPath: first.directory.path))
    }

    @Test func aLaterBuildOfTheSameVersionReplacesTheOldOne() async throws {
        // 21 Dec 2026: the version is only year.month, so a second build in December went in the same folder.
        let r1 = tmp.appending(path: "r1"), r2 = tmp.appending(path: "r2")
        try makeRelease(version: "2026.12", built: "2026-12-02", files: samplePack("a"), in: r1)
        try makeRelease(version: "2026.12", built: "2026-12-20", files: samplePack("b"), in: r2)
        let first = try await installer(release: r1).install(manifest: r1.appending(path: "manifest.json"))
        let second = try await installer(release: r2).install(manifest: r2.appending(path: "manifest.json"))
        #expect(first.directory.lastPathComponent == "2026.12-2026-12-02")
        let current = try #require(RegionPackInstaller.current(root: tmp.appending(path: "RegionPack")))
        #expect(current.manifest.built == "2026-12-20" && current.directory == second.directory)
        #expect(!FileManager.default.fileExists(atPath: first.directory.path))
        #expect(try Data(contentsOf: current.file(.hazards)) == samplePack("b")["hazards.sqlite"])
    }

    // MARK: The optional offline map (Filippo, 24 Nov: routing only by default)

    @Test func routingOnlyLeavesTheMapOutAndCountsOnlyWhatItFetches() async throws {
        let release = tmp.appending(path: "release-routing")
        try makeRelease(version: "2026.10", files: samplePack("a"), in: release)
        let log = DownloadLog(), seen = DownloadLog()
        let installed = try await installer(release: release, log: log)
            .install(manifest: release.appending(path: "manifest.json"), skip: [.basemap]) { seen.add("\($0)") }
        #expect(!log.all.contains("basemap.pmtiles.xz"))
        #expect(log.all.contains("valhalla_tiles.tar.xz") && log.all.contains("overlays.pmtiles.xz"))
        #expect(!FileManager.default.fileExists(atPath: try installed.file(.basemap).path))
        #expect(!installed.hasMap)
        #expect(try Data(contentsOf: installed.file(.routingTiles)) == samplePack("a")["valhalla_tiles.tar"])
        // Progress runs to the end of the routing files, not to the map's share of the download.
        let fractions = seen.all.compactMap(Double.init)
        #expect(fractions.last == 1 && fractions.dropLast().allSatisfy { $0 <= 1 })
        #expect(fractions.dropLast().contains { $0 > 0.9 })
    }

    @Test func turningTheMapOnFetchesOnlyTheMap() async throws {
        let release = tmp.appending(path: "release-add")
        try makeRelease(version: "2026.10", files: samplePack("a"), in: release)
        let manifest = release.appending(path: "manifest.json")
        _ = try await installer(release: release).install(manifest: manifest, skip: [.basemap])
        let log = DownloadLog()
        let installed = try await installer(release: release, log: log).install(manifest: manifest)
        #expect(log.all.filter { $0.hasSuffix(".xz") } == ["basemap.pmtiles.xz"])
        #expect(installed.hasMap)
        #expect(try Data(contentsOf: installed.file(.basemap)) == samplePack("a")["basemap.pmtiles"])
        #expect(try Data(contentsOf: installed.file(.hazards)) == samplePack("a")["hazards.sqlite"])
        let current = try #require(RegionPackInstaller.current(root: tmp.appending(path: "RegionPack")))
        #expect(current.directory == installed.directory)
    }

    @Test func anUpdateWithTheMapOffNeverFetchesIt() async throws {
        let r1 = tmp.appending(path: "u1"), r2 = tmp.appending(path: "u2")
        try makeRelease(version: "2026.10", files: samplePack("a"), in: r1)
        var next = samplePack("b")
        next["routes.sqlite"] = samplePack("a")["routes.sqlite"]          // unchanged this month
        try makeRelease(version: "2026.11", files: next, in: r2)
        _ = try await installer(release: r1).install(manifest: r1.appending(path: "manifest.json"), skip: [.basemap])
        let log = DownloadLog()
        let installed = try await installer(release: r2, log: log).install(manifest: r2.appending(path: "manifest.json"), skip: [.basemap])
        let assets = log.all.filter { $0.hasSuffix(".xz") }
        #expect(!assets.contains("basemap.pmtiles.xz"))
        #expect(!assets.contains("routes.sqlite.xz"))                     // same bytes as the installed one: kept
        #expect(assets.contains("valhalla_tiles.tar.xz"))
        #expect(try Data(contentsOf: installed.file(.routes)) == samplePack("a")["routes.sqlite"])
        #expect(installed.manifest.version == "2026.11" && !installed.hasMap)
    }

    @Test func aDamagedInstalledFileIsDownloadedAgainNotKept() async throws {
        let release = tmp.appending(path: "release-damaged")
        try makeRelease(version: "2026.10", files: samplePack("a"), in: release)
        let manifest = release.appending(path: "manifest.json")
        let first = try await installer(release: release).install(manifest: manifest, skip: [.basemap])
        try Data("short".utf8).write(to: first.file(.hazards))
        let log = DownloadLog()
        let installed = try await installer(release: release, log: log).install(manifest: manifest)
        #expect(Set(log.all.filter { $0.hasSuffix(".xz") }) == ["basemap.pmtiles.xz", "hazards.sqlite.xz"])
        #expect(try Data(contentsOf: installed.file(.hazards)) == samplePack("a")["hazards.sqlite"])
    }

    @Test func theMapComesOffAndTheRestStays() async throws {
        let release = tmp.appending(path: "release-remove")
        try makeRelease(version: "2026.10", files: samplePack("a"), in: release)
        let root = tmp.appending(path: "RegionPack")
        let installed = try await installer(release: release).install(manifest: release.appending(path: "manifest.json"))
        #expect(RegionPackInstaller.removeMap(root: root))
        #expect(RegionPackInstaller.current(root: root)?.hasMap == false)
        #expect(FileManager.default.fileExists(atPath: try installed.file(.routingTiles).path))
        #expect(!RegionPackInstaller.removeMap(root: root))                // nothing left to remove
        // On the phone: only what's there.
        let left = try #require(RegionPackInstaller.current(root: root))
        #expect(left.downloadedBytes == left.manifest.downloadBytes - left.manifest.file(.basemap)!.bytes)
    }

    @Test func rejectsUnknownSchema() throws {
        let json = #"{"schema": 2, "pack": "x", "name": "x", "version": "2026.10", "built": "2026-10-13", "valhalla": "3.9.0", "bbox": [0,0,1,1], "polygon_sha256": "", "files": [], "download_bytes": 1, "unpacked_bytes": 1, "budget_bytes": 1, "sources": []}"#
        #expect(throws: RegionPackError.unsupportedSchema(2)) {
            try RegionPackManifest.decode(Data(json.utf8))
        }
    }
}

private final class BundleToken {}

private extension SHA256.Digest {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}

struct RegionPackSigningTests {
    let tmp = FileManager.default.temporaryDirectory.appending(path: "velix-sign-tests-\(UUID().uuidString)")

    private func installer(release: URL, deadHosts: Set<String> = []) -> RegionPackInstaller {
        RegionPackInstaller(root: tmp.appending(path: "RegionPack"),
                            downloader: FolderDownloader(folder: release, deadHosts: deadHosts), key: testSigningKey.publicKey)
    }

    /// The app's key is the one the pipeline signs with (pipeline/keys/pack-signing.pub, tools/packkey/new-key.sh).
    @Test func appKeyMatchesThePipelineKey() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let pub = try String(contentsOf: repo.appending(path: "pipeline/keys/pack-signing.pub"), encoding: .utf8)
        #expect(pub.trimmingCharacters(in: .whitespacesAndNewlines) == PackSignature.publicKeyBase64)
        #expect(PackSignature.velix != nil)
    }

    @Test func signaturesCheckAgainstTheKeyOnly() throws {
        let data = Data("packs".utf8)
        let sig = try testSigningKey.signature(for: data)
        #expect(PackSignature.verify(data, signature: sig, key: testSigningKey.publicKey))
        var flipped = data; flipped[0] ^= 1
        #expect(!PackSignature.verify(flipped, signature: sig, key: testSigningKey.publicKey))
        #expect(!PackSignature.verify(data, signature: sig, key: Curve25519.Signing.PrivateKey().publicKey))
        #expect(!PackSignature.verify(data, signature: Data(), key: testSigningKey.publicKey))
        #expect(!PackSignature.verify(data, signature: sig, key: nil))
    }

    /// What pipeline/stages/sign.sh writes (OpenSSL 3, `pkeyutl -sign -rawin`), CryptoKit accepts.
    @Test func acceptsWhatThePipelineSigns() throws {
        let bundle = Bundle(for: BundleToken.self)
        let index = try Data(contentsOf: #require(bundle.url(forResource: "signed-index", withExtension: "json")))
        let sig = try Data(contentsOf: #require(bundle.url(forResource: "signed-index.json", withExtension: "sig")))
        let pub = try String(contentsOf: #require(bundle.url(forResource: "signed-index-key", withExtension: "txt")),
                             encoding: .utf8)
        let key = try #require(PackSignature.key(base64: pub))
        #expect(PackSignature.verify(index, signature: sig, key: key))
        #expect(try RegionCatalog.decode(index).assetMirrors == [RegionCatalog.github])
    }

    @Test func refusesAManifestWithoutAValidSignature() async throws {
        let unsigned = tmp.appending(path: "unsigned")
        try makeRelease(version: "2026.12", files: samplePack("a"), in: unsigned, signedBy: nil)
        await #expect(throws: RegionPackError.unsigned("manifest.json")) {
            try await installer(release: unsigned).install(manifest: unsigned.appending(path: "manifest.json"))
        }
        let forged = tmp.appending(path: "forged")
        try makeRelease(version: "2026.12", files: samplePack("a"), in: forged, signedBy: Curve25519.Signing.PrivateKey())
        await #expect(throws: RegionPackError.unsigned("manifest.json")) {
            try await installer(release: forged).install(manifest: forged.appending(path: "manifest.json"))
        }
        #expect(RegionPackInstaller.current(root: tmp.appending(path: "RegionPack")) == nil)
    }

    @Test func downloadsFromTheNextMirrorWhenAHostIsDown() async throws {
        let release = tmp.appending(path: "release")
        try makeRelease(version: "2026.12", files: samplePack("m"), in: release)
        let manifest = URL(string: "https://dead.example/releases/download/pack-lombardy-2026.12/manifest.json")!
        let installed = try await installer(release: release, deadHosts: ["dead.example"])
            .install(manifest: manifest, mirrors: [URL(string: "https://mirror.example/packs/")!])
        #expect(installed.manifest.version == "2026.12")
        #expect(RegionPackInstaller.folders(manifest: manifest, mirrors: [URL(string: "https://dead.example/releases/download/")!])
            .count == 1)
    }
}

struct RegionPackCatalogTests {
    private func index(schema: Int, extra: String = "") -> Data {
        Data(#"""
        {"schema":\#(schema),\#(extra)"regions":[{"id":"lombardy","name":"Lombardy","country":"IT","tag":"pack-lombardy-2026.12",
         "version":"2026.12","built":"2026-12-01","bbox":[8.5,44.7,11.4,46.6],"polygon":[[[[8.5,44.7],[11.4,44.7],[11.4,46.6],[8.5,44.7]]]],
         "download_bytes":5,"unpacked_bytes":9,"manifest":"https://github.com/over-map/velix/releases/download/pack-lombardy-2026.12/manifest.json"}]}
        """#.utf8)
    }

    private func serve(_ files: [String: Data]) -> RegionPackCatalog.Loader {
        { url in
            guard let d = files[url.lastPathComponent] else { throw URLError(.fileDoesNotExist) }
            return d
        }
    }

    @Test func readsASignedIndexOfEitherSchema() async throws {
        let v2 = index(schema: 2, extra: #""mirrors":["https://a.example/","https://b.example/"],"#)
        let catalog = try await RegionPackCatalog.fetch(key: testSigningKey.publicKey, load: serve(
            ["packs.json": v2, "packs.json.sig": try testSigningKey.signature(for: v2)]))
        #expect(catalog.region("lombardy")?.country == "IT")
        #expect(catalog.assetMirrors.map(\.host) == ["a.example", "b.example"])
        let v1 = index(schema: 1)
        let old = try await RegionPackCatalog.fetch(key: testSigningKey.publicKey, load: serve(
            ["packs.json": v1, "packs.json.sig": try testSigningKey.signature(for: v1)]))
        #expect(old.assetMirrors == [RegionCatalog.github])
        #expect(throws: RegionPackError.unsupportedSchema(3)) { try RegionCatalog.decode(index(schema: 3)) }
    }

    @Test func refusesAnUnsignedOrTamperedIndex() async throws {
        let v2 = index(schema: 2)
        await #expect(throws: RegionPackError.unsigned("packs.json")) {
            try await RegionPackCatalog.fetch(key: testSigningKey.publicKey, load: serve(["packs.json": v2]))
        }
        var tampered = v2; tampered[tampered.count - 3] ^= 1
        await #expect(throws: RegionPackError.unsigned("packs.json")) {
            try await RegionPackCatalog.fetch(key: testSigningKey.publicKey, load: serve(
                ["packs.json": tampered, "packs.json.sig": try testSigningKey.signature(for: v2)]))
        }
    }
}
