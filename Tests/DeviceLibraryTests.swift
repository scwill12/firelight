import Foundation
import Testing
@testable import ABSKit
@testable import DemoKit
@testable import LocalKit

// MARK: - Fixtures

private func makeDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("firelight-device-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func makeLibrary() -> LocalLibrary { LocalLibrary(directory: makeDirectory()) }

/// A library answering on a host of its own, with a real client pointed at it.
private struct Served {
    let library: LocalLibrary
    let client: ABSClient
    let host: String

    init(library: LocalLibrary = makeLibrary()) {
        self.library = library
        host = "t\(UUID().uuidString.prefix(8).lowercased()).\(DeviceLibrary.host)"
        DeviceLibraryRegistry.register(library, forHost: host)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DeviceLibraryURLProtocol.self]
        client = ABSClient(http: URLSessionHTTPClient(
            baseURL: URL(string: "https://\(host)")!,
            session: URLSession(configuration: configuration)
        ))
    }

    func close() { DeviceLibraryRegistry.register(nil, forHost: host) }
}

private func demoFile(_ name: String, _ ext: String) throws -> URL {
    try #require(DemoBundle.url(named: name, extension: ext))
}

/// A demo audio file copied to a name of the test's choosing.
private func audioCopy(of resource: String, named name: String, in directory: URL) throws -> URL {
    let destination = directory.appendingPathComponent(name)
    try FileManager.default.copyItem(at: try demoFile(resource, "m4a"), to: destination)
    return destination
}

private func sampleItem(
    id: String = "dev-1", title: String = "A Book", author: String? = "An Author", audio: Bool = true
) -> LocalItem {
    LocalItem(
        id: id, title: title, author: author,
        tracks: audio ? [
            .init(ino: "f1", fileName: "one.m4a", title: "One", duration: 100, offset: 0, size: 10, mimeType: "audio/mp4"),
            .init(ino: "f2", fileName: "two.m4a", title: "Two", duration: 50, offset: 100, size: 10, mimeType: "audio/mp4"),
        ] : [],
        chapters: audio ? [.init(title: "One", start: 0, end: 100), .init(title: "Two", start: 100, end: 150)] : []
    )
}

// MARK: - The catalogue

@Suite("On-device catalogue")
struct LocalLibraryTests {
    @Test("An item survives a relaunch")
    func persists() throws {
        let directory = makeDirectory()
        let first = LocalLibrary(directory: directory)
        try first.add(sampleItem())

        let reopened = LocalLibrary(directory: directory)
        #expect(reopened.allItems().map(\.id) == ["dev-1"])
        #expect(reopened.item(id: "dev-1")?.tracks.count == 2)
        #expect(reopened.item(id: "dev-1")?.duration == 150)
    }

    @Test("Newest first")
    func ordering() throws {
        let library = makeLibrary()
        var old = sampleItem(id: "old"); old.addedAt = Date(timeIntervalSince1970: 100)
        var new = sampleItem(id: "new"); new.addedAt = Date(timeIntervalSince1970: 200)
        try library.add(old); try library.add(new)
        #expect(library.allItems().map(\.id) == ["new", "old"])
    }

    @Test("Removing an item deletes its files too")
    func removeDeletesFiles() throws {
        let library = makeLibrary()
        try library.add(sampleItem())
        let folder = library.folder(forItemID: "dev-1")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appendingPathComponent("one.m4a"))

        try library.remove(id: "dev-1")
        #expect(library.item(id: "dev-1") == nil)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test("A catalogue that will not decode is moved aside, never overwritten")
    func corruptCatalogueIsKept() throws {
        let directory = makeDirectory()
        try Data("{ not json".utf8).write(to: directory.appendingPathComponent("catalogue.json"))

        let library = LocalLibrary(directory: directory)
        #expect(library.isEmpty)
        try library.add(sampleItem())

        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(names.contains { $0.hasPrefix("catalogue.unreadable-") })
        #expect(names.contains("catalogue.json"))
    }

    @Test("A file already imported is recognised by name and size")
    func duplicates() throws {
        let library = makeLibrary()
        try library.add(sampleItem())
        #expect(library.contains(fileName: "one.m4a", size: 10))
        #expect(!library.contains(fileName: "one.m4a", size: 11))
        #expect(!library.contains(fileName: "other.m4a", size: 10))
    }

