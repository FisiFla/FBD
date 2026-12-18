import AppKit
import CoreGraphics
import Foundation
import IOKit
import os

/// Owns the display list and routes brightness/DDC operations to the dedicated
/// controllers. The single @MainActor surface the UI talks to.
@MainActor
public final class DisplayController {
    public static let shared = DisplayController()

    /// Live display list, in CGGetActiveDisplayList order. Display instances
    /// are preserved across refreshes by id (reference identity matters —
    /// SwiftUI observes them).
    public private(set) var displays: [Display] = []

    private let apple = AppleController()
    private let external = ExternalController()
    private let ddc: DDCController
    private let resolution = ResolutionController()
    private let xdr = XDRNativeController()
    /// The overlay surface. `softwareDimPersists` is false outside the app bundle, because the
    /// software dim is a window: a one-shot `fbdcli` invocation would dim the screen and then
    /// vanish, so the brightness route keeps to hardware there instead of accepting a write
    /// that will not last. Same bundle test `Settings` and `ConfigProtectionController` use.
    private let overlay = OverlayController(
        softwareDimPersists: Bundle.main.bundleIdentifier == "dev.fisifla.fbd"
    )
    private let brightnessObserver = BrightnessChangeObserver()
    private let combined: CombinedBrightness

    /// The display's native brightness ceiling in nits (its hardware maximum,
    /// with no upscaling). Passthrough so group sync can map brightness by
    /// luminance rather than by raw slider position.
    public func hardwareCeilingNits(for display: Display) -> Int {
        combined.hardwareCeilingNits(for: display)
    }

    /// Apply and persist the rounded-corner radius for a display (#21).
    ///
    /// A radius of 0 removes the mask and never spawns a window. This is a
    /// *drawn* mask in the existing overlay, not a capture, so it costs no
    /// Screen Recording grant and holds nothing open.
    public func setCornerRadius(_ radius: Double, on display: Display) {
        Settings.setCornerRadius(radius, for: display.identityKey)
        overlay.setCornerRadius(radius, displayID: display.id)
    }

    /// Re-apply persisted corner radii — called at launch and when displays
    /// change, so a mask the user set last session comes back.
    ///
    /// Idempotent, and reads through Settings each time: a display whose radius
    /// is 0 (the default, for every display the user never touched) spawns no
    /// overlay at all.
    public func restoreCornerRadii() {
        for display in displays {
            overlay.setCornerRadius(
                Settings.cornerRadius(for: display.identityKey),
                displayID: display.id
            )
        }
    }

    /// Apply the stored startup control-value policy: read each display's brightness back,
    /// write FBD's stored value to it, or leave it alone.
    ///
    /// Called once at launch, right after `start()`, the way `restoreCornerRadii` is. The
    /// default policy returns before touching anything, so a default install behaves
    /// exactly as it did before this existed — the behaviour appears only for someone who
    /// asked for it, which is the opposite of how the dead settings this fixes came about.
    public func applyStartupControlValuePolicy() {
        let policy = Settings.brightnessPreferences.startupControlValuePolicy
        guard policy != .assumeLastUsed else { return }
        var read = 0
        var wrote = 0
        for display in displays {
            let stored = Settings.storedBrightness(for: display.identityKey)
            switch policy.action(hasStoredValue: stored != nil) {
            case .nothing:
                continue
            case .readFromDevice:
                guard let current = getBrightness(for: display) else {
                    log.debug("startup \(policy.rawValue): no brightness read for \(display.id)")
                    continue
                }
                Settings.setStoredBrightness(current, for: display.identityKey)
                read += 1
            case .writeStored:
                guard let stored, setBrightness(stored, on: display) else {
                    log.warning("startup \(policy.rawValue): could not write the stored value to \(display.id)")
                    continue
                }
                wrote += 1
            }
        }
        log.debug("startup control values: read \(read), wrote \(wrote) (\(policy.rawValue))")
    }
    private let log = Logger(subsystem: "dev.fisifla.fbd", category: "DisplayController")

    private var hasRegistered = false
    private var screenChangeObserver: NSObjectProtocol?
    private var brightnessDebounceWorkItems: [CGDirectDisplayID: DispatchWorkItem] = [:]
    /// Displays we already attempted DDC auto-configuration for, so failed
    /// capability reads are not retried on every reconfiguration event.
    private var autoConfigureAttempted: Set<CGDirectDisplayID> = []

