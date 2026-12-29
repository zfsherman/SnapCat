import Foundation
import Observation

/// Persistent store for app settings, saved-file capture history, and one-shot permission handoff.
@MainActor
@Observable
public final class SettingsStore {
    public static let defaultMaxRecentCaptures = 20

    public private(set) var settings: AppSettings
    public private(set) var recentCaptures: [RecentCaptureItem]

    /// Invoked whenever missing files are automatically pruned from `recentCaptures`.
    @ObservationIgnored
    public var onRecentCapturesPruned: (([RecentCaptureItem]) -> Void)?

    @ObservationIgnored
    private let userDefaults: UserDefaults
    @ObservationIgnored
    private let fileManager: FileManager
    @ObservationIgnored
    private let maxRecentCaptures: Int
    @ObservationIgnored
    private let settingsKey: String
    @ObservationIgnored
    private let recentCapturesKey: String
    @ObservationIgnored
    private let handoffKey: String
    @ObservationIgnored
    private let encoder: JSONEncoder
    @ObservationIgnored
    private let decoder: JSONDecoder

    public init(
        userDefaults: UserDefaults = .standard,
        fileManager: FileManager = .default,
        maxRecentCaptures: Int = SettingsStore.defaultMaxRecentCaptures,
        keyPrefix: String = "com.snapcat."
    ) {
        self.userDefaults = userDefaults
        self.fileManager = fileManager
        self.maxRecentCaptures = max(1, maxRecentCaptures)
        self.settingsKey = "\(keyPrefix)settings"
        self.recentCapturesKey = "\(keyPrefix)recentCaptures"
        self.handoffKey = "\(keyPrefix)pendingPermissionHandoff"

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder

        self.settings = Self.loadValue(AppSettings.self, key: settingsKey, from: userDefaults, decoder: decoder) ?? AppSettings()
        let storedCaptures = Self.loadValue([RecentCaptureItem].self, key: recentCapturesKey, from: userDefaults, decoder: decoder) ?? []
        self.recentCaptures = Self.filterExistingAndTrim(storedCaptures, fileManager: fileManager, limit: max(1, maxRecentCaptures))

        if recentCaptures.count != storedCaptures.count {
            persist(recentCaptures, forKey: recentCapturesKey)
        }
    }

    // MARK: - AppSettings

    public func saveSettings(_ newSettings: AppSettings) {
        settings = newSettings
        persist(newSettings, forKey: settingsKey)
    }

    public func updateSettings(_ mutate: (inout AppSettings) -> Void) {
        var updated = settings
        mutate(&updated)
        saveSettings(updated)
    }

    public func resetHotkeysToDefault() {
        updateSettings {
            $0.screenshotHotkey = .defaultScreenshot
            $0.recordingHotkey = .defaultRecording
        }
    }

    // MARK: - Recent Captures

    /// Records a capture ONLY when the exported PNG/MP4 file exists on disk.
    /// Clipboard-only captures are never recorded here.
    @discardableResult
    public func recordSavedCapture(
        kind: CaptureKind,
        fileURL: URL,
        pixelSize: PixelSize,
        durationSeconds: TimeInterval? = nil,
        createdAt: Date = Date()
    ) -> RecentCaptureItem? {
        let standardized = fileURL.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: standardized.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            return nil
        }

        let fileSizeBytes: Int64
        if let attributes = try? fileManager.attributesOfItem(atPath: standardized.path),
           let size = attributes[.size] as? NSNumber {
            fileSizeBytes = size.int64Value
        } else {
            fileSizeBytes = 0
        }

        let item = RecentCaptureItem(
            kind: kind,
            createdAt: createdAt,
            fileURL: standardized,
            fileSizeBytes: fileSizeBytes,
            pixelSize: pixelSize,
            durationSeconds: durationSeconds
        )

