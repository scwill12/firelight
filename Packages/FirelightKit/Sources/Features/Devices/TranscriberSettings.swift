import ABSKit
import Foundation
import Observation
import ReadAlongKit

/// Where the listener's own transcription server is, if they run one.
///
/// The address is a preference; the token is a credential, so it lives in the
/// Keychain and is never written anywhere else.
@MainActor
@Observable
public final class TranscriberSettings {
    public enum Test: Equatable, Sendable {
        case idle
        case testing
        case ok(String)
        case failed(String)
    }

    public private(set) var testResult: Test = .idle

    public var address: String {
        didSet { defaults.set(address, forKey: Self.addressKey); testResult = .idle }
    }

    public var token: String {
        didSet {
            if token.isEmpty { try? keychain.remove(Self.tokenKey) } else { try? keychain.setString(token, for: Self.tokenKey) }
            testResult = .idle
        }
    }

    /// Ask the server for the whole book rather than short windows. Slower, but it is what lets every
    /// word be lined up, so a page turns as its last word is said instead of within a few seconds.
    public var wholeBook: Bool {
        didSet { defaults.set(wholeBook, forKey: Self.wholeBookKey) }
    }

    public var isConfigured: Bool { client() != nil }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keychain: KeychainStore
    @ObservationIgnored private let session: URLSession

    private static let addressKey = "firelight.transcriber.address"
    private static let wholeBookKey = "firelight.transcriber.wholeBook"
    private static let tokenKey = "transcriber.token"

    public init(keychain: KeychainStore, defaults: UserDefaults = .standard, session: URLSession = .shared) {
        self.keychain = keychain
        self.defaults = defaults
        self.session = session
        address = defaults.string(forKey: Self.addressKey) ?? ""
        // On unless switched off: exact page turns need every word, not samples.
        wholeBook = defaults.object(forKey: Self.wholeBookKey) as? Bool ?? true
        token = (try? keychain.string(for: Self.tokenKey)) ?? ""
    }

    /// A client for the saved server, or nil when there is no usable address and token.
    public func client() -> TranscriberClient? {
        guard !token.isEmpty else { return nil }
        return try? TranscriberClient(address: address, token: token, session: session)
    }

    public func test() async {
        guard let client = client() else {
            testResult = .failed(L("Enter the server's address and token first."))
            return
        }
        testResult = .testing
        do {
            let health = try await client.health()
            // /health needs no token, so a wrong token would pass it; ask for something that needs one.
            _ = try await client.status(itemID: "firelight-connection-test")
            let model = health.model ?? L("unknown model")
            let device = health.device ?? "cpu"
            testResult = .ok(L("Connected. \(model) on \(device)."))
        } catch TranscriberClient.Failure.unauthorised {
            testResult = .failed(L("The server refused the token."))
        } catch TranscriberClient.Failure.unreachable {
            testResult = .failed(L("Couldn't reach the server. Check the address and that you are on the same network."))
        } catch {
            testResult = .failed(L("That does not look like a Firelight transcription server."))
        }
    }
}