    public init() {
        ddc = DDCController(external: external)
        combined = CombinedBrightness(apple: apple, ddc: ddc, xdr: xdr, overlay: overlay)
        // The ambient-light sync hangs on the observer: the built-in panel's
        // ambient sensor drives its backlight, and this is where that change
        // arrives.
        brightnessObserver.onChange = { [weak self] display, value in
            // The observer calls back on the main queue.
            MainActor.assumeIsolated { self?.syncAmbientBrightness(from: display, value: value) }
        }
    }

    // MARK: - DDC surface (typed, no controller exposure)

    /// DDC controls for a display (contrast/volume/mute/input). Each value is
    /// nil when the display has no AVService or the feature read failed.
    public struct DDCControls: Equatable {
        public let contrast: Double?
        public let volume: Double?
        public let muted: Bool?
        public let inputSource: Double?
    }

    /// Read the DDC controls for a display through the shared DDC controller
    /// (single AVService cache, per-display serial queue and cooldown).
    public func readDDCControls(for display: Display) -> DDCControls {
        DDCControls(
            contrast: ddc.getFeature(.contrast, for: display),
            volume: ddc.getFeature(.volume, for: display),
            muted: ddc.getFeature(.mute, for: display).map(DDC.isMuted),
            inputSource: ddc.getFeature(.inputSource, for: display)
        )
    }

    /// Read + parse the display's DDC capabilities reply (nil when DDC is
    /// unavailable or the reply could not be parsed).
    public func readDDCCapabilities(for display: Display) -> DDC.DDCCapabilities? {
        ddc.readCapabilities(for: display)
    }

    /// Whether a DDC feature is supported by the display (persisted feature
    /// set, falling back to one live capabilities read per display).
    public func isDDCFeatureAvailable(_ feature: DDCFeature, for display: Display) -> Bool {
        ddc.isFeatureAvailable(feature, for: display)
    }

    // MARK: - Lifecycle

    /// Register display-change observation and perform the initial refresh.
    public func start() {
        guard !hasRegistered else { return }
        hasRegistered = true

        // The reconfiguration callback arrives on a background thread — hop to main.
        let registered = CGDisplayRegisterReconfigurationCallback({ _, _, _ in
            Task { @MainActor in
                DisplayController.shared.refresh()
            }
        }, nil)
        if registered != .success {
            log.warning("CGDisplayRegisterReconfigurationCallback failed: \(registered.rawValue)")
        }

        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }

