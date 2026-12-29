import AppKit
import SnapCatCore
import SwiftUI

@MainActor @Observable
final class RecordingLiveState {
    var snapshot = RecordingSessionSnapshot()
    @ObservationIgnored weak var actions: (any SnapCatAppActions)?
    private(set) var stopRequested = false

    func stop() {
        guard let actions, !stopRequested,
              snapshot.state == .recording || snapshot.state == .paused else { return }
        stopRequested = true
        actions.stopRecording()
    }

    func reset() {
        stopRequested = false
        snapshot = RecordingSessionSnapshot()
    }
}

@MainActor
final class RecordingLiveHUDController {
    let state = RecordingLiveState()
    private let panel: NSPanel

    // Allocate once, before SCShareableContent discovery. Hiding and showing the HUD
    // must not replace the window whose ID was handed to the recording engine.
    init() {
        panel = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: 340, height: 48),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = .none
        panel.sharingType = .none
        panel.isMovableByWindowBackground = true
        panel.contentView = NSHostingView(rootView: RecordingLiveHUDView(state: state))
        if let screen = NSScreen.main { dock(on: screen) }
    }

    var windowID: CGWindowID? {
        let number = panel.windowNumber
        guard number > 0 else { return nil }
        return CGWindowID(exactly: number)
    }

    func dock(on screen: NSScreen) {
        let frame = screen.visibleFrame
        panel.setFrameOrigin(CGPoint(x: frame.maxX - panel.frame.width - 32, y: frame.minY + 32))
    }

    func update(snapshot: RecordingSessionSnapshot, showFloatingBar: Bool) {
        switch snapshot.state {
        case .recording, .paused, .finalizing:
            guard showFloatingBar else {
                if panel.isVisible { panel.orderOut(nil) }
                return
            }
            state.snapshot = snapshot
            if !panel.isVisible { panel.orderFrontRegardless() }
        case .idle, .error, .preparing, .countdown:
            dismiss()
        }
    }

    func dismiss() {
        if panel.isVisible { panel.orderOut(nil) }
        state.reset()
    }
}
