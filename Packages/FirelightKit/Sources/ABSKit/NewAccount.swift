import Foundation

/// An account an admin is creating directly: a name, a password they typed or
/// generated, and what it may do.
///
/// This is the other way to make an account. An *invitation* generates a
/// password nobody sees and hands the recipient a code; this is for when the
/// admin is standing next to the person, or is making an account for
/// themselves, and just wants it to exist.
///
/// Checked against `UserController.create` on `advplyr/audiobookshelf`:
/// `username` and `password` are required strings, `type` must be one of the
/// server's account types, a taken username is a 400, and **`isActive`
/// defaults to false** — an account made without it cannot sign in and says
/// nothing about why, so it is always sent. The server does not stop an admin
/// creating another admin, so neither does this.
public struct NewAccount: Sendable, Equatable {
    public enum Kind: String, Sendable, CaseIterable, Identifiable {
        case user, guest, admin
        public var id: String { rawValue }
    }

    public var username: String
    public var password: String
    public var kind: Kind

    public var canDownload: Bool
    public var canUpdate: Bool
    public var canDelete: Bool
    public var canUpload: Bool
    public var canAccessExplicitContent: Bool

    public init(
        username: String = "",
        password: String = "",
        kind: Kind = .user,
        canDownload: Bool = true,
        canUpdate: Bool = false,
        canDelete: Bool = false,
        canUpload: Bool = false,
        canAccessExplicitContent: Bool = true
    ) {
        self.username = username
        self.password = password
        self.kind = kind
        self.canDownload = canDownload
        self.canUpdate = canUpdate
        self.canDelete = canDelete
        self.canUpload = canUpload
        self.canAccessExplicitContent = canAccessExplicitContent
    }

    /// Short enough to be typed on a phone, long enough not to be guessed.
    /// The server has no minimum of its own; this is a floor for the client.
    public static let minimumPasswordLength = 6

    public enum Problem: Sendable, Equatable {
        case usernameEmpty
        case usernameHasWhitespace
        case passwordTooShort
    }

    public var trimmedUsername: String {
        username.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var problems: [Problem] {
        var found: [Problem] = []
        if trimmedUsername.isEmpty {
            found.append(.usernameEmpty)
        } else if trimmedUsername.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
            // Audiobookshelf accepts it, but a sign-in form that trims the
            // field on the way in would then never match.
            found.append(.usernameHasWhitespace)
        }
        if password.count < Self.minimumPasswordLength { found.append(.passwordTooShort) }
        return found
    }

    public var isValid: Bool { problems.isEmpty }

    /// A strong password for the admin to hand over, from the same alphabet an
    /// invitation uses: nothing that can be misread aloud.
    public static func generatedPassword() -> String {
        TemporaryPassword.make(length: 12)
    }
}

extension ABSEndpoint {
    public static func createAccount(_ account: NewAccount) throws -> HTTPRequest {
        struct Permissions: Encodable {
            let download: Bool
            let update: Bool
            let delete: Bool
            let upload: Bool
            let createEreader = false
            let accessAllLibraries = true
            let accessAllTags = true
            let accessExplicitContent: Bool
        }
        struct Body: Encodable {
            let username: String
            let password: String
            let type: String
            let isActive = true
            let permissions: Permissions
        }
        return HTTPRequest(
            method: .post,
            path: "/api/users",
            body: try ABSJSON.encoder.encode(Body(
                username: account.trimmedUsername,
                password: account.password,
                type: account.kind.rawValue,
                permissions: Permissions(
                    download: account.canDownload,
                    update: account.canUpdate,
                    delete: account.canDelete,
                    upload: account.canUpload,
                    accessExplicitContent: account.canAccessExplicitContent
                )
            ))
        )
    }
}

extension ABSClient {
    /// Creates the account. Admin only; a taken username is a 400.
    @discardableResult
    public func createAccount(_ account: NewAccount) async throws -> ABSUser {
        try await http.send(
            try ABSEndpoint.createAccount(account),
            decoding: CreatedUserResponse.self
        ).user
    }
}
