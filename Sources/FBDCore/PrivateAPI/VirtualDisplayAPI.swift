import CoreGraphics
import CPrivateAPI
import Foundation
import os

private let log = Logger(subsystem: "dev.fisifla.fbd", category: "VirtualDisplayAPI")

/// Typed wrapper over the SLVirtualDisplay ObjC API (macOS 26+, SkyLight).
/// Live-verified on macOS 27: create → applySettings → appears in
/// CGGetActiveDisplayList → destroy → removed.
///
/// The old CGVirtualDisplay API (macOS 13–15, VirtualDisplay.framework) is
/// reached through the CG path in `VirtualScreenController` via dlopen — the
/// framework does not exist on macOS 26+.
public enum VirtualDisplayAPI {
    private static func takeError(_ ptr: UnsafeMutableRawPointer?) -> NSError? {
        guard let ptr else { return nil }
        // Objective-C NSError** out-parameters are +0 (autoreleased). Use
        // Unmanaged.takeUnretainedValue() so ARC balances retain/release cleanly
        // without over-releasing at autorelease-pool drain and without UB.
        return Unmanaged<NSError>.fromOpaque(ptr).takeUnretainedValue()
    }
    /// P3 chromaticities used for virtual display configs (macOS 26+ path).
    public static let p3Chromaticities = fbd_chromaticities(
        red: fbd_point(x: 0.680, y: 0.320),
        green: fbd_point(x: 0.265, y: 0.690),
        blue: fbd_point(x: 0.150, y: 0.060),
        white: fbd_point(x: 0.3127, y: 0.3290)
    )

    /// True when the SLVirtualDisplay API is available (macOS 26+).
    public static var isAvailable: Bool {
        NSClassFromString("SLVirtualDisplayConfiguration") != nil
            && NSClassFromString("SLVirtualDisplay") != nil
    }

    /// A created virtual display handle. `destroy()` releases it.
    public final class VirtualDisplayHandle {
        let ref: AnyObject
        public let displayID: CGDirectDisplayID
        private let lock = NSLock()
        private var destroyed = false

        init?(ref: AnyObject?, displayID: CGDirectDisplayID) {
            guard let ref else { return nil }
            self.ref = ref
            self.displayID = displayID
        }

        public func apply(settings: AnyObject) -> Bool {
            lock.lock()
            let isDestroyed = destroyed
            lock.unlock()
            guard !isDestroyed else { return false }
            var err: UnsafeMutableRawPointer?
            let result = FBDVDApplySettings(
                Unmanaged.passUnretained(ref).toOpaque(),
                Unmanaged.passUnretained(settings).toOpaque(),
                &err
            )
            // Per Cocoa Error Handling Guidelines, *error is only meaningful on failure.
            if !result, let error = VirtualDisplayAPI.takeError(err) {
                log.warning("applySettings failed: \(error.localizedDescription)")
            }
            return result
        }

        public func destroy() {
            lock.lock()
            guard !destroyed else {
                lock.unlock()
                return
            }
            destroyed = true
            lock.unlock()
            FBDVDDestroy(Unmanaged.passUnretained(ref).toOpaque())
        }

        deinit {
            destroy()
        }
    }

