import AppKit
import CoreGraphics
import SnapCatCore
import SwiftUI

/// Non-activating `.floating` bottom drag dock that glides from the Screen Recording
/// permission row directly beneath System Settings' right-hand application list.
/// Provides native `NSDraggingSource` file dragging of `Bundle.main.bundleURL as NSURL`
/// with zero copy-path, paste-path, or manual-refresh buttons.
@MainActor
public final class PermissionTrackingPanelController: NSObject {
    private final class NonActivatingTrackerPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    public var onReturnTapped: (@MainActor () -> Void)?
    public var onReopenSettingsTapped: (@MainActor () -> Void)?
    public var onDismissTapped: (@MainActor () -> Void)?
    public var onDragDropped: (@MainActor () -> Void)?

    public private(set) var isPresented = false

    private var panel: NonActivatingTrackerPanel?
    private var contentContainer: TrackerContentHostView?
    private var isDragging = false
    private var isPausedForModal = false
    private var hasDropped = false
    private var showTimeoutFallback = false

    // Tracking & animation state
    private var trackingTimer: Timer?
    private var timeoutTask: Task<Void, Never>?
    private var calibrationTimer: Timer?
    private var glideTimer: Timer?
    private var activeAppObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?
    private struct SettingsWindowInfo {
        let windowID: CGWindowID
        let ownerPID: pid_t
        let frame: CGRect
        let isOnscreen: Bool
    }

    private var trackedWindowID: CGWindowID?
    private var trackedSettingsPID: pid_t?
    private var lastSettingsFrame: CGRect?
    private var unchangedTickCount = 0
    private var isFastPolling = false
    private var anchorFallbackRect: CGRect?
    private var presentationGeneration: UInt64 = 0
    private var autoPausedForModal = false

    // Banner target metrics (DESIGN.md Section 4)
    private let targetBannerWidth: CGFloat = 508
    private let targetBannerHeight: CGFloat = 106
    private let targetCornerRadius: CGFloat = SnapCatTokens.Radius.trackerBanner
    private let settingsBundleID = "com.apple.systempreferences"

    public override init() {
        super.init()
    }

    deinit {
        // Note: timers & observers are invalidated in dismiss(); keep safe cleanup via MainActor if needed.
    }

