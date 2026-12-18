import CoreGraphics
import CPrivateAPI
import Foundation
import os

private let log = Logger(subsystem: "dev.fisifla.fbd", category: "DisplayServicesAPI")

// MARK: - Brightness-change notification registry (file scope: the C callback
// must not capture context).

private final class BrightnessCallbackRegistry: @unchecked Sendable {
    private let callbackLock = NSLock()
    private let registrationLock = NSLock()
    private var callbacks: [CGDirectDisplayID: (CGDirectDisplayID, Double) -> Void] = [:]
    private var registered: Set<CGDirectDisplayID> = []

    func handler(for id: CGDirectDisplayID) -> ((CGDirectDisplayID, Double) -> Void)? {
        callbackLock.lock()
        defer { callbackLock.unlock() }
        return callbacks[id]
    }

    func register(
        displayID: CGDirectDisplayID,
        callback: @escaping (CGDirectDisplayID, Double) -> Void
    ) -> Bool {
        registrationLock.lock()
        defer { registrationLock.unlock() }

        let observer = UnsafeMutableRawPointer(bitPattern: UInt(displayID))
        if registered.contains(displayID) {
            // Update callback in place; DisplayServices registration is already active.
            callbackLock.lock()
            callbacks[displayID] = callback
            callbackLock.unlock()
            return true
        }

        callbackLock.lock()
        callbacks[displayID] = callback
        callbackLock.unlock()

        let status = DisplayServicesRegisterForBrightnessChangeNotifications(
            displayID,
            observer,
            displayServicesBrightnessCallback
        )
        if status != 0 {
            log.warning("DisplayServicesRegisterForBrightnessChangeNotifications failed: \(status)")
            callbackLock.lock()
            callbacks.removeValue(forKey: displayID)
            callbackLock.unlock()
            return false
        }
        registered.insert(displayID)
        return true
    }

    func unregister(displayID: CGDirectDisplayID) {
        registrationLock.lock()
        defer { registrationLock.unlock() }

        let observer = UnsafeMutableRawPointer(bitPattern: UInt(displayID))
        if registered.remove(displayID) != nil {
            DisplayServicesUnregisterForBrightnessChangeNotifications(displayID, observer)
        }
        callbackLock.lock()
        callbacks.removeValue(forKey: displayID)
        callbackLock.unlock()
    }
}

private let brightnessRegistry = BrightnessCallbackRegistry()

private func displayServicesBrightnessCallback(
    _ center: CFNotificationCenter?,
    _ observer: UnsafeMutableRawPointer?,
    _ name: CFString?,
    _ object: UnsafeRawPointer?,
    _ userInfo: CFDictionary?
) {
    guard let observer, let id = CGDirectDisplayID(exactly: UInt(bitPattern: observer)) else { return }
    guard let value = (userInfo as NSDictionary?)?["value"] as? Double else {
        log.debug("brightness notification without value for \(id)")
        return
    }
    brightnessRegistry.handler(for: id)?(id, value)
}

/// Typed wrappers over DisplayServices.framework (Apple display brightness).
/// Brightness values are 0…1 floats. Status 0 = success.
public enum DisplayServicesAPI {
    public static func canChangeBrightness(_ displayID: CGDirectDisplayID) -> Bool {
        DisplayServicesCanChangeBrightness(displayID)
    }

    public static func getBrightness(_ displayID: CGDirectDisplayID) throws -> Float {
        var value: Float = 0
        let status = DisplayServicesGetBrightness(displayID, &value)
        guard status == 0 else { throw PrivateAPIError.status("DisplayServicesGetBrightness", status) }
        return value
    }

    public static func setBrightness(_ displayID: CGDirectDisplayID, _ value: Float) throws {
        let status = DisplayServicesSetBrightness(displayID, value)
        guard status == 0 else { throw PrivateAPIError.status("DisplayServicesSetBrightness", status) }
    }

    public static func getLinearBrightness(_ displayID: CGDirectDisplayID) throws -> Float {
        var value: Float = 0
        let status = DisplayServicesGetLinearBrightness(displayID, &value)
        guard status == 0 else { throw PrivateAPIError.status("DisplayServicesGetLinearBrightness", status) }
        return value
    }

    public static func setLinearBrightness(_ displayID: CGDirectDisplayID, _ value: Float) throws {
        let status = DisplayServicesSetLinearBrightness(displayID, value)
        guard status == 0 else { throw PrivateAPIError.status("DisplayServicesSetLinearBrightness", status) }
    }

    public static func hasAmbientLightCompensation(_ displayID: CGDirectDisplayID) -> Bool {
        DisplayServicesHasAmbientLightCompensation(displayID) != 0
    }

    public static func isAmbientLightCompensationEnabled(_ displayID: CGDirectDisplayID) throws -> Bool {
        var enabled = false
        let status = DisplayServicesAmbientLightCompensationEnabled(displayID, &enabled)
        guard status == 0 else { throw PrivateAPIError.status("DisplayServicesAmbientLightCompensationEnabled", status) }
        return enabled
    }

    public static func setAmbientLightCompensation(_ displayID: CGDirectDisplayID, enabled: Bool) throws {
        let status = DisplayServicesEnableAmbientLightCompensation(displayID, enabled)
        guard status == 0 else { throw PrivateAPIError.status("DisplayServicesEnableAmbientLightCompensation", status) }
    }

    // MARK: - Brightness-change notifications

    /// Register a callback for hardware brightness changes on a display
    /// (brightness keys, ambient-light adjustments). The private notification
    /// carries the display ID in the observer token and the value in
    /// userInfo["value"] — the same pattern lunar uses.
    @discardableResult
    public static func registerForBrightnessChanges(
        displayID: CGDirectDisplayID,
        callback: @escaping (CGDirectDisplayID, Double) -> Void
    ) -> Bool {
        brightnessRegistry.register(displayID: displayID, callback: callback)
    }

    public static func unregisterForBrightnessChanges(displayID: CGDirectDisplayID) {
        brightnessRegistry.unregister(displayID: displayID)
    }
}
