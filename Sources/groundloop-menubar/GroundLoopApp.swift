import SwiftUI
import GroundLoop

@main
struct GroundLoopApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        Settings {
            if let viewModel = delegate.viewModel {
                PreferencesView()
                    .environmentObject(viewModel)
            } else {
                EmptyView()
            }
        }
    }
}

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    var viewModel: MenuBarViewModel!
    private var statusBarController: StatusBarController?

    private var initialLink: URL?

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first(where: { $0.scheme == "groundloop" && $0.host == "friend" }) else { return }
        guard let viewModel else { initialLink = url; return }
        PeersWindow.show(menu: viewModel, link: url)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        viewModel = MenuBarViewModel()
        statusBarController = StatusBarController(viewModel)
        PeersWindow.model.status.start(menu: viewModel)
        PeersWindow.resumePending()
        if let initialLink {
            PeersWindow.show(menu: viewModel, link: initialLink)
            self.initialLink = nil
        }
    }
}
