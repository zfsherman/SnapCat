import AppKit
import SnapCatCore

@main
@MainActor
final class SnapCatAppMain: NSObject, NSApplicationDelegate {
    private static let sharedDelegate = SnapCatAppMain()
    private var coordinator: AppCoordinator?

    static func main() {
        let app = NSApplication.shared
        let delegate = sharedDelegate
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let coordinator = AppCoordinator()
        self.coordinator = coordinator
        coordinator.start()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        coordinator?.handleApplicationShouldTerminate() ?? .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator?.shutdown()
    }
}