    @Test("Progress is created on first write and updated after")
    func progress() throws {
        let library = makeLibrary()
        try library.add(sampleItem())
        let t0 = Date(timeIntervalSince1970: 1000)
        library.recordProgress(itemID: "dev-1", currentTime: 30, duration: 150, isFinished: nil,
                               ebookLocation: nil, ebookProgress: nil, now: t0)
        var progress = try #require(library.item(id: "dev-1")?.progress)
        #expect(progress.currentTime == 30)
        #expect(abs(progress.fraction - 0.2) < 0.001)
        #expect(progress.startedAt == t0)

        let t1 = Date(timeIntervalSince1970: 2000)
        library.recordProgress(itemID: "dev-1", currentTime: 150, duration: nil, isFinished: true,
                               ebookLocation: nil, ebookProgress: nil, now: t1)
        progress = try #require(library.item(id: "dev-1")?.progress)
        #expect(progress.isFinished && progress.fraction == 1)
        #expect(progress.finishedAt == t1)
        #expect(progress.startedAt == t0)
    }

    @Test("Nonsense positions are ignored rather than stored")
    func badProgress() throws {
        let library = makeLibrary()
        try library.add(sampleItem())
        library.recordProgress(itemID: "dev-1", currentTime: 40, duration: nil, isFinished: nil,
                               ebookLocation: nil, ebookProgress: nil)
        library.recordProgress(itemID: "dev-1", currentTime: .nan, duration: .infinity, isFinished: nil,
                               ebookLocation: nil, ebookProgress: 7)
        let progress = try #require(library.item(id: "dev-1")?.progress)
        #expect(progress.currentTime == 40)
        #expect(progress.duration == 150)
        #expect(progress.ebookProgress == 1)
    }

    @Test("Progress for a book that is not here is dropped")
    func unknownBook() {
        let library = makeLibrary()
        library.recordProgress(itemID: "nope", currentTime: 5, duration: nil, isFinished: nil,
                               ebookLocation: nil, ebookProgress: nil)
        #expect(library.isEmpty)
    }

    @Test("Bookmarks are keyed by whole second, so saving the same place edits it")
    func bookmarks() throws {
        let library = makeLibrary()
        try library.add(sampleItem())
        _ = library.setBookmark(itemID: "dev-1", time: 61.4, title: "First")
        _ = library.setBookmark(itemID: "dev-1", time: 61.2, title: "Renamed")
        #expect(library.item(id: "dev-1")?.bookmarks.map(\.title) == ["Renamed"])
        #expect(library.removeBookmark(itemID: "dev-1", time: 61))
        #expect(!library.removeBookmark(itemID: "dev-1", time: 61))
        #expect(library.setBookmark(itemID: "missing", time: 1, title: "x") == nil)
    }

    @Test("A session belongs to the book it was opened for, until closed")
    func sessions() {
        let library = makeLibrary()
        let id = library.openSession(itemID: "dev-1")
        #expect(library.itemID(forSession: id) == "dev-1")
        library.closeSession(id: id)
        #expect(library.itemID(forSession: id) == nil)
    }

    @Test("The player is given files in book time")
    func audioTracks() throws {
        let library = makeLibrary()
        try library.add(sampleItem())
        let tracks = library.audioTracks(forItemID: "dev-1")
        #expect(tracks.map(\.offset) == [0, 100])
        #expect(tracks.map(\.duration) == [100, 50])
        #expect(tracks[0].url.lastPathComponent == "one.m4a")
        #expect(library.audioTracks(forItemID: "missing").isEmpty)
    }
}

// MARK: - Answering the API

@Suite("On-device library over the API")
struct DeviceLibraryAPITests {
    @Test("It answers the status check like a server")
    func status() async throws {
        let served = Served(); defer { served.close() }
        let status = try await served.client.status()
        #expect(status.isInit == true)
        #expect(status.app == "audiobookshelf")
    }

    @Test("A login gives tokens the app can keep")
    func login() async throws {
        let served = Served(); defer { served.close() }
        let response = try await served.client.login(username: "device", password: "device")
        #expect(response.user.accessToken != nil)
        #expect(response.user.refreshToken != nil)
    }