        var updated = recentCaptures.filter { $0.fileURL.standardizedFileURL != standardized }
        updated.insert(item, at: 0)
        let pruned = pruneAndTrim(updated, notify: true)
        recentCaptures = pruned
        persist(pruned, forKey: recentCapturesKey)
        return item
    }

    /// Reads `recentCaptures` from persistence, removing entries whose files no longer exist.
    @discardableResult
    public func reloadRecentCaptures() -> [RecentCaptureItem] {
        let stored = Self.loadValue([RecentCaptureItem].self, key: recentCapturesKey, from: userDefaults, decoder: decoder) ?? []
        let filtered = pruneAndTrim(stored, notify: true)
        recentCaptures = filtered
        if filtered.count != stored.count {
            persist(filtered, forKey: recentCapturesKey)
        }
        return filtered
    }

    /// Removes entries whose files are no longer on disk and returns the removed items.
    @discardableResult
    public func pruneMissingRecentCaptures() -> [RecentCaptureItem] {
        var existing: [RecentCaptureItem] = []
        var removed: [RecentCaptureItem] = []
        for item in recentCaptures {
            if fileExistsAsRegularFile(at: item.fileURL) {
                existing.append(item)
            } else {
                removed.append(item)
            }
        }
        if !removed.isEmpty {
            recentCaptures = existing
            persist(existing, forKey: recentCapturesKey)
            onRecentCapturesPruned?(removed)
        }
        return removed
    }

    public func removeRecentCapture(id: UUID) {
        let updated = recentCaptures.filter { $0.id != id }
        guard updated.count != recentCaptures.count else { return }
        recentCaptures = updated
        persist(updated, forKey: recentCapturesKey)
    }

    public func clearRecentCaptures() {
        recentCaptures = []
        userDefaults.removeObject(forKey: recentCapturesKey)
    }

    // MARK: - One-Shot Permission Handoff

    public func savePermissionHandoff(_ handoff: PendingPermissionHandoff) {
        persist(handoff, forKey: handoffKey)
    }

    public func peekPermissionHandoff() -> PendingPermissionHandoff? {
        Self.loadValue(PendingPermissionHandoff.self, key: handoffKey, from: userDefaults, decoder: decoder)
    }

    public func consumePermissionHandoff() -> PendingPermissionHandoff? {
        guard let handoff = peekPermissionHandoff() else {
            return nil
        }
        clearPermissionHandoff()
        return handoff
    }

    public func clearPermissionHandoff() {
        userDefaults.removeObject(forKey: handoffKey)
    }

    // MARK: - Private

    private func pruneAndTrim(_ items: [RecentCaptureItem], notify: Bool) -> [RecentCaptureItem] {
        var existing: [RecentCaptureItem] = []
        var removed: [RecentCaptureItem] = []
        for item in items {
            if fileExistsAsRegularFile(at: item.fileURL) {
                existing.append(item)
            } else {
                removed.append(item)
            }
        }
        let trimmed = Array(existing.prefix(maxRecentCaptures))
        if notify, !removed.isEmpty {
            onRecentCapturesPruned?(removed)
        }
        return trimmed
    }

    private func fileExistsAsRegularFile(at url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: url.standardizedFileURL.path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
    }

    private func persist<T: Encodable>(_ value: T, forKey key: String) {
        guard let data = try? encoder.encode(value) else { return }
        userDefaults.set(data, forKey: key)
    }

    private static func loadValue<T: Decodable>(
        _ type: T.Type,
        key: String,
        from userDefaults: UserDefaults,
        decoder: JSONDecoder
    ) -> T? {
        guard let data = userDefaults.data(forKey: key) else { return nil }
        return try? decoder.decode(type, from: data)
    }

    private static func filterExistingAndTrim(
        _ items: [RecentCaptureItem],
        fileManager: FileManager,
        limit: Int
    ) -> [RecentCaptureItem] {
        var existing: [RecentCaptureItem] = []
        existing.reserveCapacity(min(items.count, limit))
        for item in items {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: item.fileURL.standardizedFileURL.path, isDirectory: &isDirectory),
               !isDirectory.boolValue {
                existing.append(item)
                if existing.count == limit {
                    break
                }
            }
        }
        return existing
    }
}
