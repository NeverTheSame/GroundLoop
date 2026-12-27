import SwiftUI
import GroundLoop
import ServiceManagement
import AppKit

struct AccountErrorState {
    let message: String
    let canLaunchAntigravity: Bool
}

@MainActor
final class MenuBarViewModel: ObservableObject {
    @Published var accounts: [LLMAccount] = []
    @Published var usageByAccountID: [UUID: UsageData] = [:]
    @Published var errorByAccountID: [UUID: AccountErrorState] = [:]
    /// Accounts currently cooling down from a 429; skipped on refresh until
    /// this passes so retries don't keep re-triggering the rate limit.
    private var rateLimitedUntil: [UUID: Date] = [:]
    @Published var isRefreshing = false
    @Published var isDiscovering = false
    @Published var showAddForm = false
    @Published var isDetached = false
    @Published var lastRefreshed: Date?
    @Published var historyAccount: LLMAccount?
    @Published var launchAtLoginErrorMessage: String?

    @AppStorage("launchAtLogin") var launchAtLogin: Bool = false {
        didSet {
            updateLaunchAtLogin()
        }
    }

    @AppStorage("refreshIntervalSeconds") var refreshIntervalSeconds: Int = 300 {
        didSet {
            startAutoRefresh()
            PeersWindow.model.status.intervalChanged()
        }
    }

    // Add-account form state
    @Published var addService: LLMService = .claude
    @Published var addToken: String = ""
    @Published var addLabel: String = ""

    private let usage = GroundLoop()
    private var refreshTimer: Timer?
    private var detachedPanel: NSPanel?
    private var closeObserver: NSObjectProtocol?

    init() {
        Task { await initialLoad() }
    }

    func initialLoad() async {
        do { try await usage.setup() } catch { /* empty keychain on first launch */ }
        accounts = await usage.getAccounts()
        await refreshUsage()
        startAutoRefresh()
        updateLaunchAtLogin()
    }

    // MARK: - Refresh

    /// `only` limits a refresh to accounts shared with a five-minute interval.
    func refreshUsage(only: Set<UUID>? = nil) async {
        isRefreshing = true
        defer { isRefreshing = false }

        let now = Date()
        await withTaskGroup(of: (UUID, Result<UsageData, Error>).self) { group in
            for account in accounts where account.isActive && only?.contains(account.id) != false {
                // Still cooling down from a prior 429 — skip so we don't
                // re-trigger the rate limit; keep showing the existing message.
                if let until = rateLimitedUntil[account.id], until > now { continue }

                group.addTask { [usage] in
                    do {
                        let data = try await usage.fetchUsage(account: account)
                        return (account.id, .success(data))
                    } catch {
                        return (account.id, .failure(error))
                    }
                }
            }
            for await (id, result) in group {
                switch result {
                case .success(let data):
                    usageByAccountID[id] = data
                    errorByAccountID.removeValue(forKey: id)
                    rateLimitedUntil.removeValue(forKey: id)
                case .failure(let error):
                    if let usageError = error as? UsageClientError,
                       case .rateLimited(let retryAfter) = usageError {
                        let wait = retryAfter ?? 90
                        rateLimitedUntil[id] = Date().addingTimeInterval(wait)
                        errorByAccountID[id] = AccountErrorState(
                            message: "Rate limited by the provider — retrying automatically",
                            canLaunchAntigravity: false
                        )
                    } else if let account = accounts.first(where: { $0.id == id }),
                       account.service == .antigravity,
                       isNoTokenError(error) {
                        errorByAccountID[id] = AccountErrorState(
                            message: "Antigravity is not running. Launch it, then refresh.",
                            canLaunchAntigravity: true
                        )
                    } else if isTokenNeedsReimportError(error) {
                        errorByAccountID[id] = AccountErrorState(
                            message: "Token expired — click the magnifying glass to re-import. If that fails, sign in to Claude Code again first.",
                            canLaunchAntigravity: false
                        )
                    } else {
                        errorByAccountID[id] = AccountErrorState(
                            message: String(describing: error).prefix(80).description,
                            canLaunchAntigravity: false
                        )
                    }
                }
            }
        }
        if only == nil { lastRefreshed = Date() }

        // Persist a snapshot per metric (rate-limited inside the store) so
        // the 6-month history chart has data to draw.
        let successful = Array(usageByAccountID.values)
        let snapshotAccounts = accounts
        Task.detached {
            await UsageHistoryStore.shared.record(successful, accounts: snapshotAccounts)
        }

        // Fire low-quota notifications for anything that just crossed the
        // user-configured threshold, and reset notifications for any metric
        // whose quota window just rolled over.
        LowQuotaNotifier.shared.evaluate(usages: successful)
        QuotaResetNotifier.shared.evaluate(usages: successful)

        // An empty list at launch means accounts failed to load, not that they were removed.
        if !accounts.isEmpty { await PeersWindow.model.status.refreshed() }
    }

