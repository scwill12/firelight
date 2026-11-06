import Foundation

/// One book or audiobook the listener put on the device.
public struct LocalItem: Sendable, Hashable, Codable, Identifiable {
    public struct Track: Sendable, Hashable, Codable {
        /// An opaque id for the file, used in URLs instead of its name.
        public var ino: String
        public var fileName: String
        public var title: String
        public var duration: TimeInterval
        /// Where this file starts in book time.
        public var offset: TimeInterval
        public var size: Int64
        public var mimeType: String
    }

    public struct Chapter: Sendable, Hashable, Codable {
        public var title: String
        public var start: TimeInterval
        public var end: TimeInterval
    }

    public struct Ebook: Sendable, Hashable, Codable {
        public var ino: String
        public var fileName: String
        /// `epub`, `pdf`, `cbz`, `cbr`, `mobi`…
        public var format: String
        public var size: Int64
    }

    public struct Progress: Sendable, Hashable, Codable {
        public var currentTime: TimeInterval
        public var duration: TimeInterval
        public var isFinished: Bool
        public var ebookLocation: String?
        public var ebookProgress: Double?
        public var lastUpdate: Date
        public var startedAt: Date
        public var finishedAt: Date?

        /// 0...1.
        public var fraction: Double {
            if isFinished { return 1 }
            if let ebookProgress, duration <= 0 { return min(max(ebookProgress, 0), 1) }
            guard duration > 0 else { return 0 }
            return min(max(currentTime / duration, 0), 1)
        }
    }

    public struct Bookmark: Sendable, Hashable, Codable {
        public var time: TimeInterval
        public var title: String
        public var createdAt: Date
    }

    public let id: String
    public var title: String
    public var author: String?
    public var narrator: String?
    public var summary: String?
    public var addedAt: Date
    public var tracks: [Track]
    public var chapters: [Chapter]
    public var ebook: Ebook?
    /// File name of the cover inside the item's folder.
    public var coverFileName: String?
    public var progress: Progress?
    public var bookmarks: [Bookmark]

    public init(
        id: String = "dev-" + UUID().uuidString.lowercased(),
        title: String, author: String? = nil, narrator: String? = nil, summary: String? = nil,
        addedAt: Date = .now, tracks: [Track] = [], chapters: [Chapter] = [],
        ebook: Ebook? = nil, coverFileName: String? = nil,
        progress: Progress? = nil, bookmarks: [Bookmark] = []
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.narrator = narrator
        self.summary = summary
        self.addedAt = addedAt
        self.tracks = tracks
        self.chapters = chapters
        self.ebook = ebook
        self.coverFileName = coverFileName
        self.progress = progress
        self.bookmarks = bookmarks
    }

    public var duration: TimeInterval { tracks.last.map { $0.offset + $0.duration } ?? 0 }
    public var hasAudio: Bool { !tracks.isEmpty }
    public var sizeBytes: Int64 { tracks.reduce(0) { $0 + $1.size } + (ebook?.size ?? 0) }
}

