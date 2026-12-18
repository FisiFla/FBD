import CoreGraphics
import Foundation
import os

// MARK: - Control seams (protocols + conformances)

/// The Apple brightness-control surface (hardware slider / ambient path).
public protocol AppleControlling: AnyObject {
    func getBrightness(for display: Display) -> Double?
    func setBrightness(_ value: Double, on display: Display)
}

extension AppleController: AppleControlling {}

/// The DDC/CI feature surface (brightness, contrast, volume, …).
public protocol DDCControlling: AnyObject {
    func getFeature(_ feature: DDCFeature, for display: Display) -> Double?
    @discardableResult func setFeature(_ feature: DDCFeature, value: Double, for display: Display) -> Bool
}

extension DDCController: DDCControlling {}

/// The native XDR preset-upscaling surface (SkyLight preset writes).
public protocol XDRUpscaling: AnyObject {
    func isAvailable(for display: Display) -> Bool
    @discardableResult func setUpscaleTarget(_ nits: Int, for display: Display) -> Bool
    @discardableResult func disableUpscaling(for display: Display) -> Bool
    func upscaleTarget(for display: Display) -> Int?

    /// Where the live software-boost sessions come from.
    ///
    /// The overlay owns the session, so it is the only honest answer to
    /// "is a software boost active?": the display model's own flag is what
    /// the boost wrote, so a flag that is true can never clear itself — it
    /// would latch forever and the model would claim an upscale that is not
    /// on screen.
    func setSoftwareBoostProvider(_ provider: @escaping () -> [CGDirectDisplayID])
}

extension XDRNativeController: XDRUpscaling {}

/// The full-screen overlay surface (software brightness boost and dim). @MainActor —
/// callers must hop to the main thread (see `withOverlay`).
@MainActor
public protocol OverlayControlling: AnyObject {
    @discardableResult func setSoftwareBoost(_ factor: Double, displayID: CGDirectDisplayID) -> Bool

    /// Set the software *brightness* dim: `factor` 1 is undimmed, 0 is fully dimmed. Returns
    /// whether the request could be carried out at all — false only when the display has no
    /// usable geometry, which is the caller's signal to keep the hardware route.
    @discardableResult func setSoftwareDim(_ factor: Double, displayID: CGDirectDisplayID) -> Bool

    /// Apply the below-floor brightness blend's software factor: a multiplicative dim
    /// (1 = no dim) carried by the same filter pipeline as the software boost.
    ///
    /// Required rather than defaulted: a conformer that ignores the blend would silently
    /// leave the hardware pinned at the panel's floor, which is the exact failure the
    /// blend exists to avoid.
    @discardableResult func setBrightnessBlendFactor(_ factor: Double, displayID: CGDirectDisplayID) -> Bool

    /// The displays with a live boost session.
    ///
    /// The overlay owns the session, so it is the only one that knows whether
    /// the boost is still on screen: the session dies with the process that
    /// created it, and a display boosted by a one-shot CLI run is not boosted
    /// any more once that run ends.
    func activeBoostDisplayIDs() -> [CGDirectDisplayID]

    /// Called when the session for a display ends — torn down, or the capture
    /// failed.
    ///
    /// The session is what puts the brightness on screen; when it is gone the
    /// display is not boosted any more, and whatever claimed otherwise has to
    /// let go.
    var onSessionEnded: ((CGDirectDisplayID) -> Void)? { get set }

    /// Whether a dim set through this surface is still in force afterwards.
    ///
    /// The dim is a window owned by this process, so it lives exactly as long as the process
    /// does. The app's overlay persists and can hold a brightness level; a one-shot `fbdcli`
    /// invocation would dim the screen for a tenth of a second and then vanish, which from the
    /// user's side is the command silently failing. A surface that says no here keeps the
    /// caller on the hardware route it has always used rather than accepting a write that will
    /// not last.
    var softwareDimPersists: Bool { get }
}

extension OverlayController: OverlayControlling {}

// MARK: - The deepened module