    public func present(sourceRowScreenRect: CGRect?, anchorFallbackRect: CGRect? = nil) {
        presentationGeneration &+= 1
        self.anchorFallbackRect = anchorFallbackRect
        self.hasDropped = false
        self.showTimeoutFallback = false
        self.isPausedForModal = false
        self.autoPausedForModal = false
        self.isPresented = true
        self.trackedWindowID = nil
        self.trackedSettingsPID = nil

        stopTimers()

        let trackerPanel = ensurePanel()
        let host = ensureContentView(in: trackerPanel)
        host.setHasDropped(false)
        host.setTimeoutFallbackVisible(false)

        let matched = Self.findSystemSettingsWindow(preferredID: nil)
        let destination: CGRect
        if let matched {
            trackedWindowID = matched.windowID
            trackedSettingsPID = matched.ownerPID
            lastSettingsFrame = matched.frame
            destination = computeBannerFrame(for: matched.frame)
        } else {
            lastSettingsFrame = nil
            destination = computeTemporaryDockFrame(anchorFallback: anchorFallbackRect)
            startColdStartTimeout()
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if reduceMotion || sourceRowScreenRect == nil {
            trackerPanel.setFrame(destination, display: true)
            host.setMorphProgress(1.0, cornerRadius: targetCornerRadius, showSnapshot: false)
            trackerPanel.alphaValue = 0
            if shouldBeVisibleForFrontmostApp() {
                trackerPanel.orderFrontRegardless()
            }

            NSAnimationContext.runAnimationGroup { context in
                context.duration = SnapCatTokens.Motion.reducedFadeDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                trackerPanel.animator().alphaValue = 1
            }
        } else if let startRect = sourceRowScreenRect {
            // Card Detach & Morph-Glide (360ms spring, response: 0.36, dampingFraction: 0.86)
            trackerPanel.alphaValue = 1
            trackerPanel.setFrame(startRect, display: true)
            host.setMorphProgress(0.0, cornerRadius: SnapCatTokens.Radius.group, showSnapshot: true)
            if shouldBeVisibleForFrontmostApp() {
                trackerPanel.orderFrontRegardless()
            }

            startMorphGlide(
                from: startRect,
                to: destination,
                startCornerRadius: SnapCatTokens.Radius.group,
                endCornerRadius: targetCornerRadius,
                showSnapshotCrossfade: true
            )
        }

        registerWorkspaceObservers()
        startWindowTracking(fast: matched == nil)
    }

    public func updateAfterDropCompleted() {
        hasDropped = true
        contentContainer?.setHasDropped(true)
    }

    public func pauseForModalIfNeeded(_ isModalVisible: Bool) {
        guard isPresented else { return }
        isPausedForModal = isModalVisible
        if isModalVisible {
            panel?.orderOut(nil)
        } else {
            updateVisibilityForFrontmostApp()
        }
    }

    public func dismiss(animated: Bool = true, completion: (@MainActor () -> Void)? = nil) {
        presentationGeneration &+= 1
        let closingGeneration = presentationGeneration

        guard isPresented || panel?.isVisible == true else {
            completion?()
            return
        }

        isPresented = false
        trackedWindowID = nil
        trackedSettingsPID = nil
        lastSettingsFrame = nil
        autoPausedForModal = false
        stopTimers()
        removeWorkspaceObservers()
        timeoutTask?.cancel()
        timeoutTask = nil

        guard let trackerPanel = panel else {
            completion?()
            return
        }

        if !animated || !trackerPanel.isVisible {
            trackerPanel.orderOut(nil)
            trackerPanel.alphaValue = 1
            completion?()
            return
        }

        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? SnapCatTokens.Motion.reducedFadeDuration
            : 0.12

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            trackerPanel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.presentationGeneration == closingGeneration else {
                    return
                }
                trackerPanel.orderOut(nil)
                trackerPanel.alphaValue = 1
                completion?()
            }
        })
    }

    // MARK: - Panel Setup

    private func ensurePanel() -> NonActivatingTrackerPanel {
        if let existing = panel {
            return existing
        }
        let newPanel = NonActivatingTrackerPanel(
            contentRect: NSRect(x: 0, y: 0, width: targetBannerWidth, height: targetBannerHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.isFloatingPanel = true
        newPanel.level = .floating
        newPanel.backgroundColor = .clear
        newPanel.isOpaque = false
        newPanel.hasShadow = true
        newPanel.hidesOnDeactivate = false
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel = newPanel
        return newPanel
    }

    private func ensureContentView(in trackerPanel: NonActivatingTrackerPanel) -> TrackerContentHostView {
        if let existing = contentContainer {
            return existing
        }
        let host = TrackerContentHostView(
            frame: NSRect(origin: .zero, size: trackerPanel.frame.size),
            onReturnTapped: { [weak self] in
                self?.dismiss(animated: true) { [weak self] in
                    self?.onReturnTapped?()
                }
            },
            onReopenTapped: { [weak self] in
                self?.showTimeoutFallback = false
                self?.contentContainer?.setTimeoutFallbackVisible(false)
                self?.startColdStartTimeout()
                self?.onReopenSettingsTapped?()
            },
            onCloseTapped: { [weak self] in
                self?.dismiss(animated: true) { [weak self] in
                    self?.onDismissTapped?()
                }
            },
            onDragStateChanged: { [weak self] dragging in
                self?.isDragging = dragging
                if !dragging {
                    self?.updateVisibilityForFrontmostApp()
                }
            },
            onDragDropped: { [weak self] in
                self?.hasDropped = true
                self?.onDragDropped?()
            },
            shouldAcceptDrop: { [weak self] screenPoint in
                guard let self else { return false }
                return self.isValidSettingsDropLocation(screenPoint)
            }
        )
        host.autoresizingMask = [.width, .height]
        trackerPanel.contentView = host
        contentContainer = host
        return host
    }

    // MARK: - Geometry Calculations

    private func isValidSettingsDropLocation(_ screenPoint: NSPoint) -> Bool {
        guard let matched = Self.findSystemSettingsWindow(preferredID: trackedWindowID),
              matched.isOnscreen else {
            return false
        }
        let frontID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let ownID = Bundle.main.bundleIdentifier
        guard frontID == settingsBundleID || (ownID != nil && frontID == ownID) else {
            return false
        }
        let detailRect = Self.computeDetailDropArea(for: matched.frame, bannerHeight: targetBannerHeight)
        guard detailRect.contains(screenPoint) else { return false }

        // Confirm Z-order hit: the topmost normal-layer non-SnapCat window at screenPoint
        // must be the tracked System Settings window (not an overlapping Finder window).
        guard let topmostWindowID = Self.topmostNormalWindowID(
            atAppKitPoint: screenPoint,
            excludingPID: ProcessInfo.processInfo.processIdentifier
        ) else {
            return false
        }
        return topmostWindowID == matched.windowID
    }

    nonisolated private static func topmostNormalWindowID(
        atAppKitPoint point: NSPoint,
        excludingPID: pid_t
    ) -> CGWindowID? {
        guard let rawList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }
        let primaryHeight = MainActor.assumeIsolated {
            NSScreen.screens.first?.frame.height ?? CGFloat(CGDisplayPixelsHigh(CGMainDisplayID()))
        }
        for info in rawList {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  pid != excludingPID,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  layer == 0,
                  let alpha = info[kCGWindowAlpha as String] as? Double,
                  alpha > 0,
                  let winID = info[kCGWindowNumber as String] as? CGWindowID,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict),
                  cgRect.width >= 32, cgRect.height >= 32 else {
                continue
            }
            let appKitRect = CGRect(
                x: cgRect.origin.x,
                y: primaryHeight - (cgRect.origin.y + cgRect.height),
                width: cgRect.width,
                height: cgRect.height
            )
            if appKitRect.contains(point) {
                return winID
            }
        }
        return nil
    }

    nonisolated private static func computeSidebarWidth(for settingsFrame: CGRect) -> CGFloat {
        settingsFrame.width >= 720
            ? 224
            : max(180, min(224, settingsFrame.width * 0.29))
    }

    nonisolated private static func computeDetailDropArea(for settingsFrame: CGRect, bannerHeight: CGFloat) -> CGRect {
        let sidebarWidth = computeSidebarWidth(for: settingsFrame)
        let detailMinX = settingsFrame.minX + sidebarWidth
        let detailWidth = max(0, settingsFrame.maxX - detailMinX)
        let dropMinY = settingsFrame.minY + bannerHeight + 8
        let dropHeight = max(0, settingsFrame.maxY - dropMinY)
        return CGRect(x: detailMinX, y: dropMinY, width: detailWidth, height: dropHeight)
    }

    private func computeBannerFrame(for settingsFrame: CGRect) -> CGRect {
        let sidebarWidth = Self.computeSidebarWidth(for: settingsFrame)
        let detailMinX = settingsFrame.minX + sidebarWidth
        let detailWidth = max(320, settingsFrame.maxX - detailMinX)
        let horizontalPadding: CGFloat = 20
        let bannerWidth = min(targetBannerWidth, max(320, detailWidth - horizontalPadding * 2))
        let originX = detailMinX + (detailWidth - bannerWidth) / 2
        let originY = settingsFrame.minY + 12

        return CGRect(
            x: round(originX),
            y: round(originY),
            width: round(bannerWidth),
            height: targetBannerHeight
        )
    }

    private func computeTemporaryDockFrame(anchorFallback: CGRect?) -> CGRect {
        let activeScreen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = activeScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        if let anchor = anchorFallback {
            let proposedX = min(max(anchor.midX - targetBannerWidth / 2, visible.minX + 16), visible.maxX - targetBannerWidth - 16)
            let proposedY = anchor.minY - targetBannerHeight - 16
            if proposedY >= visible.minY + 20 {
                return CGRect(x: round(proposedX), y: round(proposedY), width: targetBannerWidth, height: targetBannerHeight)
            }
        }

        let originX = visible.midX - targetBannerWidth / 2
        let originY = visible.minY + 72
        return CGRect(x: round(originX), y: round(originY), width: targetBannerWidth, height: targetBannerHeight)
    }

    /// Finds the tracked System Settings window (or picks the frontmost normal-layer one).
    /// Queries `[.excludeDesktopElements]` so we can distinguish a closed window (absent)
    /// from one merely on another Space (`isOnscreen == false`).
    nonisolated private static func findSystemSettingsWindow(preferredID: CGWindowID?) -> SettingsWindowInfo? {
        guard let settingsApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first else {
            return nil
        }
        let pid = settingsApp.processIdentifier
        guard let infoList = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }

        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        var fallbackCandidate: SettingsWindowInfo?

        for entry in infoList {
            guard let ownerPID = entry[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPID == pid else {
                continue
            }
            let layer = (entry[kCGWindowLayer as String] as? Int) ?? 0
            guard layer == 0 else { continue }
            guard let windowID = entry[kCGWindowNumber as String] as? CGWindowID,
                  let boundsDict = entry[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = boundsDict["X"],
                  let y = boundsDict["Y"],
                  let w = boundsDict["Width"],
                  let h = boundsDict["Height"],
                  w >= 420,
                  h >= 300 else {
                continue
            }
            let isOnscreen = (entry[kCGWindowIsOnscreen as String] as? Bool) ?? false
            let appKitY = primaryHeight - (y + h)
            let info = SettingsWindowInfo(
                windowID: windowID,
                ownerPID: pid,
                frame: CGRect(x: x, y: appKitY, width: w, height: h),
                isOnscreen: isOnscreen
            )
            if let preferredID, windowID == preferredID {
                return info
            }
            if fallbackCandidate == nil && isOnscreen {
                fallbackCandidate = info
            }
        }

        // If we had a locked `preferredID` and it is gone from the window list, do NOT silently jump to another window.
        if preferredID != nil {
            return nil
        }
        return fallbackCandidate
    }

    /// Detects authentication prompts (Touch ID / password) or "Quit & Reopen" modal sheets
    /// that must take priority over the floating drag dock.
    nonisolated private static func detectSystemModalOverSettings(
        settingsPID: pid_t?,
        settingsWindowID: CGWindowID?,
        settingsFrame: CGRect?
    ) -> Bool {
        guard let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let authOwners: Set<String> = ["SecurityAgent", "CoreServicesUIAgent", "UserNotificationCenter"]

        for entry in infoList {
            if let ownerName = entry[kCGWindowOwnerName as String] as? String,
               authOwners.contains(ownerName),
               let boundsDict = entry[kCGWindowBounds as String] as? [String: CGFloat],
               let w = boundsDict["Width"],
               let h = boundsDict["Height"],
               w >= 200,
               h >= 120 {
                return true
            }

            if let settingsPID,
               let ownerPID = entry[kCGWindowOwnerPID as String] as? pid_t,
               ownerPID == settingsPID,
               let windowID = entry[kCGWindowNumber as String] as? CGWindowID,
               windowID != settingsWindowID,
               let boundsDict = entry[kCGWindowBounds as String] as? [String: CGFloat],
               let x = boundsDict["X"],
               let y = boundsDict["Y"],
               let w = boundsDict["Width"],
               let h = boundsDict["Height"],
               w >= 240,
               h >= 120 {
                let layer = (entry[kCGWindowLayer as String] as? Int) ?? 0
                if layer > 0 {
                    return true
                }
                if let sf = settingsFrame {
                    let appKitY = primaryHeight - (y + h)
                    let childFrame = CGRect(x: x, y: appKitY, width: w, height: h)
                    if childFrame.intersects(sf) && childFrame.width < sf.width * 0.92 {
                        return true
                    }
                }
            }
        }
        return false
    }

    // MARK: - Morph-Glide & Calibration Springs

    private func startMorphGlide(
        from startRect: CGRect,
        to endRect: CGRect,
        startCornerRadius: CGFloat,
        endCornerRadius: CGFloat,
        showSnapshotCrossfade: Bool
    ) {
        glideTimer?.invalidate()
        guard let trackerPanel = panel, let host = contentContainer else { return }

        // Analytic damped spring matching SwiftUI response: 0.36, dampingFraction: 0.86
        let omega = 2.0 * Double.pi / 0.36
        let zeta = 0.86
        let startTime = CACurrentMediaTime()
        let maxDuration: TimeInterval = 0.65

        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isPresented else {
                    self?.glideTimer?.invalidate()
                    self?.glideTimer = nil
                    return
                }
                let elapsed = CACurrentMediaTime() - startTime
                let rawProgress = Self.dampedSpringStep(t: elapsed, omega: omega, zeta: zeta)
                let clamped = min(max(rawProgress, 0.0), 1.0)

                let rect = Self.interpolateRect(from: startRect, to: endRect, t: rawProgress)
                let radius = startCornerRadius + (endCornerRadius - startCornerRadius) * clamped
                trackerPanel.setFrame(rect, display: true)
                host.setMorphProgress(clamped, cornerRadius: radius, showSnapshot: showSnapshotCrossfade)

                if elapsed >= maxDuration || (elapsed > 0.25 && abs(1.0 - rawProgress) < 0.002) {
                    self.glideTimer?.invalidate()
                    self.glideTimer = nil
                    trackerPanel.setFrame(endRect, display: true)
                    host.setMorphProgress(1.0, cornerRadius: endCornerRadius, showSnapshot: false)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        glideTimer = timer
    }

    private func animateCalibration(to destination: CGRect) {
        calibrationTimer?.invalidate()
        guard let trackerPanel = panel else { return }

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            trackerPanel.setFrame(destination, display: true)
            return
        }

        let startRect = trackerPanel.frame
        let startTime = CACurrentMediaTime()
        let duration: TimeInterval = 0.18

        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isPresented else {
                    self?.calibrationTimer?.invalidate()
                    self?.calibrationTimer = nil
                    return
                }
                let u = min(max((CACurrentMediaTime() - startTime) / duration, 0.0), 1.0)
                // Cubic ease-out
                let eased = 1.0 - pow(1.0 - u, 3.0)
                let rect = Self.interpolateRect(from: startRect, to: destination, t: eased)
                trackerPanel.setFrame(rect, display: true)
                if u >= 1.0 {
                    self.calibrationTimer?.invalidate()
                    self.calibrationTimer = nil
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        calibrationTimer = timer
    }

    private static func dampedSpringStep(t: Double, omega: Double, zeta: Double) -> Double {
        let wd = omega * sqrt(max(0.0001, 1.0 - zeta * zeta))
        let envelope = exp(-zeta * omega * t)
        let cosTerm = cos(wd * t)
        let sinTerm = (zeta / sqrt(max(0.0001, 1.0 - zeta * zeta))) * sin(wd * t)
        return 1.0 - envelope * (cosTerm + sinTerm)
    }

    private static func interpolateRect(from a: CGRect, to b: CGRect, t: Double) -> CGRect {
        let f = CGFloat(t)
        return CGRect(
            x: a.origin.x + (b.origin.x - a.origin.x) * f,
            y: a.origin.y + (b.origin.y - a.origin.y) * f,
            width: a.size.width + (b.size.width - a.size.width) * f,
            height: a.size.height + (b.size.height - a.size.height) * f
        )
    }

    // MARK: - Window Tracking & App Observers

    private func startWindowTracking(fast: Bool) {
        trackingTimer?.invalidate()
        isFastPolling = fast
        let interval: TimeInterval = fast ? (1.0 / 60.0) : (1.0 / 8.0)

        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.trackSettingsWindowTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        trackingTimer = timer
    }

    private func trackSettingsWindowTick() {
        guard isPresented, let trackerPanel = panel else { return }

        guard let currentInfo = Self.findSystemSettingsWindow(preferredID: trackedWindowID) else {
            if trackedWindowID != nil {
                // Locked System Settings window was explicitly closed — terminate tracking & trigger return permission check.
                dismiss(animated: true) { [weak self] in
                    self?.onReturnTapped?()
                }
            } else {
                updateVisibilityForFrontmostApp()
            }
            return
        }

        // Detect system auth / Quit & Reopen modal sheets over System Settings
        let modalVisible = Self.detectSystemModalOverSettings(
            settingsPID: currentInfo.ownerPID,
            settingsWindowID: currentInfo.windowID,
            settingsFrame: currentInfo.frame
        )
        if modalVisible != autoPausedForModal {
            autoPausedForModal = modalVisible
            pauseForModalIfNeeded(modalVisible)
        }
        if modalVisible {
            return
        }

        // First time System Settings becomes ready after cold start
        if lastSettingsFrame == nil {
            trackedWindowID = currentInfo.windowID
            trackedSettingsPID = currentInfo.ownerPID
            lastSettingsFrame = currentInfo.frame
            timeoutTask?.cancel()
            timeoutTask = nil
            showTimeoutFallback = false
            contentContainer?.setTimeoutFallbackVisible(false)

            let dest = computeBannerFrame(for: currentInfo.frame)
            glideTimer?.invalidate()
            glideTimer = nil
            contentContainer?.setMorphProgress(1.0, cornerRadius: targetCornerRadius, showSnapshot: false)
            animateCalibration(to: dest)
            updateVisibilityForFrontmostApp()
            return
        }

        // If window exists on another Space (not on-screen), temporarily hide without tearing down tracking
        if !currentInfo.isOnscreen {
            trackerPanel.orderOut(nil)
            return
        }

        let moved = !currentInfo.frame.equalTo(lastSettingsFrame ?? .zero)
        if moved {
            // Immediately cancel any calibration ease so dragging tracks 1:1 with zero lag
            calibrationTimer?.invalidate()
            calibrationTimer = nil
            glideTimer?.invalidate()
            glideTimer = nil
            contentContainer?.setMorphProgress(1.0, cornerRadius: targetCornerRadius, showSnapshot: false)

            lastSettingsFrame = currentInfo.frame
            unchangedTickCount = 0

            let dest = computeBannerFrame(for: currentInfo.frame)
            trackerPanel.setFrame(dest, display: true)

            if !isFastPolling {
                startWindowTracking(fast: true)
            }
        } else {
            unchangedTickCount += 1
            if isFastPolling && unchangedTickCount >= 18 {
                startWindowTracking(fast: false)
            }
        }

        updateVisibilityForFrontmostApp()
    }

    private func shouldBeVisibleForFrontmostApp() -> Bool {
        if isPausedForModal {
            return false
        }
        let frontID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let ownID = Bundle.main.bundleIdentifier
        return (frontID == settingsBundleID) || (ownID != nil && frontID == ownID)
    }

    private func updateVisibilityForFrontmostApp() {
        guard isPresented, let trackerPanel = panel else { return }
        if isPausedForModal {
            trackerPanel.orderOut(nil)
            return
        }
        if isDragging {
            return
        }

        if shouldBeVisibleForFrontmostApp() {
            if !trackerPanel.isVisible {
                trackerPanel.orderFrontRegardless()
            }
        } else {
            trackerPanel.orderOut(nil)
        }
    }

    private func startColdStartTimeout() {
        timeoutTask?.cancel()
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.isPresented, self.lastSettingsFrame == nil else { return }
                self.showTimeoutFallback = true
                self.contentContainer?.setTimeoutFallbackVisible(true)
                // Downshift from 60Hz to 8Hz after timeout so we never spin at 60Hz indefinitely.
                self.startWindowTracking(fast: false)
            }
        }
    }

    private func registerWorkspaceObservers() {
        removeWorkspaceObservers()
        let center = NSWorkspace.shared.notificationCenter

        activeAppObserver = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.updateVisibilityForFrontmostApp()
            }
        }

        terminateObserver = center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == "com.apple.systempreferences" else {
                return
            }
            Task { @MainActor in
                self?.dismiss(animated: true) { [weak self] in
                    self?.onReturnTapped?()
                }
            }
        }
    }

    private func removeWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        if let obs = activeAppObserver { center.removeObserver(obs); activeAppObserver = nil }
        if let obs = terminateObserver { center.removeObserver(obs); terminateObserver = nil }
    }

    private func stopTimers() {
        trackingTimer?.invalidate(); trackingTimer = nil
        calibrationTimer?.invalidate(); calibrationTimer = nil
        glideTimer?.invalidate(); glideTimer = nil
    }
}

