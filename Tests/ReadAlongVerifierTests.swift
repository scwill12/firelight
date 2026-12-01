import Foundation
import Testing
@testable import ReadAlongKit

/// A made-up book and a made-up narrator, so the whole listen-and-match loop
/// can be tested with a known right answer.
private struct Fixture {
    /// Milliseconds per word in each chapter: a fast and a slow narrator.
    let speeds: [UInt32]
    let wordsPerChapter: Int
    let introMs: UInt32 = 20_000
    let interludeMs: UInt32 = 120_000   // music between chapters 2 and 3
    let documents: [AlignmentBuilder.Document]
    let words: [String]
    let durationMs: UInt32
    /// Book time at which each word is spoken.
    let wordTimes: [UInt32]
    let chapterStarts: [UInt32]

    init(seed: UInt64 = 7, speeds: [UInt32] = [350, 450, 400], wordsPerChapter: Int = 4_000) {
        self.speeds = speeds
        self.wordsPerChapter = wordsPerChapter
        var generator = LCG(seed: seed)
        var words: [String] = []
        for _ in 0..<(speeds.count * wordsPerChapter) { words.append(Fixture.word(&generator)) }
        self.words = words

        var documents: [AlignmentBuilder.Document] = []
        for chapter in 0..<speeds.count {
            var text = ""
            for index in 0..<wordsPerChapter {
                let word = words[chapter * wordsPerChapter + index]
                // Sentences open with a capital, as printed ones do; the splitter relies on it.
                text += index % 12 == 0 ? word.prefix(1).uppercased() + word.dropFirst() : word
                text += index % 12 == 11 ? ". " : " "
            }
            documents.append(.init(
                spine: UInt16(chapter),
                text: VisibleTextScanner.Result(text: Array(text.unicodeScalars), idOffsets: [:], blockBoundaries: [0])
            ))
        }
        self.documents = documents

        var times: [UInt32] = []
        var starts: [UInt32] = []
        var clock = introMs
        for (chapter, speed) in speeds.enumerated() {
            if chapter == 2 { clock += interludeMs }
            starts.append(clock)
            for _ in 0..<wordsPerChapter {
                times.append(clock)
                clock += speed
            }
        }
        wordTimes = times
        chapterStarts = starts
        durationMs = clock + 10_000
        book = BookWords(documents: documents)
    }

    /// Pronounceable nonsense, long enough that two words almost never collide.
    private static func word(_ generator: inout LCG) -> String {
        let consonants = Array("bcdfghklmnprstvz")
        let vowels = Array("aeiou")
        var text = ""
        for _ in 0..<(2 + Int(generator.next() % 3)) {
            text.append(consonants[Int(generator.next() % UInt64(consonants.count))])
            text.append(vowels[Int(generator.next() % UInt64(vowels.count))])
        }
        return text
    }

    /// Built once: indexing the words of a 12,000-word book on every lookup made a test take minutes.
    let book: BookWords

    /// A narrator whose recogniser drops every ninth word and mishears every thirteenth.
    func transcriber(
        dropping: Int = 9, mishearing: Int = 13, words override: [String]? = nil
    ) -> FakeTranscriber {
        FakeTranscriber(words: override ?? words, times: wordTimes, dropping: dropping, mishearing: mishearing)
    }

    /// How far a map puts word `index` from when it is really spoken.
    func error(of map: AlignmentMap, at index: Int) -> UInt32? {
        let position = book.positions[index]
        guard let predicted = map.time(at: position) else { return nil }
        let truth = wordTimes[index]
        return predicted > truth ? predicted - truth : truth - predicted
    }
}

private struct LCG {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state >> 33
    }
}

private struct FakeTranscriber: ClipTranscriber {
    let words: [String]
    let times: [UInt32]
    let dropping: Int
    let mishearing: Int

    func words(startMs: UInt32, lengthMs: UInt32) async throws -> [TimedWord] {
        var heard: [TimedWord] = []
        for (index, time) in times.enumerated() where time >= startMs && time < startMs + lengthMs {
            if dropping > 0, index % dropping == 0 { continue }
            let text = mishearing > 0 && index % mishearing == 0 ? "zzzz" : words[index]
            heard.append(TimedWord(text: text, startMs: time - startMs))
        }
        return heard
    }
}

@Suite("Listening to the audiobook")
struct ReadAlongVerifierTests {
    // MARK: Words

    @Test func normalisingFoldsCaseAccentsAndApostrophes() {
        #expect(BookWords.normalisedWords(in: "Don’t stop, Café-au-lait!") == ["dont", "stop", "cafe", "au", "lait"])
        #expect(BookWords.normalisedWords(in: "  ...  ").isEmpty)
        #expect(BookWords.normalisedWords(in: "1984 was") == ["1984", "was"])
    }

    @Test func wordsRememberWhereTheyStart() throws {
        let document = AlignmentBuilder.Document(
            spine: 3,
            text: .init(text: Array("Hello, big world".unicodeScalars), idOffsets: [:], blockBoundaries: [0])
        )
        let book = BookWords(documents: [document])
        #expect(book.count == 3)
        #expect(book.positions == [TextPosition(spine: 3, offset: 0), .init(spine: 3, offset: 7), .init(spine: 3, offset: 11)])
        #expect(book.index(at: TextPosition(spine: 3, offset: 8)) == 1)
        #expect(book.index(at: TextPosition(spine: 0, offset: 0)) == 0)
    }

    // MARK: Matching

