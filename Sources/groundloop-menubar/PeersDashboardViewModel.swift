import SwiftUI
import AppKit
import Combine
import GroundLoop

/// Remote contact pairing and a separate, synthetic token board.
@MainActor
final class PeersDashboardViewModel: ObservableObject {
    static let youID = "you"

    @Published var provider: LLMService = .codex { didSet { model = models.first } }
    @Published var model: String? = "sample-model-a"
    @Published var showLastWeek = false
    @Published var consent = ShareConsent()

    @Published private(set) var now = Date()
    @Published var inviteSheet = false
    @Published var incoming = ""
    @Published var showDemo = false
    @Published private(set) var book = FriendBook()
    private static let bookKey = "friends.book.v1"
    private var bookUnreadable = false
    private let relay = PairingRelay()
    private var checking = false
    @Published var busy = false
    @Published var notice = ""
    @Published var syncError = ""
    private var polling: Task<Void, Never>?

    let status = FriendStatusController()
    @Published var sharingWith: FriendBook.Contact?
    private var statusChanges: AnyCancellable?

    var friendHasQuotaLeft: Bool {
        QuotaStatus.friendHasQuotaLeft(status.snapshot.peers.values.map(\.incoming),
                                       enabled: status.enabled, now: Date())
    }

    /// `upgrading` makes a one-time link that only that friend can accept.
    func create(alias: String, upgrading: UUID? = nil) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            guard !bookUnreadable else { throw CocoaError(.fileReadCorruptFile) }
            let item: RemoteInvite
            if status.enabled {
                await status.resume()
                item = try book.makeSharingInvite(alias: alias, now: Date(), upgrading: upgrading,
                                                  secrets: status.secrets)
            } else {
                item = try book.makeInvite(alias: alias, now: Date())
            }
            try await relay.create(item)
            try changeBook { current in
                current.remember(item)
                for legacy in current.pending { current.cancel(legacy.id) }
            }
            notice = "Link ready. Share it privately with one friend."
            startPolling()
        } catch { notice = message(error) }
    }

    func join(alias: String) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            // Refused before anything is claimed or stored, so the link still works later.
            if !status.enabled, (book.joining != nil ? false : try PairingTicket(incoming).kind != .v2) {
                notice = "This link sets up status sharing, which is turned off on this Mac."
                return
            }
            if status.snapshot.paused || status.secrets.isPaused { await status.resume() }
            let attempt: RemoteJoin
            if let saved = book.joining {
                attempt = saved
            } else {
                let ticket = try PairingTicket(incoming)
                guard !book.invitations.contains(where: { $0.id == ticket.id }) else { throw FriendBook.Failure.own }
                attempt = try book.makeSharingJoin(ticket, alias: alias, secrets: status.secrets)
                try changeBook { $0.retry(attempt) }
            }
            let result = try await relay.join(attempt, book: book, secrets: status.secrets)
            try changeBook {
                try $0.connect(result.contact)
                $0.retry(nil)
            }
            if result.hasChannel { await status.paired(result.contact.id) }
            incoming = ""
            connected(result.contact)
        } catch {
            if let reason = error as? PairingError, reason != .unavailable && reason != .limited {
                try? changeBook { $0.retry(nil) }
            }
            notice = message(error)
        }
    }

    private func message(_ error: Error) -> String {
        error is ChannelStoreError
            ? "Sync paused: GroundLoop can’t reach its Keychain item. Unlock your Keychain, then try again."
            : error.localizedDescription
    }

    private func connected(_ friend: FriendBook.Contact) {
        showDemo = false
        notice = "Connected with \(friend.alias). No reply needed."
    }

    func cancel(_ item: RemoteInvite) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            do { try await relay.cancel(item) } catch PairingError.gone { }
            try changeBook { $0.forget(item.id) }
            if item.ticket.kind != .v2 { try? status.secrets.delete(ChannelRef.handshake(item.id)) }
            notice = "Invitation canceled."
        } catch PairingError.taken {
            await checkInvites()
        } catch { notice = error.localizedDescription }
    }

    func startPolling() {
        guard polling == nil, !book.invitations.isEmpty else { return }
        polling = Task { [weak self] in
            while let self, !self.book.invitations.isEmpty {
                await self.checkInvites()
                if self.book.invitations.isEmpty { break }
                try? await Task.sleep(for: .seconds(self.inviteSheet ? 6 : 45))
            }
            self?.polling = nil
        }
    }

    func checkInvites() async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        syncError = ""
        for item in book.invitations {
            do {
                guard let result = try await relay.check(item, book: book, secrets: status.secrets),
                      book.invitations.contains(where: { $0.id == item.id }) else { continue }
                try changeBook {
                    try $0.connect(result.contact)
                    $0.forget(item.id)
                }
                if result.hasChannel { await status.paired(result.contact.id) }
                connected(result.contact)
            } catch PairingError.gone {
                try? changeBook { $0.forget(item.id) }
                notice = "Invitation expired or canceled."
            } catch let reason as PairingError where reason == .invalid || reason == .already {
                // This reply can never succeed; drop it so later invitations are still checked.
                try? changeBook { $0.forget(item.id) }
                try? status.secrets.delete(ChannelRef.handshake(item.id))
                notice = reason.localizedDescription
            } catch {
                syncError = message(error)
                if error is ChannelStoreError { await status.noteKeychainState() }
            }
        }
    }

    func changeBook<T>(_ change: (inout FriendBook) throws -> T) throws -> T {
        guard !bookUnreadable else { throw CocoaError(.fileReadCorruptFile) }
        var next = book
        let result = try change(&next)
        UserDefaults.standard.set(try JSONEncoder().encode(next), forKey: Self.bookKey)
        book = next
        return result
    }

    private let events: [UsageEvent]
    private let members: [PeerMember]

    init() {
        let now = Date()
        members = [
            PeerMember(id: Self.youID, alias: "You", sharesTotals: true, updatedAt: now),
            PeerMember(id: "jules", alias: "Jules (sample)", sharesTotals: true, updatedAt: now),
            PeerMember(id: "lee", alias: "Lee (sample)", sharesTotals: true,
                       updatedAt: now.addingTimeInterval(-30 * 3600)),
            PeerMember(id: "sam", alias: "Sam (sample)", sharesTotals: false, updatedAt: now),
        ]

        // No "you" events: the app has no real token counts yet, so your
        // tokens stay unknown.
        var events: [UsageEvent] = []
        let weeks = [PeerWeek(containing: now), PeerWeek(containing: now).previous]
        for (offset, week) in weeks.enumerated() {
            for provider in [LLMService.codex, .claude] {
                for (member, input, output) in [("jules", 100_000, 20_000), ("lee", 64_000, 11_000)] {
                    for model in ["sample-model-a", "sample-model-b"] {
                        let scale = model == "sample-model-a" ? 1 : 3
                        events.append(UsageEvent(
                            id: "\(offset)-\(provider.rawValue)-\(member)-\(model)",
                            memberID: member, provider: provider, model: model,
                            inputTokens: input / scale, outputTokens: output / scale,
                            occurredAt: week.start))
                    }
                }
            }
        }
        self.events = events
        statusChanges = status.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
        if let saved = UserDefaults.standard.data(forKey: Self.bookKey) {
            do {
                book = try JSONDecoder().decode(FriendBook.self, from: saved)
                book.prune(now: now)
                if !book.pending.isEmpty {
                    notice = "Your old invitations are local only. Create a new link for remote pairing."
                }
            } catch {
                bookUnreadable = true
                notice = "Could not load the local friend list."
            }
        }
    }

    /// Advance the clock so week boundaries and staleness stay current.
    func refreshClock() { now = Date() }

    var models: [String] {
        Set(events.filter { $0.provider == provider }.map(\.model)).sorted()
    }

    var week: PeerWeek {
        let current = PeerWeek(containing: now)
        return showLastWeek ? current.previous : current
    }

    var rows: [LeaderboardRow] {
        Leaderboard.rows(members: members, events: events, week: week,
                         provider: provider, model: model, now: now)
    }

    /// This Mac's readings, in account order, with the provider fetch time.
    func localRows(from menu: MenuBarViewModel) -> [LocalQuotaRow] {
        QuotaStatus.rows(usage: menu.accounts.filter(\.isActive).compactMap { menu.usageByAccountID[$0.id] },
                         now: now)
    }

    /// Your real quota use from the latest refresh. Live week only.
    private func percents(from menu: MenuBarViewModel) -> [Double] {
        menu.accounts
            .filter { $0.service == provider }
            .compactMap { menu.usageByAccountID[$0.id] }
            .flatMap(\.metrics)
            .map(\.usedPercent)
    }

    func status(from menu: MenuBarViewModel) -> String? {
        let percents = percents(from: menu)
        guard let level = PeerStatus.coarse(usedPercents: percents, week: week, now: now),
              let highest = percents.max() else { return nil }
        return "\(level) (\(Int(highest.rounded()))% used)"
    }

    func preview(from menu: MenuBarViewModel) -> (json: String?, unavailable: [String]) {
        // The shared status is coarse: no exact percentage.
        let coarse = PeerStatus.coarse(usedPercents: percents(from: menu), week: week, now: now)
        let you = rows.first { $0.id == Self.youID }
        return (
            SharePreview.json(consent: consent, alias: "You", row: you, status: coarse),
            SharePreview.unavailable(consent: consent, row: you, status: coarse, week: week, now: now)
        )
    }
}

@MainActor
enum PeersWindow {
    private static var window: NSWindow?
    static let model = PeersDashboardViewModel()

    static func resumePending() { model.startPolling() }
    static var isVisible: Bool { window?.isVisible == true }

    static func show(menu: MenuBarViewModel, link: URL? = nil) {
        if window == nil {
            let host = NSHostingController(rootView: PeersDashboardView(peers: model).environmentObject(menu))
            let new = NSWindow(contentViewController: host)
            new.title = "GroundLoop · Friends"
            new.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            new.contentMinSize = NSSize(width: 720, height: 490)
            new.setContentSize(NSSize(width: 760, height: 570))
            new.isReleasedWhenClosed = false
            new.center()
            window = new
        }
        model.refreshClock()
        model.startPolling()
        Task {
            await model.checkInvites()
            await model.status.readNow()
        }
        if let link {
            model.incoming = link.absoluteString
            model.inviteSheet = true
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
