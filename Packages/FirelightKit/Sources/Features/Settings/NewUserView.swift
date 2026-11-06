import ABSKit
import DesignSystem
import SwiftUI

/// Makes an account on this server, right now.
///
/// For when the admin is next to the person — or is the person. Someone who
/// needs to be sent a code instead has the invitation screen.
struct NewUserView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    @State private var account = NewAccount(password: NewAccount.generatedPassword())
    @State private var isShowingPassword = true
    @State private var isCreating = false
    @State private var failure: String?
    @State private var created: String?
    @FocusState private var focus: Field?

    private enum Field { case username, password }

    var body: some View {
        NavigationStack {
            Form {
                if let created {
                    madeSection(created)
                } else {
                    detailsSection
                    typeSection
                    if account.kind == .user { permissionsSection }
                    if let failure {
                        Section { Text(verbatim: failure).foregroundStyle(Palette.destructive) }
                    }
                }
            }
            .navigationTitle(Text(L("New user")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(created == nil ? L("Cancel") : L("Done")) { dismiss() }
                }
                if created == nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(L("Create")) { Task { await create() } }
                            .disabled(!account.isValid || isCreating)
                    }
                }
            }
            .task { focus = .username }
        }
        .presentationDetents([.large])
    }

    // MARK: - Form

    private var detailsSection: some View {
        Section {
            TextField(L("Username"), text: $account.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focus, equals: .username)
                .submitLabel(.next)
                .onSubmit { focus = .password }

            HStack {
                Group {
                    if isShowingPassword {
                        TextField(L("Password"), text: $account.password)
                    } else {
                        SecureField(L("Password"), text: $account.password)
                    }
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focus, equals: .password)

                Button {
                    isShowingPassword.toggle()
                } label: {
                    Image(systemName: isShowingPassword ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text(isShowingPassword ? L("Hide password") : L("Show password")))

                Button {
                    account.password = NewAccount.generatedPassword()
                    isShowingPassword = true
                } label: {
                    Image(systemName: "dice")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text(L("Make a new password")))
            }
        } header: {
            Text(L("Account details"))
        } footer: {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                ForEach(Array(account.problems.enumerated()), id: \.offset) { _, problem in
                    Text(verbatim: Self.message(for: problem))
                        .foregroundStyle(Palette.notice)
                }
                if account.problems.isEmpty {
                    Text(L("A password is suggested. Write it down: it is not shown again."))
                }
            }
        }
    }

    private var typeSection: some View {
        Section {
            Picker(L("Account type"), selection: $account.kind) {
                Text(L("User")).tag(NewAccount.Kind.user)
                Text(L("Guest")).tag(NewAccount.Kind.guest)
                Text(L("Admin")).tag(NewAccount.Kind.admin)
            }
            .pickerStyle(.segmented)
        } footer: {
            switch account.kind {
            case .user:
                Text(L("Listens and reads, with the permissions below."))
            case .guest:
                Text(L("Can listen and read, but cannot change their own password."))
            case .admin:
                Text(L("Can do everything on the server, including making more accounts."))
            }
        }
    }

    private var permissionsSection: some View {
        Section {
            Toggle(L("Download"), isOn: $account.canDownload)
            Toggle(L("Upload books"), isOn: $account.canUpload)
            Toggle(L("Edit books"), isOn: $account.canUpdate)
            Toggle(L("Delete books"), isOn: $account.canDelete)
            Toggle(L("Adult content"), isOn: $account.canAccessExplicitContent)
        } header: {
            Text(L("Allowed to"))
        }
    }

    private func madeSection(_ username: String) -> some View {
        Section {
            Label(L("\(username) can sign in now."), systemImage: "checkmark.circle.fill")
                .foregroundStyle(Palette.accent)
            LabeledContent(L("Username")) { Text(verbatim: username).textSelection(.enabled) }
            LabeledContent(L("Password")) { Text(verbatim: account.password).textSelection(.enabled) }
            ShareLink(item: L("Username: \(username)\nPassword: \(account.password)")) {
                Label(L("Share these details"), systemImage: "square.and.arrow.up")
            }
            Button {
                account = NewAccount(password: NewAccount.generatedPassword())
                created = nil
                focus = .username
            } label: {
                Label(L("Make another"), systemImage: "person.badge.plus")
            }
        } footer: {
            Text(L("Their password is shown here once. They can change it in Firelight."))
        }
    }

    // MARK: - Actions

    private func create() async {
        guard let client = environment.session.client() else {
            failure = L("Not connected to the server.")
            return
        }
        isCreating = true
        failure = nil
        defer { isCreating = false }
        do {
            try await client.createAccount(account)
            created = account.trimmedUsername
        } catch let error as APIError {
            failure = Self.message(for: error)
        } catch {
            failure = L("Couldn't create the account.")
        }
    }

    static func message(for problem: NewAccount.Problem) -> String {
        switch problem {
        case .usernameEmpty: L("Choose a username.")
        case .usernameHasWhitespace: L("A username can't contain spaces.")
        case .passwordTooShort: L("Use at least \(NewAccount.minimumPasswordLength) characters.")
        }
    }

    static func message(for error: APIError) -> String {
        switch error {
        case .forbidden: L("Only an admin can create accounts.")
        case .server(let status, let message) where status == 400:
            // "Username already taken" is the one worth passing on in words.
            message?.localizedCaseInsensitiveContains("taken") == true
                ? L("That username is already taken.")
                : L("The server refused those details.")
        case .unreachable: L("Can't reach the server.")
        default: L("Couldn't create the account.")
        }
    }
}
