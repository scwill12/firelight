import Foundation
import Testing
@testable import ABSKit

@Suite("Creating an account")
struct NewAccountTests {
    private func body(_ account: NewAccount) throws -> [String: Any] {
        let request = try ABSEndpoint.createAccount(account)
        let data = try #require(request.body)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("It posts to the users endpoint")
    func path() throws {
        let request = try ABSEndpoint.createAccount(NewAccount(username: "sam", password: "abcdef"))
        #expect(request.method == .post)
        #expect(request.path == "/api/users")
    }

    @Test("The account is active, or it could not sign in")
    func isActive() throws {
        #expect(try body(NewAccount(username: "sam", password: "abcdef"))["isActive"] as? Bool == true)
    }

    @Test("The username is trimmed on its way out")
    func trims() throws {
        #expect(try body(NewAccount(username: "  sam \n", password: "abcdef"))["username"] as? String == "sam")
    }

    @Test("Each account type is sent as the server names it")
    func types() throws {
        for kind in NewAccount.Kind.allCases {
            #expect(try body(NewAccount(username: "sam", password: "abcdef", kind: kind))["type"] as? String == kind.rawValue)
        }
    }

    @Test("Permissions follow what was chosen")
    func permissions() throws {
        let json = try body(NewAccount(
            username: "sam", password: "abcdef",
            canDownload: false, canUpdate: true, canDelete: true, canUpload: true,
            canAccessExplicitContent: false
        ))
        let permissions = try #require(json["permissions"] as? [String: Any])
        #expect(permissions["download"] as? Bool == false)
        #expect(permissions["update"] as? Bool == true)
        #expect(permissions["delete"] as? Bool == true)
        #expect(permissions["upload"] as? Bool == true)
        #expect(permissions["accessExplicitContent"] as? Bool == false)
        #expect(permissions["accessAllLibraries"] as? Bool == true)
    }

    @Test("The defaults are an ordinary listener")
    func defaults() {
        let account = NewAccount()
        #expect(account.kind == .user)
        #expect(account.canDownload && !account.canUpdate && !account.canDelete && !account.canUpload)
    }

    @Test("An empty name, a name with a space and a short password are each caught")
    func validation() {
        #expect(NewAccount(username: "", password: "abcdef").problems == [.usernameEmpty])
        #expect(NewAccount(username: "   ", password: "abcdef").problems == [.usernameEmpty])
        #expect(NewAccount(username: "sam smith", password: "abcdef").problems == [.usernameHasWhitespace])
        #expect(NewAccount(username: "sam", password: "abc").problems == [.passwordTooShort])
        #expect(NewAccount(username: "", password: "").problems == [.usernameEmpty, .passwordTooShort])
        #expect(NewAccount(username: "sam", password: "abcdef").isValid)
    }

    @Test("Surrounding whitespace on a good name is not an error")
    func trimmedNameIsFine() {
        #expect(NewAccount(username: " sam ", password: "abcdef").isValid)
    }

    @Test("A generated password is valid, the right length and different each time")
    func generated() {
        let a = NewAccount.generatedPassword()
        let b = NewAccount.generatedPassword()
        #expect(a.count == 12)
        #expect(a != b)
        #expect(NewAccount(username: "sam", password: a).isValid)
        #expect(!a.contains("0") && !a.contains("o") && !a.contains("l") && !a.contains("1"))
    }
}
