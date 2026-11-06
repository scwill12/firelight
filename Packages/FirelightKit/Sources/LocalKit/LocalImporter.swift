@preconcurrency import AVFoundation
import Foundation

/// Putting files on the device library.
///
/// Planning — what kind of file this is, what a book should be called, which
/// audio files belong together — is pure and tested. Reading the files and
/// copying them is not, and is kept to the part that needs AVFoundation.
public struct LocalImporter: Sendable {
    public enum Kind: Sendable, Equatable {
        case audio
        case ebook(format: String)
    }

    /// What reading an ebook's own metadata yielded. Supplied by the caller,
    /// because the reader that understands EPUB lives higher up the stack.
    public struct EbookMetadata: Sendable {
        public var title: String?
        public var author: String?
        public var summary: String?
        public var cover: Data?

        public init(title: String? = nil, author: String? = nil, summary: String? = nil, cover: Data? = nil) {
            self.title = title
            self.author = author
            self.summary = summary
            self.cover = cover
        }
    }

    public typealias EbookReader = @Sendable (URL) async -> EbookMetadata?

    public struct Outcome: Sendable {
        public var added: [LocalItem] = []
        /// File names left out because they were already imported.
        public var skipped: [String] = []
        public var failed: [Failure] = []

        public struct Failure: Sendable, Equatable {
            public let fileName: String
            public let reason: String
        }
    }

    private let library: LocalLibrary
    private let ebookReader: EbookReader?

    public init(library: LocalLibrary, ebookReader: EbookReader? = nil) {
        self.library = library
        self.ebookReader = ebookReader
    }

    // MARK: - Pure planning

    static let audioExtensions: Set<String> = [
        "m4b", "m4a", "mp3", "aac", "flac", "wav", "aif", "aiff", "caf", "ogg", "opus",
    ]
    static let ebookExtensions: Set<String> = ["epub", "pdf", "cbz", "cbr", "mobi", "azw3", "azw"]

    public static func kind(of url: URL) -> Kind? {
        let ext = url.pathExtension.lowercased()
        if audioExtensions.contains(ext) { return .audio }
        if ebookExtensions.contains(ext) { return .ebook(format: ext) }
        return nil
    }

