import Foundation

/// Which formats a browse list shows.
///
/// "With an ebook" means the audiobook has one *somewhere in the library*, not
/// only that the item itself carries an ebook file: the two are usually
/// separate items, often in separate libraries, joined by `EditionMatching`.
/// The counterpart is looked for in `everything`, which is why the list being
/// filtered and the list being searched are two arguments.
public enum FormatFilter: String, Sendable, CaseIterable, Codable {
    case all
    case audiobooks
    case ebooks
    case audiobooksWithEbook
    case ebooksWithAudiobook

    /// Whether this filter hides anything. Editions are not collapsed under
    /// one: collapsing drops an ebook that has an audiobook, which is exactly
    /// the thing "ebooks with an audiobook" is asking to see.
    public var isActive: Bool { self != .all }

    public func apply(
        to items: [LibraryItemSummary],
        everything: [LibraryItemSummary]
    ) -> [LibraryItemSummary] {
        guard isActive else { return items }

        // Keys of every audiobook and every ebook, by item, so an item is
        // never counted as its own counterpart.
        var audioKeys: [String: Set<String>] = [:]
        var ebookKeys: [String: Set<String>] = [:]
        for item in everything where item.mediaType == "book" {
            let key = EditionMatching.key(title: item.title, author: item.author)
            guard !key.isEmpty else { continue }
            if item.hasAudio { audioKeys[key, default: []].insert(item.id) }
            if item.hasEbook { ebookKeys[key, default: []].insert(item.id) }
        }

        func counterpart(_ item: LibraryItemSummary, in index: [String: Set<String>]) -> Bool {
            let key = EditionMatching.key(title: item.title, author: item.author)
            guard !key.isEmpty, let ids = index[key] else { return false }
            return !ids.subtracting([item.id]).isEmpty
        }

        return items.filter { item in
            guard item.mediaType == "book" else { return false }
            switch self {
            case .all:
                return true
            case .audiobooks:
                return item.hasAudio
            case .ebooks:
                return item.hasEbook
            case .audiobooksWithEbook:
                return item.hasAudio && (item.hasEbook || counterpart(item, in: ebookKeys))
            case .ebooksWithAudiobook:
                return item.hasEbook && (item.hasAudio || counterpart(item, in: audioKeys))
            }
        }
    }
}
