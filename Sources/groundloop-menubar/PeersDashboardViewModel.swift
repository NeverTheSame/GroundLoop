import SwiftUI
import AppKit
import GroundLoop

/// Local-only prototype of the friends board. Friends and token counts are
/// sample data; the only real value is your own quota status.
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
    @Published var showSamples = true
    @Published private(set) var book = FriendBook()
    private static let bookKey = "friends.book.v1"
    private var bookUnreadable = false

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
        if let saved = UserDefaults.standard.data(forKey: Self.bookKey) {
            do {
                book = try JSONDecoder().decode(FriendBook.self, from: saved)
                book.prune(now: now)
                showSamples = book.contacts.isEmpty
            } catch { bookUnreadable = true }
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
        let friends = book.contacts.map {
            PeerMember(id: $0.id.uuidString, alias: $0.alias, sharesTotals: false, updatedAt: nil)
        }
        let roster = showSamples ? members : members.filter { $0.id == Self.youID } + friends
        return Leaderboard.rows(members: roster, events: showSamples ? events : [], week: week,
                         provider: provider, model: model, now: now)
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
    private static let model = PeersDashboardViewModel()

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
        if let link {
            model.incoming = link.absoluteString
            model.inviteSheet = true
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