/// Combined brightness — the whole "where does this brightness request go?"
/// decision, its execution, and its state sync behind a tiny surface.
///
/// Owns, in one place:
/// - the nits ceiling math (`hardwareMaxNits` / `maxNits`), previously
///   duplicated across `CombinedController` and the hand-written fallback in
///   `DisplayController.setXDRUpscaleTarget`;
/// - the route decision via `XDRBoostPlanner` (the tested pure planner);
/// - the write + fallback chain: native XDR upscaling first, the software
///   boost overlay when native is unavailable *or* the preset write fails
///   (write-protected slots on macOS 27);
/// - the **upscale-state invariant**: after every call returns,
///   `display.isXDRUpscaled` / `xdrUpscaleTargetNits` mirror what is on
///   screen. The pre-deepening combined path never updated the flag on the
///   software-boost or hardware-stop branches, so brightness read-back
///   disagreed with the screen; here every branch syncs after the write
///   succeeds.
public final class CombinedBrightness {
    private let apple: AppleControlling
    private let ddc: DDCControlling
    private let xdr: XDRUpscaling
    private let overlay: OverlayControlling
    /// Optional injected brightness-model profile. `nil` (the default) means
    /// "use the stored global preferences" — see `effectivePreferences`.
    private let injectedPreferences: BrightnessPreferences?
    /// The displays this module has boosted.
    ///
    /// Weak: the display list belongs to `DisplayController`. It is what
    /// lets a session that ends — the process that owned it exited, the
    /// capture failed — clear the claim it made.
    private var boostedDisplays: [CGDirectDisplayID: () -> Display?] = [:]
    private let log = Logger(subsystem: "dev.fisifla.fbd", category: "CombinedBrightness")

    /// The brightness-model profile the route decision runs under: the
    /// injected profile when one was supplied, otherwise the stored global
    /// preferences (`Settings.brightnessPreferences`, itself `.standard` when
    /// unset). Passing `.standard` (or nothing) reproduces the legacy route.
    public var effectivePreferences: BrightnessPreferences {
        injectedPreferences ?? Settings.brightnessPreferences
    }

    public init(
        apple: AppleControlling,
        ddc: DDCControlling,
        xdr: XDRUpscaling,
        overlay: OverlayControlling,
        preferences: BrightnessPreferences? = nil
    ) {
        self.apple = apple
        self.ddc = ddc
        self.xdr = xdr
        self.overlay = overlay
        self.injectedPreferences = preferences
        // The native controller re-asserts the upscale state on every
        // refresh, and for the software boost the only honest answer is the
        // live overlay session: the model's own flag is what the boost
        // wrote, so it can never clear itself.
        xdr.setSoftwareBoostProvider { [weak self] in
            self?.liveBoostDisplayIDs() ?? []
        }
        // A session that ends leaves nothing on screen: whatever claimed an
        // upscale has to let go.
        withOverlay { overlay in
            overlay.onSessionEnded = { [weak self] displayID in
                self?.clearBoostClaim(for: displayID)
            }
        }
    }

    // MARK: - Interface

