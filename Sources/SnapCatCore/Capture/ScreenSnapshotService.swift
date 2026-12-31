import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

/// Captures full-resolution frozen display snapshots via ScreenCaptureKit and discovers
/// visible on-screen windows in front-to-back Z-order for hover snapping.
public struct ScreenSnapshotService: Sendable {
    public init() {}

    /// Captures full Retina physical-resolution frozen images of every online display,
    /// excluding windows owned by `excludingPID` (SnapCat itself by default).
    public func captureAllDisplays(
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) async throws -> [DisplaySnapshot] {
        let shareableContent: SCShareableContent
        do {
            shareableContent = try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: true
            )
        } catch let error as SCStreamError where error.code == .userDeclined {
            throw ScreenshotError.permissionDenied
        } catch {
            let nsError = error as NSError
            if nsError.domain == SCStreamErrorDomain && nsError.code == SCStreamError.userDeclined.rawValue {
                throw ScreenshotError.permissionDenied
            }
            throw ScreenshotError.captureFailed(error.localizedDescription)
        }

        let screenMetrics = await MainActor.run { () -> [CGDirectDisplayID: DisplayMetrics] in
            var map: [CGDirectDisplayID: DisplayMetrics] = [:]
            for screen in NSScreen.screens {
                if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                    let displayID = CGDirectDisplayID(number.uint32Value)
                    map[displayID] = DisplayMetrics(
                        frame: screen.frame,
                        scaleFactor: max(1, screen.backingScaleFactor)
                    )
                }
            }
            return map
        }

        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        let excludedWindows = shareableContent.windows.filter { window in
            window.owningApplication?.processID == excludingPID
        }

        var snapshots: [DisplaySnapshot] = []
        snapshots.reserveCapacity(shareableContent.displays.count)

        for display in shareableContent.displays {
            let metrics = screenMetrics[display.displayID] ?? fallbackMetrics(
                for: display,
                primaryHeight: primaryHeight
            )

            let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)
            let config = SCStreamConfiguration()
            config.width = max(1, Int((metrics.frame.width * metrics.scaleFactor).rounded()))
            config.height = max(1, Int((metrics.frame.height * metrics.scaleFactor).rounded()))
            config.showsCursor = false
            config.ignoreShadowsDisplay = false
            config.capturesAudio = false

            do {
                let image = try await SCScreenshotManager.captureImage(
                    contentFilter: filter,
                    configuration: config
                )
                snapshots.append(
                    DisplaySnapshot(
                        displayID: display.displayID,
                        frame: metrics.frame,
                        scaleFactor: metrics.scaleFactor,
                        image: image
                    )
                )
            } catch let error as SCStreamError where error.code == .userDeclined {
                throw ScreenshotError.permissionDenied
            } catch {
                throw ScreenshotError.captureFailed(error.localizedDescription)
            }
        }

        return snapshots
    }

    /// Returns visible windows in front-to-back order, optionally including menu bars for screenshots.
    public func discoverVisibleWindows(
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        includeMenuBar: Bool = false
    ) -> [WindowCandidate] {
        guard let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }

        return Self.parseWindowCandidates(
            from: infoList, primaryDisplayHeight: CGDisplayBounds(CGMainDisplayID()).height,
            excludingPID: excludingPID, includeMenuBar: includeMenuBar
        )
    }

    static func parseWindowCandidates(
        from infoList: [[String: Any]], primaryDisplayHeight: CGFloat, excludingPID: pid_t, includeMenuBar: Bool
    ) -> [WindowCandidate] {
        var candidates: [WindowCandidate] = []
        candidates.reserveCapacity(infoList.count)

        let menuLayer = Int(CGWindowLevelForKey(.mainMenuWindow))
        for info in infoList {
            guard let layer = info[kCGWindowLayer as String] as? Int,
                  layer == 0 || (includeMenuBar && layer == menuLayer) else { continue }
            guard let ownerPIDNumber = info[kCGWindowOwnerPID as String] as? NSNumber else {
                continue
            }
            let ownerPID = pid_t(ownerPIDNumber.int32Value)
            if ownerPID == excludingPID {
                continue
            }
            if let isOnscreen = info[kCGWindowIsOnscreen as String] as? Bool, !isOnscreen {
                continue
            }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha > 0 else {
                continue
            }
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let cgBounds = CGRect(dictionaryRepresentation: boundsDict) else { continue }
            if layer == menuLayer {
                guard cgBounds.width >= 100, (16...64).contains(cgBounds.height) else { continue }
            } else {
                guard cgBounds.width >= 32, cgBounds.height >= 32 else { continue }
            }
            guard let windowNumber = info[kCGWindowNumber as String] as? NSNumber else {
                continue
            }

            let appKitFrame = SelectionGeometry.appKitRect(
                fromCGGlobalRect: cgBounds,
                primaryDisplayHeight: primaryDisplayHeight
            )
            let ownerName = (info[kCGWindowOwnerName as String] as? String) ?? ""
            let title = (info[kCGWindowName as String] as? String) ?? ""

            candidates.append(
                WindowCandidate(
                    windowID: CGWindowID(windowNumber.uint32Value),
                    ownerPID: ownerPID,
                    ownerName: ownerName,
                    title: title,
                    frame: appKitFrame,
                    zIndex: candidates.count
                )
            )
        }

        return candidates
    }

    private func fallbackMetrics(
        for display: SCDisplay,
        primaryHeight: CGFloat
    ) -> DisplayMetrics {
        let cgBounds = CGDisplayBounds(display.displayID)
        let appKitFrame = SelectionGeometry.appKitRect(
            fromCGGlobalRect: cgBounds,
            primaryDisplayHeight: primaryHeight
        )
        let scaleFactor: CGFloat
        if let mode = CGDisplayCopyDisplayMode(display.displayID), mode.width > 0 {
            scaleFactor = max(1, CGFloat(mode.pixelWidth) / CGFloat(mode.width))
        } else {
            scaleFactor = 1
        }
        return DisplayMetrics(frame: appKitFrame, scaleFactor: scaleFactor)
    }

    private struct DisplayMetrics: Sendable {
        let frame: CGRect
        let scaleFactor: CGFloat
    }
}
