import CryptoKit
import Foundation
import Testing
@testable import GroundLoop

/// Regressions for consent and pairing holes. In-memory secrets and relay only.
private struct LostResponse: StatusTransport {
    let inner: FakeRelay
    func post(_ path: String, _ body: [String: String]) async throws -> StatusResponse {
        let response = try await inner.post(path, body)
        if path == "publish" { throw URLError(.timedOut) } // stored, response lost
        return response
    }
}

private actor Flaky: StatusTransport {
    let inner: FakeRelay
    var failPublish = true
    init(_ inner: FakeRelay) { self.inner = inner }
    func heal() { failPublish = false }
    func post(_ path: String, _ body: [String: String]) async throws -> StatusResponse {
        if path == "publish", failPublish { return StatusResponse(code: 500) }
        return try await inner.post(path, body)
    }
}

private let account = LLMAccount(service: .claude, label: "x")
private let share = ShareSelection(mode: .exact, accounts: [.claude: AccountShare(accountID: account.id, windows: [.monthlySpend])])

private func rows(_ at: Date, _ source: LLMAccount = account, percent: Double = 34) -> [LocalQuotaRow] {
    QuotaStatus.rows(usage: [UsageData(account: source, plan: nil, metrics: [
        UsageMetric(label: "Monthly spend", usedPercent: percent, format: .percent, window: .monthlySpend)],
        fetchedAt: at)], now: at)
}

private func channelPair(_ x: MemorySecrets, _ y: MemorySecrets, _ a: UUID, _ b: UUID) throws {
    let first = Curve25519.KeyAgreement.PrivateKey(), second = Curve25519.KeyAgreement.PrivateKey()
    try x.save(ChannelSecret.derive(mine: first, theirs: second.publicKey.rawRepresentation,
                                    inviter: a, joiner: b, invited: true), contact: b)
    try y.save(ChannelSecret.derive(mine: second, theirs: first.publicKey.rawRepresentation,
                                    inviter: a, joiner: b, invited: false), contact: a)
}

private func client(_ transport: StatusTransport, _ keys: MemorySecrets, _ box: Box, enabled: Bool = true) -> StatusSync {
    StatusSync(enabled: enabled, transport: transport, secrets: CachedChannelSecretStore(keys),
               saved: box.saved, save: { box.saved = $0 }, now: { box.time }, jitter: { 1 })
}

@Test func stopSharingRemovesASnapshotWhoseUploadResponseWasLost() async throws {
    let a = MemorySecrets(), b = MemorySecrets(), alice = UUID(), bob = UUID()
    try channelPair(a, b, alice, bob)
    let relay = FakeRelay(), box = Box()
    let sender = client(LostResponse(inner: relay), a, box)
    await sender.choose(share, for: bob, rows: rows(box.time))
    box.time += 60
    await sender.choose(nil, for: bob, rows: [])
    #expect(await relay.requests.contains("withdraw"))
    let receiver = client(relay, b, Box())
    await receiver.read(contacts: [alice])
    #expect(await receiver.incoming(alice).isEmpty)
}

@Test func featureOffWithoutEarlierUseSendsNothingOnDisconnect() async throws {
    let a = MemorySecrets(), b = MemorySecrets(), alice = UUID(), bob = UUID()
    try channelPair(a, b, alice, bob)
    let relay = FakeRelay()
    let off = client(relay, a, Box(), enabled: false)
    await off.paired(bob)
    await off.disconnect(bob)
    #expect(await relay.requests.isEmpty)
    #expect(try a.channel(bob) == nil)
    #expect(await off.snapshot().peers.isEmpty)
}

@Test func aChannelIsConfirmedOnlyOnceTheFriendOpensIt() async throws {
    let a = MemorySecrets(), b = MemorySecrets(), alice = UUID(), bob = UUID()
    try channelPair(a, b, alice, bob)
    let relay = FakeRelay()
    let first = client(relay, a, Box()), second = client(relay, b, Box())
    await first.paired(bob)
    #expect(await first.snapshot().peers[bob]?.confirmed == false)
    await second.paired(alice)
    #expect(try b.channel(alice)?.confirmed == true)
    await first.read(contacts: [bob], userInitiated: true)
    #expect(await first.snapshot().peers[bob]?.confirmed == true)
    #expect(try a.channel(bob)?.confirmed == true)
}

