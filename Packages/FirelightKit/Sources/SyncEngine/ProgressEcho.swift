import Foundation

/// Telling a position that came from another device from our own, handed back.
///
/// Audiobookshelf pushes every progress update to every one of the account's
/// open sockets — the device that made it included. Without this, each sync
/// from this phone came back as a second journal entry, labelled "Another
/// device", with no session id. Those strangers sat between the real entries
/// and cut one evening's listening into a dozen fragments, filled the
/// 500-entry window of the history screen in under an hour, and shared a
/// pruning budget with the entries they were echoing.
///
/// An echo is a remote position for the same item that matches one of our own
/// both in place and in time. A genuinely different device is at a different
/// place or at a different hour, and is kept.
public enum ProgressEcho {
    /// Seconds of book. Positions are rounded on their way through the server.
    public static let positionTolerance: TimeInterval = 3
    /// Seconds of wall clock. Generous, because the two clocks involved are a
    /// phone's and a server's, and they are rarely the same.
    public static let timeWindow: TimeInterval = 300

    public struct Mark: Sendable, Hashable {
        public let at: Date
        public let position: TimeInterval

        public init(at: Date, position: TimeInterval) {
            self.at = at
            self.position = position
        }
    }

    public static func isEcho(of local: Mark, remote: Mark) -> Bool {
        abs(remote.position - local.position) <= positionTolerance
            && abs(remote.at.timeIntervalSince(local.at)) <= timeWindow
    }

    /// Whether `remote` echoes anything in `locals`, which must be sorted by
    /// time. Binary search to the start of the window, then a short walk.
    public static func isEcho(_ remote: Mark, amongSorted locals: [Mark]) -> Bool {
        guard !locals.isEmpty else { return false }
        let windowStart = remote.at.addingTimeInterval(-timeWindow)
        var low = 0
        var high = locals.count
        while low < high {
            let middle = (low + high) / 2
            if locals[middle].at < windowStart { low = middle + 1 } else { high = middle }
        }
        var index = low
        while index < locals.count, locals[index].at <= remote.at.addingTimeInterval(timeWindow) {
            if isEcho(of: locals[index], remote: remote) { return true }
            index += 1
        }
        return false
    }

    public static func isEcho(remote: ProgressPosition, ofLocal local: ProgressPosition) -> Bool {
        guard remote.itemID == local.itemID, remote.episodeID == local.episodeID,
              let remoteTime = remote.currentTime, let localTime = local.currentTime
        else { return false }
        return isEcho(
            of: Mark(at: local.updatedAt, position: localTime),
            remote: Mark(at: remote.updatedAt, position: remoteTime)
        )
    }
}