// MARK: - AppKit Content View (Banner + Snapshot Crossfade + Native NSDraggingSource Row)

@MainActor
private final class TrackerContentHostView: NSView {
    private let bannerContainer = NSView()
    private let snapshotView: NSHostingView<DetachedPermissionRowSnapshot>
    private let backButton = TrackerBackButtonView()
    private let arrowImageView = NSImageView()
    private let instructionLabel = NSTextField(labelWithString: "")
    private let dragRowView: TrackerDragRowNSView
    private let timeoutStack = NSStackView()
    private let reopenButton = NSButton(title: "再次打开", target: nil, action: nil)
    private let closeButton = NSButton(title: "关闭", target: nil, action: nil)

    private let onReopenTapped: () -> Void
    private let onCloseTapped: () -> Void

    init(
        frame: NSRect,
        onReturnTapped: @escaping () -> Void,
        onReopenTapped: @escaping () -> Void,
        onCloseTapped: @escaping () -> Void,
        onDragStateChanged: @escaping (Bool) -> Void,
        onDragDropped: @escaping () -> Void,
        shouldAcceptDrop: @escaping (NSPoint) -> Bool
    ) {
        self.onReopenTapped = onReopenTapped
        self.onCloseTapped = onCloseTapped
        self.snapshotView = NSHostingView(rootView: DetachedPermissionRowSnapshot())
        self.dragRowView = TrackerDragRowNSView(
            onDragStateChanged: onDragStateChanged,
            onDragDropped: onDragDropped,
            shouldAcceptDrop: shouldAcceptDrop
        )
        super.init(frame: frame)

        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerRadius = SnapCatTokens.Radius.trackerBanner
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1

        // Main banner content layer
        bannerContainer.wantsLayer = true
        bannerContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bannerContainer)

