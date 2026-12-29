import Carbon
import Foundation
import os

/// Carbon-based global hotkey registration for screenshot and recording actions.
/// Does not require Accessibility permission.
@MainActor
public final class GlobalHotkeyManager {
    /// Four-character signature `'SNCT'`.
    nonisolated public static let signature: OSType = 0x534E_4354

    /// Abstracts Carbon hotkey calls so unit tests can verify conflict & rollback logic
    /// without grabbing real system hotkeys.
    public struct Backend {
        public var register: (UInt32, UInt32, UInt32) -> OSStatus
        public var unregister: @MainActor @Sendable (UInt32) -> Void
        public var ensureEventHandlerInstalled: () -> OSStatus

        public init(
            register: @escaping (UInt32, UInt32, UInt32) -> OSStatus,
            unregister: @escaping @MainActor @Sendable (UInt32) -> Void,
            ensureEventHandlerInstalled: @escaping () -> OSStatus
        ) {
            self.register = register
            self.unregister = unregister
            self.ensureEventHandlerInstalled = ensureEventHandlerInstalled
        }
    }

    public var onHotkeyTriggered: (@MainActor (CaptureKind) -> Void)?

    nonisolated internal let instanceID: UInt32
    private let backend: Backend
    nonisolated private let unregisterOnDeinit: @MainActor @Sendable (UInt32) -> Void
    nonisolated private let activeEncodedIDs = OSAllocatedUnfairLock<Set<UInt32>>(initialState: [])
    private var bindings: [CaptureKind: HotkeyBinding] = [:]

    private static var nextInstanceID: UInt32 = 1
    private static var sharedEventHandler: EventHandlerRef?
    private static var activeHandles: [UInt32: EventHotKeyRef] = [:]
    private static var instanceRegistry: [UInt32: WeakManager] = [:]

    private struct WeakManager {
        weak var value: GlobalHotkeyManager?
    }

    public init() {
        let id = Self.allocateInstanceID()
        let carbonUnregister: @MainActor @Sendable (UInt32) -> Void = { encodedID in
            if let ref = GlobalHotkeyManager.activeHandles.removeValue(forKey: encodedID) {
                UnregisterEventHotKey(ref)
            }
        }
        self.instanceID = id
        self.unregisterOnDeinit = carbonUnregister
        self.backend = Backend(
            register: { encodedID, keyCode, carbonMods in
                var hotKeyRef: EventHotKeyRef?
                let hotKeyID = EventHotKeyID(signature: GlobalHotkeyManager.signature, id: encodedID)
                let status = RegisterEventHotKey(
                    keyCode,
                    carbonMods,
                    hotKeyID,
                    GetApplicationEventTarget(),
                    0,
                    &hotKeyRef
                )
                if status == noErr, let hotKeyRef {
                    GlobalHotkeyManager.activeHandles[encodedID] = hotKeyRef
                }
                return status
            },
            unregister: carbonUnregister,
            ensureEventHandlerInstalled: {
                GlobalHotkeyManager.installSharedCarbonEventHandlerIfNeeded()
            }
        )
        Self.instanceRegistry[id] = WeakManager(value: self)
    }

    /// Creates a manager backed by an injectable registration implementation (for unit tests).
    public init(backend: Backend) {
        self.instanceID = Self.allocateInstanceID()
        self.unregisterOnDeinit = backend.unregister
        self.backend = backend
        Self.instanceRegistry[self.instanceID] = WeakManager(value: self)
    }

