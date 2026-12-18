import Foundation

/// Sends commands to a saved network device.
///
/// A seam, so routing a display's volume to its attached device is assertable
/// without a network — the same posture as `AutomationExecuting`.
public protocol NetworkDeviceCommanding: AnyObject, Sendable {
    /// Set the device's volume, 0…100. `completion` reports whether the device
    /// accepted it; a nil completion means "fire and forget".
    func setVolume(percent: Int, on device: NetworkDevice, completion: ((Bool) -> Void)?)
}

/// The shipped commander: reuses the `Network/` controllers, including the connect
/// step each brand needs before it will accept a command.
///
/// Philips is deliberately **not** supported here, and says so rather than
/// appearing to work: its controller pairs with a PIN the user reads off the TV
/// (`confirmPair(pin:)`), and that pairing does not outlive the controller
/// instance — so a fire-and-forget volume send from a media key cannot complete it.
/// Pairing a Philips set stays a `fbdcli tv philips <host>` (or Settings) action.
public final class NetworkDeviceCommander: NetworkDeviceCommanding {
    public init() {}

    public func setVolume(percent: Int, on device: NetworkDevice, completion: ((Bool) -> Void)? = nil) {
        let clamped = min(max(percent, 0), 100)
        switch device.brand {
        case .lg:
            let tv = LGWebOSController()
            let existingKey = Settings.tvLGClientKey(forHost: device.host)
            let savedKey = existingKey.isEmpty ? nil : existingKey
            tv.connect(host: device.host, clientKey: savedKey) { ok, info in
                guard ok else {
                    tv.disconnect()
                    completion?(false)
                    return
                }
                // LG hands back a client key on first pairing; persisting it per host
                // stops the TV prompting on every later connection without leaking it to other hosts.
                if existingKey.isEmpty, let info, !info.isEmpty {
                    Settings.setTVLGClientKey(info, forHost: device.host)
                }
                tv.setVolume(clamped) { succeeded in
                    tv.disconnect()
                    completion?(succeeded)
                }
            }

        case .samsung:
            let tv = TizenController()
            // First pairing shows a dialog on the TV and the controller waits up to
            // 60 s for it, so this is slower than the other brands by design.
            tv.connect(host: device.host) { ok, _ in
                guard ok else {
                    tv.disconnect()
                    completion?(false)
                    return
                }
                tv.setVolume(clamped) { succeeded in
                    tv.disconnect()
                    completion?(succeeded)
                }
            }

        case .yamaha:
            let avr = YamahaAVRController()
            avr.host = device.host
            avr.zone = device.zone
            avr.setVolume(clamped) { completion?($0) }

        case .philips:
            completion?(false)
        }
    }
}
