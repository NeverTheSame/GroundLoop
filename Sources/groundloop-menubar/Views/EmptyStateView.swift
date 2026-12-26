import SwiftUI

struct EmptyStateView: View {
    @EnvironmentObject var viewModel: MenuBarViewModel

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.largeTitle)
                .foregroundColor(.secondary)

            Text("No accounts found")
                .font(.subheadline).bold()

            Text("Find accounts on this Mac or use + to add one manually.")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            Button("Discover Now") {
                Task { await viewModel.discoverAndMerge() }
            }
            .disabled(viewModel.isDiscovering)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