    /// Current brightness 0…1 on the combined curve. When an upscale is
    /// active (native or software boost) the upscale target is reported as a
    /// fraction of `maxNits`; otherwise the hardware brightness.
    /// Current brightness 0…1 on the combined curve — what the **screen** shows, not just what
    /// the backlight is doing. When an upscale is active (native or software boost) the upscale
    /// target is reported as a fraction of `maxNits`; otherwise the hardware brightness. Either
    /// way the software dim in force multiplies in, because a read that disagrees with the
    /// screen is the bug this class documents having fixed once already.
    ///
    /// Nil still means "no control path", exactly as before.
    public func get(for display: Display) -> Double? {
        let dim = min(max(display.softwareDim.isFinite ? display.softwareDim : 1, 0), 1)
        let combined = isCombinedCapable(for: display)
        let top = maxNits(for: display)
        if combined, isUpscaledOnScreen(for: display),
           let target = display.xdrUpscaleTargetNits ?? xdr.upscaleTarget(for: display) {
            guard top > 0 else { return nil }
            return min(max(Double(target) / Double(top), 0), 1) * dim
        }
        guard let hardware = hardwareBrightness(for: display) else { return nil }
        // The below-floor blend pins the hardware at the panel's floor and lets the software
        // carry the rest, so the hardware read alone would report that floor rather than
        // the position the user asked for. Reconstruct the logical position from the pair:
        // the software factor is what says the blend is in force, and the position it
        // carries is the one the user asked for.
        let logical = floorBlend(for: display).reconstructSlider(
            hardwareReadBack: hardware,
            softwareFactor: display.floorBlendFactor,
            hdrActive: display.isHDRModeEnabled
        )
        let hardwareEffective = min(max(logical * dim, 0), 1)
        // On a combined-capable display, `set(_:on:)` maps 0…1 onto 0…top nits
        // where 0…(hardwareMax/top) is the hardware range. Express the hardware
        // read-back on the same combined 0…1 scale so `get()` and `set()` are
        // continuous across the hardware ceiling (no ~3× jump on read-modify-write).
        if combined, top > 0 {
            let hardwareMax = hardwareMaxNits(for: display)
            if hardwareMax > 0, top > hardwareMax {
                return min(max(hardwareEffective * Double(hardwareMax) / Double(top), 0), 1)
            }
        }
        return hardwareEffective
    }

    /// Set brightness 0…1. Below the hardware ceiling the write goes to
    /// hardware (Apple or DDC) and any active upscaling is torn down; above
    /// it, native XDR upscaling — or the software boost overlay as a
    /// fallback. Returns whether a control path engaged; state is synced on
    /// every branch.
    @discardableResult
    public func set(_ value: Double, on display: Display) -> Bool {
        guard value.isFinite else { return false }
        let clamped = min(max(value, 0), 1)
        guard isCombinedCapable(for: display) else {
            if display.isXDRUpscaled || boostedDisplays[display.id] != nil {
                if display.isXDRUpscaled {
                    _ = xdr.disableUpscaling(for: display)
                }
                withOverlay { $0.setSoftwareBoost(1, displayID: display.id) }
                boostedDisplays.removeValue(forKey: display.id)
                display.updateSoftwareBoost(false, targetNits: nil)
            }
            if floorBlendEngages(clamped, on: display) {
                applySoftwareDim(1, on: display)
                return setHardwareBrightness(clamped, on: display)
            }
            if let route = dimRoute(value: clamped, hardwareScaleValue: clamped, on: display) {
                applySoftwareDim(route.dim, on: display)
                releaseFloorBlend(on: display)
                guard let hardware = route.hardware else { return true }
                return writeHardwareBrightness(hardware, on: display)
            }
            applySoftwareDim(1, on: display)
            return setHardwareBrightness(clamped, on: display)
        }

        let top = maxNits(for: display)
        let hardwareMax = hardwareMaxNits(for: display)

        switch XDRBoostPlanner.plan(
            value: clamped,
            maxNits: top,
            hardwareMaxNits: hardwareMax,
            nativeAvailable: xdr.isAvailable(for: display),
            softwareEnabled: Settings.softwareUpscalingEnabled,
            preferences: effectivePreferences
        ) {
        case .hardware(let fraction):
            if display.isXDRUpscaled {
                _ = xdr.disableUpscaling(for: display)
            }
            // Stop any software boost overlay (the overlay does not clear
            // the flag, so it must be done here) — below the ceiling,
            // upscaling is off, full stop.
            withOverlay { $0.setSoftwareBoost(1, displayID: display.id) }
            display.updateSoftwareBoost(false, targetNits: nil)

            // The below-floor blend owns the bottom of the range: below the
            // threshold the hardware is pinned at the threshold and the
            // software layer carries the rest. It is decided *before* the dim
            // route, because a dim route that swallowed the request would
            // release the blend and serve it the plain way — the screen would
            // stop at the panel's floor while the slider said otherwise.
            if floorBlendEngages(fraction, on: display) {
                // The blend and the software dim both dim the screen, and only
                // one of them can be in force per display. The blend is the one
                // that can reach the floor, so the dim stands aside.
                applySoftwareDim(1, on: display)
                return setHardwareBrightness(fraction, on: display)
            }

            if let route = dimRoute(value: clamped, hardwareScaleValue: fraction, on: display) {
                applySoftwareDim(route.dim, on: display)
                // The software dim already carries the bottom of the range, so the
                // below-floor blend steps aside: two dimming sources would fight.
                releaseFloorBlend(on: display)
                guard let hardware = route.hardware else { return true }
                return writeHardwareBrightness(hardware, on: display)
            }
            // No dim in play: release any a previous route applied, so the screen cannot stay
            // dimmed after whatever dimmed it has gone.
            applySoftwareDim(1, on: display)
            return setHardwareBrightness(fraction, on: display)
        case .nativeUpscale(let nits):
            // The boost path carries the brightness on its own; the below-floor blend
            // would only add a second dimming source to fight it.
            releaseFloorBlend(on: display)
            // XDRNativeController updates the display state on success. The curve's ceiling
            // applies here as well as to the software boost: `upscaleMaxPercent` says how far
            // past the hardware ceiling an upscale may reach, and the native path is usually
            // the one doing it. A preference may only tighten the model.
            //
            // Above the ceiling the curve keeps dimming off, and a boost and a dim would fight
            // each other, so any dim the dimming zone applied is released here.
            applySoftwareDim(1, on: display)
            let target = cappedUpscaleNits(nits, ceiling: Double(hardwareMax))
            if xdr.setUpscaleTarget(target, for: display) {
                return true
            }
            // Native preset write failed (write-protected slots on macOS 27): drive the same
            // request through the software boost so slider drags above the ceiling still work.
            guard Settings.softwareUpscalingEnabled, hardwareMax > 0, target > hardwareMax else {
                return false
            }
            log.warning("set: native XDR write failed for \(display.id); using software boost")
            let factor = boostFactor(from: Double(target) / Double(hardwareMax), value: clamped, ceiling: Double(hardwareMax))
            return applySoftwareBoost(factor, targetNits: target, on: display)
        case .softwareBoost(let factor):
            log.warning("set: native XDR upscaling unavailable for \(display.id); using software boost")
            // A boost brightens and a dim darkens: they would fight, so the dim goes.
            applySoftwareDim(1, on: display)
            releaseFloorBlend(on: display)
            let boost = boostFactor(from: factor, value: clamped, ceiling: Double(hardwareMax))
            let targetNits = Int((Double(hardwareMax) * boost).rounded())
            return applySoftwareBoost(boost, targetNits: targetNits, on: display)
        case .fail:
            return false
        }
    }

