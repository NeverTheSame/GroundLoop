import Foundation

public struct StatusResponse: Sendable {
    public let code: Int
    public let body: [String: String]
    public init(code: Int, body: [String: String] = [:]) {
        self.code = code
        self.body = body
    }
}

public protocol StatusTransport: Sendable {
    func post(_ path: String, _ body: [String: String]) async throws -> StatusResponse
}

public struct HTTPStatusTransport: StatusTransport {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private let session: URLSession
    private let base: URL

    public init() {
        self.init(base: URL(string: "https://groundloop-pairing.fly.dev/v3/")!)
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

    public func post(_ path: String, _ body: [String: String]) async throws -> StatusResponse {
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let decoded = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
        return StatusResponse(code: http.statusCode, body: decoded)
    }
}

/// Diagnostics: what happened and when. Never links, names, keys, payloads or readings.
public struct ActivityEntry: Codable, Sendable, Equatable, Identifiable {
    public enum Event: String, Codable, Sendable {
        case paired, published, received, paused, expired, failed, stopped, disconnected
    }
    public enum Category: String, Codable, Sendable {
        case network, throttled, server, rejected, keychain, invalid
    }
    public var id = UUID()
    public let event: Event
    public let at: Date
    public let category: Category?
}

/// Per-friend sync state. Contains no secrets.
public struct PeerSyncState: Codable, Sendable, Equatable {
    public var selection: ShareSelection?
    public var revision = 0
    public var published: Data?          // last uploaded content, to skip repeats
    public var publishedSelection: ShareSelection?
    public var lastObservation: Date?
    public var lastUpload: Date?
    public var lastRead: Date?
    public var incoming: [QuotaReading] = []
    public var incomingRevision = -1
    public var sharingStoppedByPeer = false
    public var removalPending = false
    public var disconnectPending = false
    public var disconnected = false
    public var lastFailed = false
    public var confirmed = false
    /// Set before an upload is sent: a lost response must not hide what the relay holds.
    public var mayBePublished = false
    /// Whether this channel ever reached the relay. With the feature off, an unused one stays local.
    public var contacted = false
    public init() {}

