import Foundation

/// Makes an `AlignmentMap` from what Firelight can know about a pair of books.
///
/// Two sources, and the map says which one it came from:
///
/// - **Measured**, from media overlays (a SMIL file pairing each sentence with
///   a clip of audio, as Storyteller writes them). Exact, but only for books
///   that were aligned by something else first.
/// - **Estimated**, from text length. Narration runs at a roughly steady
///   speed, so a sentence starts after about as much of the audio as it
///   starts after of the text. Anchors — points where text and audio are
///   known to meet, such as the start and end of the narration — pin the line
///   at each end and wherever else they are known. The same assumption
///   `AudioTextSync` makes for the reader, applied per sentence.
public enum AlignmentBuilder {
    /// A point where a place in the text and a moment of the audio are known to coincide.
    public struct Anchor: Sendable, Hashable {
        public var position: TextPosition
        public var timeMs: UInt32

        public init(position: TextPosition, timeMs: UInt32) {
            self.position = position
            self.timeMs = timeMs
        }
    }

    /// One reading-order document, already scanned.
    public struct Document: Sendable {
        public var spine: UInt16
        public var text: VisibleTextScanner.Result

        public init(spine: UInt16, text: VisibleTextScanner.Result) {
            self.spine = spine
            self.text = text
        }
    }

    /// The stretch of the audio the text covers, as fractions of it. The
    /// same shape as `AudioTextSync.Window`, which this module cannot import.
    public typealias Window = (start: Double, end: Double)

    public enum Failure: Error, Equatable {
        case noText
        case noDuration
        case anchorsOutOfOrder
    }

    // MARK: - Estimated

    /// - Parameters:
    ///   - documents: the book's reading order, in order. Documents with no
    ///     text are fine and contribute nothing.
    ///   - durationMs: length of the audiobook.
    ///   - window: the stretch of the audio the text covers, as fractions of
    ///     it. A foreword read aloud before chapter one is a start above 0.
    ///     Ignored for any end covered by `anchors`.
    ///   - anchors: extra known points, in text order, with times that do not decrease.
    public static func estimated(
        documents: [Document],
        durationMs: UInt32,
        epubBytes: UInt32,
        window: Window = (0, 1),
        anchors: [Anchor] = []
    ) throws -> AlignmentMap {
        guard durationMs > 0 else { throw Failure.noDuration }

        // Every sentence, with the characters of text before it in the whole book.
        struct Sentence { var position: TextPosition; var charsBefore: UInt64 }
        var sentences: [Sentence] = []
        var running: UInt64 = 0
        for document in documents {
            let starts = SentenceSplitter.starts(in: document.text.text, blockBoundaries: document.text.blockBoundaries)
            // A document's characters are all counted, not only sentence text,
            // so a long run of markup whitespace is "narrated" as little as
            // it is read.
            for start in starts {
                sentences.append(Sentence(
                    position: TextPosition(spine: document.spine, offset: start),
                    charsBefore: running + UInt64(start)
                ))
            }
            running += UInt64(document.text.count)
        }
        guard !sentences.isEmpty else { throw Failure.noText }
        let totalChars = max(running, 1)

        let startMs = UInt64(Double(durationMs) * min(max(window.start, 0), 1))
        let endMs = UInt64(Double(durationMs) * min(max(window.end, 0), 1))
        let spanMs = max(endMs, startMs) - startMs

        // Anchors in terms of characters-before, so the line can bend through them.
        var anchorPoints: [(chars: UInt64, timeMs: UInt64)] = []
        for anchor in anchors {
            guard let chars = charsBefore(anchor.position, documents: documents) else { continue }
            guard anchor.timeMs <= durationMs else { throw Failure.anchorsOutOfOrder }
            anchorPoints.append((chars, UInt64(anchor.timeMs)))
        }

        var points: [(chars: UInt64, timeMs: UInt64)]
        if let first = anchorPoints.first {
            // With anchors the text before the first one (a table of contents, a
            // copyright page) is not narrated and is left out of the map.
            sentences.removeAll { $0.charsBefore < first.chars }
            guard !sentences.isEmpty else { throw Failure.noText }
            points = anchorPoints
            points.append((totalChars, max(startMs + spanMs, anchorPoints.last?.timeMs ?? 0)))
        } else {
            points = [(0, startMs), (totalChars, startMs + spanMs)]
        }
        for pair in zip(points, points.dropFirst()) where pair.1.chars < pair.0.chars || pair.1.timeMs < pair.0.timeMs {
            throw Failure.anchorsOutOfOrder
        }

        var entries: [AlignmentMap.Entry] = []
        entries.reserveCapacity(sentences.count)
        var segment = 0
        for sentence in sentences {
            while segment + 2 < points.count, sentence.charsBefore >= points[segment + 1].chars { segment += 1 }
            let lower = points[segment]
            let upper = points[segment + 1]
            let chars = upper.chars - lower.chars
            let time: UInt64 = chars == 0
                ? lower.timeMs
                : lower.timeMs + (upper.timeMs - lower.timeMs) * (sentence.charsBefore - lower.chars) / chars
            entries.append(AlignmentMap.Entry(startMs: UInt32(min(time, UInt64(durationMs))), position: sentence.position))
        }
        return try AlignmentMap(flags: [.estimated], durationMs: durationMs, epubBytes: epubBytes, entries: entries)
    }

    private static func charsBefore(_ position: TextPosition, documents: [Document]) -> UInt64? {
        var running: UInt64 = 0
        for document in documents {
            if document.spine == position.spine {
                return running + UInt64(min(position.offset, document.text.count))
            }
            running += UInt64(document.text.count)
        }
        return nil
    }

    // MARK: - Measured

    /// One entry of a media overlay, already placed in book time and in the book.
    public struct Fragment: Sendable, Hashable {
        public var spine: UInt16
        /// The `id` of the element, as in `chapter.xhtml#id`.
        public var textID: String
        public var startMs: UInt32

        public init(spine: UInt16, textID: String, startMs: UInt32) {
            self.spine = spine
            self.textID = textID
            self.startMs = startMs
        }
    }

    /// Fragments whose `id` the document does not contain are dropped: a
    /// sentence that cannot be placed in the text cannot turn a page.
    public static func measured(
        fragments: [Fragment],
        documents: [Document],
        durationMs: UInt32,
        epubBytes: UInt32
    ) throws -> AlignmentMap {
        let bySpine = Dictionary(documents.map { ($0.spine, $0.text) }, uniquingKeysWith: { first, _ in first })
        var entries: [AlignmentMap.Entry] = []
        for fragment in fragments {
            guard let offset = bySpine[fragment.spine]?.idOffsets[fragment.textID] else { continue }
            entries.append(AlignmentMap.Entry(
                startMs: fragment.startMs,
                position: TextPosition(spine: fragment.spine, offset: offset)
            ))
        }
        guard !entries.isEmpty else { throw Failure.noText }
        // Overlays arrive in audio order; text order within each document
        // follows from it, but documents can be listed in either order.
        entries.sort { ($0.startMs, $0.position) < ($1.startMs, $1.position) }
        return try AlignmentMap(durationMs: durationMs, epubBytes: epubBytes, entries: entries)
    }
}
