import Foundation
import Testing
@testable import GroundLoop

/// Runs against a `Relay/server.py` on this Mac; skipped unless GROUNDLOOP_TEST_RELAY is set.
private let relayURL = ProcessInfo.processInfo.environment["GROUNDLOOP_TEST_RELAY"]

@Test(.enabled(if: relayURL != nil))
func localRelayPairsUpgradesAndSyncsTwoSyntheticMacs() async throws {
    let address = try #require(relayURL)
    let base = try #require(URL(string: address))
    try #require(base.host == "127.0.0.1")
    let relay = PairingRelay(base: base.appendingPathComponent("v2/"))
    let now = Date()
    var alice = FriendBook(), bob = FriendBook()
    let aliceKeys = MemorySecrets(), bobKeys = MemorySecrets()

    // A v2 pair first: names only, no channel.
    let old = try alice.makeInvite(alias: "Alice", now: now)
    try await relay.create(old)
    let oldJoin = try bob.makeSharingJoin(old.ticket, alias: "Bob", secrets: bobKeys)
    let fromAlice = try await relay.join(oldJoin, book: bob, secrets: bobKeys)
    try bob.connect(fromAlice.contact)
    let fromBob = try #require(try await relay.check(old, book: alice, secrets: aliceKeys))
    try alice.connect(fromBob.contact)
    #expect(!fromAlice.hasChannel && !fromBob.hasChannel)
    #expect(bobKeys.items.isEmpty)

    // A stranger holding an upgrade link is refused.
    let upgrade = try alice.makeSharingInvite(alias: "Alice", now: now, upgrading: bob.identityID,
                                              secrets: aliceKeys)
    try await relay.create(upgrade)
    let stranger = FriendBook(), strangerKeys = MemorySecrets()
    let attempt = try stranger.makeSharingJoin(try PairingTicket(upgrade.ticket.url.absoluteString),
                                               alias: "Bob", secrets: strangerKeys)
    await #expect(throws: (any Error).self) {
        _ = try await relay.join(attempt, book: stranger, secrets: strangerKeys)
    }
    #expect(try strangerKeys.channel(alice.identityID) == nil)

    // The stranger used up that link, so send a fresh one.
    let second = try alice.makeSharingInvite(alias: "Alice", now: now, upgrading: bob.identityID,
                                             secrets: aliceKeys)
    try await relay.create(second)
    let pasted = try PairingTicket(second.ticket.url.absoluteString)
    #expect(pasted.kind == .upgrade)
    let join = try bob.makeSharingJoin(pasted, alias: "Bob", secrets: bobKeys)
    let joined = try await relay.join(join, book: bob, secrets: bobKeys)
    let answered = try #require(try await relay.check(second, book: alice, secrets: aliceKeys))
    try bob.connect(joined.contact)
    try alice.connect(answered.contact)
    #expect(joined.hasChannel && answered.hasChannel)
    #expect(alice.contacts.count == 1 && bob.contacts.count == 1)
    #expect(try aliceKeys.channel(bob.identityID)?.channel == bobKeys.channel(alice.identityID)?.channel)

    // Publish, read, restart, withdraw, disconnect through the real routes.
    let account = LLMAccount(service: .claude, label: "synthetic")
    let data = UsageData(account: account, plan: nil, metrics: [
        UsageMetric(label: "Monthly spend", usedPercent: 34, format: .percent, window: .monthlySpend)])
    let rows = QuotaStatus.rows(usage: [data], now: Date())
    let share = ShareSelection(mode: .exact,
                               accounts: [.claude: AccountShare(accountID: account.id, windows: [.monthlySpend])])
    let aliceBox = Box()
    func client(_ keys: MemorySecrets, _ box: Box) -> StatusSync {
        StatusSync(enabled: true, transport: HTTPStatusTransport(base: base.appendingPathComponent("v3/")),
                   secrets: CachedChannelSecretStore(keys), saved: box.saved, save: { box.saved = $0 })
    }
    let sender = client(aliceKeys, aliceBox), receiver = client(bobKeys, Box())
    await sender.choose(share, for: bob.identityID, rows: rows)
    await receiver.read(contacts: [alice.identityID])
    #expect(await receiver.incoming(alice.identityID).map(\.percent) == [34])

    let restarted = client(aliceKeys, aliceBox)
    await restarted.choose(nil, for: bob.identityID, rows: [])
    #expect(await restarted.snapshot().peers[bob.identityID]?.removalPending == false)
    await receiver.read(contacts: [alice.identityID], userInitiated: true)
    #expect(await receiver.incoming(alice.identityID).isEmpty)
    await restarted.disconnect(bob.identityID)
    await receiver.read(contacts: [alice.identityID], userInitiated: true)
    #expect(await receiver.snapshot().peers[alice.identityID]?.disconnected == true)
}

