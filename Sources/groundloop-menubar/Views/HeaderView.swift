import SwiftUI

struct HeaderView: View {
    @EnvironmentObject var viewModel: MenuBarViewModel

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 3) {
            if !viewModel.isDetached {
                Image(systemName: "infinity")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(PanelStyle.accent(scheme))
                    .padding(.trailing, 3)
                Text("GroundLoop")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
            }
            Spacer()

            Button {
                Task { await viewModel.refreshUsage() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .disabled(viewModel.isRefreshing)
            .help("Refresh usage data")
            .accessibilityLabel("Refresh usage")

            Button {
                Task { await viewModel.discoverAndMerge() }
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .disabled(viewModel.isDiscovering)
            .help("Discover accounts")
            .accessibilityLabel("Discover accounts")

            Button {
                if viewModel.isDetached {
                    viewModel.attach()
                } else {
                    viewModel.detach()
                }
            } label: {
                Image(systemName: viewModel.isDetached ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }
            .help(viewModel.isDetached ? "Return to menu bar" : "Detach into window")
            .accessibilityLabel(viewModel.isDetached ? "Return to menu bar" : "Detach into window")

            Button {
                viewModel.showAddForm.toggle()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(PanelStyle.canvas(scheme))
                    .frame(width: 26, height: 26)
                    .background(PanelStyle.accent(scheme), in: Circle())
            }
            .popover(isPresented: $viewModel.showAddForm) {
                AddAccountFormView()
                    .environmentObject(viewModel)
            }
            .help("Add account manually")
            .accessibilityLabel("Add account manually")
        }
        .buttonStyle(PanelButtonStyle())
        .padding(.horizontal, 16)
        .padding(.vertical, viewModel.isDetached ? 6 : 10)
    }
}
