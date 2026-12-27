import CryptoKit
import Foundation
import Testing
@testable import GroundLoop

/// In-memory stand-ins: these tests never touch the login Keychain or the network.
final class MemorySecrets: ChannelSecretStore, @unchecked Sendable {
    var items: [String: Data] = [:]
    var locked = false
    var attempts = 0
    private func gate() throws {
        attempts += 1
        if locked { throw ChannelStoreError.unavailable }
    }
    func read(_ ref: String) throws -> Data? { try gate(); return items[ref] }
    func write(_ ref: String, _ data: Data) throws { try gate(); items[ref] = data }
    func delete(_ ref: String) throws { try gate(); items[ref] = nil }
}

/// The relay's status rules, in memory.
actor FakeRelay: StatusTransport {
    private var caps: [String: String] = [:]
    private var slots: [String: (revision: Int, sealed: String?, withdrawn: Bool)] = [:]
    private var closed: Set<String> = []
    var requests: [String] = []
    var bodies: [[String: String]] = []
    var offline = false
    func setOffline(_ value: Bool) { offline = value }

    func post(_ path: String, _ body: [String: String]) async throws -> StatusResponse {
        requests.append(path)
        bodies.append(body)
        if offline { throw URLError(.notConnectedToInternet) }
        let channel = body["channel"]!, side = body["side"]!, cap = body["cap"]!
        let mine = channel + side, theirs = channel + (side == "a" ? "b" : "a")
        if closed.contains(channel) { return StatusResponse(code: path == "disconnect" ? 200 : 410) }
        if path == "open" {
            if let old = caps[mine], old != cap { return StatusResponse(code: 409) }
            caps[mine] = cap
            return StatusResponse(code: 200)
        }
        guard caps[mine] == cap else { return StatusResponse(code: 404) }
        switch path {
        case "publish", "withdraw":
            let revision = Int(body["revision"]!)!
            if revision <= (slots[mine]?.revision ?? -1) { return StatusResponse(code: 409) }
            slots[mine] = (revision, body["sealed"], path == "withdraw")
        case "read":
            var reply: [String: String] = caps[theirs] == nil ? [:] : ["joined": "1"]
            if let slot = slots[theirs] {
                reply["revision"] = "\(slot.revision)"
                if slot.withdrawn { reply["withdrawn"] = "1" } else { reply["sealed"] = slot.sealed! }
            }
            return StatusResponse(code: 200, body: reply)
        case "disconnect":
            closed.insert(channel)
        default:
            return StatusResponse(code: 404)
        }
        return StatusResponse(code: 200)
    }
}

final class Box: @unchecked Sendable {
    var time = Date(timeIntervalSince1970: 1_800_000_000)
    var saved: Data?
}

private let alice = UUID(), bob = UUID()

private func pair() throws -> (MemorySecrets, MemorySecrets) {
    let a = Curve25519.KeyAgreement.PrivateKey(), b = Curve25519.KeyAgreement.PrivateKey()
    let first = MemorySecrets(), second = MemorySecrets()
    try first.save(ChannelSecret.derive(mine: a, theirs: b.publicKey.rawRepresentation,
                                        inviter: alice, joiner: bob, invited: true), contact: bob)
    try second.save(ChannelSecret.derive(mine: b, theirs: a.publicKey.rawRepresentation,
                                         inviter: alice, joiner: bob, invited: false), contact: alice)
    return (first, second)
}

private func sync(_ relay: FakeRelay, _ secrets: ChannelSecretStore, _ box: Box, enabled: Bool = true) -> StatusSync {
    StatusSync(enabled: enabled, transport: relay, secrets: CachedChannelSecretStore(secrets),
               saved: box.saved, save: { box.saved = $0 }, now: { box.time }, jitter: { 1 })
}

private let account = LLMAccount(service: .claude, label: "work-secret-label")

private func rows(_ percent: Double, _ box: Box, reset: Date? = nil) -> [LocalQuotaRow] {
    let data = UsageData(account: account, plan: nil, metrics: [
        UsageMetric(label: "Monthly spend", usedPercent: percent, format: .dollars(used: 84.49, limit: 250),
                    period: reset.map { UsagePeriod(label: "Monthly", resetsAt: $0) }, window: .monthlySpend),
    ], fetchedAt: box.time)
    return QuotaStatus.rows(usage: [data], now: box.time)
}

private func selection(_ mode: ShareMode) -> ShareSelection {
    ShareSelection(mode: mode, accounts: [.claude: AccountShare(accountID: account.id, windows: [.monthlySpend])])
}