    static func mimeType(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "mp3": "audio/mpeg"
        case "m4a", "m4b", "aac": "audio/mp4"
        case "flac": "audio/flac"
        case "wav": "audio/wav"
        case "aif", "aiff": "audio/aiff"
        case "ogg", "opus": "audio/ogg"
        default: "application/octet-stream"
        }
    }

    /// A title from a file name: no extension, separators turned into spaces.
    static func title(fromFileName name: String) -> String {
        let base = (name as NSString).deletingPathExtension
        let spaced = base
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: ".", with: " ")
        let words = spaced.split(whereSeparator: \.isWhitespace)
        let cleaned = words.joined(separator: " ")
        return cleaned.isEmpty ? name : cleaned
    }

    /// The part of several file names they share, with the numbering and
    /// separators trimmed off the end: "Dune - 01", "Dune - 02" → "Dune".
    static func commonTitle(of names: [String]) -> String? {
        let titles = names.map(title(fromFileName:))
        guard var prefix = titles.first, titles.count > 1 else { return titles.first }
        for title in titles.dropFirst() {
            prefix = String(zip(prefix, title).prefix { $0 == $1 }.map(\.0))
        }
        let trimmed = prefix.trimmingCharacters(in: CharacterSet.whitespaces.union(.punctuationCharacters).union(.decimalDigits))
        // A prefix of one or two letters is coincidence, not a title.
        return trimmed.count >= 3 ? trimmed : nil
    }

    /// One audio file's facts, before grouping.
    struct AudioFile {
        var url: URL
        var title: String?
        var artist: String?
        var album: String?
        var duration: TimeInterval
        var chapters: [(title: String, start: TimeInterval, end: TimeInterval)]
        var artwork: Data?
    }

    /// Which files make one book: those with the same album tag. Files with no
    /// album tag at all are taken to be one book together when there are
    /// several, since several untagged audio files picked at once are chapters
    /// far more often than unrelated songs.
    static func group(_ files: [AudioFile]) -> [[AudioFile]] {
        var tagged: [String: [AudioFile]] = [:]
        var order: [String] = []
        var untagged: [AudioFile] = []
        for file in files {
            if let album = file.album?.trimmingCharacters(in: .whitespacesAndNewlines), !album.isEmpty {
                if tagged[album] == nil { order.append(album) }
                tagged[album, default: []].append(file)
            } else {
                untagged.append(file)
            }
        }
        var groups = order.compactMap { tagged[$0] }
        if !untagged.isEmpty { groups.append(untagged) }
        return groups.map { group in
            group.sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
        }
    }

    // MARK: - Importing

    public func importFiles(_ urls: [URL]) async -> Outcome {
        var outcome = Outcome()
        var audio: [AudioFile] = []

        for url in urls {
            let name = url.lastPathComponent
            guard let kind = Self.kind(of: url) else {
                outcome.failed.append(.init(fileName: name, reason: "Firelight can't open this kind of file."))
                continue
            }
            let size = Self.fileSize(url)
            if library.contains(fileName: name, size: size) {
                outcome.skipped.append(name)
                continue
            }
            switch kind {
            case .audio:
                if let file = await readAudio(url) {
                    audio.append(file)
                } else {
                    outcome.failed.append(.init(fileName: name, reason: "This audio file couldn't be read."))
                }
            case .ebook(let format):
                do {
                    outcome.added.append(try await importEbook(url, format: format, size: size))
                } catch {
                    outcome.failed.append(.init(fileName: name, reason: "This book couldn't be copied."))
                }
            }
        }

        for group in Self.group(audio) {
            do {
                outcome.added.append(try importAudiobook(group))
            } catch {
                for file in group {
                    outcome.failed.append(.init(fileName: file.url.lastPathComponent, reason: "This audiobook couldn't be copied."))
                }
            }
        }
        return outcome
    }

    private func readAudio(_ url: URL) async -> AudioFile? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 0 else { return nil }

        let metadata = (try? await asset.load(.commonMetadata)) ?? []
        func string(_ identifier: AVMetadataIdentifier) async -> String? {
            guard let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: identifier).first,
                  let value = try? await item.load(.stringValue)
            else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        var artwork: Data?
        if let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtwork).first {
            artwork = try? await item.load(.dataValue)
        }

        var chapters: [(String, TimeInterval, TimeInterval)] = []
        if let groups = try? await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: ["en"]) {
            for group in groups {
                let start = group.timeRange.start.seconds
                let end = group.timeRange.end.seconds
                guard start.isFinite, end.isFinite, end > start else { continue }
                var title: String?
                if let item = AVMetadataItem.metadataItems(from: group.items, filteredByIdentifier: .commonIdentifierTitle).first {
                    title = try? await item.load(.stringValue)
                }
                chapters.append((title ?? "Chapter \(chapters.count + 1)", start, min(end, duration)))
            }
        }

        return AudioFile(
            url: url,
            title: await string(.commonIdentifierTitle),
            artist: await string(.commonIdentifierArtist),
            album: await string(.commonIdentifierAlbumName),
            duration: duration,
            chapters: chapters,
            artwork: artwork
        )
    }

    private func importAudiobook(_ files: [AudioFile]) throws -> LocalItem {
        let id = "dev-" + UUID().uuidString.lowercased()
        let folder = library.folder(forItemID: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        do {
            var tracks: [LocalItem.Track] = []
            var chapters: [LocalItem.Chapter] = []
            var offset: TimeInterval = 0

            for (index, file) in files.enumerated() {
                let name = file.url.lastPathComponent
                try FileManager.default.copyItem(at: file.url, to: folder.appendingPathComponent(name))
                let trackTitle = file.title ?? Self.title(fromFileName: name)
                tracks.append(.init(
                    ino: "f\(index + 1)", fileName: name, title: trackTitle,
                    duration: file.duration, offset: offset, size: Self.fileSize(file.url),
                    mimeType: Self.mimeType(forExtension: file.url.pathExtension)
                ))
                if file.chapters.isEmpty {
                    // A book in several files is navigable by file: without
                    // chapters the scrubber would be one undivided bar.
                    if files.count > 1 {
                        chapters.append(.init(title: trackTitle, start: offset, end: offset + file.duration))
                    }
                } else {
                    chapters += file.chapters.map {
                        LocalItem.Chapter(title: $0.title, start: offset + $0.start, end: offset + $0.end)
                    }
                }
                offset += file.duration
            }

            let title = files.first?.album
                ?? (files.count == 1 ? files[0].title : nil)
                ?? Self.commonTitle(of: files.map { $0.url.lastPathComponent })
                ?? Self.title(fromFileName: files[0].url.lastPathComponent)

            var coverName: String?
            if let artwork = files.compactMap(\.artwork).first {
                coverName = try? Self.writeCover(artwork, in: folder)
            }

            let item = LocalItem(
                id: id, title: title, author: files.compactMap(\.artist).first,
                tracks: tracks, chapters: chapters, coverFileName: coverName
            )
            try library.add(item)
            return item
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    private func importEbook(_ url: URL, format: String, size: Int64) async throws -> LocalItem {
        let id = "dev-" + UUID().uuidString.lowercased()
        let folder = library.folder(forItemID: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        do {
            let name = url.lastPathComponent
            let destination = folder.appendingPathComponent(name)
            try FileManager.default.copyItem(at: url, to: destination)

            // Read from the copy, so a file picked from somewhere that vanishes
            // mid-import cannot leave an item with metadata but no book.
            let metadata = await ebookReader?(destination)
            var coverName: String?
            if let cover = metadata?.cover { coverName = try? Self.writeCover(cover, in: folder) }

            let item = LocalItem(
                id: id,
                title: Self.nonEmpty(metadata?.title) ?? Self.title(fromFileName: name),
                author: Self.nonEmpty(metadata?.author),
                summary: Self.nonEmpty(metadata?.summary),
                ebook: .init(ino: "e1", fileName: name, format: format, size: size),
                coverFileName: coverName
            )
            try library.add(item)
            return item
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    // MARK: - Small things

    static func fileSize(_ url: URL) -> Int64 {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
    }

    private static func nonEmpty(_ text: String?) -> String? {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    /// Saves cover bytes under a name that says what they are.
    private static func writeCover(_ data: Data, in folder: URL) throws -> String {
        let isPNG = data.starts(with: [0x89, 0x50, 0x4E, 0x47])
        let name = isPNG ? "cover.png" : "cover.jpg"
        try data.write(to: folder.appendingPathComponent(name), options: .atomic)
        return name
    }
}