    /// Explicit upscale target in nits (the `xdr <id> <nits>` command);
    /// `nil` disables upscaling (native teardown + overlay stop + state
    /// off). Native-first with the software overlay fallback on preset-write
    /// failure.
    @discardableResult
    public func setTarget(_ nits: Int?, on display: Display) -> Bool {
        guard let nits else {
            let native = xdr.disableUpscaling(for: display)
            withOverlay { $0.setSoftwareBoost(1, displayID: display.id) }
            display.updateSoftwareBoost(false, targetNits: nil)
            releaseFloorBlend(on: display)
            return native
        }

        let hardwareMax = hardwareMaxNits(for: display)
        switch XDRBoostPlanner.plan(
            nits: nits,
            hardwareMaxNits: hardwareMax,
            nativeAvailable: xdr.isAvailable(for: display),
            softwareEnabled: Settings.softwareUpscalingEnabled,
            preferences: effectivePreferences
        ) {
        case .nativeUpscale(let target):
            applySoftwareDim(1, on: display)
            releaseFloorBlend(on: display)
            if xdr.setUpscaleTarget(target, for: display) {
                return true
            }
            // Native preset write failed (e.g. write-protected preset slots
            // on macOS 27). Fall back to the software boost overlay when it
            // is enabled and the target has headroom above the hardware
            // ceiling — otherwise the explicit `xdr <id> <nits>` command is
            // dead on write-protected systems.
            guard Settings.softwareUpscalingEnabled, hardwareMax > 0, target > hardwareMax else {
                return false
            }
            return applySoftwareBoost(Double(target) / Double(hardwareMax), targetNits: target, on: display)
        case .softwareBoost(let factor):
            // Requires Screen Recording permission (logged by the overlay).
            applySoftwareDim(1, on: display)
            releaseFloorBlend(on: display)
            return applySoftwareBoost(factor, targetNits: nits, on: display)
        case .hardware, .fail:
            return false
        }
    }

