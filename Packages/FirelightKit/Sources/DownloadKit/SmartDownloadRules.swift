import Foundation

/// What Firelight downloads and removes on its own.
///
/// Pure rules, so "does it fetch the next book yet?" is a test rather than a
/// week of waiting. Automatic behaviour around someone's storage has to be
/// predictable, and predictable means testable.
public struct SmartDownloadRules: Sendable, Hashable, Codable {
    /// Fetch the next book in a series once the current one passes this.
    public var nextInSeriesThreshold: Double
    /// Remove a finished download after this many days. Zero means never.
    public var removeFinishedAfterDays: Int
    public var isAutoDownloadEnabled: Bool
    public var isAutoRemoveEnabled: Bool
    /// Default on, per the spec: nobody wants a 2 GB book on cellular.
    public var wifiOnly: Bool
    /// Finished downloads are cleared, oldest first, once downloads pass this.
    public var isStorageCapEnabled: Bool
    public var storageCapBytes: Int64

    /// The caps the picker offers, in gigabytes.
    public static let capChoicesGB: [Int] = [2, 5, 10, 20, 50]

    public static let `default` = SmartDownloadRules(
        nextInSeriesThreshold: 0.8,
        removeFinishedAfterDays: 7,
        isAutoDownloadEnabled: false,
        isAutoRemoveEnabled: false,
        wifiOnly: true,
        isStorageCapEnabled: false,
        storageCapBytes: Int64(10) * 1_000_000_000
    )

    public init(
        nextInSeriesThreshold: Double,
        removeFinishedAfterDays: Int,
        isAutoDownloadEnabled: Bool,
        isAutoRemoveEnabled: Bool,
        wifiOnly: Bool,
        isStorageCapEnabled: Bool = false,
        storageCapBytes: Int64 = Int64(10) * 1_000_000_000
    ) {
        self.nextInSeriesThreshold = nextInSeriesThreshold
        self.removeFinishedAfterDays = removeFinishedAfterDays
        self.isAutoDownloadEnabled = isAutoDownloadEnabled
        self.isAutoRemoveEnabled = isAutoRemoveEnabled
        self.wifiOnly = wifiOnly
        self.isStorageCapEnabled = isStorageCapEnabled
        self.storageCapBytes = max(0, storageCapBytes)
    }

