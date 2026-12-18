import CoreGraphics
import Foundation
import os

/// Underscan (overscan compensation) control for TVs.
///
/// `SLSDisplaySetUnderscan` takes a 32-bit float underscan amount (not a bool);
/// its exact valid range (e.g. 0.0…0.1 vs 0.0…1.0) is unverified on TV hardware,
/// so `setUnderscan` fails closed until measured on a real TV.
///
/// Plain class; no observers, no automatic invocation.
public final class UnderscanController {
    private let log = Logger(subsystem: "dev.fisifla.fbd", category: "UnderscanController")

    public init() {}

    /// Toggle underscan (TVs). Fails closed until `SLSDisplaySetUnderscan`'s float
    /// scale is verified on TV hardware.
    @discardableResult
    public func setUnderscan(_ enabled: Bool, for display: Display) -> Bool {
        guard !display.isVirtual else {
            log.warning("setUnderscan: virtual display \(display.id) has no underscan support")
            return false
        }
        log.warning("setUnderscan(\(enabled)) disabled for display \(display.id): SLSDisplaySetUnderscan float range is unverified on hardware")
        return false
    }
}
