import Foundation

/// The Audiobookshelf-shaped JSON for the on-device library.
///
/// Built from dictionaries rather than string templates, so a title with a
/// quotation mark in it cannot break the document. The shapes follow the demo
/// library's, which `DemoLibraryTests` proves decode with the app's real
/// decoders; `DeviceLibraryTests` does the same for these.
enum DevicePayloads {
    private static func milliseconds(_ date: Date) -> Double { (date.timeIntervalSince1970 * 1000).rounded() }

    private static func data(_ object: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
    }

    static let status = data([
        "app": "audiobookshelf", "serverVersion": "2.37.1", "isInit": true,
        "language": "en-us", "authMethods": ["local"],
    ] as [String: Any])

    static let ping = data(["success": true])
    static let success = data(["success": true])

    /// A computed property, not a stored one: `[String: Any]` is not `Sendable`,
    /// and a shared static of it would not compile under Swift 6.
    static var permissions: [String: Any] {[
        "download": true, "update": false, "delete": false, "upload": false,
        "accessAllLibraries": true, "accessAllTags": true, "accessExplicitContent": true,
    ]}

    static func login(library: LocalLibrary) -> Data {
        var user = userObject(library: library)
        user["token"] = "device-access"
        user["accessToken"] = "device-access"
        user["refreshToken"] = "device-refresh"
        return data([
            "user": user, "userDefaultLibraryId": DeviceLibrary.libraryID, "Source": "device",
        ] as [String: Any])
    }

    static func me(library: LocalLibrary) -> Data { data(userObject(library: library)) }

    private static func userObject(library: LocalLibrary) -> [String: Any] {
        [
            "id": "device-user", "username": DeviceLibrary.username, "type": "user", "isActive": true,
            "mediaProgress": library.allItems().compactMap(mediaProgress),
            "bookmarks": library.allBookmarks().map(bookmark),
            "permissions": permissions,
        ]
    }

    static let libraries = data([
        "libraries": [[
            "id": DeviceLibrary.libraryID, "name": DeviceLibrary.serverName,
            "mediaType": "book", "provider": "google", "displayOrder": 1,
        ] as [String: Any]],
    ])

    static func items(library: LocalLibrary) -> Data {
        let all = library.allItems()
        return data([
            "results": all.map(item), "total": all.count, "limit": 0, "page": 0,
            "sortDesc": false, "mediaType": "book", "minified": true, "collapseseries": false,
        ] as [String: Any])
    }

    static func emptySearch() -> Data {
        data(["book": [], "podcast": [], "series": [], "authors": [], "tags": [], "genres": []] as [String: Any])
    }

    static func bookmarks(_ list: [(itemID: String, bookmark: LocalItem.Bookmark)]) -> Data {
        data(["bookmarks": list.map(bookmark)])
    }

    static func bookmark(_ entry: (itemID: String, bookmark: LocalItem.Bookmark)) -> [String: Any] {
        [
            "libraryItemId": entry.itemID, "title": entry.bookmark.title,
            "time": entry.bookmark.time, "createdAt": milliseconds(entry.bookmark.createdAt),
        ]
    }

    static func bookmarkData(itemID: String, bookmark entry: LocalItem.Bookmark) -> Data {
        data(bookmark((itemID, entry)))
    }

    // MARK: - Items

    static func itemData(_ localItem: LocalItem) -> Data { data(item(localItem)) }

    static func item(_ item: LocalItem) -> [String: Any] {
        var media: [String: Any] = [
            "id": item.id + "-media",
            "coverPath": item.coverFileName == nil ? "" : "/device/\(item.id)",
            "duration": item.duration,
            "numTracks": item.tracks.count,
            "numAudioFiles": item.tracks.count,
            "numChapters": item.chapters.count,
            "size": item.sizeBytes,
            "ebookFormat": item.ebook?.format ?? "",
            "metadata": [
                "title": item.title, "titleIgnorePrefix": item.title, "subtitle": "",
                "authorName": item.author ?? "", "narratorName": item.narrator ?? "",
                "seriesName": "", "publishedYear": "", "publishedDate": "",
                "description": item.summary ?? "", "genres": [String](), "explicit": false,
                "language": "",
            ] as [String: Any],
            "chapters": item.chapters.enumerated().map { index, chapter in
                ["id": index, "start": chapter.start, "end": chapter.end, "title": chapter.title] as [String: Any]
            },
            "audioFiles": item.tracks.enumerated().map { index, track in
                [
                    "index": index + 1, "ino": track.ino, "duration": track.duration,
                    "metadata": ["filename": track.fileName],
                ] as [String: Any]
            },
        ]
        if let ebook = item.ebook {
            media["ebookFile"] = [
                "ino": ebook.ino, "ebookFormat": ebook.format,
                "metadata": ["filename": ebook.fileName],
            ] as [String: Any]
        }
        return [
            "id": item.id, "libraryId": DeviceLibrary.libraryID, "mediaType": "book",
            "addedAt": milliseconds(item.addedAt), "updatedAt": milliseconds(item.progress?.lastUpdate ?? item.addedAt),
            "isMissing": false, "isInvalid": false,
            "numFiles": max(item.tracks.count + (item.ebook == nil ? 0 : 1), 1),
            "size": item.sizeBytes, "media": media,
        ]
    }

    static func mediaProgress(_ item: LocalItem) -> [String: Any]? {
        guard let progress = item.progress else { return nil }
        var object: [String: Any] = [
            "id": "mp-" + item.id, "userId": "device-user", "libraryItemId": item.id,
            "episodeId": NSNull(), "mediaItemId": item.id + "-media", "mediaItemType": "book",
            "duration": progress.duration, "progress": progress.fraction,
            "currentTime": progress.currentTime, "isFinished": progress.isFinished,
            "hideFromContinueListening": false,
            "lastUpdate": milliseconds(progress.lastUpdate), "startedAt": milliseconds(progress.startedAt),
            "finishedAt": progress.finishedAt.map(milliseconds) ?? NSNull(),
            "ebookLocation": progress.ebookLocation ?? NSNull(),
            "ebookProgress": progress.ebookProgress ?? NSNull(),
        ]
        object["extraData"] = NSNull()
        return object
    }

    static func play(_ item: LocalItem, sessionID: String) -> Data {
        let tracks = item.tracks.enumerated().map { index, track in
            [
                "index": index + 1, "startOffset": track.offset, "duration": track.duration,
                "title": track.title, "contentUrl": "/api/items/\(item.id)/file/\(track.ino)",
                "mimeType": track.mimeType, "codec": "", "metadata": ["filename": track.fileName],
            ] as [String: Any]
        }
        let chapters = item.chapters.enumerated().map { index, chapter in
            ["id": index, "start": chapter.start, "end": chapter.end, "title": chapter.title] as [String: Any]
        }
        let now = milliseconds(.now)
        return data([
            "id": sessionID, "libraryItemId": item.id, "episodeId": NSNull(),
            "displayTitle": item.title, "displayAuthor": item.author ?? "",
            "coverPath": item.coverFileName == nil ? "" : "/device/\(item.id)",
            "duration": item.duration, "playMethod": 0,
            "currentTime": item.progress?.currentTime ?? 0, "startTime": item.progress?.currentTime ?? 0,
            "timeListening": 0, "startedAt": now, "updatedAt": now,
            "chapters": chapters, "audioTracks": tracks,
        ] as [String: Any])
    }
}
