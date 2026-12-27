import Foundation

/// Local address book. Legacy links are unverified contact cards, never authorization.
public struct FriendBook: Codable, Sendable {
    public struct Link: Codable, Identifiable, Sendable, Equatable {
        public let id: UUID
        public let sender: UUID
        public let alias: String
        public let expires: Date
        public let recipient: UUID?
        public var isReply: Bool { recipient != nil }

        public func url() throws -> URL {
            let text = try JSONEncoder().encode(self).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            guard let url = URL(string: "groundloop://friend/v1/" + text) else { throw Failure.invalid }
            return url
        }
    }

    public struct Contact: Codable, Identifiable, Sendable {
        public let id: UUID
        public let alias: String
        public let reply: Link?
        public internal(set) var paired: Bool? = nil
    }

    public enum Failure: LocalizedError {
        case invalid, expired, unknown, duplicate, own, badName
        public var errorDescription: String? {
            switch self {
            case .invalid: "Paste a valid GroundLoop invitation or reply."
            case .expired: "This link expired. Ask for a new invitation."
            case .unknown: "No matching open invitation on this Mac."
            case .duplicate: "This friend or link has already been added."
            case .own: "This is your own link. Send it to your friend."
            case .badName: "Use 1–32 letters, numbers, spaces, dots, underscores or hyphens."
            }
        }
    }

    let identity: UUID
    private var accepted: [UUID: Date] = [:]
    public private(set) var pending: [Link] = []
    public internal(set) var contacts: [Contact] = []
    // Optional for decoding address books written before remote pairing.
    private var remote: [RemoteInvite]?
    public var invitations: [RemoteInvite] { remote ?? [] }
    public private(set) var joining: RemoteJoin?
    public mutating func remember(_ item: RemoteInvite) { remote = invitations + [item] }
    public mutating func forget(_ id: UUID) { remote?.removeAll { $0.id == id } }
    public mutating func retry(_ item: RemoteJoin?) { joining = item }
    public init() { identity = UUID() }

    static func name(_ raw: String) throws -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count <= 32, value.utf8.count <= 128,
              value.rangeOfCharacter(from: .alphanumerics) != nil,
              value.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.union(
                CharacterSet(charactersIn: " ._-")).contains($0) }) else { throw Failure.badName }
        return value
    }

    public mutating func prune(now: Date) {
        pending.removeAll { $0.expires <= now }
        accepted = accepted.filter { $0.value > now }
    }

    public mutating func invite(alias: String, now: Date) throws -> Link {
        let link = Link(id: UUID(), sender: identity, alias: try Self.name(alias),
                        expires: now.addingTimeInterval(86400), recipient: nil)
        prune(now: now)
        pending.append(link)
        return link
    }

    public func inspect(_ raw: String, now: Date) throws -> Link {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "groundloop://friend/v1/"
        guard text.hasPrefix(prefix), text.utf8.count <= 1600 else { throw Failure.invalid }
        var token = text.dropFirst(prefix.count).replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        token += String(repeating: "=", count: (4 - token.count % 4) % 4)
        guard let data = Data(base64Encoded: token),
              let link = try? JSONDecoder().decode(Link.self, from: data),
              try Self.name(link.alias) == link.alias,
              link.expires.timeIntervalSince(now) <= 86400 + 300 else { throw Failure.invalid }
        guard link.expires > now else { throw Failure.expired }
        guard link.sender != identity else { throw Failure.own }
        guard accepted[link.id] == nil, !contacts.contains(where: { $0.id == link.sender })
        else { throw Failure.duplicate }
        if let recipient = link.recipient {
            guard recipient == identity, pending.contains(where: {
                $0.id == link.id && $0.expires == link.expires && $0.expires > now
            }) else { throw Failure.unknown }
        }
        return link
    }

    /// Revalidate after the confirmation screen. A reply consumes one local invitation.
    public mutating func accept(_ raw: String, alias: String, now: Date) throws -> Link? {
        let link = try inspect(raw, now: now)
        let reply = link.isReply ? nil : Link(id: link.id, sender: identity, alias: try Self.name(alias),
                                              expires: link.expires, recipient: link.sender)
        if link.isReply { cancel(link.id) }
        accepted[link.id] = link.expires
        contacts.append(Contact(id: link.sender, alias: link.alias, reply: reply))
        return reply
    }

    public mutating func cancel(_ id: UUID) { pending.removeAll { $0.id == id } }
    public mutating func remove(_ id: UUID) { contacts.removeAll { $0.id == id } }
}
