import SwiftUI
import GroundLoop

struct FriendInviteView: View {
    @ObservedObject var peers: PeersDashboardViewModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @AppStorage("friends.alias") private var alias = ""
    @State private var review: FriendBook.Link?
    @State private var outgoing: FriendBook.Link?
    @State private var message = ""
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Invite friends").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Exchange links privately. Each link includes a nickname and random IDs. Names are unverified. No usage or credentials are included.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("Your nickname", text: $alias)
                Button("Create invite") {
                    perform { outgoing = try peers.changeBook { try $0.invite(alias: alias, now: Date()) } }
                }.disabled(alias.isEmpty)
            }
            Divider()
            if review == nil {
                HStack {
                    TextField("Paste an invite or reply link", text: $peers.incoming)
                    Button("Review link") { inspect() }.disabled(peers.incoming.isEmpty)
                }
            }
            if let review {
                HStack {
                    Text(review.isReply ? "\(review.alias) replied to your invitation." : "\(review.alias) invited you.")
                        .fontWeight(.medium)
                    Spacer()
                    Button("Dismiss") { peers.incoming = "" }
                    Button(review.isReply ? "Add friend" : "Accept & create reply") {
                        perform {
                            guard try peers.book.inspect(peers.incoming, now: Date()) == review else {
                                throw FriendBook.Failure.invalid
                            }
                            outgoing = try peers.changeBook {
                                try $0.accept(peers.incoming, alias: alias, now: Date())
                            }
                            peers.showSamples = false
                            self.review = nil
                            peers.incoming = ""
                        }
                    }.disabled(!review.isReply && alias.isEmpty)
                }
            }
            if !message.isEmpty { Text(message).foregroundStyle(.orange) }
            if let outgoing, let url = try? outgoing.url(), outgoing.expires > peers.now {
                VStack(alignment: .leading, spacing: 8) {
                    Text(outgoing.isReply ? "Send this reply back to finish pairing." :
                            "Send the invite, then open your friend’s reply on this Mac.")
                    HStack {
                        ShareLink(item: url, subject: Text("GroundLoop Friends"),
                                  message: Text("Open in GroundLoop or paste the link in Friends → Invite friends.")) {
                            Label(outgoing.isReply ? "Share reply" : "Share invite", systemImage: "square.and.arrow.up")
                        }.buttonStyle(.borderedProminent)
                        Button(copied ? "Copied" : "Copy link") {
                            NSPasteboard.general.clearContents()
                            copied = NSPasteboard.general.setString(url.absoluteString, forType: .string)
                        }
                        Spacer()
                        Text("Expires \(outgoing.expires.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
            }
            Divider()
            Text("On this Mac").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(peers.book.pending.filter { $0.expires > peers.now }) { link in
                        HStack {
                            Text("Invite · \(link.id.uuidString.prefix(6)) · \(link.alias)")
                            Spacer()
                            Button("Share again") { perform { outgoing = link } }
                            Button("Cancel invite") {
                                perform { try peers.changeBook { $0.cancel(link.id) } }
                            }
                        }
                    }
                    ForEach(peers.book.contacts) { contact in
                        HStack {
                            Text(contact.alias).lineLimit(1)
                            Spacer()
                            if let reply = contact.reply, reply.expires > peers.now {
                                Button("Show reply") { perform { outgoing = reply } }
                            }
                            Button("Remove locally") {
                                perform { try peers.changeBook { $0.remove(contact.id) } }
                            }
                        }
                    }
                    if peers.book.pending.allSatisfy({ $0.expires <= peers.now }) && peers.book.contacts.isEmpty {
                        Text("No friends or pending invites yet.").foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 100)
            Text("Links expire after 24 hours. Canceling rejects replies here. Other Macs keep any copies already received.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(22).frame(width: 540)
        .background(PanelStyle.canvas(scheme))
        .tint(PanelStyle.accent(scheme))
        .onAppear { if !peers.incoming.isEmpty { inspect() } }
        .onChange(of: peers.incoming) { _, value in
            review = nil; message = ""
            if value.hasPrefix("groundloop://") { inspect() }
        }
    }

    private func perform(_ action: () throws -> Void) {
        message = ""
        copied = false
        outgoing = nil
        do { try action() } catch { message = error.localizedDescription }
    }

    private func inspect() {
        review = nil
        perform { review = try peers.book.inspect(peers.incoming, now: Date()) }
    }
}
