import CoreGraphics
import CPrivateAPI
import Foundation
import os

private let log = Logger(subsystem: "dev.fisifla.fbd", category: "CGVirtualDisplayAPI")

/// Legacy CGVirtualDisplay binding (macOS 13–15, CoreGraphics.framework private
/// ObjC classes: `CGVirtualDisplayDescriptor`, `CGVirtualDisplay`,
/// `CGVirtualDisplayMode`, `CGVirtualDisplaySettings`).
///
/// Method type encodings were verified against CoreGraphics.framework's ObjC
/// runtime; exact non-variadic `objc_msgSend` shims live in `fbd_virtual_display.c`.
/// On macOS 26+, `VirtualScreenController` prefers `VirtualDisplayAPI` (`SLVirtualDisplay`).
public enum CGVirtualDisplayAPI {
    /// True when all four CoreGraphics virtual-display classes resolve at runtime.
    public static var isAvailable: Bool {
        NSClassFromString("CGVirtualDisplayDescriptor") != nil
            && NSClassFromString("CGVirtualDisplay") != nil
            && NSClassFromString("CGVirtualDisplayMode") != nil
            && NSClassFromString("CGVirtualDisplaySettings") != nil
    }

    /// A created legacy virtual display. Dropping the retained `CGVirtualDisplay`
    /// instance in `destroy()` (or `deinit`) tears the display down via ObjC `-dealloc`.
    public final class Handle {
        public let displayID: CGDirectDisplayID
        private let lock = NSLock()
        private var ref: AnyObject?

        fileprivate init?(ref: AnyObject?, displayID: CGDirectDisplayID) {
            guard let ref else { return nil }
            self.ref = ref
            self.displayID = displayID
        }

        public func destroy() {
            lock.lock()
            let object = ref
            ref = nil
            lock.unlock()
            _ = object
        }

        deinit {
            destroy()
        }
    }

    /// Create a virtual display (macOS 13–15 path) with a single HiDPI mode applied.
    public static func create(name: String, width: UInt32, height: UInt32, refreshRate: Double) -> Handle? {
        guard let descClass = NSClassFromString("CGVirtualDisplayDescriptor"),
              let vdClass = NSClassFromString("CGVirtualDisplay"),
              let modeClass = NSClassFromString("CGVirtualDisplayMode"),
              let settingsClass = NSClassFromString("CGVirtualDisplaySettings") else {
            log.warning("create: CoreGraphics CGVirtualDisplay classes unavailable")
            return nil
        }

        let nsName = name as NSString
        guard let descRaw = withExtendedLifetime(nsName, {
            FBDCGVDDescriptorCreate(
                Unmanaged.passUnretained(descClass as AnyObject).toOpaque(),
                Unmanaged.passUnretained(nsName).toOpaque(),
                0xFBD0,
                0x0001,
                1,
                width,
                height,
                CGSize(width: 200, height: 112),
                CGPoint(x: 0.680, y: 0.320),
                CGPoint(x: 0.265, y: 0.690),
                CGPoint(x: 0.150, y: 0.060),
                CGPoint(x: 0.3127, y: 0.3290)
            )
        }) else {
            log.warning("create: CGVirtualDisplayDescriptor init failed")
            return nil
        }
        let descriptor = Unmanaged<AnyObject>.fromOpaque(descRaw).takeRetainedValue()

        guard let vdRaw = withExtendedLifetime(descriptor, {
            FBDCGVDCreate(
                Unmanaged.passUnretained(vdClass as AnyObject).toOpaque(),
                Unmanaged.passUnretained(descriptor).toOpaque()
            )
        }) else {
            log.warning("create: CGVirtualDisplay initWithDescriptor: returned nil")
            return nil
        }
        let displayObj = Unmanaged<AnyObject>.fromOpaque(vdRaw).takeRetainedValue()
        let displayID = CGDirectDisplayID(FBDCGVDDisplayID(Unmanaged.passUnretained(displayObj).toOpaque()))

        guard let modeRaw = FBDCGVDModeCreate(
            Unmanaged.passUnretained(modeClass as AnyObject).toOpaque(),
            width,
            height,
            refreshRate
        ) else {
            log.warning("create: CGVirtualDisplayMode init failed")
            return nil
        }
        let modeObj = Unmanaged<AnyObject>.fromOpaque(modeRaw).takeRetainedValue()
        let modesArray = [modeObj] as NSArray

        guard let settingsRaw = withExtendedLifetime(modesArray, {
            FBDCGVDSettingsCreate(
                Unmanaged.passUnretained(settingsClass as AnyObject).toOpaque(),
                1,
                Unmanaged.passUnretained(modesArray).toOpaque()
            )
        }) else {
            log.warning("create: CGVirtualDisplaySettings init failed")
            return nil
        }
        let settingsObj = Unmanaged<AnyObject>.fromOpaque(settingsRaw).takeRetainedValue()

        let applied = withExtendedLifetime((displayObj, settingsObj), {
            FBDCGVDApplySettings(
                Unmanaged.passUnretained(displayObj).toOpaque(),
                Unmanaged.passUnretained(settingsObj).toOpaque()
            )
        })
        guard applied else {
            log.warning("create: CGVirtualDisplay applySettings: returned false")
            return nil
        }

        log.info("legacy virtual display created (id \(displayID), \(width)x\(height)@\(refreshRate))")
        return Handle(ref: displayObj, displayID: displayID)
    }
}
