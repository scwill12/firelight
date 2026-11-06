import Foundation

/// Answers the Audiobookshelf API for the on-device library.
///
/// Registered in the app's `URLSession` configuration, it claims requests to
/// `DeviceLibrary.host` and nothing else. Everything the app sends — the
/// login it uses to feel like any other server, library listings, play
/// sessions, progress, bookmarks, an ebook download — is answered from the
/// catalogue on disk.
public final class DeviceLibraryURLProtocol: URLProtocol, @unchecked Sendable {
    public override class func canInit(with request: URLRequest) -> Bool {
        guard let url = request.url else { return false }
        return DeviceLibrary.isDeviceLibrary(url: url)
    }

    public override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    public override func startLoading() {
        let result = Self.respond(to: request)
        let response = HTTPURLResponse(
            url: request.url ?? DeviceLibrary.baseURL,
            statusCode: result.status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": result.contentType]
        )
        if let response {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: result.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    public override func stopLoading() {}

    struct Result {
        var status: Int
        var body: Data
        var contentType = "application/json"

        static func json(_ body: Data, status: Int = 200) -> Result { Result(status: status, body: body) }
        static func empty(status: Int) -> Result { Result(status: status, body: Data()) }
    }

    // MARK: - Routing

    static func respond(to request: URLRequest) -> Result {
        guard let url = request.url else { return .empty(status: 400) }
        let method = request.httpMethod ?? "GET"
        let path = url.path()
        let body = bodyData(of: request)

        guard let library = DeviceLibraryRegistry.library(forHost: url.host()) else { return .empty(status: 503) }

        switch (method, path) {
        case ("GET", "/status"): return .json(DevicePayloads.status)
        case ("GET", "/ping"): return .json(DevicePayloads.ping)
        case ("POST", "/login"), ("POST", "/auth/refresh"): return .json(DevicePayloads.login(library: library))
        case ("POST", "/logout"): return .json(DevicePayloads.success)
        case ("GET", "/api/me"): return .json(DevicePayloads.me(library: library))
        case ("GET", "/api/libraries"): return .json(DevicePayloads.libraries)
        case ("GET", "/api/me/bookmarks"): return .json(DevicePayloads.bookmarks(library.allBookmarks()))
        case ("POST", "/api/session/local"):
            applyLocalSession(json(body), to: library)
            return .json(DevicePayloads.success)
        case ("POST", "/api/session/local-all"):
            (json(body)?["sessions"] as? [[String: Any]] ?? []).forEach { applyLocalSession($0, to: library) }
            return .json(DevicePayloads.success)
        default:
            return routeWithParameters(method: method, path: path, body: body, library: library)
        }
    }

    private static func routeWithParameters(
        method: String, path: String, body: Data?, library: LocalLibrary
    ) -> Result {
        let parts = path.split(separator: "/").map(String.init)

        // /api/libraries/{id}/items, /search
        if parts.count == 4, parts[0] == "api", parts[1] == "libraries", method == "GET" {
            switch parts[3] {
            case "items": return .json(DevicePayloads.items(library: library))
            case "search": return .json(DevicePayloads.emptySearch())
            default: break
            }
        }

        // /api/me/bookmarks/{itemID}
        if parts.count == 4, parts[0...2] == ["api", "me", "bookmarks"], method == "GET" {
            return .json(DevicePayloads.bookmarks(library.allBookmarks().filter { $0.itemID == parts[3] }))
        }

        // /api/me/item/{itemID}/bookmark[/{time}]
        if parts.count >= 5, parts[0...2] == ["api", "me", "item"], parts[4] == "bookmark" {
            return bookmarkRoute(method: method, itemID: parts[3], timePart: parts.count > 5 ? parts[5] : nil,
                                 body: body, library: library)
        }

        // /api/me/progress/{itemID}  and  /api/me/progress/batch/update
        if parts.count >= 3, parts[0...2] == ["api", "me", "progress"], method == "PATCH" {
            if parts.count == 5, parts[3] == "batch" {
                let updates = (json(body)?["updates"] as? [[String: Any]]) ?? (try? JSONSerialization.jsonObject(with: body ?? Data()) as? [[String: Any]]) ?? []
                updates.forEach { apply(progress: $0, itemID: $0["libraryItemId"] as? String, to: library) }
                return .json(DevicePayloads.success)
            }
            if parts.count >= 4 {
                apply(progress: json(body) ?? [:], itemID: parts[3], to: library)
                return .json(DevicePayloads.success)
            }
        }

        // /api/session/{id}/sync|close
        if parts.count == 4, parts[0...1] == ["api", "session"], method == "POST" {
            let sessionID = parts[2]
            if let itemID = library.itemID(forSession: sessionID) {
                let payload = json(body) ?? [:]
                library.recordProgress(
                    itemID: itemID,
                    currentTime: number(payload["currentTime"]),
                    duration: number(payload["duration"]),
                    isFinished: nil, ebookLocation: nil, ebookProgress: nil
                )
                if parts[3] == "close" { library.closeSession(id: sessionID) }
            }
            return .json(DevicePayloads.success)
        }

        // /api/items/{id}[/play|/cover|/ebook[/{ino}]|/file/{ino}]
        if parts.count >= 3, parts[0...1] == ["api", "items"] {
            return itemRoute(method: method, itemID: parts[2], rest: Array(parts.dropFirst(3)), library: library)
        }

        // /device/{id}: the cover path the items advertise.
        if parts.count == 2, parts[0] == "device" {
            return coverResult(library: library, itemID: parts[1])
        }

        // Anything else the app might send — a session close for a session this
        // process never opened, a stats ping — is accepted. An error here would
        // surface as a failure banner over a working screen.
        return .json(DevicePayloads.success)
    }

    private static func itemRoute(method: String, itemID: String, rest: [String], library: LocalLibrary) -> Result {
        guard let item = library.item(id: itemID) else { return .empty(status: 404) }

        switch (method, rest.first) {
        case ("GET", nil):
            return .json(DevicePayloads.itemData(item))
        case ("POST", "play"):
            return .json(DevicePayloads.play(item, sessionID: library.openSession(itemID: itemID)))
        case ("GET", "cover"):
            return coverResult(library: library, itemID: itemID)
        case ("GET", "ebook"):
            let ino = rest.count > 1 ? rest[1] : item.ebook?.ino
            return fileResult(library: library, itemID: itemID, ino: ino)
        case ("GET", "file"):
            return fileResult(library: library, itemID: itemID, ino: rest.count > 1 ? rest[1] : nil)
        default:
            return .json(DevicePayloads.success)
        }
    }

    private static func coverResult(library: LocalLibrary, itemID: String) -> Result {
        guard let url = library.coverURL(itemID: itemID),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe)
        else { return .empty(status: 404) }
        let type = url.pathExtension.lowercased() == "png" ? "image/png" : "image/jpeg"
        return Result(status: 200, body: data, contentType: type)
    }

    private static func fileResult(library: LocalLibrary, itemID: String, ino: String?) -> Result {
        guard let ino, let url = library.fileURL(itemID: itemID, ino: ino),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe)
        else { return .empty(status: 404) }
        return Result(status: 200, body: data, contentType: "application/octet-stream")
    }

