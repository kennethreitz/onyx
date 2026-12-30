import XCTest
@testable import OnyxSync

/// Issue #9: connecting an end-to-end encrypted Sync vault showed no "Encryption password" field, and
/// connecting then failed with "Enter the vault's encryption password." The UI and unlock only treated a
/// missing `password` as end-to-end; these cover a missing field, null, "", whitespace and a real password.
final class RemoteVaultPasswordTests: XCTestCase {
    func vault(_ passwordJSON: String?) throws -> ObsidianAPI.RemoteVault {
        let pw = passwordJSON.map { #","password":\#($0)"# } ?? ""
        let json = #"{"id":"remote-1","name":"Throwaway","host":"sync-1.obsidian.md","salt":"0123456789abcdef0123456789abcdef","encryption_version":3\#(pw)}"#
        return try JSONDecoder().decode(ObsidianAPI.RemoteVault.self, from: Data(json.utf8))
    }

    func label(_ raw: String?) -> String { raw ?? "<missing>" }

    func testMissingNullEmptyAndBlankPasswordsNeedTheUsersPassword() throws {
        for raw in [nil, "null", #""""#, #""   ""#] as [String?] {
            let v = try vault(raw)
            XCTAssertTrue(v.needsEncryptionPassword, "password \(label(raw)) should prompt")
            XCTAssertNil(v.managedPassword, "password \(label(raw))")
            XCTAssertEqual(v.encryptionPassword(typed: "typed secret"), "typed secret", "password \(label(raw))")
        }
    }

    func testPresentPasswordIsUsedAndNoPromptIsNeeded() throws {
        let v = try vault(#""server held""#)
        XCTAssertEqual(v.password, "server held")
        XCTAssertFalse(v.needsEncryptionPassword)
        XCTAssertEqual(v.managedPassword, "server held")
        XCTAssertEqual(v.encryptionPassword(typed: "ignored"), "server held")
        // Surrounding spaces are part of a real password; only an all-blank value counts as missing.
        let padded = try vault(#"" pw ""#)
        XCTAssertFalse(padded.needsEncryptionPassword)
        XCTAssertEqual(padded.encryptionPassword(typed: "ignored"), " pw ")
    }

    func testVaultListWithEmptyPasswordDecodes() throws {
        let json = #"{"vaults":[{"id":"abc","name":"Notes","host":"sync-3.obsidian.md","salt":"s","password":"","encryption_version":3}],"shared":[],"limit":10}"#
        let l = try JSONDecoder().decode(ObsidianAPI.VaultList.self, from: Data(json.utf8))
        XCTAssertEqual(l.vaults.first?.password, "")
        XCTAssertTrue(try XCTUnwrap(l.vaults.first).needsEncryptionPassword)
    }

    func api() -> ObsidianAPI {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [CaptureProtocol.self]
        CaptureProtocol.seen = []; CaptureProtocol.responses = ["{}"]
        return ObsidianAPI(baseURL: URL(string: "https://api.example.invalid")!, session: URLSession(configuration: cfg))
    }

    func sentKeyhash() throws -> String? {
        let post = try XCTUnwrap(CaptureProtocol.seen.last)
        XCTAssertEqual(post.url, "https://api.example.invalid/vault/access")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: post.body ?? Data()) as? [String: Any])
        return body["keyhash"] as? String
    }

    func testUnlockUsesTheTypedPasswordWhenTheListedPasswordIsEmpty() async throws {
        for raw in [nil, "null", #""""#, #""  ""#] as [String?] {
            let api = api()
            let remote = try vault(raw)
            let r = try await SyncOnlyVaults.unlock(api: api, token: "tok", vault: remote, password: "correct horse",
                                                    deviceName: "Mac", accountEmail: "t@example.com")
            let expected = try ObsidianCrypto.deriveVaultKey(password: "correct horse", salt: remote.salt!)
            XCTAssertEqual(r.key, expected, "password \(label(raw))")
            XCTAssertEqual(try sentKeyhash(), try ObsidianCrypto.provider(version: 3, key: expected, salt: remote.salt!).keyHash)
        }
    }

    func testUnlockUsesTheListedPasswordWhenPresent() async throws {
        let api = api()
        let remote = try vault(#""server held""#)
        let r = try await SyncOnlyVaults.unlock(api: api, token: "tok", vault: remote, password: "",
                                                deviceName: "Mac", accountEmail: "t@example.com")
        let expected = try ObsidianCrypto.deriveVaultKey(password: "server held", salt: remote.salt!)
        XCTAssertEqual(r.key, expected)
        XCTAssertEqual(try sentKeyhash(), try ObsidianCrypto.provider(version: 3, key: expected, salt: remote.salt!).keyHash)
    }

    func testUnlockStillAsksWhenNoPasswordWasTyped() async throws {
        for raw in [nil, #""""#] as [String?] {
            let api = api()
            do {
                _ = try await SyncOnlyVaults.unlock(api: api, token: "tok", vault: try vault(raw), password: " ",
                                                    deviceName: "Mac", accountEmail: "")
                XCTFail("an end-to-end vault needs its password (\(label(raw)))")
            } catch let e as ObsidianAPI.APIError {
                XCTAssertEqual(e.message, "Enter the vault’s encryption password.")
            }
            XCTAssertTrue(CaptureProtocol.seen.isEmpty, "no server call without a password")
        }
    }
}
