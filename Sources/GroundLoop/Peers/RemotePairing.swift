import Foundation
import CryptoKit

/// The URL carries the encryption key. The relay only receives an opaque ID,
/// separate owner/claim capabilities and sealed contact cards.
public enum PairingError: LocalizedError {
    case invalid, unavailable, gone, taken, limited, legacy, already
    public var errorDescription: String? {
        switch self {
        case .invalid: "Invalid invitation. Copy the complete link."
        case .unavailable: "Couldn’t reach the pairing service. Try again when online."
        case .gone: "Invitation expired or canceled. Ask for a fresh link."
        case .taken: "This invitation has already been used."
        case .limited: "Too many attempts. Wait a minute and try again."
        case .already: "You already have this friend. Use Upgrade sharing, or Disconnect first if you already share status."
        case .legacy: "This is an old two-step link. Ask for a new invitation from the updated app."
        }
    }
}

private func secret() -> String {
    SymmetricKey(size: .bits256).withUnsafeBytes { $0.map { String(format: "%02x", $0) }.joined() }
}

/// `v2` exchanges names only. `v3` also agrees on a status channel. `upgrade` adds a
/// channel to a friend who was paired with v2.
public enum PairingKind: String, Codable, Sendable {
    case v2, v3, upgrade
}

public struct PairingTicket: Codable, Sendable, Identifiable {
    // Only the random key travels in the link. A typo addresses a different
    // mailbox instead of claiming the original with an unusable reply.
    public var id: UUID {
        let bytes = Array(SHA256.hash(data: key).prefix(16))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
    private let key: Data
    // nil in data stored before v3.
    private let version: PairingKind?
    public var kind: PairingKind { version ?? .v2 }
    private var prefix: String { "groundloop://friend/\(kind.rawValue)/" }

    fileprivate init(_ kind: PairingKind) {
        version = kind == .v2 ? nil : kind
        key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    public init(_ raw: String) throws {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("groundloop://friend/v1/") { throw PairingError.legacy }
        let kinds: [PairingKind] = [.v2, .v3, .upgrade]
        guard let kind = kinds.first(where: { text.hasPrefix("groundloop://friend/\($0.rawValue)/") }) else {
            throw PairingError.invalid
        }
        let start = "groundloop://friend/\(kind.rawValue)/"
        guard text.utf8.count == start.utf8.count + 43 else { throw PairingError.invalid }
        let token = text.dropFirst(start.count)
        guard let key = Data(base64Encoded: token.replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/") + "="), key.count == 32 else {
            throw PairingError.invalid
        }
        self.key = key
        version = kind == .v2 ? nil : kind
        guard url.absoluteString == text else { throw PairingError.invalid }
    }

    public var url: URL {
        let token = key.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return URL(string: prefix + token)!
    }

    private func context(_ role: String) -> Data {
        Data((id.uuidString + role + (version?.rawValue ?? "")).utf8)
    }

    fileprivate func seal(_ card: Card, role: String) throws -> String {
        let box = try AES.GCM.seal(JSONEncoder().encode(card), using: SymmetricKey(data: key),
                                   authenticating: context(role))
        guard let data = box.combined else { throw PairingError.invalid }
        return data.base64EncodedString()
    }

    fileprivate func open(_ text: String, role: String) throws -> Card {
        guard let data = Data(base64Encoded: text),
              let box = try? AES.GCM.SealedBox(combined: data),
              let clear = try? AES.GCM.open(box, using: SymmetricKey(data: key),
                                           authenticating: context(role)),
              let card = try? JSONDecoder().decode(Card.self, from: clear),
              try FriendBook.name(card.alias) == card.alias else { throw PairingError.invalid }
        return card
    }
}

fileprivate struct Card: Codable {
    let id: UUID
    let alias: String
    var key: Data? = nil   // X25519 public key, v3 and upgrade
    var to: UUID? = nil    // the stored friend an upgrade is meant for
}

public struct RemoteInvite: Codable, Identifiable, Sendable {
    public let ticket: PairingTicket
    public var id: UUID { ticket.id }
    public let expires: Date
    fileprivate let owner: String
    fileprivate let invite: String
    public private(set) var upgrading: UUID? = nil
    fileprivate var inviter: UUID? = nil
}

public struct RemoteJoin: Codable, Identifiable, Sendable {
    fileprivate let ticket: PairingTicket
    public var id: UUID { ticket.id }
    fileprivate let claim: String
    fileprivate let reply: String
    fileprivate var joiner: UUID? = nil
}

extension FriendBook {
    /// This Mac's public contact ID. Not a credential.
    public var identityID: UUID { identity }

    public func makeInvite(alias: String, now: Date) throws -> RemoteInvite {
        let ticket = PairingTicket(.v2)
        let card = Card(id: identity, alias: try Self.name(alias))
        return try RemoteInvite(ticket: ticket, expires: now.addingTimeInterval(86400),
                                owner: secret(), invite: ticket.seal(card, role: "invite"))
    }

    /// A v3 invite, or with `upgrading` a link that only that stored friend can accept.
    public func makeSharingInvite(alias: String, now: Date, upgrading: UUID? = nil,
                                  secrets: ChannelSecretStore) throws -> RemoteInvite {
        if let upgrading, !contacts.contains(where: { $0.id == upgrading }) { throw Failure.unknown }
        let ticket = PairingTicket(upgrading == nil ? .v3 : .upgrade)
        let key = Curve25519.KeyAgreement.PrivateKey()
        let card = Card(id: identity, alias: try Self.name(alias), key: key.publicKey.rawRepresentation,
                        to: upgrading)
        try secrets.write(ChannelRef.handshake(ticket.id), key.rawRepresentation)
        return try RemoteInvite(ticket: ticket, expires: now.addingTimeInterval(86400),
                                owner: secret(), invite: ticket.seal(card, role: "invite"),
                                upgrading: upgrading, inviter: identity)
    }

    public func makeJoin(_ ticket: PairingTicket, alias: String) throws -> RemoteJoin {
        let card = Card(id: identity, alias: try Self.name(alias))
        return try RemoteJoin(ticket: ticket, claim: secret(), reply: ticket.seal(card, role: "reply"))
    }

    /// The private key stays in `secrets` until the relay answers, so a retry reuses it.
    public func makeSharingJoin(_ ticket: PairingTicket, alias: String,
                                secrets: ChannelSecretStore) throws -> RemoteJoin {
        guard ticket.kind != .v2 else { return try makeJoin(ticket, alias: alias) }
        let key = Curve25519.KeyAgreement.PrivateKey()
        let card = Card(id: identity, alias: try Self.name(alias), key: key.publicKey.rawRepresentation)
        try secrets.write(ChannelRef.handshake(ticket.id), key.rawRepresentation)
        return try RemoteJoin(ticket: ticket, claim: secret(), reply: ticket.seal(card, role: "reply"),
                              joiner: identity)
    }

    public mutating func connect(_ contact: Contact) throws {
        guard contact.id != identity else { throw Failure.own }
        var confirmed = contact
        confirmed.paired = true
        if let index = contacts.firstIndex(where: { $0.id == contact.id }) {
            contacts[index] = confirmed
        } else {
            contacts.append(confirmed)
        }
    }
}

extension FriendBook {
    /// A contact ID is self-asserted, so it alone never moves a channel: a plain invite only
    /// adds a new friend, and a channel the other side has used is never overwritten.
    func acceptChannel(from id: UUID, kind: PairingKind, secrets: ChannelSecretStore) throws {
        if kind == .v3, contacts.contains(where: { $0.id == id }) { throw PairingError.already }
        if try secrets.channel(id)?.confirmed == true { throw PairingError.already }
    }
}

/// The friend a completed exchange produced, and whether a status channel was stored for them.
public struct PairingResult: Sendable {
    public let contact: FriendBook.Contact
    public let hasChannel: Bool
}

private func privateKey(_ invite: UUID, in secrets: ChannelSecretStore) throws -> Curve25519.KeyAgreement.PrivateKey {
    guard let data = try secrets.read(ChannelRef.handshake(invite)) else { throw PairingError.invalid }
    return try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data)
}

extension PairingRelay {
    /// Accepts any link kind. Upgrades must come from the stored friend and name this Mac.
    public func join(_ item: RemoteJoin, book: FriendBook,
                     secrets: ChannelSecretStore) async throws -> PairingResult {
        guard item.ticket.kind != .v2 else {
            return PairingResult(contact: try await join(item), hasChannel: false)
        }
        // Refuse before claiming: once claimed, the sender treats the link as accepted.
        let offer = try await peek(item)
        let existing = book.contacts.first { $0.id == offer.id }
        if item.ticket.kind == .upgrade {
            guard existing != nil, offer.to == book.identityID else { throw PairingError.invalid }
        }
        guard offer.id != book.identityID, offer.key != nil, let joiner = item.joiner,
              joiner == book.identityID else { throw PairingError.invalid }
        try book.acceptChannel(from: offer.id, kind: item.ticket.kind, secrets: secrets)
        let card = try await inviteCard(item)
        guard card.id == offer.id, let theirs = card.key else { throw PairingError.invalid }
        let channel = try ChannelSecret.derive(mine: privateKey(item.id, in: secrets), theirs: theirs,
                                               inviter: card.id, joiner: joiner, invited: false)
        try secrets.save(channel, contact: card.id)
        try secrets.delete(ChannelRef.handshake(item.id))
        return PairingResult(contact: existing ?? FriendBook.Contact(id: card.id, alias: card.alias, reply: nil),
                             hasChannel: true)
    }

