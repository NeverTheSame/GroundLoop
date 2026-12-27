import Testing
@testable import GroundLoop
import Foundation

private func credentialJSON(accessToken: String, expiresAt: Date) -> String {
    let ms = Int(expiresAt.timeIntervalSince1970 * 1000)
    return #"{"claudeAiOauth":{"accessToken":"\#(accessToken)","refreshToken":"r-\#(accessToken)","expiresAt":\#(ms)}}"#
}

private func writeCredentialFile(_ contents: String) throws -> String {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let path = dir.appendingPathComponent(".credentials.json").path
    try contents.write(toFile: path, atomically: true, encoding: .utf8)
    return path
}

@Test func claudeDiscoveryFallsBackToKeychainWhenFileTokenExpired() async throws {
    // Claude Code on macOS keeps its live session in the Keychain; a leftover
    // .credentials.json can hold a long-expired token.
    let path = try writeCredentialFile(credentialJSON(accessToken: "stale", expiresAt: Date().addingTimeInterval(-3600)))
    let discovery = ClaudeDiscovery(credentialPath: path) { _ in
        credentialJSON(accessToken: "live", expiresAt: Date().addingTimeInterval(3600))
    }

    let result = try #require(try await discovery.discover())
    #expect(result.tokens.first?.accessToken == "live")
    #expect(result.source == "keychain")
}

@Test func claudeDiscoveryPrefersValidFileWithoutTouchingKeychain() async throws {
    let path = try writeCredentialFile(credentialJSON(accessToken: "fresh", expiresAt: Date().addingTimeInterval(3600)))
    let discovery = ClaudeDiscovery(credentialPath: path) { _ in
        Issue.record("Keychain must not be read when the file token is valid")
        return nil
    }

    let result = try #require(try await discovery.discover())
    #expect(result.tokens.first?.accessToken == "fresh")
}

@Test func claudeDiscoveryKeepsExpiredFileWhenKeychainHasNothing() async throws {
    let path = try writeCredentialFile(credentialJSON(accessToken: "stale", expiresAt: Date().addingTimeInterval(-3600)))
    let discovery = ClaudeDiscovery(credentialPath: path) { _ in nil }

    let result = try #require(try await discovery.discover())
    #expect(result.tokens.first?.accessToken == "stale")
}

private let emptyKeychainItem = #"{"claudeAiOauth":{"accessToken":"","refreshToken":"","expiresAt":0}}"#
private let plainService = "Claude Code-credentials"

@Test func claudeDiscoveryReadsLiveItemSharingServiceNameWithEmptyOne() async throws {
    // Real layout seen on macOS: two items named "Claude Code-credentials",
    // an empty leftover (account "unknown") and the live one (account = user).
    let path = try writeCredentialFile(credentialJSON(accessToken: "stale", expiresAt: Date().addingTimeInterval(-3600)))
    let live = KeychainItemRef(service: plainService, account: "kirill")
    let empty = KeychainItemRef(service: plainService, account: "unknown")
    let items: [KeychainItemRef: String] = [
        live: credentialJSON(accessToken: "live", expiresAt: Date().addingTimeInterval(3600)),
        empty: emptyKeychainItem,
    ]
    let discovery = ClaudeDiscovery(credentialPath: path, keychainItems: { _ in [live, empty] }) { items[$0] }

    let result = try #require(try await discovery.discover())
    #expect(result.tokens.first?.accessToken == "live")
    #expect(result.source == "keychain")
}

@Test func claudeDiscoverySkipsEmptyNewestItem() async throws {
    let path = try writeCredentialFile(credentialJSON(accessToken: "stale", expiresAt: Date().addingTimeInterval(-3600)))
    let empty = KeychainItemRef(service: plainService, account: "unknown")
    let live = KeychainItemRef(service: plainService + "-6a97b7eb", account: "kirill")
    let items: [KeychainItemRef: String] = [
        empty: emptyKeychainItem,
        live: credentialJSON(accessToken: "live", expiresAt: Date().addingTimeInterval(3600)),
    ]
    let discovery = ClaudeDiscovery(credentialPath: path, keychainItems: { _ in [empty, live] }) { items[$0] }

    let result = try #require(try await discovery.discover())
    #expect(result.tokens.first?.accessToken == "live")
}

@Test func claudeDiscoveryStopsAtNewestLiveKeychainItem() async throws {
    let path = try writeCredentialFile(credentialJSON(accessToken: "stale", expiresAt: Date().addingTimeInterval(-3600)))
    let newest = KeychainItemRef(service: plainService, account: "kirill")
    let older = KeychainItemRef(service: plainService + "-old", account: "kirill")
    let discovery = ClaudeDiscovery(credentialPath: path, keychainItems: { _ in [newest, older] }) { item in
        if item == older {
            Issue.record("Older items must not be read once a live token is found")
        }
        return credentialJSON(accessToken: item == newest ? "newest" : "older", expiresAt: Date().addingTimeInterval(3600))
    }

    let result = try #require(try await discovery.discover())
    #expect(result.tokens.first?.accessToken == "newest")
}

@Test func claudeDiscoveryCapsKeychainReadsToAvoidPromptStorm() async throws {
    // Every read of Claude Code's items can show a password prompt. With many
    // stale items, discovery must not read them all.
    let path = try writeCredentialFile(credentialJSON(accessToken: "file", expiresAt: Date().addingTimeInterval(-86400 * 10)))
    let refs = (0..<6).map { KeychainItemRef(service: plainService + "-\($0)", account: "kirill") }
    let reads = ReadCounter()
    let discovery = ClaudeDiscovery(credentialPath: path, keychainItems: { _ in refs }) { item in
        reads.increment()
        let index = refs.firstIndex(of: item) ?? 0
        return credentialJSON(accessToken: "t\(index)", expiresAt: Date().addingTimeInterval(Double(-3600 * (index + 1))))
    }

    let result = try #require(try await discovery.discover())
    #expect(reads.value == ClaudeDiscovery.maxKeychainReads)
    #expect(result.tokens.first?.accessToken == "t0")
}

@Test func claudeDiscoveryFallsBackToFileWhenAllKeychainItemsEmpty() async throws {
    let path = try writeCredentialFile(credentialJSON(accessToken: "stale", expiresAt: Date().addingTimeInterval(-3600)))
    let discovery = ClaudeDiscovery(
        credentialPath: path,
        keychainItems: { _ in [KeychainItemRef(service: plainService, account: "unknown")] }
    ) { _ in emptyKeychainItem }

    let result = try #require(try await discovery.discover())
    #expect(result.tokens.first?.accessToken == "stale")
}

private final class ReadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}
