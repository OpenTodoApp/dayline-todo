import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import Testing

/// What Add Task calls the open account in Shortcuts and Siri (issue #60): the name this
/// device gives it, only while there is another account to confuse it with, and never the
/// server's address in what Shortcuts keeps. Invented accounts in memory only.
@Suite("The account's name in Shortcuts and Siri (issue #60)")
@MainActor
struct IntentAccountNameTests {
    private let favorites = ServerFavorites(store: TransientSidebarStore())

    private func account(
        _ id: String, user: String? = "Alex", server: String? = nil, encrypted: Bool? = false
    ) throws -> StoredAccount {
        StoredAccount(
            id: AccountID(rawValue: id),
            account: SignedInAccount(
                server: try ServerAddress(parsing: server ?? "https://\(id).example.com"), connectionMode: .tunnelOnly,
                accountName: user, tokenName: "TOKEN-MARKER", userID: "USER-ID-MARKER", encryptionEnabled: encrypted),
            signedInAt: Date(timeIntervalSince1970: 0))
    }

    private func accountName(of account: StoredAccount, among accounts: [StoredAccount]) -> IntentAccountName? {
        favorites.reconcile(accounts: accounts)
        return IntentAccountName(of: .account(account.id), among: accounts, in: favorites)
    }

    @Test("Two accounts: each by the name given on this device, else its user's")
    func severalAccounts() throws {
        let (home, work) = try (account("home"), account("work", user: "Sam"))
        favorites.rename(home, to: "Private")
        for (account, expected) in [(home, "Private"), (work, "Sam")] {
            let name = try #require(accountName(of: account, among: [home, work]))
            #expect(name.spoken == expected)
            #expect(name.saved == expected)
        }
    }

    @Test("A single account has no name to say, also with one given on this device")
    func singleAccount() throws {
        let home = try account("home")
        favorites.rename(home, to: "Private")
        #expect(accountName(of: home, among: [home]) == nil)
        #expect(accountName(of: home, among: []) == nil)
    }

    @Test("Matching local names use each server in speech and keep its address out of saved shortcuts")
    func sameLocalNames() throws {
        let home = try account("home", user: "Home")
        let work = try account("work", user: "Work")
        let accounts = [home, work]
        favorites.rename(home, to: " Work ")
        let first = try #require(accountName(of: home, among: accounts))
        #expect(first.spoken == "Work · home.example.com")
        #expect(first.saved == nil)
        favorites.rename(work, to: "work")
        let second = try #require(accountName(of: work, among: accounts))
        #expect(second.spoken == "work · work.example.com")
        #expect(second.saved == nil)
        favorites.rename(home, to: "")
        #expect(accountName(of: work, among: accounts)?.saved == "work")
    }

    @Test("The same user on two servers: the address tells them apart in an answer, and is never kept")
    func sameUser() throws {
        let home = try account("home", server: "http://localhost:8080/tasks")
        let work = try account("work")
        let accounts = [home, work]
        let first = try #require(accountName(of: home, among: accounts))
        #expect(first.spoken == "Alex · localhost:8080/tasks")
        #expect(first.saved == nil)
        #expect(accountName(of: work, among: accounts)?.spoken == "Alex · work.example.com")
        // A name given on this device replaces it in both.
        favorites.rename(home, to: "Private")
        #expect(accountName(of: home, among: accounts)?.saved == "Private")
    }

    @Test("Without a user name, and with a given name that is the address: not kept by Shortcuts")
    func addressAsName() throws {
        let (home, work) = try (account("home", user: nil), account("work"))
        #expect(accountName(of: home, among: [home, work])?.spoken == "home.example.com")
        #expect(accountName(of: home, among: [home, work])?.saved == nil)
        favorites.rename(home, to: "My HOME.example.com")
        let renamed = try #require(accountName(of: home, among: [home, work]))
        #expect(renamed.spoken == "My HOME.example.com")
        #expect(renamed.saved == nil)
        favorites.rename(home, to: "Mirror of WORK.example.com")
        #expect(accountName(of: home, among: [home, work])?.saved == nil)
    }

    @Test("Neither a scheme, a token's name nor an ID is ever part of it")
    func nothingPrivate() throws {
        let (home, work) = try (account("home", user: nil), account("work", user: nil))
        for account in [home, work] {
            let spoken = try #require(accountName(of: account, among: [home, work])).spoken
            for text in ["://", "MARKER"] { #expect(!spoken.contains(text)) }
        }
    }

    @Test("An encrypted account, and one not known to be unencrypted, are not named; the other one is")
    func encrypted() throws {
        let work = try account("work", user: "Sam")
        for encrypted: Bool? in [true, nil] {
            let home = try account("home", encrypted: encrypted)
            #expect(accountName(of: home, among: [home, work]) == nil)
            #expect(accountName(of: work, among: [home, work])?.spoken == "Sam")
        }
    }

    @Test("An account that was reported as encrypted is not named until its new sign-in; the other one is")
    func reportedAsEncrypted() throws {
        let work = try account("work", user: "Sam")
        var home = try account("home")
        home.encryptionReported = true
        #expect(accountName(of: home, among: [home, work]) == nil)
        #expect(accountName(of: work, among: [home, work])?.spoken == "Sam")
        home.encryptionReported = nil
        #expect(accountName(of: home, among: [home, work])?.spoken == "Alex")
    }

    @Test("The demo, the fixtures and an account that is gone are not named")
    func otherOwners() throws {
        let accounts = try [account("home"), account("work")]
        favorites.reconcile(accounts: accounts)
        for owner in [RouteOwner.demo, .fixtures, .account(AccountID(rawValue: "gone"))] {
            #expect(IntentAccountName(of: owner, among: accounts, in: favorites) == nil)
        }
    }
}