    private static func bookmarkRoute(
        method: String, itemID: String, timePart: String?, body: Data?, library: LocalLibrary
    ) -> Result {
        guard library.item(id: itemID) != nil else { return .empty(status: 404) }
        switch method {
        case "POST", "PATCH":
            let payload = json(body) ?? [:]
            guard let time = number(payload["time"]) else { return .empty(status: 400) }
            guard let title = payload["title"] as? String, !title.isEmpty else { return .empty(status: 400) }
            guard let bookmark = library.setBookmark(itemID: itemID, time: time, title: title) else {
                return .empty(status: 404)
            }
            return .json(DevicePayloads.bookmarkData(itemID: itemID, bookmark: bookmark))
        case "DELETE":
            guard let timePart, let time = Double(timePart) else { return .empty(status: 400) }
            return library.removeBookmark(itemID: itemID, time: time)
                ? Result(status: 200, body: Data())
                : .empty(status: 404)
        default:
            return .empty(status: 405)
        }
    }

    // MARK: - Writing back

    private static func apply(progress payload: [String: Any], itemID: String?, to library: LocalLibrary) {
        guard let itemID, library.item(id: itemID) != nil else { return }
        let source = (payload["data"] as? [String: Any]) ?? payload
        library.recordProgress(
            itemID: itemID,
            currentTime: number(source["currentTime"]),
            duration: number(source["duration"]),
            isFinished: source["isFinished"] as? Bool,
            ebookLocation: source["ebookLocation"] as? String,
            ebookProgress: number(source["ebookProgress"])
        )
    }

    private static func applyLocalSession(_ payload: [String: Any]?, to library: LocalLibrary) {
        guard let payload, let itemID = payload["libraryItemId"] as? String else { return }
        apply(progress: payload, itemID: itemID, to: library)
    }

    // MARK: - Helpers

    private static func json(_ data: Data?) -> [String: Any]? {
        guard let data, !data.isEmpty else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber, !(value is Bool) { return number.doubleValue }
        return nil
    }

    /// `URLSession` moves `httpBody` into `httpBodyStream` before a protocol
    /// sees the request, so both are read — the same trap `MockABSURLProtocol`
    /// documents.
    private static func bodyData(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