        // Snapshot layer (visible only during detach morph-glide crossfade)
        snapshotView.wantsLayer = true
        snapshotView.translatesAutoresizingMaskIntoConstraints = false
        snapshotView.alphaValue = 0
        addSubview(snapshotView)

        backButton.onTap = onReturnTapped
        backButton.translatesAutoresizingMaskIntoConstraints = false
        bannerContainer.addSubview(backButton)

        let arrowConfig = NSImage.SymbolConfiguration(pointSize: 23, weight: .bold)
        arrowImageView.image = NSImage(systemSymbolName: "arrowshape.up.fill", accessibilityDescription: "向上拖入")?.withSymbolConfiguration(arrowConfig)
        arrowImageView.contentTintColor = SnapCatTokens.accentPrimaryNS
        arrowImageView.translatesAutoresizingMaskIntoConstraints = false
        bannerContainer.addSubview(arrowImageView)

        instructionLabel.attributedStringValue = Self.makeInstructionText()
        instructionLabel.lineBreakMode = .byTruncatingTail
        instructionLabel.translatesAutoresizingMaskIntoConstraints = false
        bannerContainer.addSubview(instructionLabel)

        dragRowView.translatesAutoresizingMaskIntoConstraints = false
        bannerContainer.addSubview(dragRowView)