/// The pairing attacks from review, through `join` and `check` against a local relay.
@Test(.enabled(if: relayURL != nil))
func localRelayRefusesPairingAttacks() async throws {
    let address = try #require(relayURL)
    let base = try #require(URL(string: address))
    try #require(base.host == "127.0.0.1")
    let relay = PairingRelay(base: base.appendingPathComponent("v2/"))
    let now = Date()

    func friends(_ a: inout FriendBook, _ b: inout FriendBook) throws {
        try a.connect(.init(id: b.identityID, alias: "B", reply: nil))
        try b.connect(.init(id: a.identityID, alias: "A", reply: nil))
    }
    func copy(of id: UUID) throws -> FriendBook {
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(FriendBook())) as? [String: Any])
        json["identity"] = id.uuidString
        return try JSONDecoder().decode(FriendBook.self, from: JSONSerialization.data(withJSONObject: json))
    }
    /// Sends a link from `from` to `to` and returns what each side got back.
    func exchange(_ invite: RemoteInvite, from: FriendBook, _ fromKeys: MemorySecrets,
                  to: FriendBook, _ toKeys: MemorySecrets) async throws -> (joiner: Bool, inviter: Bool) {
        try await relay.create(invite)
        let join = try to.makeSharingJoin(invite.ticket, alias: "J", secrets: toKeys)
        var joiner = true, inviter = true
        do { _ = try await relay.join(join, book: to, secrets: toKeys) } catch { joiner = false }
        do { inviter = try await relay.check(invite, book: from, secrets: fromKeys) != nil } catch { inviter = false }
        return (joiner, inviter)
    }

    var alice = FriendBook(), bob = FriendBook(), carol = FriendBook()
    try friends(&alice, &bob)
    try friends(&alice, &carol)
    let aliceKeys = MemorySecrets(), bobKeys = MemorySecrets()

    // Someone using Bob's public ID answers a plain invite.
    let mallory = try copy(of: bob.identityID), malloryKeys = MemorySecrets()
    let plain = try alice.makeSharingInvite(alias: "A", now: now, secrets: aliceKeys)
    let claimed = try await exchange(plain, from: alice, aliceKeys, to: mallory, malloryKeys)
    #expect(!claimed.inviter)
    #expect(try aliceKeys.channel(bob.identityID) == nil)

    // The wrong friend opens an upgrade link.
    let forBob = try alice.makeSharingInvite(alias: "A", now: now, upgrading: bob.identityID, secrets: aliceKeys)
    let wrong = try await exchange(forBob, from: alice, aliceKeys, to: carol, MemorySecrets())
    #expect(!wrong.joiner && !wrong.inviter)

    // The friend has removed the sender.
    var forgetful = bob
    forgetful.remove(alice.identityID)
    let again = try alice.makeSharingInvite(alias: "A", now: now, upgrading: bob.identityID, secrets: aliceKeys)
    let removed = try await exchange(again, from: alice, aliceKeys, to: forgetful, MemorySecrets())
    #expect(!removed.joiner && !removed.inviter)

    // A working channel is not replaced by someone posing as the friend.
    let good = try alice.makeSharingInvite(alias: "A", now: now, upgrading: bob.identityID, secrets: aliceKeys)
    let done = try await exchange(good, from: alice, aliceKeys, to: bob, bobKeys)
    #expect(done.joiner && done.inviter)
    var working = try #require(try bobKeys.channel(alice.identityID))
    working.confirmed = true
    try bobKeys.save(working, contact: alice.identityID)
    var poser = try copy(of: alice.identityID)
    try poser.connect(.init(id: bob.identityID, alias: "B", reply: nil))
    let posed = MemorySecrets()
    let takeover = try poser.makeSharingInvite(alias: "A", now: now, upgrading: bob.identityID, secrets: posed)
    let attempt = try await exchange(takeover, from: poser, posed, to: bob, bobKeys)
    #expect(!attempt.joiner)
    #expect(try bobKeys.channel(alice.identityID)?.channel == working.channel)
}
