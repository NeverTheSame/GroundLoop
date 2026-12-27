import SwiftUI

struct FooterView: View {
    @EnvironmentObject var viewModel: MenuBarViewModel
    @ObservedObject private var peers = PeersWindow.model
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 4) {
            if viewModel.isRefreshing || viewModel.isDiscovering {
                ProgressView().controlSize(.small)
                Text(viewModel.isDiscovering ? "Discovering..." : "Refreshing...")
                    .font(.caption2).foregroundColor(.secondary)
            } else if let date = viewModel.lastRefreshed {
                Image(systemName: "clock")
                Text("Updated \(date, style: .relative) ago")
                    .lineLimit(1)
                    .help(date.formatted())
            }

            Spacer()

            friendsButton

            Button {
                openPreferences()
            } label: {
                Image(systemName: "gearshape")
            }
            .help("Preferences")
            .accessibilityLabel("Preferences")

            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
            .padding(.leading, 6)
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .buttonStyle(PanelButtonStyle())
        .padding(.horizontal, 17)
        .padding(.vertical, 7)
    }

    /// Friends is the main feature, so it gets a filled, labelled button. The dot only
    /// says a friend has shared quota left to look at; nothing can be transferred.
    private var friendsButton: some View {
        let hasNews = peers.friendHasQuotaLeft
        return Button {
            PeersWindow.show(menu: viewModel)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "person.2.fill")
                Text("Friends")
                if hasNews {
                    Circle().fill(.yellow).frame(width: 7, height: 7)
                        .overlay(Circle().stroke(.white, lineWidth: 1))
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(scheme == .dark ? Color.black : .white)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(PanelStyle.accent(scheme), in: Capsule())
        }
        .buttonStyle(.plain)
        .help(hasNews ? "A friend shared a current status" : "Friends")
        .accessibilityLabel(hasNews ? "Friends, a friend shared a current status" : "Friends")
    }

    private func openPreferences() {
        NSApp.activate(ignoringOtherApps: true)
        if #available(macOS 14, *) {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        } else {
            NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
        }
    }
}