        // Timeout-only fallback actions (hidden normally; shown only if System Settings missing > 3s)
        reopenButton.target = self
        reopenButton.action = #selector(handleReopen)
        reopenButton.bezelStyle = .rounded
        reopenButton.controlSize = .small

        closeButton.target = self
        closeButton.action = #selector(handleClose)
        closeButton.bezelStyle = .rounded
        closeButton.controlSize = .small

        timeoutStack.orientation = .horizontal
        timeoutStack.spacing = 6
        timeoutStack.addArrangedSubview(reopenButton)
        timeoutStack.addArrangedSubview(closeButton)
        timeoutStack.isHidden = true
        timeoutStack.translatesAutoresizingMaskIntoConstraints = false
        bannerContainer.addSubview(timeoutStack)

        NSLayoutConstraint.activate([
            bannerContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            bannerContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            bannerContainer.topAnchor.constraint(equalTo: topAnchor),
            bannerContainer.bottomAnchor.constraint(equalTo: bottomAnchor),

            snapshotView.leadingAnchor.constraint(equalTo: leadingAnchor),
            snapshotView.trailingAnchor.constraint(equalTo: trailingAnchor),
            snapshotView.topAnchor.constraint(equalTo: topAnchor),
            snapshotView.bottomAnchor.constraint(equalTo: bottomAnchor),

            // Top row: upward blue arrow + instruction text aligned above drag row
            arrowImageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 54),
            arrowImageView.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            arrowImageView.widthAnchor.constraint(equalToConstant: 26),
            arrowImageView.heightAnchor.constraint(equalToConstant: 26),

            instructionLabel.leadingAnchor.constraint(equalTo: arrowImageView.trailingAnchor, constant: 8),
            instructionLabel.centerYAnchor.constraint(equalTo: arrowImageView.centerYAnchor),
            instructionLabel.trailingAnchor.constraint(lessThanOrEqualTo: timeoutStack.leadingAnchor, constant: -8),

            timeoutStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            timeoutStack.centerYAnchor.constraint(equalTo: arrowImageView.centerYAnchor),

            // Bottom row: 28×28 back button + 44pt native draggable SnapCat row
            backButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            backButton.centerYAnchor.constraint(equalTo: dragRowView.centerYAnchor),
            backButton.widthAnchor.constraint(equalToConstant: 28),
            backButton.heightAnchor.constraint(equalToConstant: 28),

            dragRowView.leadingAnchor.constraint(equalTo: backButton.trailingAnchor, constant: 10),
            dragRowView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            dragRowView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            dragRowView.heightAnchor.constraint(equalToConstant: 44)
        ])

        refreshAppearanceColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearanceColors()
        instructionLabel.attributedStringValue = Self.makeInstructionText()
        backButton.refreshAppearance()
        dragRowView.refreshAppearance()
    }

    func setMorphProgress(_ progress: Double, cornerRadius: CGFloat, showSnapshot: Bool) {
        layer?.cornerRadius = cornerRadius

        guard showSnapshot else {
            snapshotView.alphaValue = 0
            snapshotView.isHidden = true
            bannerContainer.alphaValue = 1
            snapshotView.layer?.filters = nil
            bannerContainer.layer?.filters = nil
            return
        }

        // Overlapping crossfade tied directly to spring progress:
        // Snapshot: 1 → 0 across [0.0, 0.62], blur 0 → 4pt
        // Banner:   0 → 1 across [0.16, 0.78], blur 4 → 0pt
        // Midpoint ~0.39 keeps both ~53% visible — never an empty slab!
        let snapFadeT = min(max(progress / 0.62, 0.0), 1.0)
        let snapAlpha = 1.0 - snapFadeT
        let bannerFadeT = min(max((progress - 0.16) / 0.62, 0.0), 1.0)

        snapshotView.isHidden = snapAlpha <= 0.01
        snapshotView.alphaValue = snapAlpha
        bannerContainer.alphaValue = bannerFadeT

        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let snapBlur = snapFadeT * 3.5
            let bannerBlur = (1.0 - bannerFadeT) * 3.5
            snapshotView.layer?.filters = Self.makeBlurFilter(radius: snapBlur)
            bannerContainer.layer?.filters = Self.makeBlurFilter(radius: bannerBlur)
        } else {
            snapshotView.layer?.filters = nil
            bannerContainer.layer?.filters = nil
        }
    }

    func setHasDropped(_ dropped: Bool) {
        dragRowView.setDropped(dropped)
    }

    func setTimeoutFallbackVisible(_ visible: Bool) {
        timeoutStack.isHidden = !visible
    }

    private func refreshAppearanceColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = SnapCatTokens.trackerBannerNS.cgColor
            layer?.borderColor = SnapCatTokens.trackerBannerBorderNS.cgColor
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            arrowImageView.contentTintColor = isDark
                ? NSColor(srgbRed: 0x3B / 255.0, green: 0x82 / 255.0, blue: 0xF6 / 255.0, alpha: 1.0)
                : SnapCatTokens.accentPrimaryNS
        }
    }

    private static func makeInstructionText() -> NSAttributedString {
        let result = NSMutableAttributedString()
        let baseFont = NSFont.systemFont(ofSize: 13.5, weight: .regular)
        let boldFont = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        let secondary = SnapCatTokens.secondaryInkNS
        let primary = SnapCatTokens.primaryInkNS

        result.append(NSAttributedString(string: "将 ", attributes: [.font: baseFont, .foregroundColor: secondary]))
        result.append(NSAttributedString(string: "SnapCat", attributes: [.font: boldFont, .foregroundColor: primary]))
        result.append(NSAttributedString(string: " 拖入上方列表以开启", attributes: [.font: baseFont, .foregroundColor: secondary]))
        result.append(NSAttributedString(string: "屏幕录制", attributes: [.font: boldFont, .foregroundColor: primary]))
        return result
    }

    private static func makeBlurFilter(radius: Double) -> [CIFilter]? {
        guard radius > 0.15, let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setDefaults()
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        return [filter]
    }

    @objc private func handleReopen() {
        onReopenTapped()
    }

    @objc private func handleClose() {
        onCloseTapped()
    }
}