@Test func aChannelClosedByTheFriendCanBeReplaced() async throws {
    let a = MemorySecrets(), b = MemorySecrets(), alice = UUID(), bob = UUID()
    try channelPair(a, b, alice, bob)
    let relay = FakeRelay()
    let first = client(relay, a, Box()), second = client(relay, b, Box())
    await first.paired(bob); await second.paired(alice)
    await first.disconnect(bob)
    await second.read(contacts: [alice], userInitiated: true)
    #expect(await second.snapshot().peers[alice]?.disconnected == true)
    #expect(try b.channel(alice) == nil)
}

@Test func aFailedUploadIsRetriedWithoutAnotherProviderRefresh() async throws {
    let a = MemorySecrets(), b = MemorySecrets(), alice = UUID(), bob = UUID()
    try channelPair(a, b, alice, bob)
    let relay = FakeRelay(), box = Box()
    let flaky = Flaky(relay)
    let sender = client(flaky, a, box)
    await sender.choose(share, for: bob, rows: rows(box.time))
    await flaky.heal()
    box.time += 31
    await sender.retryUnsent()
    let receiver = client(relay, b, box)
    await receiver.read(contacts: [alice])
    #expect(await receiver.incoming(alice).map(\.percent) == [34])
}

@Test func oneProvidersOlderReadingStaysWithItsOwnAge() async throws {
    let a = MemorySecrets(), b = MemorySecrets(), alice = UUID(), bob = UUID()
    try channelPair(a, b, alice, bob)
    let relay = FakeRelay(), box = Box()
    let codex = LLMAccount(service: .codex, label: "c")
    let both = ShareSelection(mode: .exact, accounts: [
        .claude: AccountShare(accountID: account.id, windows: [.monthlySpend]),
        .codex: AccountShare(accountID: codex.id, windows: [.monthlySpend])])
    let early = box.time
    let old = rows(early, codex, percent: 50)
    box.time += 20 * 60
    let sender = client(relay, a, box), receiver = client(relay, b, box)
    await sender.choose(both, for: bob, rows: old + rows(box.time))
    await receiver.read(contacts: [alice])
    let got = await receiver.incoming(alice)
    #expect(got.map(\.percent) == [34, 50] || got.map(\.percent) == [50, 34])
    #expect(got.first { $0.provider == .codex }?.observedAt == early)
}

private func jwt(_ account: String, _ nonce: String) -> String {
    let body = #"{"https://api.openai.com/auth":{"chatgpt_account_id":"\#(account)"},"jti":"\#(nonce)"}"#
    return "e30." + Data(body.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "") + ".sig"
}

@Test func aNewSignInStopsBeingSharedButATokenRefreshDoesNot() {
    var codex = LLMAccount(service: .codex, label: "c",
                           tokens: [TokenInfo(accessToken: jwt("work", "1"), source: .discovered)])
    let selection = ShareSelection(accounts: [.codex: AccountShare(accountID: codex.id, windows: [.weekly],
                                                                   identity: codex.identityMark)])
    codex.tokens[0].accessToken = jwt("work", "2")
    #expect(!selection.keeping([codex]).isEmpty)
    codex.tokens[0].accessToken = jwt("personal", "3")
    #expect(selection.keeping([codex]).isEmpty)
    #expect(selection.readings(from: rows(Date(), codex)).isEmpty)

    var claude = account
    claude.importMark = "reimported"
    #expect(share.keeping([claude]).isEmpty)
    #expect(share.readings(from: rows(Date(), claude)).isEmpty)
}

// MARK: pairing

private func friends() throws -> (FriendBook, FriendBook) {
    var alice = FriendBook(), bob = FriendBook()
    try alice.connect(.init(id: bob.identityID, alias: "Bob", reply: nil))
    try bob.connect(.init(id: alice.identityID, alias: "Alice", reply: nil))
    return (alice, bob)
}

private func impostor(of id: UUID) throws -> FriendBook {
    var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(FriendBook())) as? [String: Any])
    json["identity"] = id.uuidString
    return try JSONDecoder().decode(FriendBook.self, from: JSONSerialization.data(withJSONObject: json))
}