    /// Settings written by an older build lack the cap. Decoding them with the
    /// synthesised initialiser would throw, and the caller treats a throw as
    /// "no settings", silently resetting everything the listener had chosen.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let base = Self.default
        self.init(
            nextInSeriesThreshold: try container.decodeIfPresent(Double.self, forKey: .nextInSeriesThreshold) ?? base.nextInSeriesThreshold,
            removeFinishedAfterDays: try container.decodeIfPresent(Int.self, forKey: .removeFinishedAfterDays) ?? base.removeFinishedAfterDays,
            isAutoDownloadEnabled: try container.decodeIfPresent(Bool.self, forKey: .isAutoDownloadEnabled) ?? base.isAutoDownloadEnabled,
            isAutoRemoveEnabled: try container.decodeIfPresent(Bool.self, forKey: .isAutoRemoveEnabled) ?? base.isAutoRemoveEnabled,
            wifiOnly: try container.decodeIfPresent(Bool.self, forKey: .wifiOnly) ?? base.wifiOnly,
            isStorageCapEnabled: try container.decodeIfPresent(Bool.self, forKey: .isStorageCapEnabled) ?? base.isStorageCapEnabled,
            storageCapBytes: try container.decodeIfPresent(Int64.self, forKey: .storageCapBytes) ?? base.storageCapBytes
        )
    }

    /// The minimum a candidate needs for the rules to reason about it.
    public struct Candidate: Sendable, Hashable {
        public let itemID: String
        public let seriesBaseName: String?
        public let seriesSequence: Double?
        public let progressFraction: Double
        public let isFinished: Bool
        public let isDownloaded: Bool
        public let finishedAt: Date?
        /// What the download occupies on disk. Zero when it is not downloaded.
        public let bytes: Int64

        public init(
            itemID: String,
            seriesBaseName: String?,
            seriesSequence: Double?,
            progressFraction: Double,
            isFinished: Bool,
            isDownloaded: Bool,
            finishedAt: Date? = nil,
            bytes: Int64 = 0
        ) {
            self.itemID = itemID
            self.seriesBaseName = seriesBaseName
            self.seriesSequence = seriesSequence
            self.progressFraction = progressFraction
            self.isFinished = isFinished
            self.isDownloaded = isDownloaded
            self.finishedAt = finishedAt
            self.bytes = bytes
        }
    }

    /// Which books to fetch next.
    ///
    /// Only the book immediately after one you are nearly through, and only
    /// when it is not already here. Downloading a whole series unasked is a
    /// way to fill someone's phone.
    public func itemsToDownload(from candidates: [Candidate]) -> [String] {
        guard isAutoDownloadEnabled else { return [] }

        var result: [String] = []
        let bySeries = Dictionary(grouping: candidates.filter { $0.seriesBaseName != nil }) {
            $0.seriesBaseName!
        }

        for (_, booksInSeries) in bySeries {
            let ordered = booksInSeries.sorted {
                ($0.seriesSequence ?? .greatestFiniteMagnitude) < ($1.seriesSequence ?? .greatestFiniteMagnitude)
            }
            guard let current = ordered.last(where: {
                $0.progressFraction >= nextInSeriesThreshold || $0.isFinished
            }) else { continue }

            let currentSequence = current.seriesSequence ?? .greatestFiniteMagnitude
            guard let next = ordered.first(where: {
                ($0.seriesSequence ?? .greatestFiniteMagnitude) > currentSequence
                && !$0.isFinished
                && !$0.isDownloaded
            }) else { continue }

            result.append(next.itemID)
        }
        return result.sorted()
    }

    /// Which downloads have outstayed their welcome.
    public func itemsToRemove(from candidates: [Candidate], now: Date = .now) -> [String] {
        guard isAutoRemoveEnabled, removeFinishedAfterDays > 0 else { return [] }
        let cutoff = TimeInterval(removeFinishedAfterDays) * 86_400

        return candidates
            .filter { $0.isDownloaded && $0.isFinished }
            .filter { candidate in
                guard let finishedAt = candidate.finishedAt else { return false }
                return now.timeIntervalSince(finishedAt) >= cutoff
            }
            .map(\.itemID)
            .sorted()
    }

    /// Which finished downloads to clear to bring storage back under the cap.
    ///
    /// Only books that are *finished* are ever offered. A cap that deleted the
    /// book you are halfway through, or the one you queued for tomorrow's
    /// drive, would be worse than no cap, so when finished books are not
    /// enough the downloads stay over the limit and the screen says so.
    /// Oldest finish goes first; a book with no finish date goes last, since
    /// nothing says how long it has been sitting there.
    public func itemsToEvict(from candidates: [Candidate]) -> [String] {
        guard isStorageCapEnabled, storageCapBytes > 0 else { return [] }

        var used = candidates.filter(\.isDownloaded).reduce(Int64(0)) { $0 + $1.bytes }
        guard used > storageCapBytes else { return [] }

        let evictable = candidates
            .filter { $0.isDownloaded && $0.isFinished }
            .sorted {
                switch ($0.finishedAt, $1.finishedAt) {
                case let (lhs?, rhs?): lhs != rhs ? lhs < rhs : $0.itemID < $1.itemID
                case (_?, nil): true
                case (nil, _?): false
                case (nil, nil): $0.itemID < $1.itemID
                }
            }

        var result: [String] = []
        for candidate in evictable where used > storageCapBytes {
            result.append(candidate.itemID)
            used -= candidate.bytes
        }
        return result
    }

    /// Whether the downloads are over the cap and nothing is left to clear.
    public func isOverCapWithNothingToClear(from candidates: [Candidate]) -> Bool {
        guard isStorageCapEnabled, storageCapBytes > 0 else { return false }
        let used = candidates.filter(\.isDownloaded).reduce(Int64(0)) { $0 + $1.bytes }
        let cleared = itemsToEvict(from: candidates).reduce(Int64(0)) { total, id in
            total + (candidates.first { $0.itemID == id }?.bytes ?? 0)
        }
        return used - cleared > storageCapBytes
    }

    /// Whether a download may start on the current connection.
    public func allowsDownload(onExpensiveConnection isExpensive: Bool) -> Bool {
        !(wifiOnly && isExpensive)
    }
}

/// Human-readable sizes.
public enum StorageFormatter {
    /// Built per call rather than shared: `ByteCountFormatter` is a mutable
    /// class and not `Sendable`, and formatting a handful of sizes is cheap.
    public static func string(fromBytes bytes: Int64) -> String {
        guard bytes > 0 else { return "—" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useMB, .useGB]
        return formatter.string(fromByteCount: bytes)
    }
}
