import Compression
import CryptoKit
import Foundation

/// Downloads a file. The live implementation is URLSession; tests serve local files.
protocol PackDownloading: Sendable {
    /// `progress` is called with the bytes received so far; it may be kept for the length of the download.
    func download(_ url: URL, to destination: URL, progress: @escaping @Sendable (Int64) -> Void) async throws
}

/// URLSession downloads with byte progress and resume: an interrupted download leaves `<destination>.resume`
/// (URLSession resume data) and the next attempt continues from there ("resumes, never restarts", P7 S0g).
struct URLSessionPackDownloader: PackDownloading {
    /// Tests serve the files through a URLProtocol.
    var configuration: URLSessionConfiguration = .default

    func download(_ url: URL, to destination: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let resumeFile = URL(fileURLWithPath: destination.path + ".resume")
        if let data = try? Data(contentsOf: resumeFile) {
            try? FileManager.default.removeItem(at: resumeFile)
            do {
                return try await attempt(url, resumeData: data, to: destination, resumeFile: resumeFile, progress: progress)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw error
            } catch {
                // Resume data holds the address the download was redirected to: for a GitHub release asset a signed
                // link that expires within minutes, so a resume after a pause gets an error page (3 Dec, Lombardy's
                // map on the phone). Start over from the asset's own address rather than wait for the next launch.
                try? FileManager.default.removeItem(at: resumeFile)
            }
        }
        try await attempt(url, resumeData: nil, to: destination, resumeFile: resumeFile, progress: progress)
    }

    private func attempt(_ url: URL, resumeData: Data?, to destination: URL, resumeFile: URL,
                         progress: @escaping @Sendable (Int64) -> Void) async throws {
        let delegate = DownloadDelegate()
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = resumeData.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: url)
        let temp: URL
        do {
            // `progress` is escaping: the session's delegate keeps it until the session is invalidated, after this
            // returns (withoutActuallyEscaping trapped on the device, 18 Oct).
            temp = try await withTaskCancellationHandler {
                try await delegate.run(task, progress: progress)
            } onCancel: {
                // Cancel in You → Offline map: keep what came, so Retry resumes.
                task.cancel(byProducingResumeData: { data in try? data?.write(to: resumeFile) })
            }
        } catch {
            if let data = (error as? URLError)?.downloadTaskResumeData { try? data.write(to: resumeFile) }
            throw error
        }
        if let http = task.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: temp)
            throw URLError(.badServerResponse)
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temp, to: destination)
    }
}

/// Bridges one download task's delegate callbacks to async/await.
private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var onProgress: (@Sendable (Int64) -> Void)?
    private var file: URL?

    func run(_ task: URLSessionDownloadTask, progress: @escaping @Sendable (Int64) -> Void) async throws -> URL {
        try await withCheckedThrowingContinuation { c in
            lock.withLock { continuation = c; onProgress = progress }
            task.resume()
        }
    }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite _: Int64) {
        let p = lock.withLock { onProgress }
        p?(totalBytesWritten)
    }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The system deletes `location` when this returns: move it somewhere we own first.
        let keep = FileManager.default.temporaryDirectory.appending(path: "velix-dl-\(UUID().uuidString)")
        do { try FileManager.default.moveItem(at: location, to: keep); lock.withLock { file = keep } } catch {}
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (c, f) = lock.withLock { () -> (CheckedContinuation<URL, Error>?, URL?) in
            defer { continuation = nil }
            return (continuation, file)
        }
        if let error { c?.resume(throwing: error) } else if let f { c?.resume(returning: f) } else {
            c?.resume(throwing: URLError(.cannotCreateFile))
        }
    }
}

/// An installed pack: `RegionPack/versions/<version>-<built>/` (`<version>/` before 21 Dec 2026) with the unpacked files and its manifest.
struct InstalledRegionPack: Equatable, Sendable {
    let directory: URL
    let manifest: RegionPackManifest

    func file(_ role: RegionPackManifest.File.Role) throws -> URL {
        guard let f = manifest.file(role) else { throw RegionPackError.missingFile(role.rawValue) }
        return directory.appending(path: f.name)
    }

    /// The offline map is on the phone (Filippo, 24 Nov: optional, routing only by default).
    var hasMap: Bool { (try? file(.basemap)).map { FileManager.default.fileExists(atPath: $0.path) } ?? false }

    /// The download size of the files on the phone (the map's share left out when it isn't there).
    var downloadedBytes: Int64 { present.reduce(0) { $0 + $1.bytes } }

    /// The space the files on the phone take (unpacked).
    var storedBytes: Int64 { present.reduce(0) { $0 + $1.unpackedBytes } }

    private var present: [RegionPackManifest.File] {
        manifest.files.filter { FileManager.default.fileExists(atPath: directory.appending(path: $0.name).path) }
    }
}

