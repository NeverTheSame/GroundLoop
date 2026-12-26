import SwiftUI
import GroundLoop

struct AccountRowView: View {
    @EnvironmentObject var viewModel: MenuBarViewModel
    @Environment(\.openURL) var openURL
    let account: LLMAccount

    private var usageData: UsageData? { viewModel.usageByAccountID[account.id] }
    private var errorState: AccountErrorState? { viewModel.errorByAccountID[account.id] }

    @State private var isEditingLabel = false
    @State private var tempLabel = ""
    @ObservedObject private var hiddenStore = HiddenMetricsStore.shared
    @AppStorage("defaultAccountID") private var defaultAccountIDString: String?

    private var defaultAccountID: UUID? {
        guard let string = defaultAccountIDString else { return nil }
        return UUID(uuidString: string)
    }

    private var isDefault: Bool { defaultAccountID == account.id }

    /// Names the account in VoiceOver labels, so the icon buttons repeated on
    /// every row can be told apart.
    private var spokenAccountName: String { "\(account.service.displayName) \(account.label)" }

    @Environment(\.colorScheme) private var scheme

    @ViewBuilder private var actions: some View {
        Button(isDefault ? "Remove as Default" : "Make Menu Bar Default",
               systemImage: isDefault ? "star.slash" : "star") {
            defaultAccountIDString = isDefault ? nil : account.id.uuidString
        }
        if let url = usageData?.settingURL {
            Button("Provider Settings", systemImage: "arrow.up.right.square") { openURL(url) }
        }
        Button("Edit Label", systemImage: "pencil") {
            tempLabel = account.label
            isEditingLabel = true
        }
        Button("Hide Account", systemImage: "eye.slash") { hiddenStore.hideAccount(account.id) }
        Divider()
        Button("Remove Account", systemImage: "trash", role: .destructive) {
            Task { await viewModel.deleteAccount(account) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                ServiceIconView(service: account.service)
                    .frame(width: 32, height: 32)
                    .background(serviceColor(for: account.service).opacity(0.12),
                                in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(account.service.displayName)
                            .font(.system(size: 14, weight: .semibold))
                        if isDefault {
                            Image(systemName: "star.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(.orange)
                                .accessibilityLabel("Default account")
                        }
                    }
                    Text([account.label, usageData?.plan?.name].compactMap { $0 }
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .help(account.label)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Button {
                    viewModel.historyAccount = account
                } label: {
                    Image(systemName: "chart.xyaxis.line")
                }
                .buttonStyle(PanelButtonStyle())
                .help("Show 6-month history")
                .accessibilityLabel("Show 6-month history for \(spokenAccountName)")

                Menu { actions } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 25, height: 28)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Account options")
                .accessibilityLabel("Options for \(spokenAccountName)")
            }

            if let errorState {
                Text(errorState.message)
                    .font(.caption)
                    .foregroundColor(.red)
                    .lineLimit(2)
                if errorState.canLaunchAntigravity {
                    Button("Launch Antigravity") {
                        viewModel.launchAntigravity()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
            } else if let data = usageData {
                if data.metrics.isEmpty {
                    Text("No usage data")
                        .font(.caption).foregroundColor(.secondary)
                } else {
                    let visible = data.metrics.filter {
                        !hiddenStore.isHidden(accountID: account.id, metricLabel: $0.label)
                    }
                    ForEach(Array(visible.enumerated()), id: \.offset) { _, metric in
                        MetricRowView(metric: metric, onHide: {
                            hiddenStore.hide(accountID: account.id, metricLabel: metric.label)
                        })
                    }
                    let hiddenCount = hiddenStore.hiddenCount(accountID: account.id)
                    if hiddenCount > 0 {
                        Button {
                            hiddenStore.unhideAll(accountID: account.id)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "eye")
                                Text("\(hiddenCount) hidden — show")
                            }
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Show hidden metrics for this account")
                    }
                }
            } else {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Loading...").font(.caption).foregroundColor(.secondary)
                }
            }
        }
        .padding(14)
        .background(scheme == .dark ? Color.white.opacity(0.055) : Color.white,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.primary.opacity(0.065), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .contextMenu { actions }
        .alert("Edit Label", isPresented: $isEditingLabel) {
            TextField("Label", text: $tempLabel)
            Button("Cancel", role: .cancel) { }
            Button("Save") {
                Task { await viewModel.updateAccountLabel(account, newLabel: tempLabel) }
            }
        } message: {
            Text("Enter a new label for this account.")
        }
    }
}
