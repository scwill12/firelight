import Nuke
import NukeUI
import SwiftUI

/// An author's picture in a circle, or their initials when the server has none.
///
/// Authors without a picture are the norm — the server only has one when
/// someone matched or uploaded it — so the initials are the default look and
/// not an error state. No retry loop here: a missing picture is not a fault,
/// and the next library refresh is when a new one would appear.
public struct AuthorAvatar: View {
    private let name: String
    private let authorID: String?
    private let size: CGFloat

    @Environment(\.coverImageProvider) private var provider

    /// - Parameter authorID: The author's id when they have a picture; nil
    ///   draws initials.
    public init(name: String, authorID: String?, size: CGFloat) {
        self.name = name
        self.authorID = authorID
        self.size = size
    }

    /// "Pierce Brown" → "PB"; "Homer" → "H". Titles and suffixes are not
    /// initials.
    nonisolated static func initials(of name: String) -> String {
        let skipped: Set<String> = ["dr", "dr.", "mr", "mr.", "mrs", "mrs.", "ms", "ms.", "jr", "jr.", "sr", "sr.", "ii", "iii", "phd"]
        let words = name.split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .filter { !skipped.contains($0.lowercased()) }
        guard let first = words.first?.first else { return "" }
        guard words.count > 1, let last = words.last?.first else { return String(first).uppercased() }
        return "\(first)\(last)".uppercased()
    }

    public var body: some View {
        Circle()
            .fill(Palette.elevatedBackground)
            .overlay {
                if let authorID, let provider, let request = provider.request(authorID: authorID) {
                    LazyImage(request: request) { state in
                        if let image = state.image {
                            image.resizable().aspectRatio(contentMode: .fill)
                        } else {
                            initialsView
                        }
                    }
                    .pipeline(provider.pipeline)
                } else {
                    initialsView
                }
            }
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(Palette.separator, lineWidth: 0.5))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private var initialsView: some View {
        Text(verbatim: Self.initials(of: name))
            .font(.system(size: size * 0.38, weight: .semibold, design: .serif))
            .foregroundStyle(Palette.secondaryText)
            .minimumScaleFactor(0.5)
    }
}
