import Foundation
import Testing
@testable import GroundLoop

@Test func friendsExchangeLinksAfterReload() throws {
    let now = Date()
    var a = FriendBook(), b = FriendBook()
    let url = try a.invite(alias: " Alex ", now: now).url().absoluteString
    #expect(url.hasPrefix("groundloop://friend/v1/"))
    #expect(try b.inspect(url, now: now).alias == "Alex")
    #expect(b.contacts.isEmpty)
    let reply = try #require(try b.accept(url, alias: "友", now: now))
    #expect(b.contacts.map(\.alias) == ["Alex"])
    let raw = try reply.url().absoluteString
    a = try JSONDecoder().decode(FriendBook.self, from: JSONEncoder().encode(a))
    #expect(try a.accept(raw, alias: "", now: now) == nil)
    #expect(a.pending.isEmpty)
    #expect(a.contacts.map(\.alias) == ["友"])
    a.remove(reply.sender)
    #expect(a.contacts.isEmpty)
    #expect(throws: FriendBook.Failure.self) { try a.inspect(raw, now: now) }
    #expect(throws: FriendBook.Failure.self) { try b.inspect(url, now: now) }
}

@Test func friendsRejectCanceledForwardedAndExpiredLinks() throws {
    let now = Date()
    var a = FriendBook(), b = FriendBook(), c = FriendBook()
    let invite = try a.invite(alias: "Alex", now: now)
    let url = try invite.url().absoluteString
    #expect(throws: FriendBook.Failure.self) { try a.inspect(url, now: now) }
    #expect(throws: FriendBook.Failure.self) { try b.accept(url, alias: "Bo", now: invite.expires) }
    let reply = try #require(try b.accept(url, alias: "Bo", now: now))
    let text = try reply.url().absoluteString
    #expect(throws: FriendBook.Failure.self) { try c.inspect(text, now: now) }
    #expect(throws: FriendBook.Failure.self) { try a.accept(text, alias: "", now: invite.expires) }
    a.cancel(invite.id)
    #expect(throws: FriendBook.Failure.self) { try a.accept(text, alias: "", now: now) }
    #expect(a.contacts.isEmpty)
    #expect(c.contacts.isEmpty)
}

@Test func friendsRejectInvalidInputAndMultipleReplies() throws {
    let now = Date()
    var a = FriendBook(), b = FriendBook(), c = FriendBook()
    for alias in ["", "  ", "fake\nname", String(repeating: "x", count: 33)] {
        #expect(throws: FriendBook.Failure.self) { try a.invite(alias: alias, now: now) }
    }
    for raw in ["https://example.com", "groundloop://friend/v1/xxx", String(repeating: "z", count: 2000)] {
        #expect(throws: FriendBook.Failure.self) { try a.inspect(raw, now: now) }
    }
    let url = try a.invite(alias: "A", now: now).url().absoluteString
    let bReply = try #require(try b.accept(url, alias: "B", now: now))
    let cReply = try #require(try c.accept(url, alias: "C", now: now))
    _ = try a.accept(bReply.url().absoluteString, alias: "", now: now)
    #expect(throws: FriendBook.Failure.self) { try a.accept(cReply.url().absoluteString, alias: "", now: now) }
    #expect(a.contacts.map(\.alias) == ["B"])
}
