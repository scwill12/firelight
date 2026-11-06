import ABSKit
import Foundation

/// What leaves the app when someone shares a bookmark.
///
/// Pure, and deliberately free of words of its own: everything in the result
/// is the listener's note, the book's own title and author, and a timecode, so
/// there is nothing here to translate and nothing that can go out of date.
public enum BookmarkSharing {
    /// The note, then where it came from.
    ///
    ///     “He was right all along.”
    ///     The Long Way · Becky Chambers · 3:12:08
    public static func text(
        bookTitle: String,
        author: String?,
        bookmark: ABSBookmark
    ) -> String {
        let note = bookmark.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let source = [
            bookTitle.trimmingCharacters(in: .whitespacesAndNewlines),
            author?.trimmingCharacters(in: .whitespacesAndNewlines),
            PlaybackController.timecode(bookmark.time),
        ]
        .compactMap { $0 }
        .filter { !$0.isEmpty }
        .joined(separator: " · ")

        guard !note.isEmpty else { return source }
        return "“\(note)”\n\(source)"
    }

    /// A file name for a clip, safe on every file system and short enough to
    /// read in a share sheet.
    public static func clipFileName(bookTitle: String, time: TimeInterval) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let cleaned = bookTitle.unicodeScalars
            .map { forbidden.contains($0) ? " " : String($0) }
            .joined()
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")
        let base = String(cleaned.prefix(40)).trimmingCharacters(in: .whitespaces)
        let stamp = PlaybackController.timecode(time).replacingOccurrences(of: ":", with: "-")
        return (base.isEmpty ? "Clip" : "\(base) \(stamp)") + ".m4a"
    }
}
