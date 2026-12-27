import Foundation
import Testing
@testable import GroundLoop

/// "header.payload.signature" encrypted with openssl, independently of our code:
/// PBKDF2-SHA1("test-password", "saltysalt", 1003), AES-128-CBC, IV of 16 spaces.
private let sealed = "cursor-safe-storage:v1:djEwaTKn8QSpJ4aIH7pIsFHxMWdeVpGH4Q7X7hMfDsr+cpE="

@Test func cursorDecryptsSafeStorageLogin() {
    #expect(CursorSafeStorage.isEncrypted(sealed))
    #expect(CursorSafeStorage.decrypt(sealed, password: "test-password") == "header.payload.signature")
}

@Test func cursorRejectsWrongKeyAndDamagedValues() {
    for (value, password) in [
        (sealed, "wrong"),
        ("cursor-safe-storage:v1:", "test-password"),
        ("cursor-safe-storage:v1:djEw", "test-password"),
        ("cursor-safe-storage:v1:!!!", "test-password"),
        ("header.payload.signature", "test-password")
    ] {
        #expect(CursorSafeStorage.decrypt(value, password: password) == nil)
    }
}

@Test func cursorDiscoveryDecryptsAndDropsRefreshToken() async throws {
    let rows = ["cursorAuth/accessToken": sealed, "cursorAuth/refreshToken": sealed]
    let result = try await CursorDiscovery(readValue: { rows[$0] }, readPassword: { "test-password" }).discover()
    let token = try #require(result?.tokens.first)
    #expect(token.accessToken == "header.payload.signature")
    #expect(token.refreshToken == nil)
}

@Test func cursorDiscoveryNeverImportsCiphertext() async throws {
    let rows = ["cursorAuth/accessToken": sealed]
    #expect(try await CursorDiscovery(readValue: { rows[$0] }, readPassword: { nil }).discover() == nil)
}

@Test func cursorPlaintextLoginNeedsNoKeychain() async throws {
    let rows = ["cursorAuth/accessToken": "a.b.c"]
    let result = try await CursorDiscovery(readValue: { rows[$0] }, readPassword: {
        Issue.record("Keychain must not be read for a plaintext login")
        return nil
    }).discover()
    #expect(result?.tokens.first?.accessToken == "a.b.c")
}

@Test func cursorExplainsPreviouslyImportedCiphertext() async {
    let account = LLMAccount(service: .cursor, label: "x", tokens: [TokenInfo(accessToken: sealed, source: .discovered)])
    await #expect(throws: CursorLoginError.encrypted) { try await CursorClient().fetchUsage(account: account) }
    // The menu bar cuts messages at 80 characters.
    for error in [CursorLoginError.encrypted, .rejected] { #expect(String(describing: error).count <= 80) }
}

@Test func cursorFreePlanWithoutEnabledFlag() throws {
    let json = """
    {"billingCycleStart":"1796841887221","billingCycleEnd":"1799520287221","planUsage":{"totalSpend":7,
    "bonusSpend":7,"autoPercentUsed":0,"apiPercentUsed":7.000000000000001,"totalPercentUsed":3.5}}
    """
    let data = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    let account = LLMAccount(service: .cursor, label: "x")
    let usage = try CursorClient().parseUsage(usageData: data, plan: PlanInfo(name: "Free"), hardLimit: nil, account: account)
    let api = try #require(usage.metrics.first { $0.label == "API models" })
    #expect(abs(api.usedPercent - 7) < 0.001)
    #expect(api.period?.resetsAt == Date(timeIntervalSince1970: 1_799_520_287.221))

    var disabled = data
    disabled["enabled"] = false
    #expect(throws: UsageClientError.self) {
        try CursorClient().parseUsage(usageData: disabled, plan: nil, hardLimit: nil, account: account)
    }
}