/// Installs a region pack: download the manifest and its signature → check the signature (``PackSignature``) →
/// download each asset → check sha256 → unpack xz → check unpacked sha256, all in `staging/<version>/`; then switch
/// `current` to the new version and remove the old one. Every download tries the mirrors in order.
/// Files of `skip` roles are left out (the offline map is optional, 24 Nov), and a file the installed version already
/// holds with the same bytes is copied from it (an APFS clone) instead of downloaded: turning the map on fetches only
/// the map, and an update with the map off never fetches it.
/// A failure at any step leaves the installed pack untouched. Finished files stay in staging and an interrupted
/// download keeps its resume data, so the next attempt picks up where this one stopped.
struct RegionPackInstaller: Sendable {
    let root: URL
    let downloader: PackDownloading
    let key: Curve25519.Signing.PublicKey?

    init(root: URL = RegionPack.root(RegionPack.active), downloader: PackDownloading = URLSessionPackDownloader(),
         key: Curve25519.Signing.PublicKey? = PackSignature.velix) {
        self.root = root
        self.downloader = downloader
        self.key = key
    }

    /// The release folders to try, in order: the manifest's own, then `<mirror><tag>/` for each mirror.
    static func folders(manifest: URL, mirrors: [URL]) -> [URL] {
        let own = manifest.deletingLastPathComponent()
        let tag = own.lastPathComponent
        var out = [own]
        for m in mirrors {
            let f = m.appending(path: tag, directoryHint: .isDirectory)
            if !out.contains(where: { $0.absoluteString.trimmingSuffix("/") == f.absoluteString.trimmingSuffix("/") }) {
                out.append(f)
            }
        }
        return out
    }

