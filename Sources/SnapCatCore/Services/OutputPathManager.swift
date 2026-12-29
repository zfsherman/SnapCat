import Darwin
import Foundation

/// Manages output directory creation, collision-safe filenames, and compact display paths.
public enum OutputPathManager {
    private static let folderDisplayNames: [String: String] = [
        "Downloads": "下载",
        "Desktop": "桌面",
        "Documents": "文稿",
        "Pictures": "图片",
        "Movies": "影片",
        "Music": "音乐"
    ]

    /// Returns the default SnapCat output directory: `~/Downloads/SnapCat`.
    public static func defaultDirectoryURL(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory
            .appendingPathComponent("Downloads", isDirectory: true)
            .appendingPathComponent("SnapCat", isDirectory: true)
    }

    /// Ensures `directory` exists as a directory and is genuinely writable.
    /// Throws `RecordingError.outputDirectoryNotWritable` if creation or probing fails.
    public static func ensureDirectoryExists(
        at directory: URL,
        fileManager: FileManager = .default
    ) throws {
        let standardized = directory.standardizedFileURL
        var isDirectory: ObjCBool = false

        if fileManager.fileExists(atPath: standardized.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw RecordingError.outputDirectoryNotWritable(standardized)
            }
        } else {
            do {
                try fileManager.createDirectory(
                    at: standardized,
                    withIntermediateDirectories: true
                )
            } catch {
                throw RecordingError.outputDirectoryNotWritable(standardized)
            }
        }

        guard fileManager.isWritableFile(atPath: standardized.path) else {
            throw RecordingError.outputDirectoryNotWritable(standardized)
        }