    // MARK: - Ceiling math (one copy — `CombinedRouting` deleted)

    /// Hardware ceiling in nits: the display's XDR preset slider max
    /// (via display.presets) or 100 fallback.
    /// The display's native brightness ceiling in nits — its hardware maximum,
    /// with no upscaling. Public so group sync can map brightness by luminance
    /// rather than by raw slider position.
    public func hardwareCeilingNits(for display: Display) -> Int {
        hardwareMaxNits(for: display)
    }

    private func hardwareMaxNits(for display: Display) -> Int {
        // Exclude FBD upscale slots: their slider ceiling IS the upscale target,
        // so including them would make every drag take the hardware branch and
        // tear down active upscaling.
        display.presets
            .filter { !XDRNativeController.isFBDSlotName($0.name) }
            .map(\.maxSliderBrightness)
            .max() ?? 100
    }

    /// Top of the combined slider: when combined mode + XDR capable →
    /// Settings.xdrUpscaleTargetNits (clamped to the display's HDR ceiling,
    /// exactly like XDRNativeController.setUpscaleTarget clamps), else
    /// hardwareMaxNits.
    private func maxNits(for display: Display) -> Int {
        let hardware = hardwareMaxNits(for: display)
        guard isCombinedCapable(for: display) else { return hardware }
        if let base = display.presets.first(where: { $0.isValid }) {
            return XDRNativeController.clampedTarget(Settings.xdrUpscaleTargetNits, preset: base)
        }
        return max(Settings.xdrUpscaleTargetNits, hardware)
    }

    // MARK: - Private helpers

    /// Apply a software boost through the overlay and record what it claims.
    ///
    /// The claim is the model's mirror of the session: the session is what
    /// puts the brightness on screen, so when it ends the overlay says so and
    /// the claim goes with it. A claim that outlives its session is a claim
    /// about nothing — and it makes the brightness read-back report a
    /// brightness the screen is not showing.
    @discardableResult
    private func applySoftwareBoost(_ factor: Double, targetNits: Int?, on display: Display) -> Bool {
        let ok = withOverlay { $0.setSoftwareBoost(factor, displayID: display.id) }
        guard ok else {
            // The overlay refused the boost, so nothing is on screen: the
            // factor must not stay behind, or a later composition would
            // brighten the display nobody asked for.
            _ = withOverlay { $0.setSoftwareBoost(1, displayID: display.id) }
            return false
        }
        display.updateSoftwareBoost(true, targetNits: targetNits)
        rememberBoosted(display)
        return true
    }

    /// Remember a display this module boosted, so a session that ends can
    /// clear the claim it made.
    private func rememberBoosted(_ display: Display) {
        boostedDisplays[display.id] = { [weak display] in display }
    }

    /// Whether the display is really upscaled on screen.
    ///
    /// The model's claim is what the boost wrote, so it cannot answer this
    /// on its own: a software boost is on screen only while its overlay
    /// session lives, and that session dies with the process that owned it
    /// (a one-shot `fbdcli xdr` run, for instance). The overlay knows — it
    /// owns the session.
    private func isUpscaledOnScreen(for display: Display) -> Bool {
        guard display.isXDRUpscaled else { return false }
        // The native path: the FBD preset is active on the display, so the
        // upscale is on screen as long as the preset is.
        guard display.isSoftwareUpscaled else { return true }
        return liveBoostDisplayIDs().contains(display.id)
    }