/// The on-device catalogue and the files behind it.
///
/// Layout, inside `directory`:
///
///     catalogue.json            every item, as JSON
///     items/<id>/<file>         the audio, ebook and cover files
///
/// Guarded by a lock rather than an actor because a `URLProtocol` answers
/// synchronously and cannot await. Every method is short: a dictionary
/// operation and, for a change, one atomic file write.
public final class LocalLibrary: @unchecked Sendable {
    public let directory: URL
    private let lock = NSLock()
    private var items: [LocalItem] = []
    /// Open playback sessions, by id, so a sync can find its book.
    private var sessions: [String: String] = [:]

    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: itemsDirectory, withIntermediateDirectories: true)
        items = Self.read(from: catalogueURL)
    }

    private var catalogueURL: URL { directory.appendingPathComponent("catalogue.json") }
    private var itemsDirectory: URL { directory.appendingPathComponent("items", isDirectory: true) }

    public func folder(forItemID id: String) -> URL {
        itemsDirectory.appendingPathComponent(id, isDirectory: true)
    }

    // MARK: - Reading

    public func allItems() -> [LocalItem] {
        lock.withLock { items }.sorted { $0.addedAt > $1.addedAt }
    }

    public func item(id: String) -> LocalItem? {
        lock.withLock { items.first { $0.id == id } }
    }

    public var isEmpty: Bool { lock.withLock { items.isEmpty } }
    public var count: Int { lock.withLock { items.count } }
    public var totalBytes: Int64 { lock.withLock { items.reduce(0) { $0 + $1.sizeBytes } } }

    /// The file behind an `ino`, whether it is an audio track or the ebook.
    public func fileURL(itemID: String, ino: String) -> URL? {
        guard let item = item(id: itemID) else { return nil }
        if let track = item.tracks.first(where: { $0.ino == ino }) {
            return folder(forItemID: itemID).appendingPathComponent(track.fileName)
        }
        if let ebook = item.ebook, ebook.ino == ino {
            return folder(forItemID: itemID).appendingPathComponent(ebook.fileName)
        }
        return nil
    }

    public func ebookURL(itemID: String) -> URL? {
        guard let ebook = item(id: itemID)?.ebook else { return nil }
        return folder(forItemID: itemID).appendingPathComponent(ebook.fileName)
    }

    public func coverURL(itemID: String) -> URL? {
        guard let name = item(id: itemID)?.coverFileName else { return nil }
        return folder(forItemID: itemID).appendingPathComponent(name)
    }

    /// The audio, as files on disk with their place in book time.
    public func audioTracks(forItemID id: String) -> [(url: URL, offset: TimeInterval, duration: TimeInterval)] {
        guard let item = item(id: id) else { return [] }
        let folder = folder(forItemID: id)
        return item.tracks.map { (folder.appendingPathComponent($0.fileName), $0.offset, $0.duration) }
    }

    // MARK: - Changing

    public func add(_ item: LocalItem) throws {
        try lock.withLock {
            items.removeAll { $0.id == item.id }
            items.append(item)
            try save()
        }
    }

    /// Deletes the item and every file of it.
    public func remove(id: String) throws {
        try lock.withLock {
            items.removeAll { $0.id == id }
            try save()
        }
        try? FileManager.default.removeItem(at: folder(forItemID: id))
    }

    @discardableResult
    public func update(id: String, _ change: (inout LocalItem) -> Void) -> Bool {
        lock.withLock {
            guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
            change(&items[index])
            try? save()
            return true
        }
    }

    /// True when a file with this name and size is already in the library, so
    /// importing the same file twice does not make two books.
    public func contains(fileName: String, size: Int64) -> Bool {
        lock.withLock {
            items.contains { item in
                item.tracks.contains { $0.fileName == fileName && $0.size == size }
                    || (item.ebook.map { $0.fileName == fileName && $0.size == size } ?? false)
            }
        }
    }

    // MARK: - Progress

    /// Writes a position. `lastUpdate` is "now": the library is the only
    /// writer, so there is nothing to reconcile against.
    public func recordProgress(
        itemID: String,
        currentTime: TimeInterval?,
        duration: TimeInterval?,
        isFinished: Bool?,
        ebookLocation: String?,
        ebookProgress: Double?,
        now: Date = .now
    ) {
        update(id: itemID) { item in
            var progress = item.progress ?? LocalItem.Progress(
                currentTime: 0, duration: item.duration, isFinished: false,
                ebookLocation: nil, ebookProgress: nil, lastUpdate: now, startedAt: now, finishedAt: nil
            )
            if let currentTime, currentTime.isFinite { progress.currentTime = max(0, currentTime) }
            if let duration, duration.isFinite, duration > 0 { progress.duration = duration }
            if let ebookLocation { progress.ebookLocation = ebookLocation }
            if let ebookProgress, ebookProgress.isFinite { progress.ebookProgress = min(max(ebookProgress, 0), 1) }
            if let isFinished {
                if isFinished, !progress.isFinished { progress.finishedAt = now }
                progress.isFinished = isFinished
            }
            progress.lastUpdate = now
            item.progress = progress
        }
    }

    // MARK: - Bookmarks

    public func allBookmarks() -> [(itemID: String, bookmark: LocalItem.Bookmark)] {
        lock.withLock { items.flatMap { item in item.bookmarks.map { (item.id, $0) } } }
    }

    public func setBookmark(itemID: String, time: TimeInterval, title: String, now: Date = .now) -> LocalItem.Bookmark? {
        var result: LocalItem.Bookmark?
        update(id: itemID) { item in
            let whole = time.rounded()
            if let index = item.bookmarks.firstIndex(where: { $0.time == whole }) {
                item.bookmarks[index].title = title
                result = item.bookmarks[index]
            } else {
                let bookmark = LocalItem.Bookmark(time: whole, title: title, createdAt: now)
                item.bookmarks.append(bookmark)
                result = bookmark
            }
        }
        return result
    }

    @discardableResult
    public func removeBookmark(itemID: String, time: TimeInterval) -> Bool {
        var removed = false
        update(id: itemID) { item in
            let before = item.bookmarks.count
            item.bookmarks.removeAll { $0.time == time.rounded() }
            removed = item.bookmarks.count < before
        }
        return removed
    }

    // MARK: - Sessions

    public func openSession(itemID: String) -> String {
        let id = "dev-session-" + UUID().uuidString.lowercased()
        lock.withLock { sessions[id] = itemID }
        return id
    }

    public func itemID(forSession id: String) -> String? {
        lock.withLock { sessions[id] }
    }

    public func closeSession(id: String) {
        lock.withLock { sessions[id] = nil }
    }

    // MARK: - Persistence

    private func save() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let data = try encoder.encode(items)
        // Written to a temporary name and swapped in, so a crash mid-write
        // leaves the previous catalogue rather than half of a new one.
        let temporary = directory.appendingPathComponent("catalogue.json.tmp")
        try data.write(to: temporary, options: .atomic)
        if FileManager.default.fileExists(atPath: catalogueURL.path) {
            _ = try FileManager.default.replaceItemAt(catalogueURL, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: catalogueURL)
        }
    }

    private static func read(from url: URL) -> [LocalItem] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        if let items = try? decoder.decode([LocalItem].self, from: data) { return items }

        // A catalogue that will not decode must not be quietly replaced by an
        // empty one the next time something is saved: the files are still on
        // disk and the listener's library is recoverable. Move it aside.
        let stamp = Int(Date.now.timeIntervalSince1970)
        let aside = url.deletingLastPathComponent().appendingPathComponent("catalogue.unreadable-\(stamp).json")
        try? FileManager.default.moveItem(at: url, to: aside)
        return []
    }
}
