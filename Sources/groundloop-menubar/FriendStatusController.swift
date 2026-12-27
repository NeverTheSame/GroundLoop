import AppKit
import GroundLoop

/// Connects the status sync actor to the app. Off by default: with the flag off nothing is
/// read, published or scheduled, except finishing a removal the user already asked for.
@MainActor
final class FriendStatusController: ObservableObject {
    nonisolated private static let flagKey = "friends.statusSharing.enabled"
    nonisolated private static let stateKey = "friends.status.v1"
    private static let backgroundRead: TimeInterval = 5 * 60

    @Published private(set) var enabled = UserDefaults.standard.bool(forKey: flagKey)
    @Published private(set) var snapshot = StatusSnapshot()
    let secrets = CachedChannelSecretStore(KeychainChannelSecretStore())
    private var sync: StatusSync
    private weak var menu: MenuBarViewModel?
    private var loop: Task<Void, Never>?
    private var lastRead = Date.distantPast
    private var fastTimer: Timer?
    private var fastIDs: Set<UUID> = []

    init() {
        sync = Self.makeSync(enabled: UserDefaults.standard.bool(forKey: Self.flagKey), secrets: secrets)
    }

    private static func makeSync(enabled: Bool, secrets: CachedChannelSecretStore) -> StatusSync {
        StatusSync(enabled: enabled, transport: HTTPStatusTransport(), secrets: secrets,
                   saved: UserDefaults.standard.data(forKey: stateKey),
                   save: { UserDefaults.standard.set($0, forKey: stateKey) })
    }

    func start(menu: MenuBarViewModel) {
        guard self.menu == nil else { return }
        self.menu = menu
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.refreshed()
                await self?.readNow()
            }
        }
        loop = Task { [weak self] in
            await self?.update()
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func tick() async {
        guard enabled, !snapshot.peers.isEmpty else { return await finishRemovals() }
        await sync.retryUnsent()
        if PeersWindow.isVisible || Date().timeIntervalSince(lastRead) >= Self.backgroundRead {
            lastRead = Date()
            await sync.read(contacts: Array(snapshot.peers.keys))
            await update()
        }
    }

    private func finishRemovals() async {
        guard snapshot.peers.values.contains(where: { $0.removalPending || $0.disconnectPending }) else { return }
        await sync.retryPending()
        await update()
    }

    /// Opening Friends or waking the Mac: read now, ignoring backoff.
    func readNow() async {
        guard enabled, !snapshot.peers.isEmpty else { return await finishRemovals() }
        lastRead = Date()
        await sync.read(contacts: Array(snapshot.peers.keys), userInitiated: true)
        await update()
    }

    /// Call after a successful provider refresh or an account change.
    func refreshed() async {
        guard enabled, let menu else { return }
        await sync.publish(rows: rows(menu), accounts: menu.accounts)
        await update()
    }

    private func rows(_ menu: MenuBarViewModel) -> [LocalQuotaRow] {
        // A failed refresh keeps the last good reading, which carries its own age.
        let usage = menu.accounts.filter(\.isActive)
            .compactMap { menu.usageByAccountID[$0.id] }
        return QuotaStatus.rows(usage: usage, now: Date())
    }

    func setEnabled(_ value: Bool) async {
        guard value != enabled else { return }
        if !value {
            // Turning the feature off also removes what was published.
            for (contact, peer) in snapshot.peers where peer.isSharing {
                await sync.choose(nil, for: contact, rows: [])
            }
        }
        UserDefaults.standard.set(value, forKey: Self.flagKey)
        enabled = value
        sync = Self.makeSync(enabled: value, secrets: secrets)
        await update()
        if value { await refreshed() }
    }

    func choose(_ selection: ShareSelection?, for contact: UUID) async {
        guard let menu else { return }
        await sync.choose(selection, for: contact, rows: rows(menu))
        await update()
    }

    func paired(_ contact: UUID) async {
        await sync.paired(contact)
        await update()
    }

    func disconnect(_ contact: UUID) async {
        guard snapshot.peers[contact] != nil else { return }
        await sync.disconnect(contact)
        await update()
    }

    /// A user action is the only thing that may reopen a paused Keychain.
    func resume() async {
        await sync.resume()
        await update()
        await refreshed()
        await readNow()
    }

    /// Pick up a pause raised outside the sync actor.
    func noteKeychainState() async { await update() }

    /// Re-evaluate the extra refresh when the configured interval changes.
    func intervalChanged() { schedule() }

    private func update() async {
        snapshot = await sync.snapshot()
        // Pairing uses the same Keychain store, so its denial pauses sync too.
        if secrets.isPaused { snapshot.paused = true }
        schedule()
    }

    private func schedule() {
        let ids = RefreshPolicy.fastAccounts(enabled: enabled, configured: menu?.refreshIntervalSeconds ?? 0,
                                             snapshot: snapshot)
        guard ids != fastIDs else { return }
        fastIDs = ids
        fastTimer?.invalidate()
        fastTimer = ids.isEmpty ? nil : Timer.scheduledTimer(
            withTimeInterval: TimeInterval(RefreshPolicy.fast), repeats: true
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.menu?.refreshUsage(only: self.fastIDs)
            }
        }
    }
}
