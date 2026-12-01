import Foundation

/// Talks to a transcription server the listener runs themselves, such as the
/// one in `tools/transcriber`. It only transcribes: the matching, the map and
/// the checking all stay on the phone.
///
/// The contract, in short: `PUT /jobs/{item}` queues a transcript, `GET
/// /jobs/{item}` says how far it has got, `GET /transcripts/{item}` returns
/// every word with its time in book time. Everything except `/health` needs
/// `Authorization: Bearer <token>`; the token is never put in a URL.
public struct TranscriberClient: Sendable {
    public enum Failure: Error, Equatable {
        /// Not an http or https address, or it carries a login or a query.
        case invalidURL(String)
        case unreachable
        case unauthorised
        case rejected(status: Int)
        /// The server answered with something that is not the contract.
        case malformed
        case jobFailed(String)
    }

    public struct Health: Sendable, Equatable, Decodable {
        public let ok: Bool
        public let model: String?
        public let device: String?
        public let backend: String?
        public let version: Int?
    }

    public struct JobStatus: Sendable, Equatable, Decodable {
        public enum State: String, Sendable, Equatable, Decodable {
            case queued, running, done, failed, unknown
        }

        public let state: State
        public let progress: Double?
        public let error: String?
    }

    private let baseURL: URL
    private let token: String
    private let session: URLSession

    /// - Throws: `Failure.invalidURL` unless `address` is a plain http(s) address.
    public init(address: String, token: String, session: URLSession = .shared) throws {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
        else { throw Failure.invalidURL(address) }
        self.baseURL = url
        self.token = token
        self.session = session
    }

    // MARK: - Calls

    public func health() async throws -> Health {
        let (data, status) = try await call("health", method: "GET", authorised: false, timeout: 8)
        guard status == 200, let health = try? JSONDecoder().decode(Health.self, from: data), health.ok else {
            throw Failure.malformed
        }
        return health
    }

    /// Asks for a transcript to be made. Asking again for one that is queued, running or done changes nothing.
    @discardableResult
    public func queue(itemID: String, sampled: Bool) async throws -> JobStatus {
        let (data, status) = try await call(
            "jobs/\(itemID)", method: "PUT", query: [URLQueryItem(name: "mode", value: sampled ? "sampled" : "full")],
            timeout: 15
        )
        guard status == 200 || status == 202, let job = try? JSONDecoder().decode(JobStatus.self, from: data) else {
            throw status == 200 || status == 202 ? Failure.malformed : Failure.rejected(status: status)
        }
        return job
    }

    /// Nil when the server has never heard of the item.
    public func status(itemID: String) async throws -> JobStatus? {
        let (data, status) = try await call("jobs/\(itemID)", method: "GET", timeout: 15)
        if status == 404 { return nil }
        guard status == 200, let job = try? JSONDecoder().decode(JobStatus.self, from: data) else {
            throw status == 200 ? Failure.malformed : Failure.rejected(status: status)
        }
        return job
    }

    /// Nil until the transcript is done.
    public func transcript(itemID: String) async throws -> RemoteTranscript? {
        let (data, status) = try await call("transcripts/\(itemID)", method: "GET", timeout: 120)
        if status == 404 { return nil }
        guard status == 200 else { throw Failure.rejected(status: status) }
        return try Self.decodeTranscript(data)
    }

    /// Queues a transcript if there is none, waits for it, and returns it.
    ///
    /// - Parameters:
    ///   - sampled: ask for listening to windows only, which is much quicker. A
    ///     whole-book transcript that already exists is used as it is.
    ///   - progress: 0 to 1, as the server reports it.
    public func waitForTranscript(
        itemID: String, sampled: Bool, pollEvery: Duration = .seconds(3), giveUpAfter: Duration = .seconds(4 * 3600),
        progress: @Sendable (Double) -> Void = { _ in }
    ) async throws -> RemoteTranscript {
        if let ready = try await transcript(itemID: itemID) { return ready }
        let deadline = ContinuousClock.now.advanced(by: giveUpAfter)
        var job = try await queue(itemID: itemID, sampled: sampled)
        while true {
            switch job.state {
            case .done:
                guard let ready = try await transcript(itemID: itemID) else { throw Failure.malformed }
                return ready
            case .failed:
                throw Failure.jobFailed(job.error ?? "")
            case .queued, .running, .unknown:
                // A job that never leaves the queue must not hold the phone forever.
                guard ContinuousClock.now < deadline else { throw Failure.jobFailed("timed out") }
                progress(min(max(job.progress ?? 0, 0), 1))
                try await Task.sleep(for: pollEvery)
                try Task.checkCancellation()
                // `??` cannot await, so the second call is made only when the first found nothing.
                if let current = try await status(itemID: itemID) {
                    job = current
                } else {
                    job = try await queue(itemID: itemID, sampled: sampled)
                }
            }
        }
    }

    // MARK: - Transcript

    private struct Row: Decodable {
        let word: String
        let startMs: UInt32

        init(from decoder: Decoder) throws {
            var container = try decoder.unkeyedContainer()
            word = try container.decode(String.self)
            startMs = try container.decode(UInt32.self)
        }
    }

    private struct Payload: Decodable {
        let version: Int
        let words: [Row]
        let windows: [[UInt32]]?
    }

    static func decodeTranscript(_ data: Data) throws -> RemoteTranscript {
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data), payload.version == 1 else {
            throw Failure.malformed
        }
        let words = payload.words.map { TimedWord(text: $0.word, startMs: $0.startMs) }
        let windows = payload.windows?.compactMap { pair -> AlignmentVerifier.Clip? in
            pair.count == 2 ? AlignmentVerifier.Clip(startMs: pair[0], lengthMs: pair[1]) : nil
        }
        return RemoteTranscript(words: words, windows: windows)
    }

    // MARK: - Plumbing

    private func call(
        _ path: String, method: String, query: [URLQueryItem] = [], authorised: Bool = true, timeout: TimeInterval
    ) async throws -> (Data, Int) {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        if !query.isEmpty { components?.queryItems = query }
        guard let url = components?.url else { throw Failure.invalidURL(path) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        if authorised { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw Failure.unreachable }
            if http.statusCode == 401 { throw Failure.unauthorised }
            return (data, http.statusCode)
        } catch let failure as Failure {
            throw failure
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw Failure.unreachable
        }
    }
}