@Test func aPlainInviteNeverAttachesToAnExistingFriend() throws {
    let (alice, bob) = try friends()
    let stranger = try impostor(of: bob.identityID)
    #expect(throws: PairingError.already) {
        try alice.acceptChannel(from: stranger.identityID, kind: .v3, secrets: MemorySecrets())
    }
}

@Test func aConfirmedChannelIsNeverOverwritten() throws {
    let (_, bob) = try friends()
    let alice = bob.contacts[0].id
    let keys = MemorySecrets()
    try channelPair(MemorySecrets(), keys, alice, bob.identityID)
    try bob.acceptChannel(from: alice, kind: .upgrade, secrets: keys) // unconfirmed: retry allowed
    var secret = try #require(try keys.channel(alice))
    secret.confirmed = true
    try keys.save(secret, contact: alice)
    #expect(throws: PairingError.already) { try bob.acceptChannel(from: alice, kind: .upgrade, secrets: keys) }
}

@Test func theIndicatorNeedsOneCurrentReadingBelowTheLimit() {
    let now = Date()
    func reading(_ window: QuotaWindow, _ level: QuotaLevel) -> QuotaReading {
        QuotaReading(provider: .claude, window: window, level: level, percent: nil, resetsAt: nil, observedAt: now)
    }
    #expect(QuotaStatus.friendHasQuotaLeft([[reading(.weekly, .atLimit), reading(.session, .ok)]], enabled: true, now: now))
    #expect(!QuotaStatus.friendHasQuotaLeft([[reading(.weekly, .atLimit)]], enabled: true, now: now))
}

@Test func theImportMarkSurvivesStorageAndOlderAccountsStillDecode() throws {
    var saved = account
    saved.importMark = "m1"
    let data = try JSONEncoder().encode([saved])
    #expect(try JSONDecoder().decode([LLMAccount].self, from: data).first?.identityMark == "m1")
    var old = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    old[0]["importMark"] = nil
    let plain = try JSONDecoder().decode([LLMAccount].self, from: JSONSerialization.data(withJSONObject: old))
    #expect(plain.first?.identityMark == nil)
}

/// Holds the first `read` response until released, so something else can happen meanwhile.
private actor Held: StatusTransport {
    let inner: FakeRelay
    private var gate: CheckedContinuation<Void, Never>?
    private var holding = true
    private(set) var waiting = false
    init(_ inner: FakeRelay) { self.inner = inner }
    func release() { gate?.resume(); gate = nil }
    func post(_ path: String, _ body: [String: String]) async throws -> StatusResponse {
        let response = try await inner.post(path, body)
        if path == "read", holding {
            holding = false
            waiting = true
            await withCheckedContinuation { gate = $0 }
        }
        return response
    }
}

@Test func aLateReadFromAnOldChannelDoesNotBringItsKeyBack() async throws {
    let a = MemorySecrets(), b = MemorySecrets(), alice = UUID(), bob = UUID()
    try channelPair(a, b, alice, bob)
    let relay = FakeRelay()
    await client(relay, b, Box()).paired(alice)
    let held = Held(relay)
    let first = client(held, a, Box())
    let late = Task { await first.read(contacts: [bob], userInitiated: true) }
    while await !held.waiting { await Task.yield() }
    await first.disconnect(bob)
    await held.release()
    await late.value
    #expect(try a.channel(bob) == nil)
    #expect(await first.snapshot().peers[bob] == nil)
}

@Test func goingBackToANarrowerChoiceReplacesAnUnacknowledgedWiderOne() async throws {
    let a = MemorySecrets(), b = MemorySecrets(), alice = UUID(), bob = UUID()
    try channelPair(a, b, alice, bob)
    let relay = FakeRelay(), box = Box()
    var levels = share
    levels.mode = .status
    await client(relay, a, box).choose(levels, for: bob, rows: rows(box.time))
    box.time += 1
    await client(LostResponse(inner: relay), a, box).choose(share, for: bob, rows: rows(box.time))
    box.time += 1
    await client(relay, a, box).choose(levels, for: bob, rows: rows(box.time))
    let receiver = client(relay, b, box)
    await receiver.read(contacts: [alice])
    #expect(await receiver.incoming(alice).map(\.percent) == [nil])
}
