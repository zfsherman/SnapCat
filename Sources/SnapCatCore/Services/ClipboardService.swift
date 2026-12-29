import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Writes lossless PNG + TIFF images and file URL references to an `NSPasteboard`.
public enum ClipboardService {
    /// Copies `cgImage` to `pasteboard` as both lossless PNG and TIFF.
    /// Throws `ScreenshotError.clipboardWriteFailed` if encoding or writing fails.
    public static func copyImage(
        _ cgImage: CGImage,
        to pasteboard: NSPasteboard = .general
    ) throws {
        guard let png = pngData(from: cgImage), !png.isEmpty,
              let tiff = tiffData(from: cgImage), !tiff.isEmpty else {
            throw ScreenshotError.clipboardWriteFailed
        }

        pasteboard.clearContents()

        let item = NSPasteboardItem()
        guard item.setData(png, forType: .png),
              item.setData(tiff, forType: .tiff),
              pasteboard.writeObjects([item]) else {
            throw ScreenshotError.clipboardWriteFailed
        }
    }

    /// Copies a file URL reference to `pasteboard` (e.g. for recent recording menu items).
    /// Throws `ScreenshotError.clipboardWriteFailed` if writing fails.
    public static func copyFileURL(
        _ url: URL,
        to pasteboard: NSPasteboard = .general
    ) throws {
        pasteboard.clearContents()
        guard pasteboard.writeObjects([url as NSURL]) else {
            throw ScreenshotError.clipboardWriteFailed
        }
    }

    /// Encodes a `CGImage` into lossless PNG data.
    public static func pngData(from cgImage: CGImage) -> Data? {
        encode(cgImage, type: .png)
    }

    /// Encodes a `CGImage` into TIFF data.
    public static func tiffData(from cgImage: CGImage) -> Data? {
        encode(cgImage, type: .tiff)
    }

    private static func encode(_ cgImage: CGImage, type: UTType) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData,
            type.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return data as Data
    }
}