    /// The displays with a live boost session.
    private func liveBoostDisplayIDs() -> [CGDirectDisplayID] {
        withOverlay { $0.activeBoostDisplayIDs() }
    }

    /// Clear the upscale claim of a display whose boost session ended.
    ///
    /// The session is what put the brightness on screen; when it is gone the
    /// display is not boosted any more, and the model must not claim it is.
    private func clearBoostClaim(for displayID: CGDirectDisplayID) {
        // Never clear a claim while a session is live: the boost is on
        // screen, so the claim is true.
        guard !liveBoostDisplayIDs().contains(displayID) else { return }
        guard let display = boostedDisplays[displayID]?() else { return }
        // Only the software claim: the native preset path owns its own.
        guard display.isSoftwareUpscaled else { return }
        display.updateSoftwareBoost(false, targetNits: nil)
    }

    /// Combined mode requires the setting plus an XDR-capable display.
    private func isCombinedCapable(for display: Display) -> Bool {
        guard Settings.combinedBrightnessEnabled, display.isXDRCapable else { return false }
        // Native preset upscaling OR the software overlay fallback (the
        // native path self-tests as unavailable when preset writes are
        // write-protected, e.g. macOS 27 — the overlay must still engage).
        return xdr.isAvailable(for: display) || Settings.softwareUpscalingEnabled
    }

    /// Hardware brightness read: Apple path when available, DDC otherwise.
    private func hardwareBrightness(for display: Display) -> Double? {
        if display.appleBrightnessAvailable {
            return apple.getBrightness(for: display)
        }
        return ddc.getFeature(.brightness, for: display)
    }

    /// Hardware brightness write: Apple path when available, DDC otherwise.
    /// Apply the software dim the route asks for, recording it so a read agrees with the screen.
    /// A factor of 1 releases it.
    @discardableResult
    private func applySoftwareDim(_ factor: Double, on display: Display) -> Bool {
        let carried = withOverlay { $0.setSoftwareDim(factor, displayID: display.id) }
        display.updateSoftwareDim(carried ? factor : 1)
        return carried
    }

    /// Whether the overlay surface outlives the call.
    ///
    /// Outside the app the overlay is transient, so a route that needs it keeps to hardware
    /// rather than accepting a write that would vanish. The software dim and the below-floor
    /// blend both depend on this: a blend applied by a one-shot CLI invocation would leave
    /// the hardware pinned at the panel's floor with nothing left to dim it.
    private func overlayPersists(on display: Display) -> Bool {
        withOverlay { $0.softwareDimPersists }
    }

    /// The `(hardware, dim)` pair a request maps to when a dim is in play, or nil to use the
    /// planner's hardware fraction unchanged.
    ///
    /// Two cases put a dim in play, and both are opt-in:
    ///
    /// - the curve's **dimming zone**, when the profile carries one of its knobs — there the
    ///   model ramps the hardware *and* dims the rest, so both halves are applied;
    /// - **prefer software brightness**, where the dim does the work so the slider is not on the
    ///   hardware write path. A dim can only *lower* what the screen shows, so a request above
    ///   the current backlight still needs the hardware, and returning nil says so.
    ///
    /// With the shipped profile and no preference set, this returns nil — which is what keeps
    /// the default route byte-for-byte what it was.
    private func dimRoute(
        value: Double,
        hardwareScaleValue: Double,
        on display: Display
    ) -> (hardware: Double?, dim: Double)? {
        guard overlayPersists(on: display) else { return nil }
        let profile = effectivePreferences.clamped()
        let standard = BrightnessPreferences.standard

        let curveKnobMoved = profile.minHardwarePercent != standard.minHardwarePercent
            || profile.softwareZeroPercent != standard.softwareZeroPercent
            || profile.dimmingSwitchoverPercent != standard.dimmingSwitchoverPercent
        let ceiling = Double(hardwareMaxNits(for: display))
        if curveKnobMoved, ceiling > 0 {
            let curve = BrightnessCurve.evaluate(value, preferences: profile, hardwareCeiling: ceiling)
            // `< 1` is exactly the dimming zone: the upscaling zone keeps dimming off.
            guard curve.softwareDim < 1 else { return nil }
            return (hardware: curve.hardware, dim: curve.softwareDim)
        }

        guard !profile.preferHardwareControl else { return nil }
        let current = hardwareBrightness(for: display) ?? 1
        guard current > 0 else { return nil }
        let dim = min(max(hardwareScaleValue / current, 0), 1)
        // Asked for more than the backlight gives: only the hardware can deliver that.
        guard dim < 1 else { return nil }
        return (hardware: nil, dim: dim)
    }