        let probeURL = standardized.appendingPathComponent(
            ".snapcat-write-probe-\(UUID().uuidString)",
            isDirectory: false
        )
        do {
            try Data().write(to: probeURL, options: .atomic)
            try? fileManager.removeItem(at: probeURL)
        } catch {
            try? fileManager.removeItem(at: probeURL)
            throw RecordingError.outputDirectoryNotWritable(standardized)
        }
    }

    /// Builds a collision-free MP4 filename in `directory`:
    /// `SnapCat_YYYY-MM-DD_HH-mm-ss.mp4`, incrementing `_2`, `_3`, ... if already present.
    public static func makeRecordingFileURL(
        in directory: URL,
        now: Date = Date(),
        timeZone: TimeZone = .current,
        fileManager: FileManager = .default
    ) -> URL {
        makeUniqueFileURL(
            in: directory,
            fileExtension: "mp4",
            now: now,
            timeZone: timeZone,
            fileManager: fileManager
        )
    }

    /// Builds a collision-free PNG filename in `directory`:
    /// `SnapCat_YYYY-MM-DD_HH-mm-ss.png`, incrementing `_2`, `_3`, ... if already present.
    public static func makeScreenshotFileURL(
        in directory: URL,
        now: Date = Date(),
        timeZone: TimeZone = .current,
        fileManager: FileManager = .default
    ) -> URL {
        makeUniqueFileURL(
            in: directory,
            fileExtension: "png",
            now: now,
            timeZone: timeZone,
            fileManager: fileManager
        )
    }

    /// Atomically reserves a unique file URL in `directory` using `O_CREAT | O_EXCL` so concurrent
    /// callers targeting the same timestamp never overwrite or collide with each other.
    public static func reserveUniqueFileURL(
        in directory: URL,
        now: Date = Date(),
        prefix: String = "SnapCat",
        fileExtension: String,
        timeZone: TimeZone = .current,
        fileManager: FileManager = .default
    ) throws -> URL {
        let standardized = directory.standardizedFileURL
        try ensureDirectoryExists(at: standardized, fileManager: fileManager)

        let timestamp = formattedTimestamp(from: now, timeZone: timeZone)
        let baseName = "\(prefix)_\(timestamp)"
        let maxAttempts = 10_000

        for attempt in 1...maxAttempts {
            let fileName = attempt == 1
                ? "\(baseName).\(fileExtension)"
                : "\(baseName)_\(attempt).\(fileExtension)"
            let candidate = standardized.appendingPathComponent(fileName, isDirectory: false)
            let fd = Darwin.open(candidate.path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
            if fd >= 0 {
                Darwin.close(fd)
                return candidate
            }
            if errno == EEXIST {
                continue
            }
            throw RecordingError.outputDirectoryNotWritable(standardized)
        }

        throw RecordingError.outputDirectoryNotWritable(standardized)
    }

    /// Atomically writes `data` to a unique non-existing file in `directory` using
    /// `.withoutOverwriting`, incrementing `_2`, `_3`, ... on collision.
    @discardableResult
    public static func writeExclusively(
        data: Data,
        in directory: URL,
        prefix: String = "SnapCat",
        fileExtension: String,
        now: Date = Date(),
        timeZone: TimeZone = .current,
        fileManager: FileManager = .default
    ) throws -> URL {
        let standardized = directory.standardizedFileURL
        try ensureDirectoryExists(at: standardized, fileManager: fileManager)

        let timestamp = formattedTimestamp(from: now, timeZone: timeZone)
        let baseName = "\(prefix)_\(timestamp)"
        let maxAttempts = 10_000

        for attempt in 1...maxAttempts {
            let fileName = attempt == 1
                ? "\(baseName).\(fileExtension)"
                : "\(baseName)_\(attempt).\(fileExtension)"
            let candidate = standardized.appendingPathComponent(fileName, isDirectory: false)
            do {
                try data.write(to: candidate, options: .withoutOverwriting)
                return candidate
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST) {
                continue
            }
        }

        throw RecordingError.outputDirectoryNotWritable(standardized)
    }

    /// Formats a directory URL as a localized breadcrumb (e.g. `下载 › SnapCat`).
    public static func localizedBreadcrumb(
        for url: URL,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String {
        displayComponents(for: url, homeDirectory: homeDirectory).joined(separator: " › ")
    }

    /// Formats a directory URL as a compact slash-separated path (e.g. `下载/SnapCat`).
    public static func compactDisplayPath(
        for url: URL,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String {
        let components = displayComponents(for: url, homeDirectory: homeDirectory)
        guard !components.isEmpty else {
            return url.standardizedFileURL.path
        }
        return components.joined(separator: "/")
    }

    // MARK: - Private

    private static func makeUniqueFileURL(
        in directory: URL,
        fileExtension: String,
        now: Date,
        timeZone: TimeZone,
        fileManager: FileManager
    ) -> URL {
        let timestamp = formattedTimestamp(from: now, timeZone: timeZone)
        let baseName = "SnapCat_\(timestamp)"
        let primaryURL = directory.appendingPathComponent("\(baseName).\(fileExtension)", isDirectory: false)
        if !fileManager.fileExists(atPath: primaryURL.path) {
            return primaryURL
        }

        var suffix = 2
        while true {
            let candidate = directory.appendingPathComponent(
                "\(baseName)_\(suffix).\(fileExtension)",
                isDirectory: false
            )
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            suffix += 1
        }
    }

    private static func formattedTimestamp(from date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: date
        )
        return String(
            format: "%04d-%02d-%02d_%02d-%02d-%02d",
            components.year ?? 1970,
            components.month ?? 1,
            components.day ?? 1,
            components.hour ?? 0,
            components.minute ?? 0,
            components.second ?? 0
        )
    }

    private static func displayComponents(for url: URL, homeDirectory: URL) -> [String] {
        let standardized = url.standardizedFileURL
        let homeStandardized = homeDirectory.standardizedFileURL
        let pathComponents = standardized.pathComponents.filter { $0 != "/" }
        let homeComponents = homeStandardized.pathComponents.filter { $0 != "/" }

        if pathComponents.count >= homeComponents.count,
           Array(pathComponents.prefix(homeComponents.count)) == homeComponents {
            let relative = Array(pathComponents.dropFirst(homeComponents.count))
            guard let first = relative.first else {
                return ["~"]
            }
            if let localizedFirst = folderDisplayNames[first] {
                return [localizedFirst] + relative.dropFirst()
            }
            return ["~"] + relative
        }

        return pathComponents.isEmpty ? ["/"] : pathComponents
    }
}