    /// Create a virtual display. `sizeMillimeters`, `maxPixels` and `chromaticities`
    /// follow the exact struct layout from the method type encodings.
    public static func create(
        name: String,
        vendorID: UInt64 = 0xFBD0,
        productID: UInt64 = 0x0001,
        serialNumber: UInt64 = 1,
        sizeMillimeters: (width: Float, height: Float) = (200, 112),
        maxPixels: (width: UInt32, height: UInt32) = (4096, 2304),
        chromaticities: fbd_chromaticities = p3Chromaticities
    ) -> VirtualDisplayHandle? {
        guard let configClass = NSClassFromString("SLVirtualDisplayConfiguration"),
              let vdClass = NSClassFromString("SLVirtualDisplay") else {
            log.warning("SLVirtualDisplay unavailable on this macOS")
            return nil
        }
        var err: UnsafeMutableRawPointer?
        let mm = fbd_point(x: sizeMillimeters.width, y: sizeMillimeters.height)
        let maxP = fbd_size_i(w: maxPixels.width, h: maxPixels.height)
        // Bind the bridged NSString so it stays alive for the whole C call; a temporary
        // would be released while SkyLight still retains the dangling pointer.
        let nsName = name as NSString
        guard let config = withExtendedLifetime(nsName, {
            FBDVDConfigCreate(
                Unmanaged.passUnretained(configClass as AnyObject).toOpaque(),
                Unmanaged.passUnretained(nsName).toOpaque(),
                vendorID, productID, serialNumber, mm, maxP, chromaticities, &err
            )
        }) else {
            log.warning("config create failed: \(takeError(err)?.localizedDescription ?? "unknown")")
            return nil
        }
        // FBDVD*Create are alloc/init shims: the results are +1, so each is adopted with
        // takeRetainedValue. The config is only needed for the create call below.
        let configObject = Unmanaged<AnyObject>.fromOpaque(config).takeRetainedValue()
        var err2: UnsafeMutableRawPointer?
        guard let vd = withExtendedLifetime(configObject, {
            FBDVDCreate(Unmanaged.passUnretained(vdClass as AnyObject).toOpaque(), config, &err2)
        }) else {
            log.warning("virtual display create failed: \(takeError(err2)?.localizedDescription ?? "unknown")")
            return nil
        }
        let displayID = FBDVDDisplayID(vd)
        log.debug("virtual display created: id=\(displayID)")
        return VirtualDisplayHandle(ref: Unmanaged<AnyObject>.fromOpaque(vd).takeRetainedValue(), displayID: CGDirectDisplayID(displayID))
    }

    /// Build a mode object (macOS 26+). Refresh rate is a Float per the encoding.
    public static func makeMode(
        pixels: (width: UInt32, height: UInt32),
        points: (width: UInt32, height: UInt32),
        refreshRate: Double
    ) -> AnyObject? {
        guard let modeClass = NSClassFromString("SLVirtualDisplayMode") else { return nil }
        var err: UnsafeMutableRawPointer?
        guard let mode = FBDVDModeCreate(
            Unmanaged.passUnretained(modeClass as AnyObject).toOpaque(),
            fbd_size_i(w: pixels.width, h: pixels.height),
            fbd_size_i(w: points.width, h: points.height),
            Float(refreshRate),
            &err
        ) else {
            if let error = takeError(err) {
                log.warning("makeMode failed: \(error.localizedDescription)")
            }
            return nil
        }
        return Unmanaged<AnyObject>.fromOpaque(mode).takeRetainedValue()
    }

    /// Build a settings object with a native/preferred mode plus optional modes
    /// and rotations (0 = none). Passed to `apply(settings:)`.
    public static func makeSettings(
        native: AnyObject,
        preferred: AnyObject? = nil,
        optional: [AnyObject] = [],
        rotations: UInt64 = 0
    ) -> AnyObject? {
        guard let settingsClass = NSClassFromString("SLVirtualDisplaySettings") else { return nil }
        var err: UnsafeMutableRawPointer?
        // Bridged NSArray must outlive the C call (see create(name:...)).
        let nsOptional = optional as NSArray
        guard let settings = withExtendedLifetime(nsOptional, {
            FBDVDSettingsCreate(
                Unmanaged.passUnretained(settingsClass as AnyObject).toOpaque(),
                Unmanaged.passUnretained(native).toOpaque(),
                Unmanaged.passUnretained(preferred ?? native).toOpaque(),
                Unmanaged.passUnretained(nsOptional).toOpaque(),
                rotations,
                &err
            )
        }) else {
            if let error = takeError(err) {
                log.warning("makeSettings failed: \(error.localizedDescription)")
            }
            return nil
        }
        return Unmanaged<AnyObject>.fromOpaque(settings).takeRetainedValue()
    }
}
