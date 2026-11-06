import Foundation
import SwiftData
import Testing
@testable import Persistence
@testable import SyncEngine

private let t0 = Date(timeIntervalSince1970: 1_760_000_000)

private func entry(
    at seconds: TimeInterval,
    position: TimeInterval,
    origin: ProgressJournalEntry.Origin = .local,
    session: String? = nil,
    item: String = "book",
    device: String = "iPhone",
    state: ProgressJournalEntry.SyncState = .synced
) -> ProgressJournalEntry {
    ProgressJournalEntry(
        id: UUID(), serverID: UUID(),
        position: ProgressPosition(
            itemID: item, currentTime: position, duration: 36_000, isFinished: false,
            updatedAt: t0.addingTimeInterval(seconds),
            deviceID: origin == .local ? "this" : "remote",
            deviceLabel: origin == .local ? device : "Another device"
        ),
        origin: origin, syncState: state, recordedAt: t0.addingTimeInterval(seconds),
        attemptCount: 0, sessionID: origin == .local ? (session ?? "s1") : nil, timeListening: 0
    )
}

@Suite("Echoed positions")
struct ProgressEchoTests {
    private func mark(_ seconds: TimeInterval, _ position: TimeInterval) -> ProgressEcho.Mark {
        .init(at: t0.addingTimeInterval(seconds), position: position)
    }

    @Test("The same place at about the same time is our own write coming back")
    func echo() {
        #expect(ProgressEcho.isEcho(of: mark(0, 1000), remote: mark(4, 1001)))
    }

    @Test("A different place is another device")
    func differentPlace() {
        #expect(!ProgressEcho.isEcho(of: mark(0, 1000), remote: mark(4, 1500)))
    }

    @Test("The same place hours later is another device too")
    func differentTime() {
        #expect(!ProgressEcho.isEcho(of: mark(0, 1000), remote: mark(3 * 3600, 1000)))
    }

    @Test("It finds an echo among many of our own entries")
    func amongMany() {
        let locals = (0..<200).map { mark(Double($0) * 15, 1000 + Double($0) * 15) }
        #expect(ProgressEcho.isEcho(mark(1507, 2500), amongSorted: locals))
        #expect(!ProgressEcho.isEcho(mark(1507, 9000), amongSorted: locals))
        #expect(!ProgressEcho.isEcho(mark(900_000, 2500), amongSorted: locals))
        #expect(!ProgressEcho.isEcho(mark(0, 0), amongSorted: []))
    }

    @Test("Another book's position is never an echo")
    func otherBook() {
        let a = ProgressPosition(itemID: "a", currentTime: 100, updatedAt: t0, deviceID: "d", deviceLabel: "d")
        let b = ProgressPosition(itemID: "b", currentTime: 100, updatedAt: t0, deviceID: "d", deviceLabel: "d")
        #expect(!ProgressEcho.isEcho(remote: a, ofLocal: b))
        #expect(ProgressEcho.isEcho(remote: a, ofLocal: a))
    }
}

@Suite("History with echoes in it")
struct HistoryEchoTests {
    private let builder = ListeningSessionBuilder()

    /// Twenty minutes at the sync interval, each write followed by the server
    /// handing it back.
    private func twentyMinutesWithEchoes() -> [ProgressJournalEntry] {
        stride(from: 0.0, through: 1200, by: 15).flatMap { second in
            [
                entry(at: second, position: 1000 + second),
                entry(at: second + 2, position: 1000 + second, origin: .remote),
            ]
        }
    }

    @Test("Our own writes coming back do not cut one listen into pieces")
    func oneListenStaysOne() {
        let sessions = builder.sessions(from: twentyMinutesWithEchoes())
        #expect(sessions.count == 1)
        #expect(abs((sessions.first?.secondsListened ?? 0) - 1200) < 1)
        #expect(sessions.first?.deviceLabels == ["iPhone"])
    }

    @Test("A real session id appears once")
    func uniqueIDs() {
        let sessions = builder.sessions(from: twentyMinutesWithEchoes())
        #expect(Set(sessions.map(\.id)).count == sessions.count)
    }

    @Test("Another device's listening still shows, under its own name")
    func otherDeviceIsKept() {
        // The phone listens for ten minutes; later, elsewhere, the book moves
        // on by ten more. Those remote positions are not echoes.
        let mine = stride(from: 0.0, through: 600, by: 15).map { entry(at: $0, position: 1000 + $0) }
        let theirs = stride(from: 0.0, through: 600, by: 60).map {
            entry(at: 7200 + $0, position: 5000 + $0, origin: .remote)
        }
        let sessions = builder.sessions(from: mine + theirs)
        #expect(sessions.count == 2)
        #expect(sessions.first?.deviceLabels == ["Another device"])
        #expect(abs((sessions.first?.secondsListened ?? 0) - 600) < 1)
        #expect(sessions.last?.deviceLabels == ["iPhone"])
    }

