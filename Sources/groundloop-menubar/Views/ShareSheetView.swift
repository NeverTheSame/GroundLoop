import SwiftUI
import GroundLoop

/// Per-friend consent. Everything starts unselected.
struct ShareSheetView: View {
    @ObservedObject var peers: PeersDashboardViewModel
    let contact: FriendBook.Contact
    @EnvironmentObject var menu: MenuBarViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @State private var selection = ShareSelection()

    private var sharing: Bool { peers.status.snapshot.peers[contact.id]?.isSharing == true }

    var body: some View {
        let rows = peers.localRows(from: menu)
        let preview = selection.publishable(from: rows, now: Date())
        return VStack(alignment: .leading, spacing: 12) {
            Text("Choose what to share with \(contact.alias)").font(.title3.bold())
            ForEach(QuotaStatus.providers, id: \.self) { provider in
                providerChoice(provider, rows: rows)
            }
            Picker("Detail", selection: $selection.mode) {
                Text("Status only").tag(ShareMode.status)
                Text("Percentage and reset").tag(ShareMode.exact)
            }.pickerStyle(.segmented)
            if RefreshPolicy.needsStaleWarning(configured: menu.refreshIntervalSeconds) {
                Text("You refresh every \(menu.refreshIntervalSeconds / 60) minutes, so \(contact.alias) may see stale or missing readings in between.")
                    .font(.caption).foregroundStyle(.orange)
                Toggle("Refresh the shared account every 5 minutes while sharing", isOn: $selection.fiveMinuteRefresh)
            }
            Divider()
            Text("\(contact.alias) will receive").font(.headline)
            if preview.isEmpty {
                Text("Nothing").foregroundStyle(.secondary)
            }
            ForEach(Array(preview.enumerated()), id: \.offset) { _, reading in
                Text(line(reading)).font(.callout)
            }
            Text("Each item carries the time it was read. Never sent: dollar amounts, account names, plans, IDs, tokens or history.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if sharing {
                    Button("Stop sharing", role: .destructive) { apply(nil) }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(sharing ? "Save" : "Start sharing") { apply(selection) }
                    .buttonStyle(.borderedProminent)
                    .disabled(selection.isEmpty)
            }
        }
        .padding(22).frame(width: 520)
        .background(PanelStyle.canvas(scheme))
        .tint(PanelStyle.accent(scheme))
        .onAppear { selection = peers.status.snapshot.peers[contact.id]?.selection ?? ShareSelection() }
    }

    @ViewBuilder
    private func providerChoice(_ provider: LLMService, rows: [LocalQuotaRow]) -> some View {
        let accounts = menu.accounts.filter { $0.service == provider && $0.isActive }
        let chosen = selection.accounts[provider]
        if !accounts.isEmpty {
            Picker(provider.displayName, selection: Binding(
                get: { chosen?.accountID },
                set: { id in selection.accounts[provider] = accounts.first { $0.id == id }.map {
                    AccountShare(accountID: $0.id, windows: [], identity: $0.identityMark)
                } }
            )) {
                Text("Don’t share").tag(UUID?.none)
                ForEach(accounts) { Text($0.label).tag(UUID?.some($0.id)) }
            }
            if let chosen {
                let available = Set(rows.filter { $0.accountID == chosen.accountID }.map(\.reading.window))
                    .union(chosen.windows)
                if available.isEmpty {
                    Text("No current reading for this account.").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    ForEach(QuotaWindow.allCases.filter(available.contains), id: \.self) { window in
                        Toggle(window.displayName, isOn: Binding(
                            get: { selection.accounts[provider]?.windows.contains(window) == true },
                            set: { on in
                                if on { selection.accounts[provider]?.windows.insert(window) }
                                else { selection.accounts[provider]?.windows.remove(window) }
                            }))
                    }
                }.toggleStyle(.checkbox)
            }
        }
    }

    private func line(_ reading: QuotaReading) -> String {
        let name = "\(reading.provider.displayName) · \(reading.window.displayName)"
        guard let percent = reading.percent else { return "\(name): \(reading.level.displayName)" }
        let reset = reading.resetsAt.map { "resets \($0.formatted(date: .abbreviated, time: .shortened))" }
            ?? "reset unknown"
        return "\(name): \(percent)% used, \(reset)"
    }

    private func apply(_ choice: ShareSelection?) {
        Task { await peers.status.choose(choice, for: contact.id) }
        dismiss()
    }
}

/// Times and outcomes only. No names, links, keys or readings.
struct ActivityView: View {
    let entries: [ActivityEntry]

    var body: some View {
        DisclosureGroup("Activity") {
            VStack(alignment: .leading, spacing: 4) {
                if entries.isEmpty { Text("Nothing yet.").foregroundStyle(.secondary) }
                ForEach(entries.reversed().prefix(30)) { entry in
                    HStack {
                        Text(entry.at.formatted(date: .abbreviated, time: .standard)).monospacedDigit()
                        Text(entry.event.rawValue.capitalized)
                        if let category = entry.category { Text(category.rawValue).foregroundStyle(.secondary) }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.font(.system(size: 11))
    }
}
