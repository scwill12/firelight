import Foundation

/// Puts files on an X4 Pro over its own web server.
///
/// The reader's File Transfer mode serves a small HTTP API on port 80
/// (`docs/webserver-endpoints.md` in the firmware). Firelight only needs two
/// calls: `GET /api/status` to find out it is talking to the right device, and
/// `POST /upload` to send the book and its alignment map. Wi-Fi is used for
/// nothing else; the live sync is Bluetooth.
public struct X4Uploader: Sendable {
    public enum Failure: Error, Equatable {
        /// The host is not a plain host name or address.
        case invalidHost(String)
        /// Nothing answered: File Transfer is not running, or this is not the reader's network.
        case unreachable
        /// Something answered, but it is not CrossPoint firmware.
        case notACrossPoint
        /// The reader refused the file, with the reason it gave.
        case rejected(status: Int, message: String)
        case unreadableFile
    }

    public struct Status: Sendable, Equatable, Decodable {
        public let version: String?
        public let firmwareFamily: String?
        public let ip: String?
        public let device: String?
        public let freeHeap: Int?
    }

    /// The name devices are given by default: what the firmware advertises over mDNS.
    public static let defaultHost = "crosspoint.local"
    public static let mapExtension = "align"

    public let host: String
    private let session: URLSession

    /// - Throws: `Failure.invalidHost` for anything that is not letters, digits, dots, hyphens and colons.
    public init(host: String, session: URLSession = .shared) throws {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-:")
        guard !trimmed.isEmpty, trimmed.unicodeScalars.allSatisfy(allowed.contains) else {
            throw Failure.invalidHost(host)
        }
        self.host = trimmed
        self.session = session
    }

    // MARK: - Status

    public func status() async throws -> Status {
        var request = URLRequest(url: try url(path: "/api/status"))
        request.timeoutInterval = 6
        let (data, response) = try await send { try await session.data(for: request) }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let status = try? JSONDecoder().decode(Status.self, from: data),
              status.firmwareFamily == "crosspoint"
        else { throw Failure.notACrossPoint }
        return status
    }

    // MARK: - Upload

    /// Sends one file into `directory` on the SD card.
    ///
    /// - Parameters:
    ///   - name: the file name on the card; use `fileName(for:extension:)`.
    ///   - overwrite: replace a file already there. The reader writes to a
    ///     temporary name first, so a failed upload keeps the old file.
    ///   - progress: 0...1 as bytes leave the phone. Called on an arbitrary queue.
    public func upload(
        _ file: URL,
        as name: String,
        directory: String = "/Books",
        overwrite: Bool = true,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        let body = try Self.multipartBody(for: file, fileName: name)
        defer { try? FileManager.default.removeItem(at: body.url) }

        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.path = "/upload"
        components.queryItems = [
            URLQueryItem(name: "path", value: directory),
            URLQueryItem(name: "overwrite", value: overwrite ? "1" : "0"),
        ]
        guard let url = components.url else { throw Failure.invalidHost(host) }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("multipart/form-data; boundary=\(body.boundary)", forHTTPHeaderField: "Content-Type")

        let delegate = ProgressDelegate(progress)
        let (data, response) = try await send {
            try await session.upload(for: request, fromFile: body.url, delegate: delegate)
        }
        guard let http = response as? HTTPURLResponse else { throw Failure.unreachable }
        guard (200..<300).contains(http.statusCode) else {
            throw Failure.rejected(status: http.statusCode, message: String(decoding: data.prefix(200), as: UTF8.self))
        }
        progress?(1)
    }

    /// A name the card will accept: the title with anything outside letters,
    /// digits, spaces and a few marks removed, then the extension.
    public static func fileName(for title: String, extension fileExtension: String) -> String {
        let allowed = CharacterSet.letters.union(.decimalDigits).union(CharacterSet(charactersIn: " -_.()'"))
        var stem = String(title.unicodeScalars.filter(allowed.contains).map(Character.init))
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        while stem.contains("..") { stem = stem.replacingOccurrences(of: "..", with: ".") }
        if stem.isEmpty { stem = "Book" }
        // FAT names are limited, and a long title leaves room for the extension.
        if stem.count > 80 { stem = String(stem.prefix(80)).trimmingCharacters(in: .whitespaces) }
        return "\(stem).\(fileExtension)"
    }

    // MARK: - Plumbing

    private func url(path: String) throws -> URL {
        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.path = path
        guard let url = components.url else { throw Failure.invalidHost(host) }
        return url
    }

    private func send<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch let error as Failure {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Failure.unreachable
        }
    }

    struct MultipartBody {
        let url: URL
        let boundary: String
    }

    /// The whole request body in a temporary file, so a large EPUB is never held in memory.
    static func multipartBody(for file: URL, fileName: String) throws -> MultipartBody {
        let boundary = "FirelightBoundary-\(UUID().uuidString)"
        let bodyURL = FileManager.default.temporaryDirectory.appendingPathComponent("x4-upload-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: bodyURL.path(percentEncoded: false), contents: nil),
              let output = try? FileHandle(forWritingTo: bodyURL),
              let input = try? FileHandle(forReadingFrom: file)
        else { throw Failure.unreadableFile }
        defer {
            try? output.close()
            try? input.close()
        }

        // Quotes and line breaks would end the header early.
        let safeName = fileName.filter { $0 != "\"" && $0 != "\r" && $0 != "\n" }
        let head = "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\n"
            + "Content-Type: application/octet-stream\r\n\r\n"
        try output.write(contentsOf: Data(head.utf8))
        while let chunk = try input.read(upToCount: 64 * 1024), !chunk.isEmpty {
            try output.write(contentsOf: chunk)
        }
        try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
        return MultipartBody(url: bodyURL, boundary: boundary)
    }

    private final class ProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let report: (@Sendable (Double) -> Void)?
        init(_ report: (@Sendable (Double) -> Void)?) { self.report = report }

        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64
        ) {
            guard totalBytesExpectedToSend > 0 else { return }
            report?(min(Double(totalBytesSent) / Double(totalBytesExpectedToSend), 1))
        }
    }
}
