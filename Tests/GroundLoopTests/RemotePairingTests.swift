import Foundation
import Testing
@testable import GroundLoop

@Test func singleLinkPersistsWithoutExposingContact() throws {
    var a = FriendBook()
    let item = try a.makeInvite(alias: "SecretAlias", now: Date())
    let raw = item.ticket.url.absoluteString
    #expect(!raw.contains("SecretAlias"))
    #expect(try PairingTicket(raw).id == item.id)
    #expect(throws: PairingError.self) { try PairingTicket(raw + "?junk") }
    #expect(throws: PairingError.self) { try PairingTicket("groundloop://friend/v1/old") }
    a.remember(item)
    let restored = try JSONDecoder().decode(FriendBook.self, from: JSONEncoder().encode(a))
    #expect(restored.invitations.first?.ticket.url == item.ticket.url)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["GROUNDLOOP_TEST_RELAY"] == "1"))
func liveSingleLinkHandshake() async throws {
    let relay = PairingRelay()
    var a = FriendBook(), b = FriendBook()
    let item = try a.makeInvite(alias: "Synthetic A", now: Date())
    try await relay.create(item)
    a.remember(item)
    let pending = try await relay.check(item)
    #expect(pending == nil)
    let ticket = try PairingTicket(item.ticket.url.absoluteString)
    let join = try b.makeJoin(ticket, alias: "Synthetic B")
    b.retry(join)
    let first = try await relay.join(join)
    try b.connect(first)
    let resumed = try JSONDecoder().decode(FriendBook.self, from: JSONEncoder().encode(b))
    let retry = try #require(resumed.joining)
    let second = try await relay.join(retry)
    #expect(first.id == second.id)
    let other = try FriendBook().makeJoin(ticket, alias: "Synthetic C")
    await #expect(throws: PairingError.taken) { try await relay.join(other) }
    let received = try await relay.check(item)
    try a.connect(try #require(received))
    #expect(a.contacts.map(\.alias) == ["Synthetic B"])
    #expect(b.contacts.map(\.alias) == ["Synthetic A"])
    let canceled = try a.makeInvite(alias: "Synthetic A", now: Date())
    try await relay.create(canceled)
    try await relay.cancel(canceled)
    await #expect(throws: PairingError.gone) { try await relay.check(canceled) }
}