/// Circular 28×28 `<` return button on the left of the drag dock.
@MainActor
private final class TrackerBackButtonView: NSView {
    var onTap: (() -> Void)?
    private let iconView = NSImageView()
    private var trackingArea: NSTrackingArea?
    private var isHovered = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 14

        let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        iconView.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "返回")?.withSymbolConfiguration(cfg)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)

        NSLayoutConstraint.activate([
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor, constant: -0.5),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        setAccessibilityRole(.button)
        setAccessibilityLabel("返回并关闭授权助手")
        toolTip = "返回"
        refreshAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func refreshAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = SnapCatTokens.trackerBackButtonNS.cgColor
            iconView.contentTintColor = SnapCatTokens.secondaryInkNS
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        alphaValue = 0.85
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        alphaValue = 1.0
    }

    override func mouseDown(with event: NSEvent) {
        alphaValue = 0.65
    }

    override func mouseUp(with event: NSEvent) {
        alphaValue = isHovered ? 0.85 : 1.0
        let local = convert(event.locationInWindow, from: nil)
        if bounds.contains(local) {
            onTap?()
        }
    }
}

/// Native `NSDraggingSource` row representing `SnapCat` (`Bundle.main.bundleURL as NSURL`).
@MainActor
private final class TrackerDragRowNSView: NSView, NSDraggingSource {
    private let contentStack = NSStackView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "SnapCat")
    private var trackingArea: NSTrackingArea?
    private var mouseDownPoint: NSPoint?
    private var isDragging = false
    private var isHovered = false
    private var hasDropped = false

    private let onDragStateChanged: (Bool) -> Void
    private let onDragDropped: () -> Void
    private let shouldAcceptDrop: (NSPoint) -> Bool

    init(
        onDragStateChanged: @escaping (Bool) -> Void,
        onDragDropped: @escaping () -> Void,
        shouldAcceptDrop: @escaping (NSPoint) -> Bool
    ) {
        self.onDragStateChanged = onDragStateChanged
        self.onDragDropped = onDragDropped
        self.shouldAcceptDrop = shouldAcceptDrop
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1

        // 30×30 cropped Logo A icon
        iconView.image = SnapCatBrandIcon.makeRoundedIcon(size: 30, cornerRadius: 7)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 30),
            iconView.heightAnchor.constraint(equalToConstant: 30)
        ])

        titleLabel.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        contentStack.orientation = .horizontal
        contentStack.alignment = .centerY
        contentStack.spacing = 10
        contentStack.addArrangedSubview(iconView)
        contentStack.addArrangedSubview(titleLabel)
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentStack)

        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10)
        ])

        setAccessibilityRole(.image)
        setAccessibilityLabel("SnapCat 应用拖拽条目，拖入上方列表开启屏幕录制")
        refreshAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setDropped(_ dropped: Bool) {
        hasDropped = dropped
        alphaValue = dropped ? 0.65 : 1.0
        refreshAppearance()
    }

    func refreshAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = SnapCatTokens.trackerDragRowNS.cgColor
            layer?.borderColor = (isHovered && !hasDropped
                ? SnapCatTokens.accentPrimaryNS.withAlphaComponent(0.55)
                : SnapCatTokens.trackerDragRowBorderNS).cgColor
            titleLabel.textColor = SnapCatTokens.primaryInkNS
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways],
            owner: self
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func cursorUpdate(with event: NSEvent) {
        if hasDropped {
            NSCursor.arrow.set()
        } else if isDragging {
            NSCursor.closedHand.set()
        } else {
            NSCursor.openHand.set()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard !hasDropped else { return }
        isHovered = true
        refreshAppearance()
        animateLift(up: true)
        NSCursor.openHand.set()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refreshAppearance()
        animateLift(up: false)
    }

    override func mouseDown(with event: NSEvent) {
        guard !hasDropped else { return }
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard !hasDropped, !isDragging, let downPoint = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        let dist = hypot(current.x - downPoint.x, current.y - downPoint.y)
        guard dist >= 3.0 else { return }

        beginBundleDrag(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
        if isHovered && !hasDropped {
            NSCursor.openHand.set()
        }
    }

    private func beginBundleDrag(with event: NSEvent) {
        isDragging = true
        onDragStateChanged(true)

        let appURL = Bundle.main.bundleURL as NSURL
        let item = NSDraggingItem(pasteboardWriter: appURL)

        let previewImage = renderDragPreviewImage()
        let previewFrame = NSRect(
            x: (bounds.width - previewImage.size.width) / 2,
            y: (bounds.height - previewImage.size.height) / 2,
            width: previewImage.size.width,
            height: previewImage.size.height
        )
        item.setDraggingFrame(previewFrame, contents: previewImage)

        // Leave an empty slot while dragging (DESIGN.md Section 4)
        contentStack.isHidden = true

        beginDraggingSession(with: [item], event: event, source: self)
    }

    private func renderDragPreviewImage() -> NSImage {
        let size = NSSize(width: min(bounds.width, 220), height: bounds.height)
        let image = NSImage(size: size)
        image.lockFocus()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let rect = NSRect(origin: .zero, size: size)
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
            SnapCatTokens.trackerDragRowNS.setFill()
            path.fill()
            SnapCatTokens.trackerDragRowBorderNS.setStroke()
            path.lineWidth = 1
            path.stroke()

            if let icon = SnapCatBrandIcon.makeRoundedIcon(size: 30, cornerRadius: 7) {
                icon.draw(in: NSRect(x: 10, y: (size.height - 30) / 2, width: 30, height: 30))
            }

            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 14, weight: .semibold),
                .foregroundColor: SnapCatTokens.primaryInkNS
            ]
            let textSize = ("SnapCat" as NSString).size(withAttributes: attrs)
            ("SnapCat" as NSString).draw(
                at: NSPoint(x: 50, y: (size.height - textSize.height) / 2),
                withAttributes: attrs
            )
        }
        image.unlockFocus()
        return image
    }

    private func animateLift(up: Bool) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            self.layer?.transform = up
                ? CATransform3DMakeTranslation(0, 2, 0)
                : CATransform3DIdentity
        }
    }

    // MARK: - NSDraggingSource

    nonisolated func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        .copy
    }

    nonisolated func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        Task { @MainActor in
            self.isDragging = false
            self.mouseDownPoint = nil
            self.contentStack.isHidden = false
            self.onDragStateChanged(false)
            if operation != [] && self.shouldAcceptDrop(screenPoint) {
                self.hasDropped = true
                self.refreshAppearance()
                self.onDragDropped()
            } else {
                // Dropped onto Finder or outside System Settings' right list — stay draggable!
                self.hasDropped = false
                self.refreshAppearance()
            }
        }
    }
}

/// Visual-only snapshot of the detached Screen Recording permission row used during crossfade.
private struct DetachedPermissionRowSnapshot: View {
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "display")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(SnapCatTokens.secondaryInk)
                .frame(width: 24, height: 24)

            Text("屏幕与系统音频录制")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(SnapCatTokens.primaryInk)

            Spacer(minLength: 8)

            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(SnapCatTokens.warningAmber)
                Text("未授权")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(SnapCatTokens.warningText)
            }

            Text("去授权")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.white)
                .frame(minWidth: 70)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: SnapCatTokens.Radius.button, style: .continuous)
                        .fill(SnapCatTokens.accentPrimary)
                )
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SnapCatTokens.groupSurface)
    }
}
