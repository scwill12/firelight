import Foundation
import Testing
@testable import ABSKit
@testable import Persistence

private func entry(
    _ id: String,
    _ title: String,
    author: String? = "Pierce Brown",
    audio: Bool,
    ebook: Bool,
    library: String = "lib-1",
    mediaType: String = "book"
) -> LibraryItemSummary {
    LibraryItemSummary(
        id: id, serverID: UUID(), libraryID: library, title: title, sortTitle: title,
        subtitle: nil, author: author, narrator: nil, seriesName: nil, seriesBaseName: nil,
        seriesSequence: nil, genres: [], publishedYear: nil, releasedAt: nil,
        releasePrecision: nil, summary: nil, duration: audio ? 3600 : 0, sizeBytes: 0,
        numChapters: 0, ebookFormat: ebook ? "epub" : nil, hasAudio: audio, coverPath: nil,
        mediaType: mediaType, isMissing: false, addedAt: .distantPast, updatedAt: .distantPast,
        progressCurrentTime: 0, progressFraction: 0, isFinished: false,
        progressLastUpdate: nil, progressStartedAt: nil, isHiddenFromContinue: false
    )
}

@Suite("Format filter")
struct FormatFilterTests {
    // Red Rising exists as an audiobook in one library and an ebook in
    // another; Golden Son is audio only; Iron Gold is an ebook only; Dune is
    // one item holding both formats.
    private let redAudio = entry("ra", "Red Rising", audio: true, ebook: false, library: "audio")
    private let redBook = entry("re", "Red Rising", audio: false, ebook: true, library: "books")
    private let goldenSon = entry("gs", "Golden Son", audio: true, ebook: false)
    private let ironGold = entry("ig", "Iron Gold", audio: false, ebook: true)
    private let dune = entry("du", "Dune", author: "Frank Herbert", audio: true, ebook: true)
    private let noAuthorAudio = entry("na", "Orphan", author: nil, audio: true, ebook: false)
    private let noAuthorBook = entry("nb", "Orphan", author: nil, audio: false, ebook: true)
    private let show = entry("pod", "A Show", audio: false, ebook: false, mediaType: "podcast")

    private var everything: [LibraryItemSummary] {
        [redAudio, redBook, goldenSon, ironGold, dune, noAuthorAudio, noAuthorBook, show]
    }

    private func ids(_ filter: FormatFilter, in list: [LibraryItemSummary]? = nil) -> Set<String> {
        Set(filter.apply(to: list ?? everything, everything: everything).map(\.id))
    }

    @Test("All changes nothing, not even a podcast")
    func allIsEverything() {
        #expect(ids(.all) == Set(everything.map(\.id)))
        #expect(!FormatFilter.all.isActive)
    }

    @Test("Audiobooks with an ebook finds the ebook in another item")
    func audiobookWithEbook() {
        // Red Rising by its counterpart, Dune because the item has both.
        #expect(ids(.audiobooksWithEbook) == ["ra", "du"])
    }

    @Test("Ebooks with an audiobook finds the audiobook in another item")
    func ebookWithAudiobook() {
        #expect(ids(.ebooksWithAudiobook) == ["re", "du"])
    }

    @Test("A book is never its own counterpart")
    func notItsOwnCounterpart() {
        // Golden Son and Iron Gold each exist in one format only.
        #expect(!ids(.audiobooksWithEbook).contains("gs"))
        #expect(!ids(.ebooksWithAudiobook).contains("ig"))
    }

    @Test("Without an author there is nothing safe to match on")
    func noAuthorNoMatch() {
        #expect(!ids(.audiobooksWithEbook).contains("na"))
        #expect(!ids(.ebooksWithAudiobook).contains("nb"))
    }

    @Test("The counterpart can be in a library that is not being shown")
    func counterpartOutsideTheList() {
        // Browsing only the audio library still sees that the ebook exists.
        let shown = [redAudio, goldenSon]
        #expect(ids(.audiobooksWithEbook, in: shown) == ["ra"])
    }

    @Test("The plain format filters follow what each item holds")
    func plainFormats() {
        #expect(ids(.audiobooks) == ["ra", "gs", "du", "na"])
        #expect(ids(.ebooks) == ["re", "ig", "du", "nb"])
    }

    @Test("A format filter drops podcasts")
    func podcastsDropped() {
        for filter in FormatFilter.allCases where filter.isActive {
            #expect(!ids(filter).contains("pod"))
        }
    }

    @Test("The order of the list is kept")
    func keepsOrder() {
        let result = FormatFilter.audiobooks.apply(to: [goldenSon, redAudio, dune], everything: everything)
        #expect(result.map(\.id) == ["gs", "ra", "du"])
    }
}