    /// The curve's `upscaleMaxPercent` applied to a nits target, or the target unchanged
    /// when the profile carries no curve knob.
    ///
    /// `upscaleMaxPercent` is a multiple of the *hardware* ceiling — 320 means "up to 3.2×
    /// the ceiling" — so the cap is that multiple of the ceiling, never above the target
    /// already asked for.
    private func cappedUpscaleNits(_ nits: Int, ceiling: Double) -> Int {
        let profile = effectivePreferences.clamped()
        guard profile.upscaleMaxPercent != BrightnessPreferences.standard.upscaleMaxPercent,
              ceiling > 0 else {
            return nits
        }
        let cap = ceiling * profile.upscaleMaxPercent / 100
        guard cap.isFinite, cap > 0 else { return nits }
        return min(nits, Int(cap.rounded()))
    }

    /// The software-boost factor for a slider value.
    ///
    /// Normally the planner's own factor. When the profile carries a knob the linear model
    /// has no notion of — `upscaleMaxPercent` or `dimmingSwitchoverPercent` — the boost
    /// follows `BrightnessCurve`'s upscaling ramp instead, which is where those two live.
    /// That is the call site the curve was written for and never had: four labelled sliders
    /// in Settings shaped nothing at all before this.
    ///
    /// Only the boost path takes it. The curve's *dimming* zone wants a software dim (a
    /// hardware ramp plus an overlay dim), and this process does not track software
    /// brightness — `get` would then report a value the screen is not showing, which is the
    /// read-back disagreement this class exists to fix.
    private func boostFactor(from plannerFactor: Double, value: Double, ceiling: Double) -> Double {
        let profile = effectivePreferences.clamped()
        let standard = BrightnessPreferences.standard
        guard profile.upscaleMaxPercent != standard.upscaleMaxPercent
            || profile.dimmingSwitchoverPercent != standard.dimmingSwitchoverPercent else {
            return plannerFactor
        }
        let curve = BrightnessCurve.evaluate(value, preferences: profile, hardwareCeiling: ceiling)
        return max(curve.upscaleFactor, 1)
    }

    /// Hardware brightness write, with the below-floor blend applied.
    ///
    /// `value` is a brightness on the *hardware scale* — the DDC scale for an
    /// external display — which is the space the panel's floor lives in.
    ///
    /// The blend splits the request: below the threshold the hardware is pinned
    /// at the threshold and the software layer carries the rest. The software
    /// factor goes first: if the overlay refuses it, the request is written to
    /// the hardware unchanged, so the screen is never left pinned brighter than
    /// the slider says. If the hardware write then fails, the factor is
    /// released again — a screen left dimmed to a value nobody asked for is
    /// worse than a failed write.
    private func setHardwareBrightness(_ value: Double, on display: Display) -> Bool {
        let clamped = min(max(value, 0), 1)
        let blend = floorBlend(for: display)
        guard blend.isEnabled, overlayPersists(on: display) else {
            // The blend is off, or the overlay would not outlive the call (a
            // one-shot CLI invocation): the hardware carries the request alone.
            releaseFloorBlend(on: display)
            return writeHardwareBrightness(clamped, on: display)
        }
        let output = blend.evaluate(clamped, hdrActive: display.isHDRModeEnabled)
        guard applyFloorBlendFactor(output.factor, on: display) else {
            log.warning("set: the below-floor blend could not be applied for \(display.id); writing the request unchanged")
            return writeHardwareBrightness(clamped, on: display)
        }
        guard let hardware = output.hardware else {
            // HDR: the software layer is the only path, and it is already in force.
            return true
        }
        guard writeHardwareBrightness(hardware, on: display) else {
            releaseFloorBlend(on: display)
            return false
        }
        return true
    }