    @Test func aClipIsFoundWhereItWasSaid() async throws {
        let fixture = Fixture()
        let matcher = TranscriptMatcher(book: fixture.book)
        let start: UInt32 = 200_000
        let heard = try await fixture.transcriber().words(startMs: start, lengthMs: 20_000)
        let match = try #require(matcher.match(words: heard, clipStartMs: start, searchRange: 0..<fixture.book.count))

        let truthIndex = fixture.wordTimes.firstIndex { $0 >= start && $0 < start + 20_000 }!
        #expect(abs(match.first.wordIndex - truthIndex) <= 12)
        // The word it names is spoken at the time it names.
        #expect(abs(Int(fixture.wordTimes[match.first.wordIndex]) - Int(match.first.timeMs)) <= 1_000)
        #expect(abs(Int(fixture.wordTimes[match.last.wordIndex]) - Int(match.last.timeMs)) <= 1_000)
    }

    @Test func aClipFromAnotherBookIsNotFound() async throws {
        let fixture = Fixture()
        let other = Fixture(seed: 99)
        let matcher = TranscriptMatcher(book: fixture.book)
        let heard = try await other.transcriber().words(startMs: 200_000, lengthMs: 20_000)
        #expect(matcher.match(words: heard, clipStartMs: 200_000, searchRange: 0..<fixture.book.count) == nil)
    }

    @Test func silenceAndTooFewWordsAreNotFound() {
        let matcher = TranscriptMatcher(book: Fixture().book)
        #expect(matcher.match(words: [], clipStartMs: 0, searchRange: 0..<100) == nil)
        let few = [TimedWord(text: "one", startMs: 0), TimedWord(text: "two", startMs: 400)]
        #expect(matcher.match(words: few, clipStartMs: 0, searchRange: 0..<100) == nil)
    }

    @Test func aPassageThatAppearsTwiceIsRefusedNotGuessed() throws {
        // The same thirty words in two places, as a refrain or a repeated paragraph can be.
        var generator = LCG(seed: 3)
        let refrain = (0..<30).map { _ in "w\(generator.next() % 5000)x" }
        let filler1 = (0..<200).map { _ in "a\(generator.next() % 5000)b" }
        let filler2 = (0..<200).map { _ in "c\(generator.next() % 5000)d" }
        let text = (refrain + filler1 + refrain + filler2).joined(separator: " ")
        let book = BookWords(documents: [.init(
            spine: 0, text: .init(text: Array(text.unicodeScalars), idOffsets: [:], blockBoundaries: [0])
        )])
        let heard = refrain.enumerated().map { TimedWord(text: $1, startMs: UInt32($0) * 400) }
        let matcher = TranscriptMatcher(book: book)
        #expect(matcher.match(words: heard, clipStartMs: 0, searchRange: 0..<book.count) == nil)
        // Told which of the two to look in, it is found.
        #expect(matcher.match(words: heard, clipStartMs: 0, searchRange: 0..<100) != nil)
    }

    // MARK: Planning

    @Test func theSamplingPlanCoversChapterEdgesAndNeverOverlaps() {
        let clips = AlignmentVerifier.plan(durationMs: 1_000_000, chapterStartsMs: [0, 400_000, 700_000])
        #expect(clips.first?.startMs == 0)
        #expect(clips.contains { $0.startMs == 406_000 })     // just after a chapter starts
        #expect(clips.contains { $0.startMs == 378_500 })     // just before it
        #expect(clips.last!.startMs + clips.last!.lengthMs <= 1_000_000)
        #expect(clips.last!.startMs >= 1_000_000 - 40_000)    // the end is covered
        for pair in zip(clips, clips.dropFirst()) {
            #expect(pair.1.startMs >= pair.0.startMs + pair.0.lengthMs)
        }
        let longestUnheard = zip(clips, clips.dropFirst()).map { $1.startMs - ($0.startMs + $0.lengthMs) }.max()!
        #expect(longestUnheard <= 150_000)
    }

    @Test func aBookShorterThanOneClipHasNoPlan() {
        #expect(AlignmentVerifier.plan(durationMs: 10_000, chapterStartsMs: []).isEmpty)
    }

    // MARK: Refining

    @Test func aFixThatMatchedTheWrongPassageIsDropped() {
        func fix(_ time: UInt32, _ word: Int, clip: Int) -> Fix {
            Fix(timeMs: time, wordIndex: word, position: TextPosition(spine: 0, offset: UInt32(word * 6)), clip: clip)
        }
        let fixes = [
            fix(10_000, 100, clip: 0), fix(60_000, 220, clip: 1),
            fix(110_000, 9_000, clip: 2),      // matched a similar passage far away
            fix(160_000, 460, clip: 3), fix(210_000, 580, clip: 4),
        ]
        let chain = AlignmentRefiner.increasingChain(fixes)
        #expect(chain.map(\.wordIndex) == [100, 220, 460, 580])
    }

    @Test func aChapterAnchorThatDisagreesWithWhatWasHeardIsIgnored() {
        func anchor(_ time: UInt32, _ offset: UInt32) -> AlignmentBuilder.Anchor {
            .init(position: TextPosition(spine: 0, offset: offset), timeMs: time)
        }
        let measured = [anchor(10_000, 100), anchor(100_000, 1_000), anchor(200_000, 2_000)]
        let chapters = [
            anchor(150_000, 1_500),   // between two measurements, agrees: kept
            anchor(160_000, 50),      // claims text from before the previous measurement: dropped
            anchor(5_000, 10),        // before anything was measured: dropped
        ]
        let merged = AlignmentRefiner.merging(chapterAnchors: chapters, into: measured)
        #expect(merged.map(\.timeMs) == [10_000, 100_000, 150_000, 200_000])
    }

    // MARK: The whole loop

