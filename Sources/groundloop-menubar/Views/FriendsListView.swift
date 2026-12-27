import SwiftUI
import GroundLoop

/// Real contacts and this Mac's own readings. One row per quota window; nothing is ranked.
struct FriendsListView: View {
    @EnvironmentObject var menu: MenuBarViewModel
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var peers: PeersDashboardViewModel
    @AppStorage("friends.alias") private var alias = ""
    @State private var upgrading: FriendBook.Contact?

    private var accent: Color { PanelStyle.accent(scheme) }
    private var surface: Color { scheme == .dark ? .white.opacity(0.055) : .white }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            you
            if peers.status.snapshot.paused {
                HStack {
                    Text("Sync paused: unlock your Keychain, then resume.").font(.callout).foregroundStyle(.orange)
                    Button("Resume") { Task { await peers.status.resume() } }
                }
            }
            if peers.book.contacts.isEmpty {
                card {
                    Text("No friends yet").font(.headline)
                    Text("Invite a friend to see the quota status they choose to share.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else {
                ForEach(peers.book.contacts) { friend($0) }
            }
        }
        .alert("Upgrade sharing with \(upgrading?.alias ?? "")?", isPresented: Binding(
            get: { upgrading != nil }, set: { if !$0 { upgrading = nil } }
        ), presenting: upgrading) { contact in
            Button("Create link") {
                if alias.isEmpty { alias = "Friend-" + String(UUID().uuidString.prefix(5)) }
                peers.inviteSheet = true
                Task { await peers.create(alias: alias, upgrading: contact.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { contact in
            Text("This is a one-time step. Send the link privately to \(contact.alias), who opens it and joins. Nothing is shared until you choose it.")
        }
    }

    private var you: some View {
        let rows = peers.localRows(from: menu)
        let showAccount = Set(rows.map(\.accountID)).count > Set(rows.map(\.reading.provider)).count
        return card {
            Text("You").font(.headline)
            if rows.isEmpty {
                Text("No current Codex or Claude reading on this Mac.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(rows) { row in
                QuotaReadingRow(reading: row.reading, now: peers.now,
                                account: showAccount ? row.accountLabel : nil,
                                refreshFailed: menu.errorByAccountID[row.accountID] != nil)
            }
        }
    }

    private func friend(_ contact: FriendBook.Contact) -> some View {
        let status = peers.status
        let paired = contact.paired == true
        let known = status.snapshot.peers[contact.id]
        // A removal still in flight stays visible after the feature is turned off.
        let pending = known?.removalPending == true || known?.disconnectPending == true
        let peer = status.enabled || pending ? known : nil
        let readings = (status.enabled ? peer?.incoming ?? [] : []).filter { $0.freshness(now: peers.now) != .expired }
        return card {
            HStack {
                Text(contact.alias).font(.headline)
                Spacer()
                Text(connection(paired: paired, peer: peer)).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Array(readings.enumerated()), id: \.offset) { _, reading in
                QuotaReadingRow(reading: reading, now: peers.now)
            }
            if readings.isEmpty {
                Text(peer?.sharingStoppedByPeer == true ? "\(contact.alias) stopped sharing" : "No status received")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Text(sharing(contact.alias, peer: peer)).font(.caption)
                    .foregroundStyle(peer?.removalPending == true ? .orange : .secondary)
                Spacer()
                actions(contact, paired: paired, peer: peer)
            }
        }
    }

    private func connection(paired: Bool, peer: PeerSyncState?) -> String {
        guard paired else { return "Local only · Invite to connect" }
        guard peers.status.enabled else { return "Connected · Status sharing is off" }
        guard let peer else { return "Connected · Upgrade sharing to exchange status" }
        if peers.status.snapshot.paused { return "Sync paused" }
        if peer.disconnected { return "Disconnected by your friend" }
        if peer.disconnectPending { return "Disconnecting…" }
        if peer.lastFailed { return "Couldn’t sync · retrying" }
        if !peer.confirmed { return "Waiting for your friend to finish connecting" }
        guard let read = peer.lastRead else { return "Connected · Not checked yet" }
        return "Connected · Checked \(read.formatted(date: .omitted, time: .shortened))"
    }

    private func sharing(_ alias: String, peer: PeerSyncState?) -> String {
        if peer?.removalPending == true { return "Removal pending" }
        guard peer?.isSharing == true else { return "Sharing with \(alias): Off" }
        guard let upload = peer?.lastUpload else { return "Sharing with \(alias): On · Not sent yet" }
        let observed = peer?.lastObservation.map { " · Reading from \($0.formatted(date: .omitted, time: .shortened))" } ?? ""
        return "Sharing with \(alias): On · Sent \(upload.formatted(date: .omitted, time: .shortened))" + observed
    }

    @ViewBuilder
    private func actions(_ contact: FriendBook.Contact, paired: Bool, peer: PeerSyncState?) -> some View {
        if peers.status.enabled, paired {
            if peers.status.snapshot.paused {
                Button("Resume") { Task { await peers.status.resume() } }
            } else if peer == nil || peer?.disconnected == true {
                Button("Upgrade sharing") { upgrading = contact }
                    .disabled(peers.busy || peers.book.invitations.count >= 5)
            } else if peer?.disconnectPending != true {
                if peer?.confirmed == false {
                    Button("Upgrade sharing") { upgrading = contact }
                        .disabled(peers.busy || peers.book.invitations.count >= 5)
                }
                Button("Choose what to share") { peers.sharingWith = contact }
                Button("Disconnect") { Task { await peers.status.disconnect(contact.id) } }
            }
        }
    }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(surface, in: RoundedRectangle(cornerRadius: 16))
    }
}

struct QuotaReadingRow: View {
    let reading: QuotaReading
    let now: Date
    var account: String? = nil
    var refreshFailed = false

    var body: some View {
        HStack(spacing: 12) {
            Text(reading.provider.displayName).frame(width: 60, alignment: .leading)
            Text(reading.window.displayName + (account.map { " · \($0)" } ?? ""))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(value).fontWeight(.semibold)
                .foregroundStyle(reading.level == .ok ? Color.primary : .orange)
                .frame(width: 100, alignment: .leading)
            Text(reset).frame(width: 130, alignment: .leading)
            Text(age).frame(width: 120, alignment: .trailing)
                .foregroundStyle(reading.freshness(now: now) == .current && !refreshFailed ? Color.secondary : .orange)
        }
        .font(.system(size: 12)).monospacedDigit()
        .opacity(reading.freshness(now: now) == .stale ? 0.7 : 1)
    }

    private var value: String {
        reading.percent.map { "\($0)% used" } ?? reading.level.displayName
    }

    private var reset: String {
        guard let resetsAt = reading.resetsAt else { return "Reset unknown" }
        let minutes = max(1, Int(resetsAt.timeIntervalSince(now) / 60))
        if minutes < 60 { return "Resets in \(minutes)m" }
        if minutes < 48 * 60 { return "Resets in \(minutes / 60)h \(minutes % 60)m" }
        return "Resets in \(minutes / 1440)d \(minutes % 1440 / 60)h"
    }

    private var age: String {
        let minutes = max(0, Int(now.timeIntervalSince(reading.observedAt) / 60))
        let text = minutes == 0 ? "Just now" : "\(minutes) min ago"
        if refreshFailed { return "Refresh failed · \(minutes)m" }
        return reading.freshness(now: now) == .stale ? "Stale · \(text)" : text
    }
}