    /// Downloads `name` from the first folder that serves it; rethrows the last folder's error.
    private func download(_ name: String, from folders: [URL], to destination: URL,
                          progress: @escaping @Sendable (Int64) -> Void) async throws {
        var last: Error = URLError(.badURL)
        for folder in folders {
            do {
                try await downloader.download(folder.appending(path: name), to: destination, progress: progress)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw error }
                last = error
            }
        }
        throw last
    }

    /// - Parameters:
    ///   - manifest: URL of `manifest.json` (release download URL); its signature is `manifest.json.sig` beside it.
    ///   - mirrors: other hosts of the same releases (the index's `mirrors`), tried after the manifest's own folder.
    @discardableResult
    ///   - skip: roles to leave out (`[.basemap]`: routing only).
    func install(manifest manifestURL: URL, mirrors: [URL] = [], skip: Set<RegionPackManifest.File.Role> = [],
                 progress: @escaping @Sendable (Double) -> Void = { _ in })
        async throws -> InstalledRegionPack
    {
        let fm = FileManager.default
        let stagingRoot = root.appending(path: "staging", directoryHint: .isDirectory)
        try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        let folders = Self.folders(manifest: manifestURL, mirrors: mirrors)
        let id = UUID().uuidString
        let manifestFile = stagingRoot.appending(path: "manifest-\(id).json")
        let signatureFile = stagingRoot.appending(path: "manifest-\(id).json.sig")
        defer { try? fm.removeItem(at: manifestFile); try? fm.removeItem(at: signatureFile) }
        try await download(manifestURL.lastPathComponent, from: folders, to: manifestFile) { _ in }
        let manifestData = try Data(contentsOf: manifestFile)
        let signature = try? await {
            try await download(manifestURL.lastPathComponent + ".sig", from: folders, to: signatureFile) { _ in }
            return try Data(contentsOf: signatureFile)
        }()
        guard let signature, PackSignature.verify(manifestData, signature: signature, key: key) else {
            throw RegionPackError.unsigned(manifestURL.lastPathComponent)
        }
        let manifest = try RegionPackManifest.decode(manifestData)
        // Staging for this version only: leftovers of other versions can't be resumed.
        for old in (try? fm.contentsOfDirectory(at: stagingRoot, includingPropertiesForKeys: nil)) ?? []
        where old.lastPathComponent != manifest.release && !old.lastPathComponent.hasPrefix("manifest-") {
            try? fm.removeItem(at: old)
        }
        let staging = stagingRoot.appending(path: manifest.release, directoryHint: .isDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        let stagedManifest = staging.appending(path: "manifest.json")
        try? fm.removeItem(at: stagedManifest)
        try fm.copyItem(at: manifestFile, to: stagedManifest)
        let stagedSignature = staging.appending(path: "manifest.json.sig")
        try? fm.removeItem(at: stagedSignature)
        try signature.write(to: stagedSignature)

        let wanted = manifest.files.filter { !skip.contains($0.role) }
        let total = Double(max(wanted.reduce(0) { $0 + $1.bytes }, 1))
        var done: Int64 = 0
        let previous = Self.current(root: root)
        for file in wanted {
            let unpacked = staging.appending(path: file.name)
            if (try? Self.verify(unpacked, bytes: file.unpackedBytes, sha256: file.unpackedSha256, label: file.name)) != nil {
                done += file.bytes                       // finished by an earlier attempt
                progress(Double(done) / total)
                continue
            }
            if let previous, Self.reuse(file, from: previous, to: unpacked) {
                done += file.bytes                       // the installed version holds the same bytes
                progress(Double(done) / total)
                continue
            }
            let asset = staging.appending(path: file.asset)
            let before = done
            // Already here: a background download finished it while Velix was suspended, or an unpack was cut short.
            if (try? Self.verify(asset, bytes: file.bytes, sha256: file.sha256, label: file.asset)) == nil {
                try await download(file.asset, from: folders, to: asset) { bytes in
                    progress(Double(before + bytes) / total)
                }
            }
            done += file.bytes
            do {
                try Self.verify(asset, bytes: file.bytes, sha256: file.sha256, label: file.asset)
            } catch {
                try? fm.removeItem(at: asset)            // corrupt: never resume from it
                throw error
            }
            try Self.decompressXZ(asset, to: unpacked)
            try fm.removeItem(at: asset)
            try Self.verify(unpacked, bytes: file.unpackedBytes, sha256: file.unpackedSha256, label: file.name)
        }
        let versions = root.appending(path: "versions", directoryHint: .isDirectory)
        try fm.createDirectory(at: versions, withIntermediateDirectories: true)
        let target = versions.appending(path: manifest.release, directoryHint: .isDirectory)
        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
        try fm.moveItem(at: staging, to: target)
        try Self.writeCurrent(manifest.release, root: root)
        if let previous, previous.directory.standardizedFileURL != target.standardizedFileURL {
            try? fm.removeItem(at: previous.directory)
        }
        progress(1)
        return InstalledRegionPack(directory: target, manifest: manifest)
    }

    /// Copies the installed version's file when its manifest lists the same bytes and the file on disk has their size
    /// (it was checked when installed). A copy on APFS is a clone: no second copy of the bytes.
    private static func reuse(_ file: RegionPackManifest.File, from installed: InstalledRegionPack, to destination: URL) -> Bool {
        guard let old = installed.manifest.files.first(where: { $0.name == file.name }),
              old.unpackedSha256 == file.unpackedSha256, old.unpackedBytes == file.unpackedBytes else { return false }
        let source = installed.directory.appending(path: file.name)
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        guard size == file.unpackedBytes else { return false }
        try? FileManager.default.removeItem(at: destination)
        return (try? FileManager.default.copyItem(at: source, to: destination)) != nil
    }

    /// Removes the installed version's offline map (You → Offline map, the map switch off). The manifest keeps listing
    /// it; the map then comes online. Returns whether there was one to remove.
    @discardableResult
    static func removeMap(root: URL) -> Bool {
        guard let installed = current(root: root), installed.hasMap, let url = try? installed.file(.basemap) else { return false }
        return (try? FileManager.default.removeItem(at: url)) != nil
    }

    /// The installed pack `current` points to, if any.
    static func current(root: URL = RegionPack.root(RegionPack.active)) -> InstalledRegionPack? {
        guard let version = try? String(contentsOf: root.appending(path: "current"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !version.isEmpty
        else { return nil }
        let dir = root.appending(path: "versions").appending(path: version, directoryHint: .isDirectory)
        guard let data = try? Data(contentsOf: dir.appending(path: "manifest.json")),
              let manifest = try? RegionPackManifest.decode(data)
        else { return nil }
        return InstalledRegionPack(directory: dir, manifest: manifest)
    }

    /// Atomic: write a temp file, then replace `current` in one rename.
    private static func writeCurrent(_ version: String, root: URL) throws {
        let tmp = root.appending(path: "current.\(UUID().uuidString)")
        try Data(version.utf8).write(to: tmp)
        let current = root.appending(path: "current")
        if FileManager.default.fileExists(atPath: current.path) {
            _ = try FileManager.default.replaceItemAt(current, withItemAt: tmp)
        } else {
            try FileManager.default.moveItem(at: tmp, to: current)
        }
    }

    private static func verify(_ url: URL, bytes: Int64, sha256 expected: String, label: String) throws {
        let size = (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? -1
        guard size == bytes else { throw RegionPackError.sizeMismatch(label) }
        guard try sha256Hex(url) == expected else { throw RegionPackError.checksumMismatch(label) }
    }

    static func sha256Hex(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: xz (Compression framework: COMPRESSION_LZMA reads and writes the xz container)

    /// Streams `source` (.xz) into `destination` without holding the file in memory.
    static func decompressXZ(_ source: URL, to destination: URL) throws {
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let input = try FileHandle(forReadingFrom: source)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? input.close(); try? output.close() }
        var failed = false
        let filter = try OutputFilter(.decompress, using: .lzma) { data in
            if let data { do { try output.write(contentsOf: data) } catch { failed = true } }
        }
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
            try filter.write(chunk)
        }
        try filter.finalize()
        if failed { throw RegionPackError.decompression(source.lastPathComponent) }
    }

    /// Used by tests to build fixtures with the same codec the app reads.
    static func compressXZ(_ data: Data) throws -> Data {
        var out = Data()
        let filter = try OutputFilter(.compress, using: .lzma) { chunk in if let chunk { out.append(chunk) } }
        try filter.write(data)
        try filter.finalize()
        return out
    }
}

private extension String {
    func trimmingSuffix(_ suffix: String) -> String { hasSuffix(suffix) ? String(dropLast(suffix.count)) : self }
}
