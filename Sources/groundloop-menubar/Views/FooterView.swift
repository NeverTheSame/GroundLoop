import SwiftUI

struct FooterView: View {
    @EnvironmentObject var viewModel: MenuBarViewModel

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

            Button {
                PeersWindow.show(menu: viewModel)
            } label: {
                Image(systemName: "person.2")
            }
            .help("Friends (prototype)")
            .accessibilityLabel("Friends (prototype)")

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

    private func openPreferences() {
        NSApp.activate(ignoringOtherApps: true)
        if #available(macOS 14, *) {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        } else {
            NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
        }
    }
}