    @Test func listeningFixesAnEstimateThatIsMinutesOff() async throws {
        let fixture = Fixture()
        let estimate = try AlignmentBuilder.estimated(
            documents: fixture.documents, durationMs: fixture.durationMs, epubBytes: 1
        )
        // The point of the test: the estimate alone is badly wrong in places.
        let probes = stride(from: 100, to: fixture.words.count - 100, by: 613).map { $0 }
        let estimateWorst = probes.compactMap { fixture.error(of: estimate, at: $0) }.max()!
        #expect(estimateWorst > 60_000)

        let clips = AlignmentVerifier.plan(durationMs: fixture.durationMs, chapterStartsMs: fixture.chapterStarts)
        let output = try await AlignmentVerifier.run(
            documents: fixture.documents, estimate: estimate, chapterAnchors: [],
            chapterStartsMs: fixture.chapterStarts,
            clips: clips, transcriber: fixture.transcriber(),
            durationMs: fixture.durationMs, epubBytes: 1
        )

        #expect(output.report.verdict == .verified)
        #expect(output.report.heldOut >= 3)
        #expect(output.report.clipsMatched * 10 >= clips.count * 7)
        // Judged on words nobody listened for, against the real times.
        let refinedErrors = probes.compactMap { probe -> UInt32? in
            // Before the first and after the last measurement the map has nothing to go on.
            guard fixture.wordTimes[probe] > 30_000, fixture.wordTimes[probe] < fixture.durationMs - 30_000 else { return nil }
            return fixture.error(of: output.map, at: probe)
        }
        #expect(!refinedErrors.isEmpty)
        #expect(refinedErrors.max()! < 6_000)
        #expect(output.report.worstErrorMs! <= 10_000)
    }

    @Test func aBookTheNarratorDidNotReadIsReportedNotAligned() async throws {
        let fixture = Fixture()
        let other = Fixture(seed: 1234)
        let estimate = try AlignmentBuilder.estimated(
            documents: fixture.documents, durationMs: fixture.durationMs, epubBytes: 1
        )
        let clips = AlignmentVerifier.plan(durationMs: fixture.durationMs, chapterStartsMs: [])
        let output = try await AlignmentVerifier.run(
            documents: fixture.documents, estimate: estimate, chapterAnchors: [],
            clips: clips, transcriber: other.transcriber(),
            durationMs: fixture.durationMs, epubBytes: 1
        )
        #expect(output.report.verdict == .notTheSameBook)
        #expect(output.map == estimate)
    }

    @Test func aRecogniserThatFailsOnSomeClipsStillGivesAMap() async throws {
        struct Flaky: ClipTranscriber {
            let inner: FakeTranscriber
            func words(startMs: UInt32, lengthMs: UInt32) async throws -> [TimedWord] {
                if (startMs / 150_000) % 3 == 1 { throw CocoaError(.fileReadUnknown) }
                return try await inner.words(startMs: startMs, lengthMs: lengthMs)
            }
        }
        let fixture = Fixture()
        let estimate = try AlignmentBuilder.estimated(
            documents: fixture.documents, durationMs: fixture.durationMs, epubBytes: 1
        )
        let clips = AlignmentVerifier.plan(durationMs: fixture.durationMs, chapterStartsMs: [])
        let output = try await AlignmentVerifier.run(
            documents: fixture.documents, estimate: estimate, chapterAnchors: [],
            clips: clips, transcriber: Flaky(inner: fixture.transcriber()),
            durationMs: fixture.durationMs, epubBytes: 1
        )
        #expect(output.report.verdict != .notTheSameBook)
        #expect(output.report.anchorsUsed > 3)
    }

    @Test func cancellationStopsTheRun() async throws {
        let fixture = Fixture()
        let estimate = try AlignmentBuilder.estimated(
            documents: fixture.documents, durationMs: fixture.durationMs, epubBytes: 1
        )
        let clips = AlignmentVerifier.plan(durationMs: fixture.durationMs, chapterStartsMs: [])
        let transcriber = fixture.transcriber()
        let task = Task {
            try await AlignmentVerifier.run(
                documents: fixture.documents, estimate: estimate, chapterAnchors: [],
                clips: clips, transcriber: transcriber, durationMs: fixture.durationMs, epubBytes: 1
            )
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

@Suite("A transcript that already exists")
struct TranscriptSlicerTests {
    @Test func slicingReturnsClipRelativeTimes() async throws {
        let slicer = TranscriptSlicer(RemoteTranscript(words: [
            TimedWord(text: "a", startMs: 500), TimedWord(text: "b", startMs: 10_000),
            TimedWord(text: "c", startMs: 10_400), TimedWord(text: "d", startMs: 30_000),
        ]))
        let heard = try await slicer.words(startMs: 10_000, lengthMs: 20_000)
        #expect(heard == [TimedWord(text: "b", startMs: 0), TimedWord(text: "c", startMs: 400)])
        #expect(try await slicer.words(startMs: 40_000, lengthMs: 5_000).isEmpty)
    }

    @Test func aWholeTranscriptRunsTheSameLoopAsClips() async throws {
        let fixture = Fixture()
        let remote = RemoteTranscript(words: zip(fixture.words, fixture.wordTimes).enumerated().compactMap { index, pair in
            index % 9 == 0 ? nil : TimedWord(text: pair.0, startMs: pair.1)
        })
        let estimate = try AlignmentBuilder.estimated(
            documents: fixture.documents, durationMs: fixture.durationMs, epubBytes: 1
        )
        let output = try await AlignmentVerifier.run(
            documents: fixture.documents, estimate: estimate, chapterAnchors: [],
            chapterStartsMs: fixture.chapterStarts,
            clips: TranscriptSlicer.plan(durationMs: fixture.durationMs, chapterStartsMs: fixture.chapterStarts),
            transcriber: TranscriptSlicer(remote), durationMs: fixture.durationMs, epubBytes: 1
        )
        #expect(output.report.verdict == .verified)
        #expect(output.map.flags.contains(.checked))
        #expect(!output.map.flags.contains(.estimated))
    }
}

// MARK: - The transcription server's client

/// Answers by host name, so tests running side by side cannot see each other's stubs.
private final class StubServerProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handlers: [String: @Sendable (URLRequest) -> (Int, String)] = [:]
    nonisolated(unsafe) static var seen: [String: [URLRequest]] = [:]
    private static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host ?? ""
        Self.lock.lock()
        Self.seen[host, default: []].append(request)
        let handler = Self.handlers[host]
        Self.lock.unlock()
        let (status, body) = handler?(request) ?? (500, "")
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubServerProtocol.self]
        return URLSession(configuration: configuration)
    }

