import AppKit
import SnapCatCore

@main
@MainActor
final class SnapCatAppMain: NSObject, NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = SnapCatAppMain()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // S7 will wire AppCoordinator, StatusBarController, Hotkeys, Screenshot & Recording flows here.
        _ = SnapCatStatusBarIcon.makeTemplateImage()
    }
}