    @Test("The library list and its items decode with the app's real decoders")
    func listing() async throws {
        let served = Served(); defer { served.close() }
        try served.library.add(sampleItem(id: "dev-a", title: "Quote \"Marks\" & Backslash \\", author: "Ünïcode Author"))
        try served.library.add(sampleItem(id: "dev-b", title: "Ebook only", audio: false))

        let libraries = try await served.client.libraries()
        #expect(libraries.map(\.id) == [DeviceLibrary.libraryID])

        let page = try await served.client.libraryItems(libraryID: DeviceLibrary.libraryID, limit: 0, page: 0)
        #expect(Set(page.results.map(\.id)) == ["dev-a", "dev-b"])
        let audio: ABSLibraryItem = try #require(page.results.first(where: { $0.id == "dev-a" }))
        #expect(audio.media?.metadata.title == "Quote \"Marks\" & Backslash \\")
        #expect(audio.media?.metadata.authorName == "Ünïcode Author")
        #expect(audio.hasAudio)
        #expect(audio.media?.duration == 150)
    }

    @Test("One item decodes expanded, with its chapters")
    func singleItem() async throws {
        let served = Served(); defer { served.close() }
        try served.library.add(sampleItem())
        let item = try await served.client.item(id: "dev-1")
        #expect(item.id == "dev-1")
        #expect(item.media?.numChapters == 2)
    }

    @Test("A play session lists the files in book time, and resumes where the listener was")
    func play() async throws {
        let served = Served(); defer { served.close() }
        try served.library.add(sampleItem())
        served.library.recordProgress(itemID: "dev-1", currentTime: 72, duration: 150, isFinished: nil,
                                      ebookLocation: nil, ebookProgress: nil)

        let request = PlaybackSessionRequest(deviceID: "d", clientVersion: "1", model: "iPhone", systemVersion: nil)
        let session = try await served.client.openPlaybackSession(itemID: "dev-1", request: request)
        #expect(session.currentTime == 72)
        #expect(session.orderedTracks.map(\.startOffset) == [0, 100])
        #expect(session.orderedChapters.count == 2)
        #expect(served.library.itemID(forSession: session.id) == "dev-1")
    }

    @Test("A position written through the API lands in the catalogue and comes back")
    func progressRoundTrip() async throws {
        let served = Served(); defer { served.close() }
        try served.library.add(sampleItem())

        try await served.client.updateProgress(
            itemID: "dev-1", episodeID: nil, currentTime: 90, duration: 150, progress: 0.6,
            isFinished: false, ebookLocation: nil, ebookProgress: nil
        )
        #expect(served.library.item(id: "dev-1")?.progress?.currentTime == 90)

        let progress = try await served.client.myProgress()
        let mine = try #require(progress.first { $0.libraryItemId == "dev-1" })
        #expect(mine.currentTime == 90)
        #expect(mine.isFinished == false)
        #expect(mine.lastUpdate != nil)
    }

    @Test("Syncing and closing a session records the position")
    func sessionSync() async throws {
        let served = Served(); defer { served.close() }
        try served.library.add(sampleItem())
        let request = PlaybackSessionRequest(deviceID: "d", clientVersion: "1", model: "iPhone", systemVersion: nil)
        let session = try await served.client.openPlaybackSession(itemID: "dev-1", request: request)

        try await served.client.syncSession(id: session.id, currentTime: 33, timeListened: 5, duration: 150)
        #expect(served.library.item(id: "dev-1")?.progress?.currentTime == 33)

        try await served.client.closeSession(id: session.id, currentTime: 44, timeListened: 5, duration: 150)
        #expect(served.library.item(id: "dev-1")?.progress?.currentTime == 44)
        #expect(served.library.itemID(forSession: session.id) == nil)
    }

    @Test("Bookmarks can be created, listed, renamed and deleted through the client")
    func bookmarkLifecycle() async throws {
        let served = Served(); defer { served.close() }
        try served.library.add(sampleItem())

        _ = try await served.client.createBookmark(itemID: "dev-1", time: 61, title: "Good bit")
        #expect(try await served.client.bookmarks(itemID: "dev-1").map(\.title) == ["Good bit"])
        #expect(try await served.client.allBookmarks().count == 1)

        _ = try await served.client.updateBookmark(itemID: "dev-1", time: 61, title: "Better")
        #expect(try await served.client.bookmarks(itemID: "dev-1").first?.title == "Better")

        try await served.client.deleteBookmark(itemID: "dev-1", time: 61)
        #expect(try await served.client.allBookmarks().isEmpty)
    }

    @Test("Asking about a book that is not here is a 404, not a crash")
    func missingItem() async throws {
        let served = Served(); defer { served.close() }
        await #expect(throws: (any Error).self) { _ = try await served.client.item(id: "dev-missing") }
    }

