import AppKit
import SwiftUI
import Combine
import GroundLoop

@MainActor
class StatusBarController {
    private var statusItem: NSStatusItem
    private var popover: NSPopover
    private var viewModel: MenuBarViewModel
    private var cancellables = Set<AnyCancellable>()

    init(_ viewModel: MenuBarViewModel) {
        self.viewModel = viewModel
        self.popover = NSPopover()
        self.popover.contentSize = NSSize(width: PanelStyle.width, height: PanelStyle.height)
        self.popover.behavior = .transient
        self.popover.contentViewController = NSHostingController(rootView: MenuBarContentView().environmentObject(viewModel))

        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = self.statusItem.button {
            button.image = NSImage(systemSymbolName: "gauge.medium", accessibilityDescription: "GroundLoop")
            button.setAccessibilityLabel("GroundLoop")
            button.imagePosition = .imageLeading
            button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            button.action = #selector(handleAction(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        // Refresh menu bar label whenever usage data or refresh state changes.
        viewModel.$usageByAccountID
            .combineLatest(viewModel.$isRefreshing, viewModel.$accounts)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _, _ in
                self?.updateStatusItemLabel()
            }
            .store(in: &cancellables)

        // Also re-render when the user toggles the "show %" preference.
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateStatusItemLabel()
            }
            .store(in: &cancellables)

