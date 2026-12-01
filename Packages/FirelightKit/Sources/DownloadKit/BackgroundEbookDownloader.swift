import Foundation
import Persistence


/// Fetches an ebook in a way that survives the phone locking.
///
/// A background `URLSession`, like the audiobook downloader, so a book that is half downloaded when
/// the app is suspended still arrives. Each task remembers where its file belongs
/// (`taskDescription`), so if the system relaunches the app to finish the job the file is put in place
/// even though nothing is waiting for it. Callers that are still waiting are resumed as well.
public final class BackgroundEbookDownloader: NSObject, @unchecked Sendable {
    public static let sessionIdentifier = "com.colewilliams.firelight.ebooks"

    public enum Failure: Error, Equatable {
        /// The server answered with something other than the book.
        case badResponse(status: Int)
        /// What arrived was empty, or could not be put where it belongs.
        case unusableFile
        case interrupted
    }

    private let lock = NSLock()
    /// Callers waiting on a task, by task identifier. Gone after a relaunch, which is fine: the file is still placed.
    private var waiters: [Int: [UUID: CheckedContinuation<URL, Error>]] = [:]
    /// Called when the system hands control back after a background transfer.
    public var backgroundCompletionHandler: (@Sendable () -> Void)?

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        configuration.sharedContainerIdentifier = AppGroup.identifier
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    public override init() { super.init() }

    /// Reattaches to whatever was in flight, so the system's callbacks have somewhere to go. Call when
    /// the system wakes the app for this session.
    public func reattach() async {
        _ = await session.allTasks
    }

    /// Downloads `request` to `destination` and returns it. If the same file is already being
    /// downloaded, waits for that one instead of starting another.
    public func fetch(_ request: URLRequest, to destination: URL) async throws -> URL {
        let key = destination.path(percentEncoded: false)
        let tasks = await session.allTasks
        let existing = tasks.first { $0.taskDescription == key && $0.state == .running }
        let waiter = UUID()
        // The identifier of the task this caller waits on, known once it has been chosen below.
        let chosen = LockedBox<Int?>(nil)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                let task: URLSessionTask
                if let existing {
                    task = existing
                } else {
                    let new = session.downloadTask(with: request)
                    new.taskDescription = key
                    task = new
                }
                chosen.value = task.taskIdentifier
                lock.withLock { waiters[task.taskIdentifier, default: [:]][waiter] = continuation }
                if existing == nil { task.resume() }
            }
        } onCancel: { [weak self] in
            // Only this caller stops waiting; a download already under way is left to finish and be put in place.
            guard let self, let id = chosen.value else { return }
            let continuation = lock.withLock { waiters[id]?.removeValue(forKey: waiter) }
            continuation?.resume(throwing: CancellationError())
        }
    }

    /// Puts a finished download where it belongs. The system deletes the temporary file the moment
    /// the delegate returns, so this has to be done there and then. Pure of any session, so it can be
    /// tested.
    static func install(from location: URL, to destination: URL, status: Int?) throws {
        if let status, status != 200 { throw Failure.badResponse(status: status) }
        let size = (try? FileManager.default.attributesOfItem(atPath: location.path(percentEncoded: false))[.size] as? Int64) ?? 0
        guard size > 0 else { throw Failure.unusableFile }
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        // Replace atomically: a half-written book must never be mistaken for a whole one.
        if FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: location)
        } else {
            try FileManager.default.moveItem(at: location, to: destination)
        }
    }

    private func finish(_ taskID: Int, _ result: Result<URL, Error>) {
        let continuations = lock.withLock { () -> [CheckedContinuation<URL, Error>] in
            defer { waiters[taskID] = nil }
            return Array((waiters[taskID] ?? [:]).values)
        }
        for continuation in continuations { continuation.resume(with: result) }
    }
}

extension BackgroundEbookDownloader: URLSessionDownloadDelegate {
    public func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL
    ) {
        guard let path = downloadTask.taskDescription else {
            finish(downloadTask.taskIdentifier, .failure(Failure.unusableFile))
            return
        }
        let destination = URL(fileURLWithPath: path)
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode
        do {
            try Self.install(from: location, to: destination, status: status)
            finish(downloadTask.taskIdentifier, .success(destination))
        } catch {
            finish(downloadTask.taskIdentifier, .failure(error))
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        // A finished download was handled above; this is for one that did not finish.
        guard let error else { return }
        finish(task.taskIdentifier, .failure((error as? URLError)?.code == .cancelled ? CancellationError() : error))
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        backgroundCompletionHandler?()
    }
}

/// A value shared between a task and its cancellation handler.
private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