        refresh()
    }

    /// Re-enumerate displays with CGGetActiveDisplayList, preserving existing
    /// Display instances by id, and refresh per-display mode/DDC/XDR status,
    /// plus hardware brightness-change observation.
    public func refresh() {
        // Replug / wake / dock changes can re-create the IOAVService nodes; drop cached refs
        // (positive and negative) so the next DDC call resolves against the live registry.
        external.invalidateCache()
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success else {
            log.error("CGGetActiveDisplayList failed")
            return
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard ids.withUnsafeMutableBufferPointer({
            CGGetActiveDisplayList(UInt32($0.count), $0.baseAddress, &count)
        }) == .success else {
            log.error("CGGetActiveDisplayList (fill) failed")
            return
        }
        ids = Array(ids.prefix(Int(count)))

        var byID: [CGDirectDisplayID: Display] = [:]
        for display in displays { byID[display.id] = display }

        var updated: [Display] = []
        for id in ids {
            let display = byID[id] ?? makeDisplay(id: id)
            populate(display, id: id)
            xdr.refresh(for: display)
            if display.appleBrightnessAvailable {
                brightnessObserver.observe(display: display)
                // Initial read so the UI shows the current value at launch —
                // the observer only fires on external brightness *changes*.
                _ = getBrightness(for: display)
            }
            updated.append(display)
        }
        displays = updated

        // Drop bookkeeping for displays that vanished.
        let liveIDs = Set(ids)
        VirtualDisplayRegistry.shared.prune(keeping: liveIDs)
        autoConfigureAttempted = autoConfigureAttempted.intersection(liveIDs)
        brightnessObserver.prune(keeping: liveIDs)
        for (oldID, oldDisplay) in byID where !liveIDs.contains(oldID) {
            ddc.resetReadHealth(for: oldDisplay.identityKey)
        }
        let vanished = brightnessDebounceWorkItems.keys.filter { !liveIDs.contains($0) }
        for id in vanished {
            brightnessDebounceWorkItems[id]?.cancel()
            brightnessDebounceWorkItems[id] = nil
        }

        NotificationCenter.default.post(name: .fbdDisplaysChanged, object: nil)
    }

    public func display(withID id: CGDirectDisplayID) -> Display? {
        displays.first { $0.id == id }
    }

    // MARK: - Brightness

    /// Set brightness 0…1, debounced per display via `Settings.brightnessDebounceMilliseconds`.
    /// Routes through CombinedController: Tier 1 (Apple when
    /// `display.appleBrightnessAvailable`, else DDC) unless combined mode is
    /// on, which extends the curve with XDR upscaling / software boost.
    /// Returns true when a control path exists for the display (delivery of the
    /// debounced write is asynchronous; DDC delivery is confirmed by read-back).
    @discardableResult
    public func setBrightness(_ value: Double, on display: Display) -> Bool {
        guard value.isFinite else { return false }
        let clamped = min(max(value, 0), 1)
        guard display.appleBrightnessAvailable || display.ddcAvailable else {
            log.warning("setBrightness: no control path for \(display.id)")
            return false
        }
        let combined = self.combined
        brightnessDebounceWorkItems[display.id]?.cancel()
        let workItem = DispatchWorkItem { [log] in
            // Only a write that engaged a control path counts: persisting (and updating the
            // model with) a value the display never received would show/restore a lie.
            guard combined.set(clamped, on: display) else {
                log.warning("setBrightness: write failed for \(display.id) — not persisting")
                return
            }
            Settings.setStoredBrightness(clamped, for: display.identityKey)
            display.updateBrightness(clamped)
            // Let the OSD and any observers follow UI/CLI brightness writes.
            NotificationCenter.default.post(name: .fbdDisplayUpdated, object: nil, userInfo: ["displayID": display.id])
        }
        brightnessDebounceWorkItems[display.id] = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + .milliseconds(Settings.brightnessDebounceMilliseconds),
            execute: workItem
        )
        return true
    }

    /// Immediate (non-debounced) brightness write for teardown/restore paths
    /// such as `LockDimController.stop()`, where process exit could outrun a
    /// debounced work item.
    @discardableResult
    public func setBrightnessImmediate(_ value: Double, on display: Display) -> Bool {
        guard value.isFinite else { return false }
        let clamped = min(max(value, 0), 1)
        guard display.appleBrightnessAvailable || display.ddcAvailable else { return false }
        brightnessDebounceWorkItems[display.id]?.cancel()
        brightnessDebounceWorkItems[display.id] = nil
        guard combined.set(clamped, on: display) else { return false }
        Settings.setStoredBrightness(clamped, for: display.identityKey)
        display.updateBrightness(clamped)
        NotificationCenter.default.post(name: .fbdDisplayUpdated, object: nil, userInfo: ["displayID": display.id])
        return true
    }

    /// Current user screen-filter parameters active for a display (`.neutral` when none).
    public func activeScreenFilter(for display: Display) -> ScreenFilterParams {
        overlay.activeScreenFilter(for: display.id)
    }

    /// Current brightness 0…1 and updates `display.brightness`.
    public func getBrightness(for display: Display) -> Double? {
        let value = combined.get(for: display)
        if let value {
            display.updateBrightness(value)
        }
        return value
    }

    // MARK: - Ambient brightness sync (auto-brightness)

    /// Drive the displays that follow the built-in display's auto-brightness.
    ///
    /// An external monitor has no ambient sensor, so the only way for it to
    /// follow the room's light is to follow the built-in panel, which does.
    /// The mapping goes through nits (`AmbientBrightnessSync`), because a 0…1
    /// fraction means nothing across two panels with different ceilings.
    ///
    /// The write goes through `CombinedBrightness`, so it inherits the DDC
    /// write cooldown and the read quarantine, and it cannot race the slider
    /// path — that path drives the same route.
    private func syncAmbientBrightness(from source: Display, value: Double) {
        // The built-in panel is the one with the sensor; nothing else drives
        // the sync.
        guard source.isBuiltin else { return }
        let followers = Settings.ambientSyncFollowers()
        guard !followers.isEmpty else { return }
        let sourceCeiling = combined.hardwareCeilingNits(for: source)
        // Only the displays the user opted in, and never the source itself.
        for target in AmbientBrightnessSync.targets(
            source: source,
            candidates: displays,
            followers: followers
        ) {
            guard target.isOnline else { continue }
            let targetCeiling = combined.hardwareCeilingNits(for: target)
            guard let fraction = AmbientBrightnessSync.targetFraction(
                sourceFraction: value,
                sourceCeilingNits: sourceCeiling,
                targetCeilingNits: targetCeiling
            ) else {
                log.debug("ambient sync: the brightness ceiling of \(target.id) is unknown — skipping")
                continue
            }
            guard AmbientBrightnessSync.shouldWrite(current: target.brightness, target: fraction) else {
                continue
            }
            guard combined.set(fraction, on: target) else {
                log.warning("ambient sync: could not write the brightness of \(target.id)")
                continue
            }
            target.updateBrightness(fraction)
        }
    }

    // MARK: - XDR, HDR, overlays (passthroughs)

    /// Raise the native XDR upscale target (nits) for the display. The
    /// fallback chain (native -> software boost overlay on write-protected
    /// systems) and the upscale-state sync live in CombinedBrightness.
    @discardableResult
    public func setXDRUpscaleTarget(_ nits: Int, on display: Display) -> Bool {
        combined.setTarget(nits, on: display)
    }

    /// Display IDs currently running a software boost overlay.
    public func activeBoostDisplayIDs() -> [UInt32] {
        overlay.activeBoostDisplayIDs()
    }

    // MARK: - Full-screen image adjustments

    /// Apply (or update) the full-screen software filter for a display.
    /// Neutral params stop it.
    @discardableResult
    public func setScreenFilter(_ params: ScreenFilterParams, on display: Display) -> Bool {
        overlay.setScreenFilter(params, displayID: display.id)
    }

    /// Stop the full-screen filter for a display.
    public func stopScreenFilter(on display: Display) {
        overlay.stopScreenFilter(displayID: display.id)
    }

    // MARK: - Ambient light compensation (Auto Brightness)

    /// Whether the display's ambient-light compensation ("auto brightness")
    /// is on. Nil when the display does not support it.
    public func isAmbientLightCompensationEnabled(on display: Display) -> Bool? {
        apple.isAmbientLightCompensationEnabled(for: display)
    }

    public func setAmbientLightCompensation(_ enabled: Bool, on display: Display) {
        apple.setAmbientLightCompensation(enabled, for: display)
    }

    /// Rotate the display (degrees: 0/90/180/270). Returns the applied
    /// rotation on success, nil on failure.
    @discardableResult
    public func setRotation(_ degrees: Int, on display: Display) -> Int? {
        let applied = SkyLightAPI.setRotation(degrees, for: display.id)
        // Rotation cannot be read back, so the value FBD applied is the only record of it —
        // and the only thing configuration protection could restore. Recorded only when the
        // write actually succeeded.
        if let applied {
            Settings.setStoredRotation(applied, for: display.identityKey)
        }
        return applied
    }

    // MARK: - Main display / arrangement

    /// Make the display the main (menu-bar) display by moving its origin to
    /// (0, 0) — the arrangement macOS treats as primary. Same mechanism as
    /// LayoutProtectionController.restoreArrangement.
    @discardableResult
    public func setAsMainDisplay(_ display: Display) -> Bool {
        setOrigin(CGPoint(x: 0, y: 0), for: display)
    }

    /// Move a display to an absolute origin on the desktop (System
    /// Settings-style arrangement) via the public CoreGraphics display
    /// configuration API. The other displays keep their origins; the change
    /// is committed permanently (like System Settings' Apply).
    @discardableResult
    public func setOrigin(_ origin: CGPoint, for display: Display) -> Bool {
        guard origin.x.isFinite, origin.y.isFinite,
              let x = Int32(exactly: origin.x.rounded()),
              let y = Int32(exactly: origin.y.rounded()) else {
            return false
        }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else {
            return false
        }
        guard CGConfigureDisplayOrigin(config, display.id, x, y) == .success else {
            CGCancelDisplayConfiguration(config)
            return false
        }
        return CGCompleteDisplayConfiguration(config, .permanently) == .success
    }

    /// Remove native XDR upscaling (restore the factory preset) and stop any
    /// software boost overlay. State sync lives in CombinedBrightness.
    @discardableResult
    public func disableXDRUpscaling(on display: Display) -> Bool {
        combined.setTarget(nil, on: display)
    }

    /// Activate a display preset by index.
    @discardableResult
    public func selectPreset(_ index: Int, on display: Display) -> Bool {
        xdr.selectPreset(index, for: display)
    }

    /// Force the HDR framebuffer mode (external HDR displays only).
    @discardableResult
    public func setHDRMode(_ enabled: Bool, on display: Display) -> Bool {
        xdr.setHDRMode(enabled, for: display)
    }

    /// Enable or disable a display, optionally remembering the choice across a
    /// replug.
    ///
    /// The built-in display's guard runs inside `DisconnectController`, before
    /// anything is touched: on the affected Macs a soft-disconnected built-in
    /// panel may not come back without a reboot.
    ///
    /// Re-enabling a display forgets a remembered disconnect — the user asked
    /// for it back, so the memory would only contradict them.
    @discardableResult
    public func setDisplayConnected(_ connected: Bool, remember: Bool, for display: Display) -> Bool {
        let controller = DisconnectController()
        guard controller.setEnabled(connected, displayID: display.id) else { return false }
        if connected {
            controller.forgetDisconnect(for: display)
        } else if remember {
            controller.rememberDisconnect(for: display)
        }
        return true
    }

    /// The smooth-scaling state of a display.
    public func hiDPIOverrideState(for display: Display) -> HiDPIOverrideState {
        HiDPIOverrideService.shared.state(for: display)
    }

    /// Install or remove the smooth-scaling ladder.
    ///
    /// Installing asks for an administrator password — the override folder
    /// lives under /Library — so the caller can say so before the prompt
    /// appears rather than after.
    @discardableResult
    public func setHiDPIOverride(_ install: Bool, for display: Display) -> Bool {
        let service = HiDPIOverrideService.shared
        let result = install
            ? service.installSmoothScaling(for: display)
            : service.removeSmoothScaling(for: display)
        switch result {
        case .success:
            return true
        case .failure(let error):
            log.error("setHiDPIOverride(\(install)) failed for display \(display.id): \(String(describing: error))")
            return false
        }
    }

    /// Turn the below-floor brightness blend on or off for a display.
    ///
    /// A threshold of nil keeps the one that is configured. The current
    /// brightness is re-applied afterwards, so the change is visible now
    /// instead of at the next drag of the slider.
    @discardableResult
    public func setFloorBlend(_ enabled: Bool, threshold: Double?, for display: Display) -> Bool {
        var blend = Settings.floorBlend(for: display.identityKey)
        blend.isEnabled = enabled
        if let threshold {
            blend.threshold = min(max(threshold, 0), 1)
        }
        Settings.setFloorBlend(blend, for: display.identityKey)
        if let current = getBrightness(for: display) {
            _ = setBrightness(current, on: display)
        }
        return true
    }

    /// Start (or update) the software brightness-boost overlay for a display;
    /// factor <= 1 stops the stream.
    @discardableResult
    public func setSoftwareBoost(_ factor: Double, on display: Display) -> Bool {
        let ok = overlay.setSoftwareBoost(factor, displayID: display.id)
        display.updateSoftwareBoost(factor > 1 && ok, targetNits: nil)
        return ok
    }

    /// Set the software brightness dim: 1 is undimmed, 0 is fully dimmed. Records what the
    /// display is at, so a brightness read reports what the screen shows rather than only what
    /// the backlight is doing.
    ///
    /// Returns false when the overlay cannot hold the dim — the caller's signal to fall back
    /// rather than accept a write that will not last.
    @discardableResult
    public func setSoftwareDim(_ factor: Double, on display: Display) -> Bool {
        let carried = overlay.setSoftwareDim(factor, displayID: display.id)
        display.updateSoftwareDim(carried ? factor : 1)
        return carried
    }

    /// Set the dim-to-black overlay opacity 0…1 (0 = none, 1 = fully black).
    public func setDimFactor(_ factor: Double, on display: Display) {
        overlay.setDimFactor(factor, displayID: display.id)
    }

    /// Dim-to-black on/off (fully black vs. no dimming).
    public func setDimToBlack(_ enabled: Bool, on display: Display) {
        overlay.setDimFactor(enabled ? 1 : 0, displayID: display.id)
    }

    // MARK: - DDC controls

    /// Read contrast 0…1 via DDC/CI, or nil when the monitor doesn't answer.
    public func readContrast(for display: Display) -> Double? {
        ddc.getFeature(.contrast, for: display)
    }

    /// Set contrast 0…1 via DDC/CI. Returns whether the write was accepted.
    @discardableResult
    public func setContrast(_ value: Double, on display: Display) -> Bool {
        ddc.setFeature(.contrast, value: value, for: display)
    }

    /// Read speaker volume 0…1 via DDC/CI, or nil when the monitor doesn't answer.
    public func readVolume(for display: Display) -> Double? {
        ddc.getFeature(.volume, for: display)
    }

    /// Set speaker volume 0…1 via DDC/CI. Returns whether the write was accepted.
    @discardableResult
    public func setVolume(_ value: Double, on display: Display) -> Bool {
        ddc.setFeature(.volume, value: value, for: display)
    }

    /// Read the speaker mute state via DDC/CI (MCCS 0x8D: 1 = on, 2 = off),
    /// or nil when the monitor doesn't answer.
    public func readMuted(for display: Display) -> Bool? {
        guard let raw = ddc.getFeature(.mute, for: display) else { return nil }
        return DDC.isMuted(raw)
    }

    /// Read the DDC panel's read-back values in one pass, off the main actor.
    ///
    /// The three synchronous accessors above each block their caller, and the only
    /// caller is `@MainActor`, so refreshing the panel used to stall the UI three
    /// times over.
    public func readDDCState(
        for display: Display,
        completion: @escaping @MainActor (DDC.DDCState) -> Void
    ) {
        ddc.readState(for: display, completion: completion)
    }

    /// Mute/unmute the display's speakers via DDC/CI. Returns whether the write was accepted.
    @discardableResult
    public func setMuted(_ muted: Bool, on display: Display) -> Bool {
        // MCCS 0x8D: 1 = mute on, 2 = mute off.
        ddc.setFeature(.mute, value: muted ? 1 : 2, for: display)
    }

    /// Read the current input source (VCP 0x60 raw value) via DDC/CI, or nil
    /// when the monitor doesn't answer.
    public func readInputSource(for display: Display) -> Double? {
        ddc.getFeature(.inputSource, for: display)
    }

    /// Raw VCP read (the CLI's `ddc-test` diagnostic) — one serialized DDC
    /// stack, no second probe.
    public func readRawVCP(_ code: UInt8, for display: Display) -> DDC.DDCValue? {
        ddc.readVCP(code, for: display)
    }

    /// Switch the display's input source (VCP 0x60 value) via DDC/CI.
    /// Returns whether the write was accepted.
    @discardableResult
    public func setInputSource(_ source: UInt16, on display: Display) -> Bool {
        ddc.setFeature(.inputSource, value: Double(source), for: display)
    }

    /// Read and cache the display's DDC capabilities (also updates its status).
    public func readCapabilities(for display: Display) {
        guard let caps = ddc.readCapabilities(for: display) else {
            log.warning("readCapabilities failed for \(display.id)")
            return
        }
        display.updateDDCStatus(available: true, capabilities: caps)
    }

    /// Asynchronous capabilities read, reporting whether the display answered.
    ///
    /// The synchronous form above is `@MainActor` and the DDC probe underneath it
    /// blocks (settle sleep + up to three I2C reads), so calling it froze the UI
    /// for the duration. This one keeps the caller responsive so it can show
    /// progress, and reports the outcome instead of only logging it.
    public func readCapabilities(
        for display: Display,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        ddc.readCapabilities(for: display) { capabilities in
            guard let capabilities else {
                self.log.warning("readCapabilities failed for \(display.id)")
                completion(false)
                return
            }
            display.updateDDCStatus(available: true, capabilities: capabilities)
            completion(true)
        }
    }

    // MARK: - Modes

    /// Apply a resolution/refresh-rate mode.
    @discardableResult
    public func applyMode(_ mode: DisplayMode, to display: Display) -> Bool {
        return resolution.applyMode(mode, to: display)
    }

    // MARK: - Environment

    /// Whether the process runs under Rosetta 2 (DDC is unavailable then).
    public var isRunningUnderRosetta: Bool {
        IOAVServiceAPI.isRunningUnderRosetta
    }

    // MARK: - Display construction

    private func makeDisplay(id: CGDirectDisplayID) -> Display {
        Display(
            id: id,
            name: displayName(for: id) ?? "Display \(id)",
            isBuiltin: CGDisplayIsBuiltin(id) != 0,
            vendorNumber: CGDisplayVendorNumber(id),
            modelNumber: CGDisplayModelNumber(id),
            serialNumber: CGDisplaySerialNumber(id),
            bounds: CGDisplayBounds(id),
            isOnline: CGDisplayIsOnline(id) != 0,
            isActive: CGDisplayIsActive(id) != 0
        )
    }

    private func populate(_ display: Display, id: CGDirectDisplayID) {
        display.updateSnapshot(
            name: displayName(for: id),
            bounds: CGDisplayBounds(id),
            isOnline: CGDisplayIsOnline(id) != 0,
            isActive: CGDisplayIsActive(id) != 0
        )
        display.updateModes(resolution.modes(for: display), current: resolution.currentMode(for: display))
        display.updateAppleBrightnessStatus(available: apple.isAvailable(for: display))
        refreshDDCStatus(for: display)
    }

    /// DDC availability + persisted capabilities. On first connect, when
    /// `Settings.ddcAutoConfigure` is on, auto-configure from a live
    /// capabilities read (once per display).
    private func refreshDDCStatus(for display: Display) {
        guard ddc.isAvailable(for: display) else {
            display.updateDDCStatus(available: false, capabilities: nil)
            return
        }
        let features = Settings.ddcFeatures(for: display.identityKey)
        if features.isEmpty, Settings.ddcAutoConfigure {
            if autoConfigureAttempted.insert(display.id).inserted {
                let configured = ddc.autoConfigure(for: display)
                if !configured, ddc.isTrafficPaused {
                    // The probe was refused because a display topology change
                    // was in progress, not because the display is mute: let
                    // the next refresh try again.
                    autoConfigureAttempted.remove(display.id)
                }
                return
            }
            // Auto-configure already ran and persisted nothing: the display has an AVService
            // but never answered DDC/CI (typical of TVs), so don't offer DDC controls.
            display.updateDDCStatus(available: false, capabilities: nil)
            return
        }
        display.updateDDCStatus(available: true, capabilities: display.ddcCapabilities)
    }

    /// Preferred display name via the public AppKit API (NSScreen.localizedName),
    /// which matches the name shown in System Settings.
    private func displayName(for id: CGDirectDisplayID) -> String? {
        guard let screen = NSScreen.screens.first(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }),
              !screen.localizedName.isEmpty else {
            return nil
        }
        return screen.localizedName
    }
}

