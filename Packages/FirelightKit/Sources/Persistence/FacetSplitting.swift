import Foundation

/// One field, several people.
///
/// Audiobookshelf joins co-authors and narrators into a single string with
/// ", ". Treated as one value, "Terry Pratchett, Neil Gaiman" is its own
/// author, a cast of twelve is its own narrator, and tapping either finds
/// exactly the books with that precise line-up. Split, each person is a person.
///
/// Only ", " (comma and space) separates: a bare comma is also how "Last,
/// First" is written, and splitting that would cut one person in two.
public enum FacetSplitting {
    public static func values(of field: String?) -> [String] {
        guard let field else { return [] }
        var seen = Set<String>()
        return field.components(separatedBy: ", ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Whether `value` is one of the people in `field`.
    public static func contains(_ value: String, in field: String?) -> Bool {
        values(of: field).contains(value)
    }
}