    @Test("A host nobody registered answers 503")
    func unregisteredHost() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DeviceLibraryURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let url = URL(string: "https://nobody-\(UUID().uuidString.prefix(6)).\(DeviceLibrary.host)/status")!
        let (_, response) = try await session.data(from: url)
        #expect((response as? HTTPURLResponse)?.statusCode == 503)
    }

    @Test("The protocol claims only its own hosts")
    func claimsOnlyItsHosts() {
        #expect(DeviceLibraryURLProtocol.canInit(with: URLRequest(url: DeviceLibrary.baseURL)))
        #expect(!DeviceLibraryURLProtocol.canInit(with: URLRequest(url: URL(string: "https://example.com")!)))
        #expect(!DeviceLibraryURLProtocol.canInit(with: URLRequest(url: URL(string: "https://evil-device.firelight.invalid.example.com")!)))
        #expect(!DemoMode.isDemo(url: DeviceLibrary.baseURL))
        #expect(!DeviceLibrary.isDeviceLibrary(url: DemoMode.baseURL))
    }

    @Test("An ebook is served from its copy on disk")
    func ebookDownload() async throws {
        let served = Served(); defer { served.close() }
        let epub = try demoFile("alice", "epub")
        let folder = served.library.folder(forItemID: "dev-e")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: epub, to: folder.appendingPathComponent("alice.epub"))
        try served.library.add(LocalItem(
            id: "dev-e", title: "Alice",
            ebook: .init(ino: "e1", fileName: "alice.epub", format: "epub", size: LocalImporter.fileSize(epub))
        ))

        let url = URL(string: "https://\(served.host)/api/items/dev-e/ebook")!
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DeviceLibraryURLProtocol.self]
        let (data, response) = try await URLSession(configuration: configuration).data(from: url)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(data == (try Data(contentsOf: epub)))
    }
}

// MARK: - Importing

@Suite("Importing files")
struct LocalImporterTests {
    @Test("Files are told apart by extension")
    func kinds() {
        func kind(_ name: String) -> LocalImporter.Kind? { LocalImporter.kind(of: URL(fileURLWithPath: "/x/\(name)")) }
        #expect(kind("book.m4b") == .audio)
        #expect(kind("Song.MP3") == .audio)
        #expect(kind("novel.epub") == .ebook(format: "epub"))
        #expect(kind("scan.PDF") == .ebook(format: "pdf"))
        #expect(kind("issue.cbz") == .ebook(format: "cbz"))
        #expect(kind("notes.txt") == nil)
        #expect(kind("noextension") == nil)
    }

    @Test("A title is made from a file name")
    func titles() {
        #expect(LocalImporter.title(fromFileName: "The_Long.Way__Home.m4b") == "The Long Way Home")
        #expect(LocalImporter.title(fromFileName: "  .m4b") == "  .m4b")
    }

    @Test("The shared part of several chapter files is the book's title")
    func commonTitle() {
        #expect(LocalImporter.commonTitle(of: ["Dune - 01.mp3", "Dune - 02.mp3", "Dune - 10.mp3"]) == "Dune")
        #expect(LocalImporter.commonTitle(of: ["a.mp3", "b.mp3"]) == nil)
        #expect(LocalImporter.commonTitle(of: ["Only One.mp3"]) == "Only One")
    }

    private func file(_ name: String, album: String?) -> LocalImporter.AudioFile {
        .init(url: URL(fileURLWithPath: "/x/\(name)"), title: nil, artist: nil, album: album,
              duration: 10, chapters: [], artwork: nil)
    }

    @Test("Files group by album, in natural filename order")
    func groupsByAlbum() {
        let groups = LocalImporter.group([
            file("10.mp3", album: "Dune"), file("2.mp3", album: "Dune"), file("1.mp3", album: "Dune"),
            file("x.mp3", album: "Other"),
        ])
        #expect(groups.count == 2)
        #expect(groups[0].map(\.url.lastPathComponent) == ["1.mp3", "2.mp3", "10.mp3"])
        #expect(groups[1].count == 1)
    }

    @Test("Several untagged files are one book; a lone untagged file is its own")
    func untagged() {
        let several = LocalImporter.group([file("a.mp3", album: nil), file("b.mp3", album: nil), file("c.mp3", album: " ")])
        #expect(several.count == 1 && several[0].count == 3)
        #expect(LocalImporter.group([file("a.mp3", album: nil)]).count == 1)
        #expect(LocalImporter.group([]).isEmpty)
    }