@Test func bothSidesDeriveMirroredKeysAndOwnCapabilities() throws {
    let (a, b) = try pair()
    let mine = try #require(try a.channel(bob)), theirs = try #require(try b.channel(alice))
    #expect(mine.channel == theirs.channel)
    #expect(mine.sendKey == theirs.receiveKey)
    #expect(mine.receiveKey == theirs.sendKey)
    #expect(mine.sendKey != mine.receiveKey)
    #expect(mine.capability != theirs.capability)
    let (other, _) = try pair()
    #expect(try other.channel(bob)?.channel != mine.channel)
}

@Test func payloadRejectsTamperingReplayContextAndExtraKeys() throws {
    let (a, b) = try pair()
    let mine = try #require(try a.channel(bob)), theirs = try #require(try b.channel(alice))
    let box = Box()
    let readings = selection(.exact).readings(from: rows(34, box))
    let sealed = try StatusPayload.seal(readings, with: mine, revision: 7)
    #expect(try StatusPayload.open(sealed, with: theirs, revision: 7) == readings)
    #expect(sealed != (try StatusPayload.seal(readings, with: mine, revision: 7)))
    #expect(throws: (any Error).self) { try StatusPayload.open(sealed, with: theirs, revision: 8) }
    #expect(throws: (any Error).self) { try StatusPayload.open(sealed, with: mine, revision: 7) }
    var bytes = Data(base64Encoded: sealed)!
    bytes[bytes.count - 1] ^= 1
    #expect(throws: (any Error).self) { try StatusPayload.open(bytes.base64EncodedString(), with: theirs, revision: 7) }
    let extra = #"{"v":1,"items":[{"provider":"claude","window":"weekly","at":1,"mode":"status","level":"ok","alias":"x"}]}"#
    #expect(throws: (any Error).self) { try StatusPayload.decode(Data(extra.utf8)) }
}

@Test func payloadHoldsOnlyWhatThePreviewPromised() throws {
    let box = Box()
    let all = rows(84, box, reset: box.time.addingTimeInterval(3600))
    for (mode, keys) in [(ShareMode.status, ["at", "level", "mode", "provider", "window"]),
                         (.exact, ["at", "mode", "percent", "provider", "reset", "window"])] {
        let data = try StatusPayload.encode(selection(mode).readings(from: all))
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let item = try #require((root["items"] as? [[String: Any]])?.first)
        #expect(item.keys.sorted() == keys)
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("work-secret-label"))
        #expect(!text.contains("84.49"))
        #expect(!text.contains(account.id.uuidString))
    }
    #expect(ShareSelection().readings(from: all).isEmpty)
    #expect(selection(.exact).keeping([]).isEmpty)
    #expect(!selection(.exact).keeping([account]).isEmpty)
}

@Test func publishReadWithdrawAndDisconnect() async throws {
    let (a, b) = try pair()
    let relay = FakeRelay(), box = Box(), other = Box()
    other.time = box.time
    let sender = sync(relay, a, box), receiver = sync(relay, b, other)
    await receiver.read(contacts: [alice])
    #expect(await receiver.incoming(alice).isEmpty)

    await sender.choose(selection(.exact), for: bob, rows: rows(34, box))
    await receiver.read(contacts: [alice], userInitiated: true)
    #expect(await receiver.incoming(alice).map(\.percent) == [34])
    #expect(await receiver.snapshot().peers[alice]?.published == nil) // receiving never uploads

    let before = await relay.requests.count
    await sender.publish(rows: rows(34, box), accounts: [account])
    #expect(await relay.requests.count == before) // unchanged reading is not resent

    await sender.choose(selection(.status), for: bob, rows: rows(34, box))
    await receiver.read(contacts: [alice], userInitiated: true)
    #expect(await receiver.incoming(alice).map(\.percent) == [nil])

    await relay.setOffline(true)
    await sender.choose(nil, for: bob, rows: [])
    #expect(await sender.snapshot().peers[bob]?.removalPending == true)
    await relay.setOffline(false)
    let restarted = sync(relay, a, box)
    await restarted.retryPending()
    #expect(await restarted.snapshot().peers[bob]?.removalPending == false)
    await receiver.read(contacts: [alice], userInitiated: true)
    #expect(await receiver.incoming(alice).isEmpty)
    #expect(await receiver.snapshot().peers[alice]?.sharingStoppedByPeer == true)

    await restarted.disconnect(bob)
    #expect(try a.channel(bob) == nil)
    await receiver.read(contacts: [alice], userInitiated: true)
    #expect(await receiver.snapshot().peers[alice]?.disconnected == true)
}

@Test func staleReadingsAreNeverRetransmittedAndExpire() async throws {
    let (a, b) = try pair()
    let relay = FakeRelay(), box = Box()
    let sender = sync(relay, a, box), receiver = sync(relay, b, box)
    let old = rows(34, box)
    box.time += 16 * 60
    await sender.choose(selection(.exact), for: bob, rows: old)
    #expect(await relay.requests.isEmpty)
    await sender.publish(rows: rows(40, box), accounts: [account])
    await receiver.read(contacts: [alice], userInitiated: true)
    #expect(await receiver.incoming(alice).count == 1)
    box.time += 60 * 60
    #expect(await receiver.incoming(alice).isEmpty)
}

