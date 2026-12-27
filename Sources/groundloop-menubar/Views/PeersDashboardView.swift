import SwiftUI
import Combine
import GroundLoop

struct PeersDashboardView: View {
    @EnvironmentObject var menu: MenuBarViewModel
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var peers: PeersDashboardViewModel
    private let clock = Timer.publish(every: 60, on: .main, in: .common).autoconnect()
    private var accent: Color { PanelStyle.accent(scheme) }
    private var surface: Color { scheme == .dark ? .white.opacity(0.055) : .white }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Image(systemName: "person.2.fill").foregroundStyle(accent)
                    Text("Friends").font(.system(size: 23, weight: .bold, design: .rounded))
                    Spacer()
                    if peers.showDemo {
                        Button("Back to friends") { peers.showDemo = false }
                        Picker("Week", selection: $peers.showLastWeek) {
                            Text("This week").tag(false)
                            Text("Last week").tag(true)
                        }.labelsHidden().pickerStyle(.segmented).frame(width: 188)
                    } else {
                        Button("Demo") { peers.showDemo = true }
                            .help("A fictional token leaderboard")
                        Button {
                            peers.incoming = ""
                            peers.inviteSheet = true
                        } label: {
                            Label("Invite friends", systemImage: "person.badge.plus")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                if !peers.notice.isEmpty || !peers.syncError.isEmpty || !peers.book.invitations.isEmpty {
                    Text(!peers.syncError.isEmpty ? peers.syncError : peers.notice.isEmpty
                         ? "Waiting for a friend to join…" : peers.notice)
                        .font(.callout).foregroundStyle(.secondary)
                }
                if peers.showDemo {
                    demo
                } else {
                    FriendsListView(peers: peers)
                    if peers.status.enabled { ActivityView(entries: peers.status.snapshot.activity) }
                    Label("Nothing is shared unless you choose it for a friend.", systemImage: "lock.fill")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }.padding(22)
        }
        .frame(minWidth: 720, minHeight: 490)
        .background(PanelStyle.canvas(scheme))
        .tint(accent)
        .sheet(isPresented: $peers.inviteSheet) { FriendInviteView(peers: peers) }
        .sheet(item: $peers.sharingWith) { ShareSheetView(peers: peers, contact: $0) }
        .onReceive(clock) { _ in peers.refreshClock() }
    }

    private var demo: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Picker("Provider", selection: $peers.provider) {
                    Text("Codex").tag(LLMService.codex)
                    Text("Claude").tag(LLMService.claude)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 164)
                Picker("Model", selection: $peers.model) {
                    ForEach(peers.models, id: \.self) { Text($0).tag(String?.some($0)) }
                    Text("All models").tag(String?.none)
                }.labelsHidden().frame(width: 165)
                Spacer()
                Text(peers.week.label).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            board
            sharing
            Label("Demo: fictional friends and token counts. Nothing here is sent.", systemImage: "theatermasks")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private var board: some View {
        let rows = peers.rows
        let maximum = max(1, rows.compactMap(\.totalTokens).max() ?? 1)
        return VStack(spacing: 0) {
            HStack {
                Text("Demo board").font(.headline)
                Spacer()
                Text(peers.model == nil ? "All models · unranked" : "\(rows.filter { $0.rank != nil }.count) of \(rows.count) ranked")
                    .foregroundStyle(.secondary).font(.caption)
            }.padding(.bottom, 14)
            Grid(horizontalSpacing: 22, verticalSpacing: 8) {
                GridRow {
                    Text("#")
                    Text("Member").gridColumnAlignment(.leading)
                    Text("Input").gridColumnAlignment(.trailing)
                    Text("Output").gridColumnAlignment(.trailing)
                    Text("Total").gridColumnAlignment(.trailing)
                    Text("Status").gridColumnAlignment(.leading)
                }.foregroundStyle(.secondary).font(.system(size: 11, weight: .medium))
                ForEach(rows) { row in
                    Divider().opacity(0.55)
                    GridRow {
                        Text(row.rank.map(String.init) ?? "–")
                            .foregroundStyle(row.rank == 1 ? accent : .secondary)
                            .frame(width: 18)
                        member(row)
                        Text(tokens(row.inputTokens))
                        Text(tokens(row.outputTokens))
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(tokens(row.totalTokens)).fontWeight(.semibold)
                            if let total = row.totalTokens {
                                Capsule().fill(.primary.opacity(0.09))
                                    .frame(width: 90, height: 4)
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(row.standing == .stale ? .secondary : accent)
                                            .frame(width: 90 * Double(total) / Double(maximum))
                                    }
                            }
                        }
                        status(row).frame(minWidth: 130, alignment: .leading)
                    }
                    .monospacedDigit()
                    .frame(minHeight: 31)
                }
            }
        }
        .padding(16)
        .background(surface, in: RoundedRectangle(cornerRadius: 16))
    }

    private func member(_ row: LeaderboardRow) -> some View {
        let name = row.member.alias.replacingOccurrences(of: " (sample)", with: "")
        let color: Color = switch row.id {
        case "jules": .indigo
        case "lee": .orange
        case "sam": .pink
        default: accent
        }
        return HStack(spacing: 9) {
            Text(String(name.prefix(1))).font(.system(size: 12, weight: .bold))
                .foregroundStyle(color).frame(width: 28, height: 28)
                .background(color.opacity(0.15), in: Circle())
            Text(name).fontWeight(.medium).lineLimit(1).help(name)
            Spacer(minLength: 4)
        }
    }

    private func status(_ row: LeaderboardRow) -> some View {
        let info: (String, String, Color)
        if row.id == PeersDashboardViewModel.youID {
            info = (peers.status(from: menu) ?? "Unknown", "gauge.medium", .primary)
        } else {
            info = switch row.standing {
            case .current: ("Shared", "checkmark.circle", accent)
            case .stale: ("Stale · 24h+", "clock", .orange)
            case .privateData: ("Private", "lock", .secondary)
            case .noData: ("No data", "minus.circle", .secondary)
            }
        }
        return Label(info.0, systemImage: info.1)
            .font(.system(size: 11, weight: .medium)).foregroundStyle(info.2)
    }

    private var sharing: some View {
        let preview = peers.preview(from: menu)
        return HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Sharing preview").font(.headline)
                Toggle(isOn: $peers.consent.weeklyTotals) { Text("Weekly token totals").frame(width: 128, alignment: .leading) }
                Toggle(isOn: $peers.consent.status) { Text("Quota status").frame(width: 128, alignment: .leading) }
                    .help("Shows OK or Near limit without your exact percentage")
            }
            .toggleStyle(.switch).controlSize(.small).frame(width: 245, alignment: .leading)
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text("What friends would see").font(.headline)
                if let json = preview.json {
                    Text(json).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                } else {
                    Text(peers.consent.sharesNothing ? "Nothing shared" : "Nothing available")
                        .foregroundStyle(.secondary)
                }
                ForEach(preview.unavailable, id: \.self) { reason in
                    Text(reason).font(.caption).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .background(surface, in: RoundedRectangle(cornerRadius: 16))
    }

    private func tokens(_ value: Int?) -> String {
        value.map { $0.formatted() } ?? "—"
    }
}
