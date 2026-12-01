import Foundation

/// When to ask "Read along on your X4?".
///
/// Asking too often is worse than not asking, so the rules are strict: only
/// with a paired reader, only when the listener has not turned the question
/// off, once per book per launch, and never again for a book they said no to
/// for good.
public enum ConnectionOffer {
    public static func shouldAsk(
        offersEnabled: Bool,
        hasPairedReader: Bool,
        isReadingAlong: Bool,
        isAlreadyAsking: Bool,
        itemID: String?,
        askedThisLaunch: Set<String>,
        refusedForGood: Set<String>
    ) -> Bool {
        guard offersEnabled, hasPairedReader, !isReadingAlong, !isAlreadyAsking, let itemID else { return false }
        return !askedThisLaunch.contains(itemID) && !refusedForGood.contains(itemID)
    }
}
