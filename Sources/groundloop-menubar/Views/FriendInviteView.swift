import SwiftUI
import GroundLoop

struct FriendInviteView: View {
    @ObservedObject var peers: PeersDashboardViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @AppStorage("friends.alias") private var alias = ""
    @State private var copied: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Invite friends").font(.title2.bold())
                Spacer()
                if peers.busy { ProgressView().controlSize(.small) }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack {
                Text("Your nickname")
                TextField("Nickname", text: $alias).textFieldStyle(.roundedBorder)
            }
            HStack {
                Button("Create invite") { Task { await peers.create(alias: alias) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(alias.isEmpty || peers.busy || peers.book.invitations.count >= 5)
                Text("One friend per link · Expires in 24 hours").foregroundStyle(.secondary)
            }
            Divider()
            Text("Have a link?").font(.headline)
            HStack {
                TextField("Paste a GroundLoop invite", text: $peers.incoming)
                    .textFieldStyle(.roundedBorder)
                    .disabled(peers.busy || peers.book.joining != nil)
                Button(peers.book.joining == nil ? "Join" : "Retry join") {
                    Task { await peers.join(alias: alias) }
                }
                .disabled(peers.busy || (peers.book.joining == nil && (alias.isEmpty || peers.incoming.isEmpty)))
            }
            if !peers.notice.isEmpty {
                Text(peers.notice).fontWeight(.medium).textSelection(.enabled)
            }
            if !peers.syncError.isEmpty { Text(peers.syncError).foregroundStyle(.orange) }
            Divider()
            HStack {
                Text("Connections").font(.headline)
                Spacer()
                if !peers.book.invitations.isEmpty {
                    Button("Check now") { Task { await peers.checkInvites() } }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(peers.book.invitations.reversed()) { item in
                        HStack {
                            VStack(alignment: .leading) {
                                Text("Waiting · \(item.id.uuidString.prefix(6))")
                                Text("Expires \(item.expires.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            ShareLink(item: item.ticket.url, subject: Text("GroundLoop Friends"),
                                      message: Text("Open in GroundLoop or paste in Friends → Invite friends and click Join.")) {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                            Button(copied == item.id ? "Copied" : "Copy link") {
                                NSPasteboard.general.clearContents()
                                if NSPasteboard.general.setString(item.ticket.url.absoluteString, forType: .string) {
                                    copied = item.id
                                }
                            }
                            Button("Cancel") { Task { await peers.cancel(item) } }.disabled(peers.busy)
                        }
                    }
                    ForEach(peers.book.contacts) { contact in
                        HStack {
                            Label(contact.alias, systemImage: "checkmark.circle.fill")
                                .lineLimit(1).foregroundStyle(PanelStyle.accent(scheme))
                            Spacer()
                            Text(contact.paired == true ? "Connected" : "Local only").foregroundStyle(.secondary)
                            Button("Remove") {
                                Task { await peers.status.disconnect(contact.id) }
                                do {
                                    try peers.changeBook { $0.remove(contact.id) }
                                    peers.notice = "Removed on this Mac."
                                } catch { peers.notice = error.localizedDescription }
                            }
                        }
                    }
                    if peers.book.invitations.isEmpty && peers.book.contacts.isEmpty {
                        Text("Create a link and share it privately. Both Macs update when your friend joins.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 138)
            Text("Anyone with the link can join. The relay exchanges encrypted nicknames and IDs. No prompts or credentials are shared. Quota status is sent only if you turn on status sharing and choose it for a friend.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(22).frame(width: 540)
        .background(PanelStyle.canvas(scheme))
        .tint(PanelStyle.accent(scheme))
        .onAppear {
            if alias.isEmpty { alias = "Friend-" + String(UUID().uuidString.prefix(5)) }
        }
        .task { await peers.checkInvites() }
    }
}