    static func requests(for host: String) -> [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return seen[host] ?? []
    }
}

@Suite("The transcription server")
struct TranscriberClientTests {
    private func client(_ host: String, path: String = "") throws -> TranscriberClient {
        try TranscriberClient(address: "http://\(host):8787\(path)", token: "secret", session: StubServerProtocol.session())
    }

    @Test func addressesMustBePlainHTTP() {
        for bad in ["", "ftp://x", "http://", "http://user:pw@host", "http://host/?token=abc", "host:8787"] {
            #expect(throws: TranscriberClient.Failure.self) {
                _ = try TranscriberClient(address: bad, token: "t")
            }
        }
        #expect(throws: Never.self) { _ = try TranscriberClient(address: "http://192.168.1.10:8787/sub", token: "t") }
    }

    @Test func aTranscriptDecodesToBookTimeWords() async throws {
        StubServerProtocol.handlers["t1.test"] = { _ in
            (200, #"{"version":1,"mode":"sampled","words":[["Hello",1200],["world",1700]],"windows":[[1000,20000],[150000,20000]]}"#)
        }
        let transcript = try #require(try await client("t1.test").transcript(itemID: "abc"))
        #expect(transcript.words == [TimedWord(text: "Hello", startMs: 1200), TimedWord(text: "world", startMs: 1700)])
        #expect(transcript.windows == [.init(startMs: 1000, lengthMs: 20000), .init(startMs: 150000, lengthMs: 20000)])
        let request = try #require(StubServerProtocol.requests(for: "t1.test").first)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        #expect(request.url?.absoluteString.contains("secret") == false)
    }

    @Test func aMissingTranscriptIsNilAndABadOneIsRefused() async throws {
        StubServerProtocol.handlers["t2.test"] = { _ in (404, "{}") }
        #expect(try await client("t2.test").transcript(itemID: "abc") == nil)
        StubServerProtocol.handlers["t3.test"] = { _ in (200, #"{"version":2,"words":[]}"#) }
        await #expect(throws: TranscriberClient.Failure.malformed) { _ = try await client("t3.test").transcript(itemID: "abc") }
        StubServerProtocol.handlers["t4.test"] = { _ in (401, "") }
        await #expect(throws: TranscriberClient.Failure.unauthorised) { _ = try await client("t4.test").transcript(itemID: "abc") }
    }

    @Test func healthNeedsNoToken() async throws {
        StubServerProtocol.handlers["t5.test"] = { _ in (200, #"{"ok":true,"model":"small","device":"cpu","backend":"local","version":1}"#) }
        let health = try await client("t5.test").health()
        #expect(health.model == "small")
        #expect(StubServerProtocol.requests(for: "t5.test").first?.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func waitingQueuesOnceThenPollsToTheEnd() async throws {
        let counter = Counter()
        StubServerProtocol.handlers["t6.test"] = { request in
            let path = request.url?.path ?? ""
            if path.hasPrefix("/transcripts") {
                return counter.value < 3 ? (404, "{}") : (200, #"{"version":1,"words":[["a",1]]}"#)
            }
            if request.httpMethod == "PUT" { return (202, #"{"state":"queued","progress":0}"#) }
            counter.bump()
            return counter.value < 3 ? (200, #"{"state":"running","progress":0.5}"#) : (200, #"{"state":"done","progress":1}"#)
        }
        let seen = Counter()
        let transcript = try await client("t6.test").waitForTranscript(
            itemID: "abc", sampled: true, pollEvery: .milliseconds(5), progress: { _ in seen.bump() }
        )
        #expect(transcript.words.count == 1)
        #expect(StubServerProtocol.requests(for: "t6.test").filter { $0.httpMethod == "PUT" }.count == 1)
        #expect(seen.value >= 1)
        let put = StubServerProtocol.requests(for: "t6.test").first { $0.httpMethod == "PUT" }
        #expect(put?.url?.query == "mode=sampled")
    }

    @Test func aFailedJobSaysWhy() async throws {
        StubServerProtocol.handlers["t7.test"] = { request in
            if request.url?.path.hasPrefix("/transcripts") == true { return (404, "{}") }
            return (202, #"{"state":"failed","error":"not a book"}"#)
        }
        await #expect(throws: TranscriberClient.Failure.jobFailed("not a book")) {
            _ = try await client("t7.test").waitForTranscript(itemID: "abc", sampled: false, pollEvery: .milliseconds(5))
        }
    }

    @Test func aServerThatIsNotThereIsUnreachable() async throws {
        let dead = try TranscriberClient(address: "http://127.0.0.1:1", token: "t")
        await #expect(throws: TranscriberClient.Failure.unreachable) { _ = try await dead.health() }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    func bump() { lock.lock(); count += 1; lock.unlock() }
}

// MARK: - Does the reader count the text the way the phone does?

@Suite("Checking the reader's pages")
struct PageTextCheckTests {
    // The same vectors as the firmware's PageTextTest; if either side changes, both fail.
    @Test func hashesMatchTheFirmwaresGoldenValues() {
        func hash(_ text: String) -> UInt32 { PageTextCheck.wordHash(text.unicodeScalars) }
        #expect(hash("hello") == 0x4f9f2cab)
        #expect(hash("Hello,") == 0x4f9f2cab)
        #expect(hash("well-known") == hash("wellknown"))
        #expect(hash("wellknown") == 0x4fc0c298)
        #expect(hash("café") == 0xf87445fd)
        #expect(hash("1984") == 0x15475523)
        #expect(hash("the") == 0xb40eb21c)
        #expect(hash("…") == 0)
        #expect(hash("") == 0)
    }

    @Test func theMessageMatchesTheFirmwaresGoldenBytes() throws {
        let golden = Data([0x82, 0x00, 0x03, 0x00, 0xd2, 0x04, 0x00, 0x00,
                           0xab, 0x2c, 0x9f, 0x4f, 0x93, 0xe8, 0xa3, 0x37])
        let message = try #require(DeviceMessage.decode(golden))
        let page = DeviceMessage.PageText(position: TextPosition(spine: 3, offset: 1234), first: 0x4f9f2cab, second: 0x37a3e893)
        #expect(message == .pageText(page))
        #expect(DeviceMessage.pageText(page).encoded(seq: 0) == golden)
        #expect(DeviceMessage.decode(golden.prefix(10)) == nil)
    }

    private func document(_ text: String, spine: UInt16 = 0) -> AlignmentBuilder.Document {
        .init(spine: spine, text: .init(text: Array(text.unicodeScalars), idOffsets: [:], blockBoundaries: [0]))
    }

    private func page(_ offset: UInt32, _ first: String, _ second: String, spine: UInt16 = 0) -> DeviceMessage.PageText {
        .init(
            position: TextPosition(spine: spine, offset: offset),
            first: PageTextCheck.wordHash(first.unicodeScalars), second: PageTextCheck.wordHash(second.unicodeScalars)
        )
    }

    @Test func aPageThatStartsWhereTheTextSaysAgrees() {
        let text = "It was a bright cold day in April, and the clocks were striking thirteen."
        let check = PageTextCheck(documents: [document(text)])
        let offset = UInt32(text.distance(from: text.startIndex, to: text.range(of: "bright")!.lowerBound))
        #expect(check.check(page(offset, "bright", "cold")) == .agrees)
        // A line that begins a character early, on the space before the word, still agrees.
        #expect(check.check(page(offset - 1, "bright", "cold")) == .agrees)
        // The second word is enough when the first is a drop cap's remainder.
        #expect(check.check(page(offset, "xq", "cold")) == .agrees)
    }

    @Test func aPageThatStartsFarFromWhereTheTextSaysDoesNot() {
        let words = (0..<400).map { "w\($0 * 7919 % 10007)q" }
        let text = words.joined(separator: " ")
        let check = PageTextCheck(documents: [document(text)])
        let target = 200
        let offset = UInt32(words[..<target].reduce(0) { $0 + $1.count + 1 })
        #expect(check.check(page(offset, words[target], words[target + 1])) == .agrees)
        // The reader's offset is 90 characters too early: its words are not here.
        #expect(check.check(page(offset - 90, words[target], words[target + 1])) == .disagrees)
        // Too late, likewise.
        #expect(check.check(page(offset + 400, words[target], words[target + 1])) == .disagrees)
    }

    @Test func hyphenatedWordsMatchEitherLayout() {
        let text = "She was a well-known author of many books"
        let check = PageTextCheck(documents: [document(text)])
        let offset = UInt32(text.distance(from: text.startIndex, to: text.range(of: "well")!.lowerBound))
        #expect(check.check(page(offset, "well-known", "author")) == .agrees)
        // Laid out across a line break, the page can begin at "known".
        let known = UInt32(text.distance(from: text.startIndex, to: text.range(of: "known")!.lowerBound))
        #expect(check.check(page(known, "known", "author")) == .agrees)
    }

    @Test func nothingToCompareIsUnknownNotAFailure() {
        let check = PageTextCheck(documents: [document("hello world")])
        #expect(check.check(.init(position: TextPosition(spine: 0, offset: 0), first: 0, second: 0)) == .unknown)
        #expect(check.check(page(0, "hello", "world", spine: 9)) == .unknown)
    }

    @Test func oneOddPageIsForgivenButARunOfThemIsNot() {
        var tally = PageAgreement()
        tally.record(.agrees); tally.record(.agrees)
        #expect(tally.verdict == .unknown)           // too early to say
        tally.record(.agrees); tally.record(.disagrees)
        #expect(tally.verdict == .agrees)
        tally.record(.unknown)                        // does not count either way
        #expect(tally.checked == 4)
        for _ in 0..<4 { tally.record(.disagrees) }
        #expect(tally.verdict == .disagrees)
        #expect(tally.agreed == 3)
    }
}

// MARK: - Defects found in review, each reproduced first

@Suite("Review findings")
struct ReviewFindingsTests {
    @Test func searchingAfterTheTextHasRunOutDoesNotCrash() throws {
        let words = (0..<1_000).map { "w\($0)x" }
        let text = words.joined(separator: " ")
        let doc = AlignmentBuilder.Document(
            spine: 0, text: .init(text: Array(text.unicodeScalars), idOffsets: [:], blockBoundaries: [0])
        )
        let book = BookWords(documents: [doc])
        let estimate = try AlignmentBuilder.estimated(documents: [doc], durationMs: 1_000_000, epubBytes: 1)
        // The last match was at the final word, and 300 s of audio the ebook does not have followed.
        let range = AlignmentVerifier.searchRange(
            around: 700_000, estimate: estimate, book: book, latest: (400_000, 990), wide: false
        )
        #expect(range.isEmpty)
        #expect(range.upperBound <= book.count)
    }

    @Test func aGarbledOffsetFromTheRadioCannotCrashThePageCheck() {
        let doc = AlignmentBuilder.Document(
            spine: 0, text: .init(text: Array("hello brave new world".unicodeScalars), idOffsets: [:], blockBoundaries: [0])
        )
        let check = PageTextCheck(documents: [doc])
        let hello = PageTextCheck.wordHash("hello".unicodeScalars)
        for offset in [UInt32.max, UInt32.max - 10, UInt32.max - 59] {
            let page = DeviceMessage.PageText(position: TextPosition(spine: 0, offset: offset), first: hello, second: hello)
            #expect(check.check(page) == .disagrees)
        }
    }

    @Test func aMatchThatBeginsLateDoesNotEraseTheOpeningOfTheBook() async throws {
        let fixture = Fixture()
        let estimate = try AlignmentBuilder.estimated(
            documents: fixture.documents, durationMs: fixture.durationMs, epubBytes: 1
        )
        // The first ten minutes are credits and an unrecognisable intro: nothing in them matches.
        let late = LateStart(inner: fixture.transcriber(), silentUntilMs: 600_000)
        let clips = AlignmentVerifier.plan(durationMs: fixture.durationMs, chapterStartsMs: fixture.chapterStarts)
        let output = try await AlignmentVerifier.run(
            documents: fixture.documents, estimate: estimate, chapterAnchors: [],
            chapterStartsMs: fixture.chapterStarts,
            clips: clips, transcriber: late, durationMs: fixture.durationMs, epubBytes: 1
        )
        // Words spoken before the first match are still in the map, close to when they were spoken.
        let probes = Array(stride(from: 0, to: 1_200, by: 97))
        let early = probes.compactMap { fixture.error(of: output.map, at: $0) }
        #expect(early.count == probes.count)
        #expect(early.max()! < 5_000)
    }

    @Test func heldBackCountsClipsNotFixes() throws {
        let fixture = Fixture()
        let book = fixture.book
        // Eight perfect clips, two fixes each, 100 s apart inside one chapter.
        var fixes: [Fix] = []
        for clip in 0..<8 {
            let start = 40_000 + UInt32(clip) * 100_000
            for extra: UInt32 in [0, 10_000] {
                let time = start + extra
                let index = fixture.wordTimes.firstIndex { $0 >= time }!
                fixes.append(Fix(timeMs: fixture.wordTimes[index], wordIndex: index, position: book.positions[index], clip: clip))
            }
        }
        let result = try AlignmentRefiner.refine(
            fixes: fixes, clipsTried: 8, chapterAnchors: [], documents: fixture.documents,
            durationMs: fixture.durationMs, epubBytes: 1
        )
        #expect(result.report.heldOut == 2)           // clips 3 and 7, not four fixes
        #expect(result.report.verdict == .approximate) // two clips are too few to call it verified
        #expect(!result.map.flags.contains(.estimated) == false)
    }

    @Test func theLongestChainSurvivesTwoPlacesForOneWord() {
        // Transcript word 1 occurs at book 120 and book 105. Skipping one loses the chain 110, 120, 125.
        let sorted = [(heard: 0, book: 110), (heard: 1, book: 120), (heard: 1, book: 105), (heard: 2, book: 125)]
        let chain = TranscriptMatcher.longestIncreasing(sorted)
        #expect(chain.map(\.book) == [110, 120, 125])
        #expect(chain.map(\.heard) == [0, 1, 2])
    }

    @Test func aTranscriptServerThatNeverFinishesIsGivenUpOn() async throws {
        let stub = StubForTimeout.client()
        await #expect(throws: TranscriberClient.Failure.jobFailed("timed out")) {
            _ = try await stub.waitForTranscript(
                itemID: "abc", sampled: true, pollEvery: .milliseconds(5), giveUpAfter: .milliseconds(60)
            )
        }
    }
}

private struct LateStart: ClipTranscriber {
    let inner: FakeTranscriber
    let silentUntilMs: UInt32
    func words(startMs: UInt32, lengthMs: UInt32) async throws -> [TimedWord] {
        startMs < silentUntilMs ? [] : try await inner.words(startMs: startMs, lengthMs: lengthMs)
    }
}

private enum StubForTimeout {
    static func client() -> TranscriberClient {
        StubServerProtocol.handlers["timeout.test"] = { request in
            if request.url?.path.hasPrefix("/transcripts") == true { return (404, "{}") }
            return (200, #"{"state":"queued","progress":0}"#)
        }
        return try! TranscriberClient(address: "http://timeout.test:8787", token: "t", session: StubServerProtocol.session())
    }
}

// MARK: - Listening again where it was hard to hear

@Suite("Second look")
struct GapFillingTests {
    /// Cannot hear clips that start inside one stretch, unless the clip is off the regular grid
    /// (the first plan sits on multiples of 150 s; the second look does not).
    private struct DeafPatch: ClipTranscriber {
        let inner: FakeTranscriber
        let from: UInt32
        let to: UInt32
        func words(startMs: UInt32, lengthMs: UInt32) async throws -> [TimedWord] {
            if startMs >= from, startMs < to, startMs % 150_000 == 0 { return [] }
            return try await inner.words(startMs: startMs, lengthMs: lengthMs)
        }
    }

    @Test func aStretchTheFirstPassCouldNotHearIsListenedToAgain() async throws {
        let fixture = Fixture()
        let estimate = try AlignmentBuilder.estimated(
            documents: fixture.documents, durationMs: fixture.durationMs, epubBytes: 1
        )
        let clips = AlignmentVerifier.plan(durationMs: fixture.durationMs, chapterStartsMs: [])
        let deaf = DeafPatch(inner: fixture.transcriber(), from: 300_000, to: 1_000_000)

        let single = try await AlignmentVerifier.run(
            documents: fixture.documents, estimate: estimate, chapterAnchors: [], clips: clips,
            transcriber: deaf, durationMs: fixture.durationMs, epubBytes: 1, gapFilling: false
        )
        let filled = try await AlignmentVerifier.run(
            documents: fixture.documents, estimate: estimate, chapterAnchors: [], clips: clips,
            transcriber: deaf, durationMs: fixture.durationMs, epubBytes: 1
        )
        #expect(single.report.longestGapMs > 500_000)
        #expect(filled.report.longestGapMs < single.report.longestGapMs / 2)
        #expect(filled.report.clipsTried > single.report.clipsTried)
        #expect(filled.report.clipsTried <= single.report.clipsTried + max(30, clips.count * 2 / 5))
    }

    @Test func aBookThatNeedsNoSecondLookGetsNone() async throws {
        let fixture = Fixture()
        let estimate = try AlignmentBuilder.estimated(
            documents: fixture.documents, durationMs: fixture.durationMs, epubBytes: 1
        )
        let clips = AlignmentVerifier.plan(durationMs: fixture.durationMs, chapterStartsMs: fixture.chapterStarts)
        let output = try await AlignmentVerifier.run(
            documents: fixture.documents, estimate: estimate, chapterAnchors: [],
            chapterStartsMs: fixture.chapterStarts, clips: clips, transcriber: fixture.transcriber(),
            durationMs: fixture.durationMs, epubBytes: 1
        )
        #expect(output.report.clipsTried == clips.count)
        #expect(output.report.p90ErrorMs != nil)
    }

    @Test func oldSavedReportsStillLoad() throws {
        let old = #"{"medianErrorMs":2405,"verdict":"approximate","clipsTried":377,"worstErrorMs":11602,"anchorsUsed":589,"clipsMatched":294,"heldOut":58,"longestGapMs":441330}"#
        let report = try JSONDecoder().decode(AlignmentReport.self, from: Data(old.utf8))
        #expect(report.p90ErrorMs == nil)
        #expect(report.verdict == .approximate)
    }
}

// MARK: - Every word, from a full transcript

@Suite("Word by word")
struct FullAlignerTests {
    private func transcript(_ fixture: Fixture, dropping: Int = 20, mishearing: Int = 31) -> [TimedWord] {
        zip(fixture.words, fixture.wordTimes).enumerated().compactMap { index, pair in
            if dropping > 0, index % dropping == 0 { return nil }
            return TimedWord(text: mishearing > 0 && index % mishearing == 0 ? "zzzz" : pair.0, startMs: pair.1)
        }
    }

    @Test func everyWordLandsWithinAFractionOfASecond() throws {
        let fixture = Fixture()
        let output = try FullAligner.align(
            transcript: transcript(fixture), documents: fixture.documents, durationMs: fixture.durationMs, epubBytes: 1
        )
        var worst: UInt32 = 0
        var total: UInt64 = 0
        for index in 0..<fixture.words.count {
            let error = fixture.error(of: output.map, at: index)!
            worst = max(worst, error)
            total += UInt64(error)
        }
        #expect(worst < 1_200)
        #expect(total / UInt64(fixture.words.count) < 250)
        #expect(output.report.verdict == .verified)
        #expect(output.report.wordsTotal == fixture.words.count)
        #expect(Double(output.report.wordsMatched!) / Double(fixture.words.count) > 0.8)
        #expect(output.map.flags.contains(.checked))
    }

    @Test func theMapHasFarFewerEntriesThanWords() throws {
        let fixture = Fixture()
        let output = try FullAligner.align(
            transcript: transcript(fixture, dropping: 0, mishearing: 0),
            documents: fixture.documents, durationMs: fixture.durationMs, epubBytes: 1
        )
        // Words take the same time whatever their length here, which is a little off a straight line in
        // letters, so some entries are needed; a real narrator's pace is looser still.
        #expect(output.map.entries.count < fixture.words.count / 3)
        for index in stride(from: 0, to: fixture.words.count, by: 97) {
            #expect(fixture.error(of: output.map, at: index)! < 300)
        }
    }

    @Test func textTheNarratorNeverReadDoesNotShiftTheRest() throws {
        let fixture = Fixture()
        // A foreword and a table of contents sit in front of the book and are never spoken.
        let front = Fixture(seed: 55, speeds: [300], wordsPerChapter: 500).documents[0]
        let prefixed = [AlignmentBuilder.Document(spine: 0, text: front.text)] + fixture.documents.map {
            AlignmentBuilder.Document(spine: $0.spine + 1, text: $0.text)
        }
        let output = try FullAligner.align(
            transcript: transcript(fixture), documents: prefixed, durationMs: fixture.durationMs, epubBytes: 1
        )
        let book = BookWords(documents: prefixed)
        let shift = BookWords(documents: [front]).count
        var worst: UInt32 = 0
        for index in stride(from: 0, to: fixture.words.count, by: 41) {
            let position = book.positions[index + shift]
            let predicted = output.map.time(at: position)!
            let truth = fixture.wordTimes[index]
            worst = max(worst, predicted > truth ? predicted - truth : truth - predicted)
        }
        #expect(worst < 1_500)
    }

    @Test func aDifferentBookIsRefusedNotForced() throws {
        let fixture = Fixture()
        let other = Fixture(seed: 4242)
        let output = try FullAligner.align(
            transcript: transcript(other), documents: fixture.documents, durationMs: fixture.durationMs, epubBytes: 1
        )
        #expect(output.report.verdict == .notTheSameBook)
        #expect(output.map.flags.contains(.estimated))
    }

    @Test func aRepeatedRefrainDoesNotPullTheAlignmentOffCourse() throws {
        // A chorus that appears many times must not let one occurrence stand in for another.
        let fixture = Fixture()
        var words = fixture.words
        let refrain = ["la", "la", "la", "la", "la", "la", "la", "la", "la", "la"]
        for slot in stride(from: 300, to: 11_000, by: 1_500) {
            words.replaceSubrange(slot..<(slot + refrain.count), with: refrain)
        }
        // Rebuild documents with the refrains in the text.
        let rebuilt = fixture.documents.indices.map { chapter -> AlignmentBuilder.Document in
            var text = ""
            for index in 0..<fixture.wordsPerChapter {
                let word = words[chapter * fixture.wordsPerChapter + index]
                text += index % 12 == 0 ? word.prefix(1).uppercased() + word.dropFirst() : word
                text += index % 12 == 11 ? ". " : " "
            }
            return .init(spine: UInt16(chapter), text: .init(text: Array(text.unicodeScalars), idOffsets: [:], blockBoundaries: [0]))
        }
        let heard = zip(words, fixture.wordTimes).map { TimedWord(text: $0, startMs: $1) }
        let output = try FullAligner.align(
            transcript: heard, documents: rebuilt, durationMs: fixture.durationMs, epubBytes: 1
        )
        let book = BookWords(documents: rebuilt)
        var worst: UInt32 = 0
        for index in stride(from: 0, to: words.count, by: 53) {
            let predicted = output.map.time(at: book.positions[index])!
            let truth = fixture.wordTimes[index]
            worst = max(worst, predicted > truth ? predicted - truth : truth - predicted)
        }
        #expect(worst < 1_000)
    }

    @Test func aLongBookIsAlignedInReasonableTime() throws {
        let fixture = Fixture(seed: 9, speeds: [380, 410, 360], wordsPerChapter: 40_000)   // 120,000 words
        let start = ContinuousClock.now
        let output = try FullAligner.align(
            transcript: transcript(fixture), documents: fixture.documents, durationMs: fixture.durationMs, epubBytes: 1
        )
        let elapsed = ContinuousClock.now - start
        #expect(elapsed < .seconds(30))
        #expect(output.report.verdict == .verified)
    }
}

// MARK: - Carrying on after an interruption

@Suite("Resuming a check")
struct ResumeTests {
    /// Lets a few clips through and then stops the whole check, as a locked phone would.
    private final class Interrupter: ClipTranscriber, @unchecked Sendable {
        let inner: FakeTranscriber
        let after: Int
        private let lock = NSLock()
        private var calls = 0
        private var heard: [UInt32] = []
        init(inner: FakeTranscriber, after: Int) { self.inner = inner; self.after = after }
        var clipsHeard: [UInt32] { lock.lock(); defer { lock.unlock() }; return heard }
        private func record(_ startMs: UInt32) -> Bool {
            lock.lock(); defer { lock.unlock() }
            calls += 1
            let stop = after > 0 && calls > after
            if !stop { heard.append(startMs) }
            return stop
        }
        func words(startMs: UInt32, lengthMs: UInt32) async throws -> [TimedWord] {
            if record(startMs) { throw CancellationError() }
            return try await inner.words(startMs: startMs, lengthMs: lengthMs)
        }
    }

    private final class Saved: @unchecked Sendable {
        private let lock = NSLock()
        private var latest: AlignmentVerifier.Checkpoint?
        var value: AlignmentVerifier.Checkpoint? { lock.lock(); defer { lock.unlock() }; return latest }
        func set(_ checkpoint: AlignmentVerifier.Checkpoint) { lock.lock(); latest = checkpoint; lock.unlock() }
    }

    @Test func anInterruptedCheckFinishesWithTheSameMapAsAnUninterruptedOne() async throws {
        let fixture = Fixture()
        let estimate = try AlignmentBuilder.estimated(
            documents: fixture.documents, durationMs: fixture.durationMs, epubBytes: 1
        )
        let clips = AlignmentVerifier.plan(durationMs: fixture.durationMs, chapterStartsMs: fixture.chapterStarts)

        let straight = try await AlignmentVerifier.run(
            documents: fixture.documents, estimate: estimate, chapterAnchors: [],
            chapterStartsMs: fixture.chapterStarts, clips: clips, transcriber: fixture.transcriber(),
            durationMs: fixture.durationMs, epubBytes: 1
        )

        // First attempt: cut off after 12 clips (the saved progress is what survives).
        let saved = Saved()
        let interrupter = Interrupter(inner: fixture.transcriber(), after: 12)
        do {
            _ = try await AlignmentVerifier.run(
                documents: fixture.documents, estimate: estimate, chapterAnchors: [],
                chapterStartsMs: fixture.chapterStarts, clips: clips, transcriber: interrupter,
                durationMs: fixture.durationMs, epubBytes: 1, onCheckpoint: { saved.set($0) }
            )
            Issue.record("expected the first run to be interrupted")
        } catch is CancellationError {}
        let checkpoint = try #require(saved.value)
        #expect(checkpoint.attempted.count == 12)   // the clip being heard when the stop came is not counted

        // The checkpoint survives being written down and read back.
        let revived = try JSONDecoder().decode(
            AlignmentVerifier.Checkpoint.self, from: try JSONEncoder().encode(checkpoint)
        )
        #expect(revived == checkpoint)

        // Second attempt: carries on, listens to nothing twice, and ends where the straight run did.
        let second = Interrupter(inner: fixture.transcriber(), after: 0)
        let resumed = try await AlignmentVerifier.run(
            documents: fixture.documents, estimate: estimate, chapterAnchors: [],
            chapterStartsMs: fixture.chapterStarts, clips: [], transcriber: second,
            durationMs: fixture.durationMs, epubBytes: 1, resumingFrom: revived
        )
        let alreadyDone = Set(revived.attempted.map(\.startMs))
        #expect(second.clipsHeard.allSatisfy { !alreadyDone.contains($0) })
        #expect(resumed.map == straight.map)
        #expect(resumed.report == straight.report)
    }
}