// MARK: - Notifications

/// Where a display change came from.
public enum DisplayUpdateOrigin: String, Sendable {
    /// FBD changed the display itself — the panel, the CLI, the HTTP API, a preset.
    case user
    /// The hardware changed the display on its own: the brightness keys, the
    /// ambient-light sensor, another application.
    case hardware

    /// The `userInfo` key a `.fbdDisplayUpdated` post carries the origin in.
    public static let userInfoKey = "FBDUpdateOrigin"
}

public extension Notification.Name {
    /// Posted after a full display enumeration (displays added/removed/changed).
    /// No userInfo.
    static let fbdDisplaysChanged = Notification.Name("FBDDisplaysChanged")
    /// Posted when global media-key interception is unavailable (permission
    /// missing/revoked or the event tap failed to enable).
    static let fbdHotkeysUnavailable = Notification.Name("FBDHotkeysUnavailable")
    /// Posted after an individual display's mode changed.
    /// userInfo: ["displayID": CGDirectDisplayID].
    static let fbdDisplayUpdated = Notification.Name("FBDDisplayUpdated")
}

public extension Notification {
    /// The origin of a `.fbdDisplayUpdated` post. `.user` when the post does
    /// not say, because every change FBD makes is a change the user asked for.
    var fbdUpdateOrigin: DisplayUpdateOrigin {
        guard let raw = userInfo?[DisplayUpdateOrigin.userInfoKey] as? String,
              let origin = DisplayUpdateOrigin(rawValue: raw) else { return .user }
        return origin
    }
}
