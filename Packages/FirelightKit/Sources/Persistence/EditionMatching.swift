import Foundation

/// Deciding that an audiobook and an ebook are the same book.
///
/// Audiobookshelf stores a book once per *item*, and an audiobook and its
/// ebook are very often two items — frequently in two libraries — with nothing
/// linking them. Listeners think of "Red Rising" as one thing in two formats,
/// so Firelight joins them by what they are called and who wrote them.
///
/// The rule is deliberately conservative: a wrong join shows someone the wrong
/// book's Read button, while a missed join only shows the same two entries the
/// server shows. So both the title and the author's surname must agree, a
/// subtitle and an "(Unabridged)" tag are ignored, and nothing joins on a
/// title alone.
public enum EditionMatching {
    /// An identity for "this book, in any format". Empty when there is not
    /// enough to go on, and an empty key never matches anything.
    public static func key(title: String, author: String?) -> String {
        let titleKey = normalisedTitle(title)
        guard !titleKey.isEmpty else { return "" }
        guard let surname = surname(of: author), !surname.isEmpty else { return "" }
        return "\(titleKey)|\(surname)"
    }

    /// Lowercased, folded, without a subtitle, a format tag or a leading article.
    static func normalisedTitle(_ title: String) -> String {
        var text = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)

        // Everything from the first subtitle separator on. "Dune: Book One" and
        // "Dune" are the same book; "Dune (Unabridged)" too.
        for separator in [":", " - ", " – ", " — ", "(", "["] {
            if let range = text.range(of: separator) {
                text = String(text[..<range.lowerBound])
            }
        }

        let words = text
            .unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
            .map(String.init)
            .joined()
            .split(separator: " ")
            .map(String.init)

        // "The Hobbit" and "Hobbit, The" both reach here as ["hobbit", "the"]
        // or ["the", "hobbit"]; dropping a leading *or* trailing article
        // makes them agree.
        let articles: Set<String> = ["the", "a", "an"]
        var trimmed = words
        if let first = trimmed.first, articles.contains(first), trimmed.count > 1 { trimmed.removeFirst() }
        if let last = trimmed.last, articles.contains(last), trimmed.count > 1 { trimmed.removeLast() }
        return trimmed.joined(separator: " ")
    }

    /// The last word of the first listed author, folded. "Pierce Brown",
    /// "Brown, Pierce" and "Pierce Brown, Some Narrator" all give "brown".
    static func surname(of author: String?) -> String? {
        guard let author else { return nil }
        let folded = author.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)

        // "Last, First" is a single author written backwards. Telling it from
        // a list of two ("Neil Gaiman, Terry Pratchett") rests on whether the
        // part before the comma is a single word.
        let commaParts = folded.split(separator: ",", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let first: String
        if commaParts.count == 2, !commaParts[0].contains(" "), commaParts[0].count > 1 {
            first = commaParts[0]  // "brown, pierce" → "brown"
        } else {
            first = commaParts.first ?? folded
        }

        // Several authors joined by "&", "and" or ";" — take the first.
        let firstAuthor = first
            .replacingOccurrences(of: " & ", with: ";")
            .replacingOccurrences(of: " and ", with: ";")
            .split(separator: ";")
            .first
            .map(String.init) ?? first

        let words = firstAuthor
            .unicodeScalars
            .map { CharacterSet.letters.contains($0) || $0 == "'" ? Character($0) : " " }
            .map(String.init)
            .joined()
            .split(separator: " ")
            .map(String.init)
        // Initials and suffixes are not a surname.
        let suffixes: Set<String> = ["jr", "sr", "ii", "iii", "iv", "phd", "md"]
        return words.last(where: { !suffixes.contains($0) && $0.count > 1 })
            ?? words.last
    }

    /// Lists with an audiobook and its ebook shown once.
    ///
    /// The audiobook stays, in its own place in the order, and the ebook-only
    /// item it absorbs is dropped. Anything that already has both formats, has
    /// no usable key, or has no counterpart is left exactly as it was.
    public static func collapse(_ items: [LibraryItemSummary]) -> [LibraryItemSummary] {
        var audioHolder: [String: String] = [:]  // key → id of the item that keeps the slot
        for item in items where item.mediaType == "book" && item.hasAudio {
            let key = key(title: item.title, author: item.author)
            if !key.isEmpty, audioHolder[key] == nil { audioHolder[key] = item.id }
        }

        return items.filter { item in
            guard item.mediaType == "book", !item.hasAudio, item.hasEbook else { return true }
            let key = key(title: item.title, author: item.author)
            return key.isEmpty || audioHolder[key] == nil
        }
    }
}

/// One book, in the formats the library has of it.
public struct EditionSet: Sendable, Hashable {
    /// The item to play. May be the same item as `ebook`.
    public let audio: LibraryItemSummary?
    /// The item to read or send to a Kindle.
    public let ebook: LibraryItemSummary?
    /// What the page is headed by: the audiobook when there is one, so Play
    /// and the listening progress read from the item they belong to.
    public let primary: LibraryItemSummary

    /// `item` is what was tapped; `companions` are other items that matched it.
    public init(item: LibraryItemSummary, companions: [LibraryItemSummary]) {
        let others = companions.filter { $0.id != item.id && $0.mediaType == "book" }

        // The tapped item wins for any format it has itself.
        audio = item.hasAudio ? item : others.first(where: \.hasAudio)
        ebook = item.hasEbook ? item : others.first(where: \.hasEbook)
        primary = audio ?? item
    }

    public var hasBothFormats: Bool { audio != nil && ebook != nil }
    /// True when the formats live in two separate items on the server.
    public var isSplitAcrossItems: Bool {
        guard let audio, let ebook else { return false }
        return audio.id != ebook.id
    }
}