    /// The plain hardware write, without the below-floor blend.
    private func writeHardwareBrightness(_ value: Double, on display: Display) -> Bool {
        let clamped = min(max(value, 0), 1)
        if display.appleBrightnessAvailable {
            apple.setBrightness(clamped, on: display)
            return true
        }
        return ddc.setFeature(.brightness, value: clamped, for: display)
    }

    /// The below-floor blend configured for a display.
    private func floorBlend(for display: Display) -> BrightnessFloorBlend {
        Settings.floorBlend(for: display.identityKey)
    }

    /// Whether the below-floor blend takes the request.
    ///
    /// The blend is in force when it is enabled, the overlay can outlive the
    /// call (a one-shot CLI invocation cannot dim the screen afterwards, and
    /// a pinned hardware with nothing left to dim it would leave the screen
    /// brighter than the slider says) and the request is below the threshold.
    ///
    /// In HDR the whole range goes to the software layer, so the blend takes
    /// the request there too — a software dim on top of it would dim twice.
    ///
    /// `value` is on the *hardware scale* — the space the threshold lives in.
    private func floorBlendEngages(_ value: Double, on display: Display) -> Bool {
        let blend = floorBlend(for: display)
        guard blend.isEnabled, overlayPersists(on: display) else { return false }
        if display.isHDRModeEnabled { return true }
        let threshold = blend.effectiveThreshold
        guard threshold > 0 else { return false }
        return value < threshold
    }

    /// Apply the below-floor blend's software factor, recording it so a read
    /// agrees with the screen.
    ///
    /// Fail-closed: when the overlay refuses the factor the blend cannot be
    /// carried, so it is dropped from the overlay as well — a factor the
    /// brightness route has given up on must not come back with the next
    /// composition — and the caller falls back to the hardware write.
    @discardableResult
    private func applyFloorBlendFactor(_ factor: Double, on display: Display) -> Bool {
        let clamped = min(max(factor, 0), 1)
        let carried = withOverlay { $0.setBrightnessBlendFactor(clamped, displayID: display.id) }
        if !carried {
            _ = withOverlay { $0.setBrightnessBlendFactor(1, displayID: display.id) }
        }
        // The logical position the factor carries — expressed on the display's
        // slider scale (combined scale when combined-capable, hardware scale otherwise).
        let hardwarePosition = floorBlend(for: display).reconstructSlider(
            hardwareReadBack: nil,
            softwareFactor: clamped,
            hdrActive: display.isHDRModeEnabled
        )
        var position = hardwarePosition
        if isCombinedCapable(for: display) {
            let top = maxNits(for: display)
            let hardwareMax = hardwareMaxNits(for: display)
            if top > hardwareMax, hardwareMax > 0 {
                position = min(max(hardwarePosition * Double(hardwareMax) / Double(top), 0), 1)
            }
        }
        display.updateFloorBlendFactor(carried ? clamped : 1, position: position)
        return carried
    }

    /// Release the below-floor blend's software factor.
    private func releaseFloorBlend(on display: Display) {
        _ = withOverlay { $0.setBrightnessBlendFactor(1, displayID: display.id) }
        display.updateFloorBlendFactor(1, position: 0)
    }

    /// OverlayController is @MainActor; CombinedBrightness is driven from the
    /// main thread (DisplayController). Satisfies the isolation checker on
    /// main and hops defensively when called off main.
    /// Marked discardable: several callers invoke it purely for the side effect.
    @discardableResult
    private func withOverlay<T>(_ body: @MainActor (OverlayControlling) -> T) -> T {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { body(overlay) }
        }
        log.warning("withOverlay called off the main thread; hopping synchronously")
        return DispatchQueue.main.sync { MainActor.assumeIsolated { body(overlay) } }
    }
}