    deinit {
        let id = instanceID
        let remaining = activeEncodedIDs.withLock { current -> [UInt32] in
            let ids = Array(current)
            current.removeAll()
            return ids
        }
        let unregister = unregisterOnDeinit
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                GlobalHotkeyManager.cleanupSharedInstance(instanceID: id)
                for encodedID in remaining {
                    unregister(encodedID)
                }
            }
        } else {
            Task { @MainActor in
                GlobalHotkeyManager.cleanupSharedInstance(instanceID: id)
                for encodedID in remaining {
                    unregister(encodedID)
                }
            }
        }
    }

    // MARK: - Pure Helpers

    /// Converts platform-independent `KeyModifiers` into a Carbon modifier bitmask.
    public static func carbonModifiers(from modifiers: KeyModifiers) -> UInt32 {
        var mask: UInt32 = 0
        if modifiers.contains(.command) { mask |= UInt32(cmdKey) }
        if modifiers.contains(.shift) { mask |= UInt32(shiftKey) }
        if modifiers.contains(.option) { mask |= UInt32(optionKey) }
        if modifiers.contains(.control) { mask |= UInt32(controlKey) }
        return mask
    }

    /// Returns `true` when two hotkey bindings map to the exact same key and modifiers.
    public static func hasConflict(_ lhs: HotkeyBinding, _ rhs: HotkeyBinding) -> Bool {
        lhs.keyCode == rhs.keyCode && lhs.modifiers == rhs.modifiers
    }

    // MARK: - Registration

    public func binding(for action: CaptureKind) -> HotkeyBinding? {
        bindings[action]
    }

    public var registeredBindings: [CaptureKind: HotkeyBinding] {
        bindings
    }

    /// Registers or updates the hotkey for `action`.
    /// On conflict with the other action or registration failure, the previous binding is restored
    /// and this method returns `false`.
    @discardableResult
    public func register(_ binding: HotkeyBinding, for action: CaptureKind) -> Bool {
        let otherAction: CaptureKind = (action == .screenshot) ? .recording : .screenshot
        if let otherBinding = bindings[otherAction], Self.hasConflict(binding, otherBinding) {
            return false
        }

        if let current = bindings[action], Self.hasConflict(current, binding) {
            Self.instanceRegistry[instanceID] = WeakManager(value: self)
            return true
        }

        guard backend.ensureEventHandlerInstalled() == noErr else {
            return false
        }

        let encodedID = Self.encodeID(instanceID: instanceID, action: action)
        let previousBinding = bindings[action]

        if previousBinding != nil {
            backend.unregister(encodedID)
            activeEncodedIDs.withLock { _ = $0.remove(encodedID) }
        }

        let carbonMods = Self.carbonModifiers(from: binding.modifiers)
        let status = backend.register(encodedID, binding.keyCode, carbonMods)

        if status == noErr {
            bindings[action] = binding
            activeEncodedIDs.withLock { _ = $0.insert(encodedID) }
            Self.instanceRegistry[instanceID] = WeakManager(value: self)
            return true
        }

        // Rollback to previous binding when registration fails.
        if let previousBinding {
            let previousMods = Self.carbonModifiers(from: previousBinding.modifiers)
            if backend.register(encodedID, previousBinding.keyCode, previousMods) == noErr {
                bindings[action] = previousBinding
                activeEncodedIDs.withLock { _ = $0.insert(encodedID) }
                Self.instanceRegistry[instanceID] = WeakManager(value: self)
            } else {
                bindings.removeValue(forKey: action)
                activeEncodedIDs.withLock { _ = $0.remove(encodedID) }
            }
        } else {
            bindings.removeValue(forKey: action)
            activeEncodedIDs.withLock { _ = $0.remove(encodedID) }
        }
        return false
    }

    /// Unregisters the hotkey bound to `action`.
    public func unregister(_ action: CaptureKind) {
        guard bindings.removeValue(forKey: action) != nil else { return }
        let encodedID = Self.encodeID(instanceID: instanceID, action: action)
        backend.unregister(encodedID)
        activeEncodedIDs.withLock { _ = $0.remove(encodedID) }
        if bindings.isEmpty {
            Self.instanceRegistry.removeValue(forKey: instanceID)
        }
    }

    /// Unregisters all hotkeys owned by this manager.
    public func unregisterAll() {
        for action in Array(bindings.keys) {
            let encodedID = Self.encodeID(instanceID: instanceID, action: action)
            backend.unregister(encodedID)
            activeEncodedIDs.withLock { _ = $0.remove(encodedID) }
        }
        bindings.removeAll()
        Self.instanceRegistry.removeValue(forKey: instanceID)
    }

    /// Triggers the callback for `action` (used by the Carbon event handler and unit tests).
    public func handleHotkeyAction(_ action: CaptureKind) {
        guard bindings[action] != nil else { return }
        onHotkeyTriggered?(action)
    }

    // MARK: - Internal / Test Helpers

    nonisolated internal static func encodeID(instanceID: UInt32, action: CaptureKind) -> UInt32 {
        let actionCode: UInt32 = (action == .screenshot) ? 1 : 2
        return (instanceID << 8) | actionCode
    }

    internal static func dispatch(encodedID: UInt32) {
        guard let (instanceID, action) = decodeID(encodedID) else { return }
        guard let manager = instanceRegistry[instanceID]?.value else {
            cleanupSharedInstance(instanceID: instanceID)
            return
        }
        manager.handleHotkeyAction(action)
    }

    internal static func isRegisteredInSharedRegistry(instanceID: UInt32) -> Bool {
        instanceRegistry[instanceID]?.value != nil
    }

    // MARK: - Private Carbon Dispatch

    private static func allocateInstanceID() -> UInt32 {
        let id = nextInstanceID
        nextInstanceID &+= 1
        if nextInstanceID == 0 {
            nextInstanceID = 1
        }
        return id
    }

    private static func decodeID(_ encodedID: UInt32) -> (instanceID: UInt32, action: CaptureKind)? {
        let instanceID = encodedID >> 8
        let actionCode = encodedID & 0xFF
        switch actionCode {
        case 1: return (instanceID, .screenshot)
        case 2: return (instanceID, .recording)
        default: return nil
        }
    }

    private static func cleanupSharedInstance(instanceID: UInt32) {
        instanceRegistry.removeValue(forKey: instanceID)
        for action in [CaptureKind.screenshot, CaptureKind.recording] {
            let encodedID = encodeID(instanceID: instanceID, action: action)
            if let ref = activeHandles.removeValue(forKey: encodedID) {
                UnregisterEventHotKey(ref)
            }
        }
    }

    private static func installSharedCarbonEventHandlerIfNeeded() -> OSStatus {
        if sharedEventHandler != nil {
            return noErr
        }

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        var handlerRef: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            carbonHotKeyCallback,
            1,
            &eventSpec,
            nil,
            &handlerRef
        )
        if status == noErr {
            sharedEventHandler = handlerRef
        }
        return status
    }
}

private func carbonHotKeyCallback(
    nextHandler _: EventHandlerCallRef?,
    event: EventRef?,
    userData _: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event else { return OSStatus(eventNotHandledErr) }

    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )

    guard status == noErr, hotKeyID.signature == GlobalHotkeyManager.signature else {
        return OSStatus(eventNotHandledErr)
    }

    let capturedID = hotKeyID.id
    Task { @MainActor in
        GlobalHotkeyManager.handleCarbonEvent(encodedID: capturedID)
    }
    return noErr
}

extension GlobalHotkeyManager {
    fileprivate static func handleCarbonEvent(encodedID: UInt32) {
        dispatch(encodedID: encodedID)
    }
}
