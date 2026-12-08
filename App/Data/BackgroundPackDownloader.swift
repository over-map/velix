import Foundation

/// Pack files through one background URLSession (Filippo, 8 Dec: updates should finish with the phone locked). iOS
/// carries a download on while Velix is suspended; a file that finishes meanwhile lands at its destination (kept in
/// the task's description), where the installer finds it verified and skips the download.
/// In the foreground it behaves as ``URLSessionPackDownloader``: byte progress, and `<destination>.resume` when a
/// download stops (Cancel, a lost connection), tried first next time and dropped if the link behind it expired.
final class BackgroundPackDownloader: NSObject, PackDownloading, URLSessionDownloadDelegate, @unchecked Sendable {
    static let identifier = "io.github.over-map.velix.packs"
    /// One session per identifier and process: built at launch, so iOS can hand it the events of an earlier run.
    static let shared = BackgroundPackDownloader()

    private struct Waiter {
        let continuation: CheckedContinuation<Void, Error>
        let progress: @Sendable (Int64) -> Void
    }

    private let lock = NSLock()
    private var waiting: [Int: Waiter] = [:]
    /// What `didFinishDownloadingTo` made of a task's file (nil: in place), until the task completes.
    private var placed: [Int: Error?] = [:]
    private var finishedEvents: (() -> Void)?
    private var session: URLSession!

    override private init() {
        super.init()
        let c = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        c.isDiscretionary = false          // started in the foreground: now (iOS decides for ones started in the background)
        c.sessionSendsLaunchEvents = true  // wake Velix when a file is in, so the install goes on
        session = URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }

    /// The app delegate's `handleEventsForBackgroundURLSession`: called once this session's events are delivered.
    func handleEvents(_ completion: @escaping () -> Void) {
        lock.withLock { finishedEvents = completion }
    }

    func download(_ url: URL, to destination: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let resumeFile = URL(fileURLWithPath: destination.path + ".resume")
        // Still going from before (Velix was suspended or quit): wait for it rather than start it again.
        if let running = await runningTask(to: destination) {
            return try await wait(running, to: destination, resumeFile: resumeFile, progress: progress)
        }
        if let data = try? Data(contentsOf: resumeFile) {
            try? FileManager.default.removeItem(at: resumeFile)
            do {
                return try await wait(session.downloadTask(withResumeData: data), to: destination, resumeFile: resumeFile,
                                      progress: progress)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw error
            } catch {
                // An expired signed link behind the resume data (4 Dec): start over from the asset's own address.
                try? FileManager.default.removeItem(at: resumeFile)
            }
        }
        try await wait(session.downloadTask(with: url), to: destination, resumeFile: resumeFile, progress: progress)
    }

    private func runningTask(to destination: URL) async -> URLSessionDownloadTask? {
        let key = Self.describe(destination)
        return await session.allTasks.lazy
            .compactMap { $0 as? URLSessionDownloadTask }
            .first { $0.taskDescription == key && ($0.state == .running || $0.state == .suspended) }
    }

    private func wait(_ task: URLSessionDownloadTask, to destination: URL, resumeFile: URL,
                      progress: @escaping @Sendable (Int64) -> Void) async throws {
        task.taskDescription = Self.describe(destination)
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                    lock.withLock { waiting[task.taskIdentifier] = Waiter(continuation: c, progress: progress) }
                    task.resume()
                }
            } onCancel: {
                // Cancel in You → Offline map, or the update giving way: keep what came, so the next try resumes.
                task.cancel(byProducingResumeData: { data in try? data?.write(to: resumeFile) })
            }
        } catch {
            if let data = (error as? URLError)?.downloadTaskResumeData { try? data.write(to: resumeFile) }
            throw error
        }
    }

    // MARK: Where a file goes

    /// The destination as the task keeps it: relative to the app's home, which can move between installs.
    static func describe(_ destination: URL, home: String = NSHomeDirectory()) -> String {
        let path = destination.standardizedFileURL.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    static func destination(of description: String?, home: String = NSHomeDirectory()) -> URL? {
        guard let description, !description.isEmpty else { return nil }
        return URL(fileURLWithPath: description.hasPrefix("~/") ? home + description.dropFirst() : description)
    }

    /// Moves a finished download to its destination (the system deletes `location` once the delegate returns).
    /// An error page is never kept.
    static func place(_ location: URL, response: URLResponse?, description: String?, home: String = NSHomeDirectory()) -> Error? {
        let fm = FileManager.default
        guard let destination = destination(of: description, home: home) else { return URLError(.cannotCreateFile) }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            return URLError(.badServerResponse)
        }
        do {
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: destination)
            try fm.moveItem(at: location, to: destination)
            return nil
        } catch {
            return error
        }
    }

    // MARK: URLSessionDownloadDelegate

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite _: Int64) {
        let w = lock.withLock { waiting[downloadTask.taskIdentifier] }
        w?.progress(totalBytesWritten)
    }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let outcome = Self.place(location, response: downloadTask.response, description: downloadTask.taskDescription)
        lock.withLock { placed[downloadTask.taskIdentifier] = .some(outcome) }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (waiter, outcome) = lock.withLock {
            (waiting.removeValue(forKey: task.taskIdentifier), placed.removeValue(forKey: task.taskIdentifier))
        }
        guard let waiter else {
            // Nobody waits (an earlier run): keep resume data where the next try looks for it.
            if let data = (error as? URLError)?.downloadTaskResumeData,
               let destination = Self.destination(of: task.taskDescription) {
                try? data.write(to: URL(fileURLWithPath: destination.path + ".resume"))
            }
            return
        }
        if let error { waiter.continuation.resume(throwing: error) }
        else if let outcome, let failure = outcome { waiter.continuation.resume(throwing: failure) }
        else if outcome == nil { waiter.continuation.resume(throwing: URLError(.cannotCreateFile)) }
        else { waiter.continuation.resume() }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let done = lock.withLock { () -> (() -> Void)? in defer { finishedEvents = nil }; return finishedEvents }
        if let done { DispatchQueue.main.async(execute: done) }
    }
}
