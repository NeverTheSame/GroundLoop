import Foundation
import CryptoKit

/// The URL carries the encryption key. The relay only receives an opaque ID,
/// separate owner/claim capabilities and sealed contact cards.
public enum PairingError: LocalizedError {
    case invalid, unavailable, gone, taken, limited, legacy
    public var errorDescription: String? {
        switch self {
        case .invalid: "Invalid invitation. Copy the complete link."
        case .unavailable: "Couldn’t reach the pairing service. Try again when online."
        case .gone: "Invitation expired or canceled. Ask for a fresh link."
        case .taken: "This invitation has already been used."
        case .limited: "Too many attempts. Wait a minute and try again."
        case .legacy: "This is an old two-step link. Ask for a new invitation from the updated app."
        }
    }
}

private func secret() -> String {
    SymmetricKey(size: .bits256).withUnsafeBytes { $0.map { String(format: "%02x", $0) }.joined() }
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
    private static let prefix = "groundloop://friend/v2/"

    fileprivate init() {
        key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    public init(_ raw: String) throws {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("groundloop://friend/v1/") { throw PairingError.legacy }
        guard text.hasPrefix(Self.prefix), text.utf8.count == Self.prefix.count + 43 else {
            throw PairingError.invalid
        }
        let token = text.dropFirst(Self.prefix.count)
        guard let key = Data(base64Encoded: token.replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/") + "="), key.count == 32 else {
            throw PairingError.invalid
        }
        self.key = key
        guard url.absoluteString == text else { throw PairingError.invalid }
    }

    public var url: URL {
        let token = key.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return URL(string: Self.prefix + token)!
    }

    fileprivate func seal(_ card: Card, role: String) throws -> String {
        let box = try AES.GCM.seal(JSONEncoder().encode(card), using: SymmetricKey(data: key),
                                   authenticating: Data((id.uuidString + role).utf8))
        guard let data = box.combined else { throw PairingError.invalid }
        return data.base64EncodedString()
    }

    fileprivate func open(_ text: String, role: String) throws -> Card {
        guard let data = Data(base64Encoded: text),
              let box = try? AES.GCM.SealedBox(combined: data),
              let clear = try? AES.GCM.open(box, using: SymmetricKey(data: key),
                                           authenticating: Data((id.uuidString + role).utf8)),
              let card = try? JSONDecoder().decode(Card.self, from: clear),
              try FriendBook.name(card.alias) == card.alias else { throw PairingError.invalid }
        return card
    }
}

fileprivate struct Card: Codable {
    let id: UUID
    let alias: String
}

public struct RemoteInvite: Codable, Identifiable, Sendable {
    public let ticket: PairingTicket
    public var id: UUID { ticket.id }
    public let expires: Date
    fileprivate let owner: String
    fileprivate let invite: String
}

public struct RemoteJoin: Codable, Identifiable, Sendable {
    fileprivate let ticket: PairingTicket
    public var id: UUID { ticket.id }
    fileprivate let claim: String
    fileprivate let reply: String
}

extension FriendBook {
    public func makeInvite(alias: String, now: Date) throws -> RemoteInvite {
        let ticket = PairingTicket()
        let card = Card(id: identity, alias: try Self.name(alias))
        return try RemoteInvite(ticket: ticket, expires: now.addingTimeInterval(86400),
                                owner: secret(), invite: ticket.seal(card, role: "invite"))
    }

    public func makeJoin(_ ticket: PairingTicket, alias: String) throws -> RemoteJoin {
        let card = Card(id: identity, alias: try Self.name(alias))
        return try RemoteJoin(ticket: ticket, claim: secret(), reply: ticket.seal(card, role: "reply"))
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

    private func post(_ path: String, id: UUID, values: [String: String]) async throws -> [String: String] {
        var request = URLRequest(url: base.appendingPathComponent(path))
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
        let result = try await post("join", id: item.id, values: ["reply": item.reply, "claim": item.claim])
        guard let encrypted = result["invite"] else { throw PairingError.unavailable }
        let card = try item.ticket.open(encrypted, role: "invite")
        return FriendBook.Contact(id: card.id, alias: card.alias, reply: nil)
    }

    public func check(_ item: RemoteInvite) async throws -> FriendBook.Contact? {
        let result = try await post("check", id: item.id, values: ["owner": item.owner])
        guard let encrypted = result["reply"] else { return nil }
        let card = try item.ticket.open(encrypted, role: "reply")
        return FriendBook.Contact(id: card.id, alias: card.alias, reply: nil)
    }

    public func cancel(_ item: RemoteInvite) async throws {
        _ = try await post("cancel", id: item.id, values: ["owner": item.owner])
    }
}