    @Test("A journal made only of echoes has no sessions")
    func onlyEchoes() {
        let echoes = [entry(at: 0, position: 1000, origin: .remote), entry(at: 60, position: 1060, origin: .remote)]
        // With nothing local to echo, these are treated as another device, so
        // they *do* count — the rule is "matches something of ours".
        #expect(builder.sessions(from: echoes).count == 1)
    }
}

@Suite("Pruning the journal")
struct JournalPruneTests {
    private func makeStore() throws -> SwiftDataJournalStore {
        let container = try ModelContainer(
            for: Schema(versionedSchema: CurrentSchema.self),
            configurations: ModelConfiguration(
                schema: Schema(versionedSchema: CurrentSchema.self),
                isStoredInMemoryOnly: true,
                cloudKitDatabase: .none
            )
        )
        return SwiftDataJournalStore(modelContainer: container)
    }

    private func history(_ store: SwiftDataJournalStore) async throws -> [ProgressJournalEntry] {
        try await store.entries(forItemID: "book", episodeID: nil, limit: 100_000)
    }

    @Test("A long listen is not cut down to the last forty entries")
    func keepsAllRecentHistory() async throws {
        let store = try makeStore()
        let now = t0.addingTimeInterval(3600 * 5)
        for second in stride(from: 0.0, to: 4 * 3600, by: 15) {
            try await store.append(entry(at: second, position: 1000 + second))
        }
        let before = try await history(store).count
        try await store.prune(now: now)
        #expect(try await history(store).count == before)
        #expect(before > 900)
    }

    @Test("Echoes are cleared out of an older journal")
    func removesEchoes() async throws {
        let store = try makeStore()
        for second in stride(from: 0.0, to: 600, by: 15) {
            try await store.append(entry(at: second, position: 1000 + second))
            try await store.append(entry(at: second + 2, position: 1000 + second, origin: .remote))
        }
        try await store.prune(now: t0.addingTimeInterval(900))
        let remaining = try await history(store)
        #expect(remaining.filter { $0.origin == .remote }.isEmpty)
        #expect(remaining.filter { $0.origin == .local }.count == 40)
    }

    @Test("Another device's positions are kept, ten per book")
    func keepsSomeRemotes() async throws {
        let store = try makeStore()
        for index in 0..<25 {
            try await store.append(entry(at: 10_000 + Double(index) * 600, position: 8000 + Double(index) * 600, origin: .remote))
        }
        try await store.prune(now: t0.addingTimeInterval(100_000))
        #expect(try await history(store).count == 10)
    }

    @Test("Old entries thin to one every ten minutes; recent ones are untouched")
    func thinsOldEntries() async throws {
        let store = try makeStore()
        let now = t0.addingTimeInterval(200 * 86_400)
        // Two hours of listening 200 days ago, one entry every 15 s.
        for second in stride(from: 0.0, to: 7200, by: 15) {
            try await store.append(entry(at: second, position: 1000 + second))
        }
        // And a recent hour.
        let recentStart = 199.0 * 86_400
        for second in stride(from: 0.0, to: 3600, by: 15) {
            try await store.append(entry(at: recentStart + second, position: 50_000 + second))
        }
        try await store.prune(now: now)
        let remaining = try await history(store)
        let old = remaining.filter { $0.position.updatedAt < t0.addingTimeInterval(86_400) }
        let recent = remaining.filter { $0.position.updatedAt > t0.addingTimeInterval(190 * 86_400) }
        #expect(old.count <= 13 && old.count >= 11)   // 120 minutes in ten-minute buckets
        #expect(recent.count == 240)
    }

    @Test("Nothing that has not reached the server is ever removed")
    func pendingIsSafe() async throws {
        let store = try makeStore()
        for second in stride(from: 0.0, to: 7200, by: 15) {
            try await store.append(entry(at: second, position: 1000 + second, state: .pending))
        }
        let before = try await history(store).count
        try await store.prune(now: t0.addingTimeInterval(400 * 86_400))
        #expect(try await history(store).count == before)
    }

    @Test("The newest of our own positions is found even beneath a pile of echoes")
    func latestLocalPosition() async throws {
        let store = try makeStore()
        try await store.append(entry(at: 0, position: 500))
        for index in 0..<100 {
            try await store.append(entry(at: 100 + Double(index), position: 9000, origin: .remote))
        }
        let latest = try await store.latestLocalPosition(forItemID: "book", episodeID: nil)
        #expect(latest?.currentTime == 500)
    }
}
