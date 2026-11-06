import Foundation
import Persistence
import SwiftData

/// The journal, on SwiftData.
///
/// Writes land here before any network call; nothing in the app changes a
/// position except through this actor.
@ModelActor
public actor SwiftDataJournalStore: ProgressJournalStore {
    public func append(_ entry: ProgressJournalEntry) async throws {
        modelContext.insert(Self.record(from: entry))
        try modelContext.save()
    }

    /// Appends and returns what the app should act on, having resolved the new
    /// entry against what was already known.
    public func appendAndResolve(
        _ entry: ProgressJournalEntry,
        resolver: ProgressConflictResolver
    ) async throws -> ProgressConflictOutcome {
        let existing = try currentPosition(
            forItemID: entry.position.itemID,
            episodeID: entry.position.episodeID
        )
        modelContext.insert(Self.record(from: entry))
        try modelContext.save()

        // A position this device just produced is not in conflict with itself.
        guard entry.origin == .remote else { return .noChange }
        return resolver.resolve(local: existing, remote: entry.position)
    }

    public func entries(forItemID itemID: String, episodeID: String?, limit: Int) async throws -> [ProgressJournalEntry] {
        var descriptor = FetchDescriptor<JournalEntryRecord>(
            predicate: Self.predicate(itemID: itemID, episodeID: episodeID),
            sortBy: [SortDescriptor(\.positionUpdatedAt, order: .reverse)]
        )
        descriptor.fetchLimit = limit
        return try modelContext.fetch(descriptor).map(Self.entry(from:))
    }

    public func pendingEntries(limit: Int) async throws -> [ProgressJournalEntry] {
        let pending = ProgressJournalEntry.SyncState.pending.rawValue
        var descriptor = FetchDescriptor<JournalEntryRecord>(
            predicate: #Predicate { $0.syncStateRaw == pending },
            sortBy: [SortDescriptor(\.positionUpdatedAt)]
        )
        descriptor.fetchLimit = limit
        return try modelContext.fetch(descriptor).map(Self.entry(from:))
    }

    public func markSynced(ids: [UUID]) async throws {
        try setState(ProgressJournalEntry.SyncState.synced, for: ids)
    }

    public func markFailed(ids: [UUID]) async throws {
        try setState(ProgressJournalEntry.SyncState.failed, for: ids, incrementAttempts: true)
    }

    public func latestPosition(forItemID itemID: String, episodeID: String?) async throws -> ProgressPosition? {
        try currentPosition(forItemID: itemID, episodeID: episodeID)
    }

    /// The most recent position per item, for restoring "Continue" offline.
    public func latestPositions(serverID: UUID, limit: Int = 50) async throws -> [ProgressPosition] {
        var descriptor = FetchDescriptor<JournalEntryRecord>(
            predicate: #Predicate { $0.serverID == serverID },
            sortBy: [SortDescriptor(\.positionUpdatedAt, order: .reverse)]
        )
        descriptor.fetchLimit = limit * 10
        var seen = Set<String>()
        var results: [ProgressPosition] = []
        for record in try modelContext.fetch(descriptor) {
            let key = "\(record.itemID)/\(record.episodeID ?? "")"
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            results.append(Self.position(from: record))
            if results.count >= limit { break }
        }
        return results
    }

    /// Groups pending entries into the offline sessions ABS wants.
    ///
    /// One session per uninterrupted listen rather than one request per
    /// position: a two-hour offline listen is a few hundred journal entries
    /// and should be a handful of sessions.
    public func pendingSessions(limit: Int = 50) async throws -> [(sessionID: String, entries: [ProgressJournalEntry])] {
        let pending = try await pendingEntries(limit: limit * 50)
        var groups: [String: [ProgressJournalEntry]] = [:]
        var order: [String] = []
        for entry in pending where entry.origin == .local {
            let key = entry.sessionID ?? entry.id.uuidString
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(entry)
        }
        return order.prefix(limit).compactMap { key in
            guard let entries = groups[key] else { return nil }
            return (key, entries)
        }
    }

    /// The days this device recorded listening on, for the streak.
    ///
    /// Only local entries count: a position that arrived from another device
    /// means someone listened, but not here, and a streak built from remote
    /// entries would count the same evening twice.
    public func listeningDays(serverID: UUID, since: Date) async throws -> [Date] {
        let local = ProgressJournalEntry.Origin.local.rawValue
        let descriptor = FetchDescriptor<JournalEntryRecord>(
            predicate: #Predicate {
                $0.serverID == serverID && $0.originRaw == local && $0.positionUpdatedAt >= since
            },
            sortBy: [SortDescriptor(\.positionUpdatedAt, order: .reverse)]
        )
        return try modelContext.fetch(descriptor).map(\.positionUpdatedAt)
    }

    /// Local entries for the statistics screen.
    public func entriesForStats(serverID: UUID, since: Date) async throws -> [ProgressJournalEntry] {
        let local = ProgressJournalEntry.Origin.local.rawValue
        let descriptor = FetchDescriptor<JournalEntryRecord>(
            predicate: #Predicate {
                $0.serverID == serverID && $0.originRaw == local && $0.positionUpdatedAt >= since
            },
            sortBy: [SortDescriptor(\.positionUpdatedAt)]
        )
        return try modelContext.fetch(descriptor).map(Self.entry(from:))
    }

    /// The newest position *this device* recorded, ignoring anything that came
    /// from the server. What an incoming position is compared against to see
    /// whether it is only our own write coming back.
    public func latestLocalPosition(forItemID itemID: String, episodeID: String?) async throws -> ProgressPosition? {
        let local = ProgressJournalEntry.Origin.local.rawValue
        var descriptor = FetchDescriptor<JournalEntryRecord>(
            predicate: Self.predicate(itemID: itemID, episodeID: episodeID),
            sortBy: [SortDescriptor(\.positionUpdatedAt, order: .reverse)]
        )
        // Echoes can outnumber our own entries many times over in an older
        // journal, so look a good way back rather than at the newest handful.
        descriptor.fetchLimit = 400
        return try modelContext.fetch(descriptor)
            .first { $0.originRaw == local }
            .map(Self.position(from:))
    }

    /// Keeps the journal useful without letting it grow without bound.
    ///
    /// The journal is not only a sync queue. The history screen, the
    /// statistics, the streak and the goals are all computed from it, so
    /// pruning it hard is deleting the listener's past. An earlier version
    /// kept the newest **40 entries per book** — about ten minutes of
    /// listening at the sync interval — which is how a listening history ended
    /// up reaching back no further than the last sitting.
    ///
    /// What it does now, never touching anything that has not reached the
    /// server:
    /// - **Echoes** of our own writes are deleted. They add nothing and, left
    ///   in, made up most of the journal.
    /// - **Other devices' positions** are kept ten per book: the latest few
    ///   are what a conflict is decided from.
    /// - **Our own entries** are kept in full for `keepingFullDays` days, and
    ///   after that thinned to one every ten minutes. Thinning preserves what
    ///   the statistics measure — how far the position moved, and when — at a
    ///   fraction of the size.
    public func prune(
        now: Date = .now,
        keepingFullDays: Int = 90,
        remotePerItem: Int = 10
    ) async throws {
        let synced = ProgressJournalEntry.SyncState.synced.rawValue
        let local = ProgressJournalEntry.Origin.local.rawValue
        let all = try modelContext.fetch(
            FetchDescriptor<JournalEntryRecord>(sortBy: [SortDescriptor(\.positionUpdatedAt, order: .reverse)])
        )

        func key(_ record: JournalEntryRecord) -> String { "\(record.itemID)/\(record.episodeID ?? "")" }

        // Our own marks per book, oldest first, for the echo test.
        var localMarks: [String: [ProgressEcho.Mark]] = [:]
        for record in all.reversed() where record.originRaw == local {
            localMarks[key(record), default: []].append(
                ProgressEcho.Mark(at: record.positionUpdatedAt, position: record.currentTime)
            )
        }

        let cutoff = now.addingTimeInterval(-TimeInterval(keepingFullDays) * 86_400)
        var remoteKept: [String: Int] = [:]
        var thinned = Set<String>()
        var removed = false

        for record in all {
            guard record.syncStateRaw == synced else { continue }
            let itemKey = key(record)

            if record.originRaw == local {
                guard record.positionUpdatedAt < cutoff else { continue }
                let bucket = "\(itemKey)/\(Int(record.positionUpdatedAt.timeIntervalSince1970 / 600))"
                if !thinned.insert(bucket).inserted {
                    modelContext.delete(record)
                    removed = true
                }
                continue
            }

            let mark = ProgressEcho.Mark(at: record.positionUpdatedAt, position: record.currentTime)
            if ProgressEcho.isEcho(mark, amongSorted: localMarks[itemKey] ?? []) {
                modelContext.delete(record)
                removed = true
                continue
            }
            remoteKept[itemKey, default: 0] += 1
            if remoteKept[itemKey]! > remotePerItem {
                modelContext.delete(record)
                removed = true
            }
        }
        if removed { try modelContext.save() }
    }

    // MARK: - Private

    /// Named apart from the async protocol method, which would otherwise
    /// shadow it and make every internal call an `await`.
    private func currentPosition(forItemID itemID: String, episodeID: String?) throws -> ProgressPosition? {
        var descriptor = FetchDescriptor<JournalEntryRecord>(
            predicate: Self.predicate(itemID: itemID, episodeID: episodeID),
            sortBy: [SortDescriptor(\.positionUpdatedAt, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first.map(Self.position(from:))
    }

    private func setState(
        _ state: ProgressJournalEntry.SyncState,
        for ids: [UUID],
        incrementAttempts: Bool = false
    ) throws {
        guard !ids.isEmpty else { return }
        let idSet = Set(ids)
        let records = try modelContext.fetch(
            FetchDescriptor<JournalEntryRecord>(predicate: #Predicate { idSet.contains($0.id) })
        )
        for record in records {
            record.syncStateRaw = state.rawValue
            if incrementAttempts { record.attemptCount += 1 }
        }
        try modelContext.save()
    }

    private static func predicate(itemID: String, episodeID: String?) -> Predicate<JournalEntryRecord> {
        if let episodeID {
            return #Predicate { $0.itemID == itemID && $0.episodeID == episodeID }
        }
        return #Predicate { $0.itemID == itemID && $0.episodeID == nil }
    }

    private static func record(from entry: ProgressJournalEntry) -> JournalEntryRecord {
        JournalEntryRecord(
            id: entry.id,
            serverID: entry.serverID,
            itemID: entry.position.itemID,
            episodeID: entry.position.episodeID,
            currentTime: entry.position.currentTime ?? 0,
            duration: entry.position.duration ?? 0,
            ebookLocation: entry.position.ebookLocation,
            ebookProgress: entry.position.ebookProgress,
            isFinished: entry.position.isFinished,
            positionUpdatedAt: entry.position.updatedAt,
            deviceID: entry.position.deviceID,
            deviceLabel: entry.position.deviceLabel,
            originRaw: entry.origin.rawValue,
            syncStateRaw: entry.syncState.rawValue,
            recordedAt: entry.recordedAt,
            attemptCount: entry.attemptCount,
            sessionID: entry.sessionID,
            timeListening: entry.timeListening
        )
    }

    private static func position(from record: JournalEntryRecord) -> ProgressPosition {
        ProgressPosition(
            itemID: record.itemID,
            episodeID: record.episodeID,
            currentTime: record.currentTime,
            duration: record.duration > 0 ? record.duration : nil,
            ebookLocation: record.ebookLocation,
            ebookProgress: record.ebookProgress,
            isFinished: record.isFinished,
            updatedAt: record.positionUpdatedAt,
            deviceID: record.deviceID,
            deviceLabel: record.deviceLabel
        )
    }

    private static func entry(from record: JournalEntryRecord) -> ProgressJournalEntry {
        ProgressJournalEntry(
            id: record.id,
            serverID: record.serverID,
            position: position(from: record),
            origin: ProgressJournalEntry.Origin(rawValue: record.originRaw) ?? .local,
            syncState: ProgressJournalEntry.SyncState(rawValue: record.syncStateRaw) ?? .pending,
            recordedAt: record.recordedAt,
            attemptCount: record.attemptCount,
            sessionID: record.sessionID,
            timeListening: record.timeListening
        )
    }
}