    @Test("An unsupported file is reported, not silently dropped")
    func unsupported() async throws {
        let directory = makeDirectory()
        let text = directory.appendingPathComponent("notes.txt")
        try Data("hi".utf8).write(to: text)
        let outcome = await LocalImporter(library: makeLibrary()).importFiles([text])
        #expect(outcome.added.isEmpty)
        #expect(outcome.failed.map(\.fileName) == ["notes.txt"])
    }

    @Test("An audio file is copied in, measured, and plays from the copy")
    func importsAudio() async throws {
        let source = makeDirectory()
        let library = makeLibrary()
        let file = try audioCopy(of: "holmes-1", named: "Holmes Adventure.m4a", in: source)

        let outcome = await LocalImporter(library: library).importFiles([file])
        let item = try #require(outcome.added.first)
        #expect(outcome.failed.isEmpty)
        #expect(item.tracks.count == 1)
        #expect(abs(item.duration - 12.3) < 1)
        let copy = library.fileURL(itemID: item.id, ino: item.tracks[0].ino)
        #expect(copy.map { FileManager.default.fileExists(atPath: $0.path) } == true)
        #expect(library.audioTracks(forItemID: item.id).count == 1)
    }

    @Test("Importing the same file twice makes one book")
    func importsOnce() async throws {
        let source = makeDirectory()
        let library = makeLibrary()
        let file = try audioCopy(of: "holmes-1", named: "Holmes.m4a", in: source)
        let importer = LocalImporter(library: library)

        _ = await importer.importFiles([file])
        let second = await importer.importFiles([file])
        #expect(second.added.isEmpty)
        #expect(second.skipped == ["Holmes.m4a"])
        #expect(library.count == 1)
    }

    @Test("Chapter files picked together become one book with a chapter per file")
    func importsMultipleFilesAsOneBook() async throws {
        let source = makeDirectory()
        let library = makeLibrary()
        let one = try audioCopy(of: "pride-1", named: "Pride - 01.m4a", in: source)
        let two = try audioCopy(of: "pride-2", named: "Pride - 02.m4a", in: source)

        let outcome = await LocalImporter(library: library).importFiles([two, one])
        #expect(outcome.added.count == 1)
        let item = try #require(outcome.added.first)
        #expect(item.title == "Pride")
        #expect(item.tracks.map(\.fileName) == ["Pride - 01.m4a", "Pride - 02.m4a"])
        #expect(item.tracks[1].offset == item.tracks[0].duration)
        #expect(item.chapters.count == 2)
        #expect(item.chapters[1].start == item.tracks[0].duration)
    }

    @Test("An ebook is copied in and named by what the reader finds in it")
    func importsEbook() async throws {
        let source = makeDirectory()
        let library = makeLibrary()
        let epub = source.appendingPathComponent("alice.epub")
        try FileManager.default.copyItem(at: try demoFile("alice", "epub"), to: epub)

        let importer = LocalImporter(library: library) { _ in
            .init(title: "Alice's Adventures", author: "Lewis Carroll", cover: Data([0x89, 0x50, 0x4E, 0x47, 1, 2]))
        }
        let item = try #require(await importer.importFiles([epub]).added.first)
        #expect(item.title == "Alice's Adventures")
        #expect(item.author == "Lewis Carroll")
        #expect(item.ebook?.format == "epub")
        #expect(item.coverFileName == "cover.png")
        #expect(library.ebookURL(itemID: item.id).map { FileManager.default.fileExists(atPath: $0.path) } == true)
    }

    @Test("An ebook the reader cannot read still imports, under its file name")
    func ebookWithoutMetadata() async throws {
        let source = makeDirectory()
        let epub = source.appendingPathComponent("my_book.epub")
        try FileManager.default.copyItem(at: try demoFile("alice", "epub"), to: epub)
        let item = try #require(await LocalImporter(library: makeLibrary()).importFiles([epub]).added.first)
        #expect(item.title == "my book")
        #expect(item.author == nil)
    }

    @Test("A file that vanishes mid-import leaves no half-made book behind")
    func failedImportLeavesNothing() async throws {
        let library = makeLibrary()
        let missing = makeDirectory().appendingPathComponent("gone.epub")
        let outcome = await LocalImporter(library: library).importFiles([missing])
        #expect(outcome.added.isEmpty)
        #expect(library.isEmpty)
        let items = (try? FileManager.default.contentsOfDirectory(atPath: library.directory.appendingPathComponent("items").path)) ?? []
        #expect(items.isEmpty)
    }
}