        updateStatusItemLabel()
    }

    /// Show the most-constrained quota (highest used %) across all active accounts,
    /// so the menu bar functions as a glanceable "lowest remaining" indicator.
    private func updateStatusItemLabel() {
        guard let button = statusItem.button else { return }

        let activeIDs = Set(viewModel.accounts.filter { $0.isActive }.map { $0.id })
        let accountMetrics = viewModel.usageByAccountID
            .filter { activeIDs.contains($0.key) }

        // Check for default account first
        var targetAccountID: UUID?
        var mostUsedData: UsageData?
        var mostUsedMetric: UsageMetric?

        if let defaultID = UserDefaults.standard.string(forKey: "defaultAccountID"),
           let uuid = UUID(uuidString: defaultID),
           let defaultData = accountMetrics[uuid] {
            // Use default account
            targetAccountID = uuid
            mostUsedData = defaultData
            mostUsedMetric = primaryMetric(in: defaultData)
        } else if let (accountID, data) = accountMetrics.max(by: {
            let max1 = $0.value.metrics.map(\.usedPercent).max() ?? 0
            let max2 = $1.value.metrics.map(\.usedPercent).max() ?? 0
            return max1 < max2
        }) {
            // Fall back to most-constrained account
            targetAccountID = accountID
            mostUsedData = data
            mostUsedMetric = primaryMetric(in: data)
        }

        guard let accountID = targetAccountID,
              let data = mostUsedData,
              let mostUsed = mostUsedMetric else {
            button.title = ""
            button.contentTintColor = nil
            button.image = NSImage(systemSymbolName: "gauge.medium", accessibilityDescription: "GroundLoop")
            setAccessibilityLabel("GroundLoop", on: button)
            button.toolTip = nil
            return
        }

        let remaining = max(0, 100 - mostUsed.usedPercent)
        let showLabel = UserDefaults.standard.object(forKey: "showRemainingPercent") as? Bool ?? true
        let account = viewModel.accounts.first(where: { $0.id == accountID })
        let serviceName = (account?.service ?? data.account.service).displayName
        let spokenLabel = "GroundLoop, \(serviceName) \(Int(remaining.rounded()))% remaining"

        button.title = ""
        button.contentTintColor = nil
        button.image = makeStatusBarImage(service: account?.service, remaining: remaining)
        button.title = showLabel ? String(format: " %.0f%%", remaining) : ""
        setAccessibilityLabel(spokenLabel, on: button)
        button.toolTip = "\(data.account.service.displayName): \(mostUsed.label) — \(Int(remaining.rounded()))% remaining"
    }

    /// VoiceOver reads the status item from the button's label, falling back to
    /// the image's description. The custom-drawn image has neither by default,
    /// so set both every time the image is replaced.
    private func setAccessibilityLabel(_ label: String, on button: NSStatusBarButton) {
        button.image?.accessibilityDescription = label
        button.setAccessibilityLabel(label)
    }

    /// Picks the metric that drives the menu bar badge. "Session" (the
    /// short rolling window — 5h for Claude/Codex/GLM) is what users
    /// actually watch minute-to-minute, so it takes priority over longer,
    /// less urgent quotas like GLM's monthly MCP call budget. Falls back to
    /// the most-used metric for services with no "Session" metric at all
    /// (Copilot, Cursor, OpenRouter, ...).
    private func primaryMetric(in data: UsageData) -> UsageMetric? {
        data.metrics.first(where: { $0.label == "Session" })
            ?? data.metrics.max(by: { $0.usedPercent < $1.usedPercent })
    }

    /// Returns an NSColor for the menu bar indicator based on remaining quota.
    /// Green > 60%, Yellow 20–60%, Red < 20%.
    private func usageColor(remainingPercent: Double) -> NSColor {
        if remainingPercent > 60 { return .systemGreen }
        if remainingPercent > 20 { return .systemYellow }
        return .systemRed
    }

    /// Keep the percentage in the native button so it follows menu bar contrast.
    private func makeStatusBarImage(service: LLMService?, remaining: Double) -> NSImage {
        let color = usageColor(remainingPercent: remaining)
        let logo = service.flatMap(serviceLogoName).flatMap(serviceLogoURL)
            .flatMap { NSImage(contentsOf: $0) }
            ?? NSImage(systemSymbolName: "infinity", accessibilityDescription: nil)
        let image = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { _ in
            let track = NSBezierPath(ovalIn: NSRect(x: 1, y: 1, width: 18, height: 18))
            track.lineWidth = 1.75
            color.withAlphaComponent(0.3).setStroke()
            track.stroke()
            if remaining > 0 {
                let arc = NSBezierPath()
                arc.appendArc(withCenter: NSPoint(x: 10, y: 10), radius: 9,
                              startAngle: 90, endAngle: 90 - 3.6 * remaining, clockwise: true)
                arc.lineCapStyle = .round
                arc.lineWidth = 1.75
                color.setStroke()
                arc.stroke()
            }
            let rect = NSRect(x: 4.5, y: 4.5, width: 11, height: 11)
            logo?.draw(in: rect)
            color.setFill()
            rect.fill(using: .sourceAtop)
            return true
        }
        image.isTemplate = false
        return image
    }

    @objc func handleAction(_ sender: Any?) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp {
            showContextMenu()
        } else {
            togglePopover(sender)
        }
    }

    func togglePopover(_ sender: Any?) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            if let button = statusItem.button {
                // Adjust height before showing
                let height = UserDefaults.standard.double(forKey: "menuBarHeight")
                if height > 0 {
                    popover.contentSize = NSSize(width: PanelStyle.width, height: height)
                }
                popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
                popover.contentViewController?.view.window?.makeKey()
            }
        }
    }

    private func showContextMenu() {
        let menu = NSMenu()

        let prefsItem = NSMenuItem(title: "Preferences…", action: #selector(openPreferences), keyEquivalent: ",")
        prefsItem.target = self
        menu.addItem(prefsItem)

        let launchAtLoginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        launchAtLoginItem.target = self
        launchAtLoginItem.state = viewModel.launchAtLogin ? .on : .off
        menu.addItem(launchAtLoginItem)

        menu.addItem(NSMenuItem.separator())

        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc func openPreferences() {
        NSApp.activate(ignoringOtherApps: true)
        if #available(macOS 14, *) {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        } else {
            NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
        }
    }

    @objc func toggleLaunchAtLogin() {
        viewModel.launchAtLogin.toggle()
    }
}