    func launchAntigravity() {
        let workspace = NSWorkspace.shared
        let configuration = NSWorkspace.OpenConfiguration()

        let bundleIDs = [
            "com.google.antigravity",
            "com.antigravity.desktop",
            "com.exafunction.antigravity"
        ]

        for bundleID in bundleIDs {
            if let appURL = workspace.urlForApplication(withBundleIdentifier: bundleID) {
                workspace.openApplication(at: appURL, configuration: configuration, completionHandler: nil)
                return
            }
        }

        let defaultPaths = [
            "/Applications/Antigravity.app",
            "/Applications/Google Antigravity.app"
        ]
        for path in defaultPaths where FileManager.default.fileExists(atPath: path) {
            workspace.openApplication(
                at: URL(fileURLWithPath: path),
                configuration: configuration,
                completionHandler: nil
            )
            return
        }

        if let url = URL(string: "antigravity://") {
            workspace.open(url)
        }
    }

    // MARK: - Discovery
 
    func discoverAndMerge(service: LLMService? = nil) async {
        isDiscovering = true
        defer { isDiscovering = false }
 
        _ = try? await usage.discoverAndImport(service: service)
        accounts = await usage.getAccounts()
        await refreshUsage()
    }
 
    // MARK: - Account Management
 
    func addAccount() async {
        if addService == .antigravity {
            await discoverAndMerge(service: .antigravity)
        } else {
            let token = TokenInfo(accessToken: addToken, source: .manual)
            let account = LLMAccount(
                service: addService,
                label: addLabel.isEmpty ? "Manual" : addLabel,
                tokens: [token],
                isActive: true
            )
            try? await usage.saveAccount(account)
            accounts = await usage.getAccounts()
        }

        addToken = ""
        addLabel = ""
        showAddForm = false

        await refreshUsage()
    }

    /// Reorders accounts from the *displayed* (filtered, default-pinned) order
    /// and splices that order back into the full model, keeping hidden
    /// accounts in their existing slots.
    func moveAccounts(displayIDs: [UUID], from source: IndexSet, to destination: Int) {
        var newDisplayIDs = displayIDs
        newDisplayIDs.move(fromOffsets: source, toOffset: destination)

        let accountByID = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
        let displayedSet = Set(newDisplayIDs)
        var nextDisplayed = newDisplayIDs.makeIterator()

        var reordered: [LLMAccount] = []
        reordered.reserveCapacity(accounts.count)
        for account in accounts {
            if displayedSet.contains(account.id), let id = nextDisplayed.next() {
                reordered.append(accountByID[id] ?? account)
            } else {
                reordered.append(account)
            }
        }
        accounts = reordered
        Task { try? await usage.saveAccountsInOrder(accounts) }
    }

    func deleteAccount(_ account: LLMAccount) async {
        try? await usage.deleteAccount(id: account.id)
        accounts = await usage.getAccounts()
        usageByAccountID.removeValue(forKey: account.id)
        errorByAccountID.removeValue(forKey: account.id)
        await PeersWindow.model.status.refreshed()
    }

    func updateAccountLabel(_ account: LLMAccount, newLabel: String) async {
        var updated = account
        updated.label = newLabel
        updated.updatedAt = Date()
        try? await usage.saveAccount(updated)
        accounts = await usage.getAccounts()
    }

    // MARK: - Detach / Attach

    func detach() {
        guard !isDetached else { return }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: PanelStyle.width, height: 500),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.contentMinSize = NSSize(width: PanelStyle.width, height: 300)
        panel.setFrameAutosaveName("GroundLoopDetached")
        panel.contentView = NSHostingView(
            rootView: MenuBarContentView(isDetachedWindow: true)
                .ignoresSafeArea(edges: .top)
                .environmentObject(self)
        )
        panel.center()
        panel.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)

        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isDetached = false
                self?.detachedPanel = nil
                if let obs = self?.closeObserver {
                    NotificationCenter.default.removeObserver(obs)
                    self?.closeObserver = nil
                }
            }
        }

        detachedPanel = panel
        isDetached = true
    }

    func attach() {
        if let obs = closeObserver {
            NotificationCenter.default.removeObserver(obs)
            closeObserver = nil
        }
        detachedPanel?.close()
        detachedPanel = nil
        isDetached = false
    }

    // MARK: - Auto-refresh

    private func startAutoRefresh() {
        refreshTimer?.invalidate()
        let interval = max(60, TimeInterval(refreshIntervalSeconds))
        refreshTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.refreshUsage()
            }
        }
    }

    func clearHistory() {
        Task.detached {
            await UsageHistoryStore.shared.clearAll()
        }
    }

    private func updateLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            if launchAtLogin {
                try service.register()
                print("✅ Launch at login enabled")
            } else {
                try service.unregister()
                print("✅ Launch at login disabled")
            }
            launchAtLoginErrorMessage = nil
        } catch {
            let errorMessage = "Failed to \(launchAtLogin ? "enable" : "disable") launch at login: \(error.localizedDescription)"
            print("❌ \(errorMessage)")
            launchAtLoginErrorMessage = errorMessage
            // Revert the state since the operation failed
            launchAtLogin = !launchAtLogin
        }
    }

    private func isNoTokenError(_ error: Error) -> Bool {
        guard let usageError = error as? UsageClientError else { return false }
        if case .noToken = usageError {
            return true
        }
        return false
    }

    private func isTokenNeedsReimportError(_ error: Error) -> Bool {
        guard let usageError = error as? UsageClientError else { return false }
        if case .tokenNeedsReimport = usageError {
            return true
        }
        return false
    }
}