    public func check(_ item: RemoteInvite, book: FriendBook,
                      secrets: ChannelSecretStore) async throws -> PairingResult? {
        guard item.ticket.kind != .v2 else {
            return try await check(item).map { PairingResult(contact: $0, hasChannel: false) }
        }
        guard let card = try await replyCard(item) else { return nil }
        let existing = book.contacts.first { $0.id == card.id }
        if let upgrading = item.upgrading {
            guard card.id == upgrading, existing != nil else { throw PairingError.invalid }
        }
        guard card.id != book.identityID, let theirs = card.key, let inviter = item.inviter,
              inviter == book.identityID else { throw PairingError.invalid }
        try book.acceptChannel(from: card.id, kind: item.ticket.kind, secrets: secrets)
        let channel = try ChannelSecret.derive(mine: privateKey(item.id, in: secrets), theirs: theirs,
                                               inviter: inviter, joiner: card.id, invited: true)
        try secrets.save(channel, contact: card.id)
        try secrets.delete(ChannelRef.handshake(item.id))
        return PairingResult(contact: existing ?? FriendBook.Contact(id: card.id, alias: card.alias, reply: nil),
                             hasChannel: true)
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public struct PairingRelay: Sendable {
    private let base: URL
    private let session: URLSession
    public init() {
        self.init(base: URL(string: "https://groundloop-pairing.fly.dev/v2/")!)
    }
    init(base: URL) {
        self.base = base
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 25
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }

    private func post(_ path: String, id: UUID, values: [String: String],
                      at root: URL? = nil) async throws -> [String: String] {
        var request = URLRequest(url: (root ?? base).appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body = values
        body["id"] = id.uuidString.lowercased()
        request.httpBody = try JSONEncoder().encode(body)
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { throw PairingError.unavailable }
        switch http.statusCode {
        case 200, 201:
            guard let decoded = try? JSONDecoder().decode([String: String].self, from: data)
            else { throw PairingError.unavailable }
            return decoded
        case 404, 410: throw PairingError.gone
        case 409: throw PairingError.taken
        case 429: throw PairingError.limited
        default: throw PairingError.unavailable
        }
    }

    public func create(_ item: RemoteInvite) async throws {
        _ = try await post("create", id: item.id, values: ["owner": item.owner, "invite": item.invite])
    }

    public func join(_ item: RemoteJoin) async throws -> FriendBook.Contact {
        let card = try await inviteCard(item)
        return FriendBook.Contact(id: card.id, alias: card.alias, reply: nil)
    }

    fileprivate func peek(_ item: RemoteJoin) async throws -> Card {
        let v3 = base.deletingLastPathComponent().appendingPathComponent("v3/")
        let result = try await post("peek", id: item.id, values: [:], at: v3)
        guard let encrypted = result["invite"] else { throw PairingError.unavailable }
        return try item.ticket.open(encrypted, role: "invite")
    }

    fileprivate func inviteCard(_ item: RemoteJoin) async throws -> Card {
        let result = try await post("join", id: item.id, values: ["reply": item.reply, "claim": item.claim])
        guard let encrypted = result["invite"] else { throw PairingError.unavailable }
        return try item.ticket.open(encrypted, role: "invite")
    }

    fileprivate func replyCard(_ item: RemoteInvite) async throws -> Card? {
        let result = try await post("check", id: item.id, values: ["owner": item.owner])
        guard let encrypted = result["reply"] else { return nil }
        return try item.ticket.open(encrypted, role: "reply")
    }

    public func check(_ item: RemoteInvite) async throws -> FriendBook.Contact? {
        guard let card = try await replyCard(item) else { return nil }
        return FriendBook.Contact(id: card.id, alias: card.alias, reply: nil)
    }

    public func cancel(_ item: RemoteInvite) async throws {
        _ = try await post("cancel", id: item.id, values: ["owner": item.owner])
    }
}