@Test func disabledFeatureSendsNothing() async throws {
    let (a, _) = try pair()
    let relay = FakeRelay(), box = Box()
    let off = sync(relay, a, box, enabled: false)
    await off.choose(selection(.exact), for: bob, rows: rows(34, box))
    await off.publish(rows: rows(35, box), accounts: [account])
    await off.read(contacts: [bob], userInitiated: true)
    await off.retryPending()
    #expect(await relay.requests.isEmpty)
    #expect(a.attempts == 1) // only the setup write
}

@Test func lockedKeychainPausesOnceAndKeepsKeys() async throws {
    let (a, _) = try pair()
    let relay = FakeRelay(), box = Box()
    let store = CachedChannelSecretStore(a)
    let paused = StatusSync(enabled: true, transport: relay, secrets: store, saved: nil, save: { _ in },
                            now: { box.time }, jitter: { 1 })
    a.locked = true
    let before = a.attempts
    for _ in 0..<5 { await paused.read(contacts: [bob], userInitiated: true) }
    #expect(a.attempts == before + 1)
    #expect(await paused.snapshot().paused)
    #expect(await relay.requests.isEmpty)
    a.locked = false
    await paused.resume()
    await paused.read(contacts: [bob])
    #expect(await relay.requests == ["open", "read"])
    #expect(a.items.count == 1)
}

@Test func failuresBackOffAndActivityHoldsNoPayload() async throws {
    let (a, _) = try pair()
    let relay = FakeRelay(), box = Box()
    let client = sync(relay, a, box)
    await relay.setOffline(true)
    await client.read(contacts: [bob])
    await client.read(contacts: [bob])
    #expect(await relay.requests.count == 1)
    box.time += 31
    await client.read(contacts: [bob])
    #expect(await relay.requests.count == 2)
    for _ in 0..<150 { await client.read(contacts: [bob], userInitiated: true) }
    let log = await client.snapshot().activity
    #expect(log.count == 100)
    #expect(log.allSatisfy { $0.event == .failed && $0.category == .network })
}

@Test func fiveMinuteRefreshOnlyShortensTheSharedAccount() {
    for configured in [900, 1800, 3600] {
        #expect(RefreshPolicy.needsStaleWarning(configured: configured))
        #expect(RefreshPolicy.interval(configured: configured, sharedWithFiveMinutes: true) == 300)
        #expect(RefreshPolicy.interval(configured: configured, sharedWithFiveMinutes: false) == configured)
    }
    #expect(RefreshPolicy.interval(configured: 60, sharedWithFiveMinutes: true) == 60)
}

@Test func linkKindsRoundTripAndOldDataStaysV2() throws {
    let book = FriendBook()
    let secrets = MemorySecrets()
    let now = Date()
    let legacy = try book.makeInvite(alias: "Me", now: now)
    #expect(legacy.ticket.kind == .v2)
    let new = try book.makeSharingInvite(alias: "Me", now: now, secrets: secrets)
    #expect(new.ticket.url.absoluteString.hasPrefix("groundloop://friend/v3/"))
    #expect(try PairingTicket(new.ticket.url.absoluteString).kind == .v3)
    let stored = String(decoding: try JSONEncoder().encode(new), as: UTF8.self)
    let key = try #require(secrets.items.values.first)
    #expect(!stored.contains(key.base64EncodedString().replacingOccurrences(of: "/", with: "\\/")))
    #expect(throws: (any Error).self) {
        try book.makeSharingInvite(alias: "Me", now: now, upgrading: UUID(), secrets: secrets)
    }
}

@Test func changedConsentWithNothingCurrentRemovesTheOldSnapshot() async throws {
    let (a, b) = try pair()
    let relay = FakeRelay(), box = Box()
    let sender = sync(relay, a, box), receiver = sync(relay, b, Box())
    await sender.choose(selection(.exact), for: bob, rows: rows(34, box))
    await sender.choose(selection(.status), for: bob, rows: []) // provider refresh failed
    #expect(await relay.requests.contains("withdraw"))
    await receiver.read(contacts: [alice])
    #expect(await receiver.incoming(alice).isEmpty)
    await sender.publish(rows: rows(34, box), accounts: [account])
    await receiver.read(contacts: [alice], userInitiated: true)
    #expect(await receiver.incoming(alice).map(\.percent) == [nil])
}

@Test func disconnectingAFriendWithoutAChannelLeavesNothingPending() async throws {
    let relay = FakeRelay()
    let client = sync(relay, MemorySecrets(), Box())
    await client.disconnect(bob)
    #expect(await client.snapshot().peers.isEmpty)
    #expect(await relay.requests.isEmpty)
}
