import CryptoKit
import Foundation
import Security

/// Everything one side of a friend channel needs. Lives only in a `ChannelSecretStore`.
public struct ChannelSecret: Codable, Sendable, Equatable {
    public let channel: String   // 64 hex, derived; known only to the two members
    public let side: String      // "a" invited, "b" joined
    public let capability: String // 64 hex, random, this member's relay credential
    let sendKey: Data
    let receiveKey: Data
    /// Set once the friend's side of the channel is seen, which proves they hold the key.
    public var confirmed: Bool? = nil

    var peerSide: String { side == "a" ? "b" : "a" }

    /// X25519 then HKDF, bound to the protocol version, both identities, roles and public keys.
    static func derive(mine: Curve25519.KeyAgreement.PrivateKey, theirs: Data,
                       inviter: UUID, joiner: UUID, invited: Bool) throws -> ChannelSecret {
        let peer = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: theirs)
        let shared = try mine.sharedSecretFromKeyAgreement(with: peer)
        let own = mine.publicKey.rawRepresentation
        var info = Data("groundloop-channel-v3|inviter=\(inviter.uuidString)|joiner=\(joiner.uuidString)|".utf8)
        info += invited ? own : theirs
        info += invited ? theirs : own
        func bytes(_ label: String) -> Data {
            shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data("groundloop-v3".utf8),
                                           sharedInfo: info + Data(label.utf8), outputByteCount: 32)
                .withUnsafeBytes { Data($0) }
        }
        let toJoiner = bytes("a-to-b"), toInviter = bytes("b-to-a")
        return ChannelSecret(channel: hex(bytes("channel")), side: invited ? "a" : "b",
                             capability: randomToken(),
                             sendKey: invited ? toJoiner : toInviter,
                             receiveKey: invited ? toInviter : toJoiner)
    }

    static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    static func randomToken() -> String {
        hex(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    }
}

public enum ChannelStoreError: Error, Sendable {
    /// Locked, denied, or the app's signature changed. Never a reason to discard keys.
    case unavailable
}

public protocol ChannelSecretStore: Sendable {
    /// nil only when the item does not exist.
    func read(_ ref: String) throws -> Data?
    func write(_ ref: String, _ data: Data) throws
    func delete(_ ref: String) throws
}

public enum ChannelRef {
    public static func channel(_ contact: UUID) -> String { "channel-\(contact.uuidString)" }
    public static func handshake(_ invite: UUID) -> String { "handshake-\(invite.uuidString)" }
}

extension ChannelSecretStore {
    public func channel(_ contact: UUID) throws -> ChannelSecret? {
        guard let data = try read(ChannelRef.channel(contact)) else { return nil }
        return try? JSONDecoder().decode(ChannelSecret.self, from: data)
    }

    public func save(_ secret: ChannelSecret, contact: UUID) throws {
        try write(ChannelRef.channel(contact), JSONEncoder().encode(secret))
    }
}

/// Reads each item once per launch and stops at the first failure, so background
/// polling can never raise a second Keychain prompt. `resume()` is for a user action.
public final class CachedChannelSecretStore: ChannelSecretStore, @unchecked Sendable {
    private let base: ChannelSecretStore
    private let lock = NSLock()
    private var cache: [String: Data] = [:]
    private var failed = false

    public init(_ base: ChannelSecretStore) { self.base = base }

    public var isPaused: Bool { lock.withLock { failed } }
    public func resume() { lock.withLock { failed = false } }

    private func guarded<T>(_ work: () throws -> T) throws -> T {
        try lock.withLock {
            if failed { throw ChannelStoreError.unavailable }
            do { return try work() } catch {
                failed = true
                throw ChannelStoreError.unavailable
            }
        }
    }

    public func read(_ ref: String) throws -> Data? {
        try guarded {
            if let data = cache[ref] { return data }
            let data = try base.read(ref)
            cache[ref] = data
            return data
        }
    }

    public func write(_ ref: String, _ data: Data) throws {
        try guarded {
            try base.write(ref, data)
            cache[ref] = data
        }
    }

    public func delete(_ ref: String) throws {
        try guarded {
            try base.delete(ref)
            cache[ref] = nil
        }
    }
}

public struct KeychainChannelSecretStore: ChannelSecretStore {
    private let service = "com.groundloop.friend-channel"
    public init() {}

    private func query(_ ref: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: ref]
    }

    public func read(_ ref: String) throws -> Data? {
        var request = query(ref)
        request[kSecReturnData as String] = true
        var result: AnyObject?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw ChannelStoreError.unavailable }
        return data
    }

    public func write(_ ref: String, _ data: Data) throws {
        var status = SecItemUpdate(query(ref) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query(ref)
            item[kSecValueData as String] = data
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ChannelStoreError.unavailable }
    }

    public func delete(_ ref: String) throws {
        let status = SecItemDelete(query(ref) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ChannelStoreError.unavailable }
    }
}