    public var isSharing: Bool { !(selection?.isEmpty ?? true) }
}

public struct StatusSnapshot: Codable, Sendable {
    public var peers: [UUID: PeerSyncState] = [:]
    public var activity: [ActivityEntry] = []
    public var paused = false
    public init() {}
}

/// Publishes and reads friend status. All network and Keychain access for status goes through here.
public actor StatusSync {
    private let enabled: Bool
    private let transport: StatusTransport
    private let secrets: CachedChannelSecretStore
    private let save: @Sendable (Data) -> Void
    private let now: @Sendable () -> Date
    private let jitter: @Sendable () -> Double
    private var state: StatusSnapshot
    private var opened: Set<UUID> = []
    private var backoff: [Lane: (failures: Int, until: Date)] = [:]
    private var lastRows: [LocalQuotaRow] = []
    private var unsent: Set<UUID> = []
    private static let activityLimit = 100
    /// Reads and writes back off separately, so a failing read never delays a consent change.
    private struct Lane: Hashable { let contact: UUID; let reading: Bool }

    public init(enabled: Bool, transport: StatusTransport, secrets: CachedChannelSecretStore,
                saved: Data?, save: @escaping @Sendable (Data) -> Void,
                now: @escaping @Sendable () -> Date = { Date() },
                jitter: @escaping @Sendable () -> Double = { Double.random(in: 0.8...1.2) }) {
        self.enabled = enabled
        self.transport = transport
        self.secrets = secrets
        self.save = save
        self.now = now
        self.jitter = jitter
        state = saved.flatMap { try? JSONDecoder().decode(StatusSnapshot.self, from: $0) } ?? StatusSnapshot()
        state.paused = false
    }

    public func snapshot() -> StatusSnapshot { state }

    /// Readings still worth showing for a friend; stale ones are included, expired ones are not.
    public func incoming(_ contact: UUID) -> [QuotaReading] {
        (state.peers[contact]?.incoming ?? []).filter { $0.freshness(now: now()) != .expired }
    }

    /// Consent. `nil` or an empty selection stops sharing and queues the remote removal.
    public func choose(_ selection: ShareSelection?, for contact: UUID, rows: [LocalQuotaRow]) async {
        var peer = state.peers[contact] ?? PeerSyncState()
        let next = selection.flatMap { $0.isEmpty ? nil : $0 }
        peer.selection = next
        lastRows = rows
        if next == nil {
            unsent.remove(contact)
            if peer.mayBePublished { peer.removalPending = true; record(.stopped) }
        } else {
            peer.removalPending = false
        }
        state.peers[contact] = peer
        clearBackoff(contact)
        persist()
        if next == nil { await retryPending() } else { await publish(to: contact, rows: rows) }
    }

    /// Call after a successful provider refresh, on startup and on wake.
    public func publish(rows: [LocalQuotaRow], accounts: [LLMAccount]) async {
        lastRows = rows
        for (contact, peer) in state.peers {
            guard let selection = peer.selection else { continue }
            let kept = selection.keeping(accounts)
            if kept != selection {
                await choose(kept, for: contact, rows: rows)
            } else {
                await publish(to: contact, rows: rows)
            }
        }
        await retryPending()
    }

    /// Resends uploads that failed, without waiting for another provider refresh.
    public func retryUnsent() async {
        for contact in unsent { await publish(to: contact, rows: lastRows) }
    }

    private func publish(to contact: UUID, rows: [LocalQuotaRow]) async {
        if enabled, !ready(contact) { unsent.insert(contact) }
        guard enabled, ready(contact), var peer = state.peers[contact], let selection = peer.selection,
              !peer.disconnected, !peer.disconnectPending else { return }
        let time = now()
        let readings = selection.publishable(from: rows, now: time)
        let fresh = readings.contains { $0.freshness(now: time) == .current }
        guard let content = try? StatusPayload.encode(readings), content != peer.published else { return }
        // With nothing current to send, leave the old snapshot to age out, unless consent
        // changed since it was uploaded: then it must not stay readable.
        if !fresh {
            unsent.remove(contact)
            if peer.mayBePublished && peer.publishedSelection != selection {
                state.peers[contact]?.removalPending = true
                persist()
                await retryPending()
            }
            return
        }
        let revision = max(peer.revision + 1, Int(time.timeIntervalSince1970 * 1000))
        peer.revision = revision
        state.peers[contact] = peer
        persist()
        do {
            guard let secret = try secret(contact) else { return }
            let sealed = try StatusPayload.seal(readings, with: secret, revision: revision)
            state.peers[contact]?.mayBePublished = true
            // Until this upload is acknowledged, the relay's contents are unknown.
            state.peers[contact]?.published = nil
            state.peers[contact]?.publishedSelection = nil
            unsent.insert(contact)
            persist()
            let response = try await call("publish", contact: contact, secret: secret,
                                          ["revision": String(revision), "sealed": sealed])
            guard isCurrent(secret, contact) else { return }
            guard response.code == 200 else { return fail(contact, response.code) }
            unsent.remove(contact)
            // Consent may have changed while the request was in flight.
            guard state.peers[contact]?.selection == selection else {
                state.peers[contact]?.published = content
                state.peers[contact]?.publishedSelection = selection
                if state.peers[contact]?.selection == nil { state.peers[contact]?.removalPending = true }
                persist()
                return await retryPending()
            }
            state.peers[contact]?.published = content
            state.peers[contact]?.publishedSelection = selection
            state.peers[contact]?.lastUpload = time
            state.peers[contact]?.lastObservation = readings.map(\.observedAt).max()
            succeed(contact, .published)
        } catch {
            fail(contact, error)
        }
    }

    /// Reads every friend's latest snapshot. `userInitiated` skips backoff.
    public func read(contacts: [UUID], userInitiated: Bool = false) async {
        guard enabled else { return }
        if userInitiated { backoff = [:] }
        for contact in contacts { await read(contact) }
        await retryPending()
        await retryUnsent()
    }

    private func read(_ contact: UUID) async {
        guard ready(contact, reading: true), state.peers[contact]?.disconnected != true,
              state.peers[contact]?.disconnectPending != true else { return }
        do {
            guard let secret = try secret(contact) else { return }
            let response = try await call("read", contact: contact, secret: secret, [:])
            guard isCurrent(secret, contact), state.peers[contact]?.disconnectPending != true else { return }
            if response.code == 410 { return closedByPeer(contact) }
            guard response.code == 200 else { return fail(contact, response.code, reading: true) }
            if response.body["joined"] != nil {
                if secret.confirmed != true {
                    var proven = secret
                    proven.confirmed = true
                    try secrets.save(proven, contact: contact)
                }
                state.peers[contact, default: PeerSyncState()].confirmed = true
            }
            var peer = state.peers[contact] ?? PeerSyncState()
            let time = now()
            peer.lastRead = time
            let hadReadings = !peer.incoming.isEmpty
            if let revision = response.body["revision"].flatMap(Int.init), revision >= peer.incomingRevision {
                if response.body["withdrawn"] != nil {
                    peer.incoming = []
                    peer.sharingStoppedByPeer = true
                    peer.incomingRevision = revision
                } else if let sealed = response.body["sealed"], revision > peer.incomingRevision {
                    let readings = try StatusPayload.open(sealed, with: secret, revision: revision)
                        .filter { $0.freshness(now: time) != .expired }
                    peer.incoming = readings
                    peer.sharingStoppedByPeer = false
                    peer.incomingRevision = revision
                    record(.received)
                }
            }
            peer.incoming.removeAll { $0.freshness(now: time) == .expired }
            if hadReadings && peer.incoming.isEmpty && !peer.sharingStoppedByPeer { record(.expired) }
            peer.lastFailed = false
            state.peers[contact] = peer
            backoff[Lane(contact: contact, reading: true)] = nil
            persist()
        } catch {
            fail(contact, error, reading: true)
        }
    }

    /// Removal and disconnect requests survive restarts and run even with the feature off.
    public func retryPending() async {
        for (contact, peer) in state.peers where (peer.removalPending || peer.disconnectPending) && ready(contact) {
            do {
                if !enabled && !peer.contacted {
                    try secrets.delete(ChannelRef.channel(contact))
                    state.peers[contact] = nil
                    persist()
                    continue
                }
                guard let secret = try secret(contact) else {
                    // No channel (a v2 friend): there is nothing remote to revoke.
                    state.peers[contact] = nil
                    persist()
                    continue
                }
                if peer.disconnectPending {
                    let response = try await call("disconnect", contact: contact, secret: secret, [:])
                    guard isCurrent(secret, contact) else { continue }
                    guard response.code == 200 || response.code == 410 else { fail(contact, response.code); continue }
                    try secrets.delete(ChannelRef.channel(contact))
                    state.peers[contact] = nil
                    opened.remove(contact)
                    record(.disconnected)
                    persist()
                } else {
                    let revision = max(peer.revision + 1, Int(now().timeIntervalSince1970 * 1000))
                    state.peers[contact]?.revision = revision
                    persist()
                    let response = try await call("withdraw", contact: contact, secret: secret,
                                                  ["revision": String(revision)])
                    guard isCurrent(secret, contact) else { continue }
                    guard response.code == 200 || response.code == 410 else { fail(contact, response.code); continue }
                    state.peers[contact]?.removalPending = false
                    state.peers[contact]?.published = nil
                    state.peers[contact]?.mayBePublished = false
                    succeed(contact, .stopped)
                }
            } catch {
                fail(contact, error)
            }
        }
    }

    /// Revokes both directions; local secrets go once the relay confirms.
    public func disconnect(_ contact: UUID) async {
        var peer = state.peers[contact] ?? PeerSyncState()
        peer.selection = nil
        peer.incoming = []
        peer.disconnectPending = true
        state.peers[contact] = peer
        unsent.remove(contact)
        clearBackoff(contact)
        persist()
        await retryPending()
    }

    /// Record a newly derived channel. Sharing stays off. Opening our side lets the friend
    /// see that we hold the key.
    public func paired(_ contact: UUID) async {
        state.peers[contact] = PeerSyncState()
        opened.remove(contact)
        unsent.remove(contact)
        clearBackoff(contact)
        record(.paired)
        persist()
        if enabled { await read(contact) }
    }

    /// Foreground "try again": the only path that may reopen the Keychain.
    public func resume() {
        secrets.resume()
        state.paused = false
        backoff = [:]
        persist()
    }

    private func secret(_ contact: UUID) throws -> ChannelSecret? {
        do { return try secrets.channel(contact) }
        catch {
            if !state.paused { state.paused = true; record(.paused, .keychain); persist() }
            throw error
        }
    }

    private func isCurrent(_ secret: ChannelSecret, _ contact: UUID) -> Bool {
        (try? secrets.channel(contact))?.channel == secret.channel
    }

    private func call(_ path: String, contact: UUID, secret: ChannelSecret,
                      _ extra: [String: String]) async throws -> StatusResponse {
        if state.peers[contact]?.contacted != true {
            state.peers[contact, default: PeerSyncState()].contacted = true
            persist()
        }
        let member = ["channel": secret.channel, "side": secret.side, "cap": secret.capability]
        if !opened.contains(contact) {
            let response = try await transport.post("open", member)
            guard response.code == 200 else { return response }
            opened.insert(contact)
        }
        let response = try await transport.post(path, member.merging(extra) { _, new in new })
        if response.code == 404 { opened.remove(contact) } // reopen next time
        return response
    }

    private func ready(_ contact: UUID, reading: Bool = false) -> Bool {
        !state.paused && (backoff[Lane(contact: contact, reading: reading)].map { $0.until <= now() } ?? true)
    }

    private func clearBackoff(_ contact: UUID) {
        backoff[Lane(contact: contact, reading: true)] = nil
        backoff[Lane(contact: contact, reading: false)] = nil
    }

    private func succeed(_ contact: UUID, _ event: ActivityEntry.Event) {
        backoff[Lane(contact: contact, reading: false)] = nil
        state.peers[contact]?.lastFailed = false
        record(event)
        persist()
    }

    private func closedByPeer(_ contact: UUID) {
        state.peers[contact]?.disconnected = true
        state.peers[contact]?.incoming = []
        state.peers[contact]?.selection = nil
        state.peers[contact]?.mayBePublished = false
        unsent.remove(contact)
        // A closed channel is dead; dropping its key lets a new upgrade replace it.
        try? secrets.delete(ChannelRef.channel(contact))
        record(.disconnected)
        persist()
    }

    private func fail(_ contact: UUID, _ code: Int, reading: Bool = false) {
        if code == 410 { return closedByPeer(contact) }
        delay(contact, code == 429 ? .throttled : code >= 500 ? .server : .rejected, reading)
    }

    private func fail(_ contact: UUID, _ error: Error, reading: Bool = false) {
        if error is ChannelStoreError { return }
        delay(contact, error is URLError ? .network : .invalid, reading)
    }

    private func delay(_ contact: UUID, _ category: ActivityEntry.Category, _ reading: Bool) {
        let lane = Lane(contact: contact, reading: reading)
        let failures = (backoff[lane]?.failures ?? 0) + 1
        let seconds = min(900, 30 * pow(2, Double(failures - 1))) * jitter()
        backoff[lane] = (failures, now().addingTimeInterval(seconds))
        state.peers[contact]?.lastFailed = true
        record(.failed, category)
        persist()
    }

    private func record(_ event: ActivityEntry.Event, _ category: ActivityEntry.Category? = nil) {
        state.activity.append(ActivityEntry(event: event, at: now(), category: category))
        if state.activity.count > Self.activityLimit {
            state.activity.removeFirst(state.activity.count - Self.activityLimit)
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(state) { save(data) }
    }
}
