import Foundation
import Security

/// Centralized UserDefaults-backed settings. Keys mirror the semantics of the
/// BetterDisplay settings surface (see betterdisplay-reverse-engineering.md).
public enum Settings {
    /// Human-readable settings dump for support/debugging (one "key =
    /// value" per line, secrets masked). Safe to paste into a bug report.
    public static var debugSummary: String {
        var lines: [String] = []
        func add(_ key: String, _ value: Any) {
            lines.append("\(key) = \(value)")
        }
        add("ddcCooldownMilliseconds", ddcCooldownMilliseconds)
        add("brightnessDebounceMilliseconds", brightnessDebounceMilliseconds)
        add("interceptMediaKeys", interceptMediaKeys)
        add("allowUnsafeInvalidModes", allowUnsafeInvalidModes)
        add("ddcAutoConfigure", ddcAutoConfigure)
        add("ddcReadRetries", ddcReadRetries)
        add("ddcSettleMilliseconds", ddcSettleMilliseconds)
        add("ddcReadCooldownMilliseconds", ddcReadCooldownMilliseconds)
        add("ddcReadCacheSeconds", ddcReadCacheSeconds)
        add("xdrUpscaleTargetNits", xdrUpscaleTargetNits)
        add("xdrUpscaleMaxFactor", xdrUpscaleMaxFactor)
        add("softwareUpscalingEnabled", softwareUpscalingEnabled)
        add("combinedBrightnessEnabled", combinedBrightnessEnabled)
        add("dimToBlackEnabled", dimToBlackEnabled)
        add("allowExperimentalDirectXDR", allowExperimentalDirectXDR)
        add("reconnectVirtualScreensOnWake", reconnectVirtualScreensOnWake)
        add("disconnectVirtualScreensOnLock", disconnectVirtualScreensOnLock)
        add("autoDisconnectBuiltInOnExternal", autoDisconnectBuiltInOnExternal)
        add("allowBuiltInDisconnectOnAffectedMacs", allowBuiltInDisconnectOnAffectedMacs)
        add("dockedBuiltInOffEnabled", dockedBuiltInOffEnabled)
        add("ambientBrightnessSyncFollowers", ambientSyncFollowers().count)
        add("rememberedDisconnects", UserDefaultsDisconnectMemoryStore(defaults: defaults).rememberedIdentities().count)
        add("layoutProtectionEnabled", layoutProtectionEnabled)
        add("edgeCrossingEnabled", edgeCrossingEnabled)
        add("showOfflineDisplays", showOfflineDisplays)
        add("enableDisconnectOption", enableDisconnectOption)
        add("experimentalCursorContainment", experimentalCursorContainment)
        add("virtualDisplayIDs", virtualDisplayIDs)
        add("httpServerEnabled", httpServerEnabled)
        add("httpServerPort", httpServerPort)
        add("httpServerActivePort", httpServerActivePort)
        add("customOSDEnabled", customOSDEnabled)
        add("autoApplyEDIDOverride", autoApplyEDIDOverride)
        add("restoreFactoryEDIDOnQuit", restoreFactoryEDIDOnQuit)
        add("configProtectionEnabled", configProtectionEnabled)
        add("lockDimEnabled", lockDimEnabled)
        add("lockDimTargetPercent", lockDimTargetPercent)
        add("keyboardControlTarget", keyboardControlTargetRaw)
        add("menuBarIcon", menuBarIconRaw)
        add("hideMenuBarIconWhenSingleDisplay", hideMenuBarIconWhenSingleDisplay)
        add("brightnessPreferences", debugBrightnessPreferences)
        add("brightnessFloorBlendEnabled", brightnessFloorBlendEnabled)
        add("brightnessFloorBlendThresholdPercent", brightnessFloorBlendThresholdPercent)
        add("launchAtLogin", launchAtLogin)
        add("keepAwakeEnabled", keepAwakeEnabled)
        add("uiScaleMatchingEnabled", uiScaleMatchingEnabled)
        add("uiScaleMatchingTolerancePercent", uiScaleMatchingTolerancePercent)
        add("showRosettaWarning", showRosettaWarning)
        add("httpAPIToken", "****")
        add("tvLGClientKey", "****")
        return lines.sorted().joined(separator: "\n")
    }

    /// The app bundle's standard domain IS dev.fisifla.fbd; anything else
    /// (CLI, tests) must target the suite explicitly so both read the same plist.
    public static var defaults: UserDefaults {
        if Bundle.main.bundleIdentifier == "dev.fisifla.fbd" {
            return .standard
        }
        return UserDefaults(suiteName: suite) ?? .standard
    }
    static let suite = "dev.fisifla.fbd"

    // MARK: DDC

    /// Minimum delay between consecutive DDC writes per display, milliseconds.
    @Storage(key: "ddcBacklightCoolOffMilliseconds", defaultValue: 1000)
    public static var ddcCooldownMilliseconds: Int

    /// Debounce window for brightness slider writes, milliseconds.
    @Storage(key: "brightnessDebounceMilliseconds", defaultValue: 100)
    public static var brightnessDebounceMilliseconds: Int

    /// Intercept F1/F2 and F10/F11/F12 media keys for external displays.
    /// Off by default — on by explicit opt-in (key capture must never be
    /// silent).
    @Storage(key: "interceptMediaKeys", defaultValue: false)
    public static var interceptMediaKeys: Bool

    /// Allow applying modes outside the safe-mode flag set (experimental).
    @Storage(key: "allowUnsafeInvalidModes", defaultValue: false)
    public static var allowUnsafeInvalidModes: Bool

    /// Auto-configure DDC features from the capabilities reply on first connect.
    @Storage(key: "ddcAutoConfigure", defaultValue: true)
    public static var ddcAutoConfigure: Bool

    /// Extra attempts after the first for a VCP read (some displays only
    /// answer on the 2nd-3rd try). Total attempts = retries + 1.
    @Storage(key: "ddcReadRetries", defaultValue: 2)
    public static var ddcReadRetries: Int

    /// Settle time between DDC request write and reply read, milliseconds
    /// (some displays need 50-100 ms).
    @Storage(key: "ddcSettleMilliseconds", defaultValue: 30)
    public static var ddcSettleMilliseconds: Int

    /// Minimum delay between two DDC read operations on the same display,
    /// milliseconds.
    ///
    /// Reads are paced like writes: a display's DDC controller answers less
    /// often the more it is asked, and a controller that answers rarely turns
    /// into a display whose brightness slider does nothing.
    @Storage(key: "ddcReadCooldownMilliseconds", defaultValue: 100)
    public static var ddcReadCooldownMilliseconds: Int

    /// How long a cached VCP read stays valid, seconds.
    ///
    /// A short cache keeps a panel refresh from turning into a burst of I2C
    /// traffic; a write to the same feature drops the entry, so the next read
    /// always asks the display.
    @Storage(key: "ddcReadCacheSeconds", defaultValue: 5)
    public static var ddcReadCacheSeconds: Int

    // MARK: XDR/HDR (Tier 2)

    /// Target for native XDR upscaling in nits (built-in XDR panel: up to 1600).
    @Storage(key: "xdrUpscaleTargetNits", defaultValue: 1600)
    public static var xdrUpscaleTargetNits: Int

    /// Clamp for the upscale target relative to the display's HDR maximum.
    @Storage(key: "xdrUpscaleMaxFactor", defaultValue: 3)
    public static var xdrUpscaleMaxFactor: Double

    /// Use the Metal software upscaling overlay when native upscaling is unavailable.
    /// Software boost overlay fallback for XDR upscaling when the native
    /// preset path is unavailable (write-protected on macOS 27). Defaults ON
    /// so the documented fallback actually works out of the box; users can
    /// disable the overlay explicitly.
    @Storage(key: "softwareUpscalingEnabled", defaultValue: true)
    public static var softwareUpscalingEnabled: Bool

    /// Combine hardware + software + XDR upscaling into one brightness slider.
    @Storage(key: "combinedBrightnessEnabled", defaultValue: false)
    public static var combinedBrightnessEnabled: Bool

    /// Dim-to-black (allows turning the panel fully black via software).
    @Storage(key: "dimToBlackEnabled", defaultValue: false)
    public static var dimToBlackEnabled: Bool

    // MARK: Below-floor brightness blend

    /// Carry the bottom of the brightness slider in software when the
    /// hardware cannot go that low (the "below-floor blend").
    ///
    /// Off by default: the blend needs a software overlay, and a monitor whose
    /// DDC scale reaches black gains nothing from it. It is enabled per
    /// display, because only a display with a high floor needs it.
    @Storage(key: "brightnessFloorBlendEnabled", defaultValue: false)
    public static var brightnessFloorBlendEnabled: Bool

    /// Where the below-floor blend hands over to the hardware, as a percentage
    /// of the hardware brightness scale.
    ///
    /// The default matches the point where a panel's own floor usually sits;
    /// a per-display override can move it.
    @Storage(key: "brightnessFloorBlendThresholdPercent", defaultValue: 15)
    public static var brightnessFloorBlendThresholdPercent: Double

    /// The below-floor blend configured for a display.
    ///
    /// A per-display override (stored as JSON under `floorBlend.<identity>`)
    /// wins; otherwise the global default applies — the global switch decides
    /// whether the blend is on at all, the global threshold where it hands
    /// over.
    public static func floorBlend(
        for identity: String,
        in defaults: UserDefaults = Settings.defaults
    ) -> BrightnessFloorBlend {
        let key = "floorBlend.\(identity)"
        if let data = defaults.data(forKey: key),
           let stored = try? JSONDecoder().decode(BrightnessFloorBlend.self, from: data) {
            return stored
        }
        return BrightnessFloorBlend(
            threshold: brightnessFloorBlendThresholdPercent / 100,
            isEnabled: brightnessFloorBlendEnabled,
            hardwareFloor: 0
        )
    }

    /// Store (or clear) the per-display below-floor blend override.
    public static func setFloorBlend(
        _ blend: BrightnessFloorBlend?,
        for identity: String,
        in defaults: UserDefaults = Settings.defaults
    ) {
        let key = "floorBlend.\(identity)"
        guard let blend else {
            defaults.removeObject(forKey: key)
            return
        }
        guard let data = try? JSONEncoder().encode(blend) else { return }
        defaults.set(data, forKey: key)
    }

    /// Allow the experimental direct color-table method (entitlement-gated on
    /// macOS 26+; has no effect there).
    @Storage(key: "allowExperimentalDirectXDR", defaultValue: false)
    public static var allowExperimentalDirectXDR: Bool

    // MARK: Virtual displays & layout (Tier 3)

    /// Reconnect virtual screens after wake / app start.
    @Storage(key: "reconnectVirtualScreensOnWake", defaultValue: true)
    public static var reconnectVirtualScreensOnWake: Bool

    /// Disconnect virtual screens while the session is locked.
    @Storage(key: "disconnectVirtualScreensOnLock", defaultValue: false)
    public static var disconnectVirtualScreensOnLock: Bool

    /// Auto-disconnect the built-in display when an external display connects
    /// (Apple Silicon only; experimental).
    @Storage(key: "autoDisconnectBuiltInOnExternal", defaultValue: false)
    public static var autoDisconnectBuiltInOnExternal: Bool

    /// Explicit override allowing the built-in display to be soft-disconnected
    /// on Macs where it may not reconnect without a reboot — the M3 MacBook Air
    /// and entry-level M3 MacBook Pro. Off by default; see
    /// `BuiltInDisconnectGuard`.
    @Storage(key: "allowBuiltInDisconnectOnAffectedMacs", defaultValue: false)
    public static var allowBuiltInDisconnectOnAffectedMacs: Bool

    /// Turn the built-in display off while an external display is attached, so
    /// the user works on the external screen.
    ///
    /// Off by default: switching a panel off without being asked is never
    /// silent. The decision itself lives in `DockedBuiltInPolicy`, which
    /// refuses on the Macs whose built-in panel may not come back without a
    /// reboot (see `BuiltInDisconnectGuard`).
    ///
    /// This is a *different* setting from `autoDisconnectBuiltInOnExternal`:
    /// that one keys on an external display becoming **active**, this one on
    /// an external display being **attached**.
    @Storage(key: "dockedBuiltInOffEnabled", defaultValue: false)
    public static var dockedBuiltInOffEnabled: Bool

    /// The displays whose brightness follows the built-in display's
    /// auto-brightness (the ambient sensor), as identity keys.
    ///
    /// An external monitor has no ambient sensor, so the only way for it to
    /// follow the room's light is to follow the built-in panel, which does.
    /// The list is a setting rather than a per-display flag because the
    /// *source* is the built-in display: what the user picks is the set of
    /// displays that follow it.
    ///
    /// Stored as one JSON array under `ambientBrightnessSyncFollowers.v1`.
    private static let ambientSyncFollowersKey = "ambientBrightnessSyncFollowers.v1"

    /// The identity keys of the displays that follow the built-in display's
    /// auto-brightness.
    public static func ambientSyncFollowers(
        in defaults: UserDefaults = Settings.defaults
    ) -> [String] {
        guard let data = defaults.data(forKey: ambientSyncFollowersKey),
              let identities = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return identities
    }

    /// Replace the list of displays that follow the built-in display's
    /// auto-brightness.
    public static func setAmbientSyncFollowers(
        _ identities: [String],
        in defaults: UserDefaults = Settings.defaults
    ) {
        guard !identities.isEmpty else {
            defaults.removeObject(forKey: ambientSyncFollowersKey)
            return
        }
        guard let data = try? JSONEncoder().encode(identities) else { return }
        defaults.set(data, forKey: ambientSyncFollowersKey)
    }

    /// Whether this display follows the built-in display's auto-brightness.
    public static func isAmbientSyncFollower(
        _ identity: String,
        in defaults: UserDefaults = Settings.defaults
    ) -> Bool {
        ambientSyncFollowers(in: defaults).contains(identity)
    }

    /// Turn the "follows the built-in display's auto-brightness" behaviour on
    /// or off for one display.
    public static func setAmbientSyncFollower(
        _ follows: Bool,
        for identity: String,
        in defaults: UserDefaults = Settings.defaults
    ) {
        var identities = ambientSyncFollowers(in: defaults)
        if follows {
            if !identities.contains(identity) { identities.append(identity) }
        } else {
            identities.removeAll { $0 == identity }
        }
        setAmbientSyncFollowers(identities, in: defaults)
    }

    /// Re-apply the saved display arrangement when the layout changes.
    @Storage(key: "layoutProtectionEnabled", defaultValue: false)
    public static var layoutProtectionEnabled: Bool

    /// Move the pointer across displays whose facing edges do not line up.
    ///
    /// Off by default because it moves the user's pointer — the same reason
    /// `experimentalCursorContainment` is off by default. It never fights the
    /// user for the pointer, only carries it over an edge macOS would stop at.
    @Storage(key: "edgeCrossingEnabled", defaultValue: false)
    public static var edgeCrossingEnabled: Bool

    /// Show currently-offline displays in the Settings per-display tab.
    @Storage(key: "showOfflineDisplays", defaultValue: true)
    public static var showOfflineDisplays: Bool

    /// Whether the per-display "Disable/Re-enable" (connect/disconnect)
    /// controls are offered in the UI.
    @Storage(key: "enableDisconnectOption", defaultValue: true)
    public static var enableDisconnectOption: Bool

    /// Keep the pointer off a streamed display so it never appears in the
    /// stream (#14). **Experimental** upstream (BetterDisplay 5.0.4+), and it
    /// moves the user's pointer, so it defaults to OFF and is honoured only
    /// when a stream explicitly asks for it.
    @Storage(key: "experimentalCursorContainment", defaultValue: false)
    public static var experimentalCursorContainment: Bool

    /// Persisted virtual screen configurations (JSON-encoded).
    private static let virtualScreensKey = "virtualScreens.v1"

    public static func loadVirtualScreens() -> [VirtualScreenConfig] {
        guard let data = defaults.data(forKey: virtualScreensKey),
              let configs = try? JSONDecoder().decode([VirtualScreenConfig].self, from: data) else {
            return []
        }
        return configs
    }

    /// Persisted per-display automation rules (JSON-encoded). Stored through
    /// `defaults` like every other setting, so the app and the CLI share one
    /// copy — a rule added from `fbdcli automation add` is visible to the app.
    private static let automationRulesKey = "automation.v1"

    public static func loadAutomationRules() -> [AutomationRule] {
        guard let data = defaults.data(forKey: automationRulesKey),
              let rules = try? JSONDecoder().decode([AutomationRule].self, from: data) else {
            return []
        }
        return rules
    }

    public static func saveAutomationRules(_ rules: [AutomationRule]) {
        guard let data = try? JSONEncoder().encode(rules) else { return }
        defaults.set(data, forKey: automationRulesKey)
    }

    /// Approval seals for the rules above, keyed by rule id — see
    /// `AutomationSeal`. A rule without a valid one never fires on its event.
    private static let automationSealsKey = "automation.v1.seals"

    static func loadAutomationSeals() -> [String: String] {
        defaults.dictionary(forKey: automationSealsKey) as? [String: String] ?? [:]
    }

    static func saveAutomationSeals(_ seals: [String: String]) {
        defaults.set(seals, forKey: automationSealsKey)
    }

    public static func saveVirtualScreens(_ configs: [VirtualScreenConfig]) {
        if let data = try? JSONEncoder().encode(configs) {
            defaults.set(data, forKey: virtualScreensKey)
        }
    }

    /// Persisted virtual-screen ↔ real-display associations (JSON-encoded), through
    /// the same `defaults` as everything else so the app and the CLI share one copy.
    ///
    /// The nested value type means these are keyed per virtual screen rather than
    /// stored as one blob with ids inside it — the difference that made the settings
    /// transfer in `DisplaySettingsTransfer` need two code paths.
    private static let virtualScreenAssociationsKey = "virtualScreenAssociations.v1"

    public static func loadVirtualScreenAssociations(
        in defaults: UserDefaults = Settings.defaults
    ) -> [VirtualScreenAssociation] {
        guard let data = defaults.data(forKey: virtualScreenAssociationsKey),
              let associations = try? JSONDecoder().decode([VirtualScreenAssociation].self, from: data) else {
            return []
        }
        return associations
    }

    public static func saveVirtualScreenAssociations(
        _ associations: [VirtualScreenAssociation],
        in defaults: UserDefaults = Settings.defaults
    ) {
        if associations.isEmpty {
            // An empty list means "no associations"; leaving an empty blob behind
            // would make `load` return [] for the wrong reason.
            defaults.removeObject(forKey: virtualScreenAssociationsKey)
            return
        }
        if let data = try? JSONEncoder().encode(associations) {
            defaults.set(data, forKey: virtualScreenAssociationsKey)
        }
    }

    // MARK: Integrations (Tier 5)

    /// Enable the local HTTP control API.
    /// Display IDs currently registered as FBD-created virtual screens
    /// (persisted so the CLI and other processes see them too).
    @Storage(key: "virtualDisplayIDs", defaultValue: [])
    public static var virtualDisplayIDs: [UInt32]

    @Storage(key: "httpServerEnabled", defaultValue: false)
    public static var httpServerEnabled: Bool

    /// Port for the HTTP control API (0 = ephemeral).
    @Storage(key: "httpServerPort", defaultValue: 8765)
    public static var httpServerPort: Int

    /// ACTUAL listening port of the running app's HTTP API (0 = not running).
    /// Written by the app after the server starts so fbdcli can discover an
    /// ephemeral port; never read by the app itself.
    @Storage(key: "httpServerActivePort", defaultValue: 0)
    public static var httpServerActivePort: Int

    /// Where secrets live (Keychain); swapped for an in-memory fake in tests.
    static var secretStore: SecretStore = KeychainSecretStore()

    /// Read a secret from `store`, migrating a legacy plaintext copy out of
    /// `defaults` ONLY when the Keychain item genuinely does not exist yet
    /// (`.notFound`) AND the write to `store` succeeds. Fails closed when the
    /// Keychain is locked/denied (`.unavailable`) or when migration cannot be
    /// persisted — never returns an unpersisted UserDefaults secret.
    static func secret(account: String, store: SecretStore, defaults: UserDefaults) -> String? {
        switch store.readResult(account: account) {
        case .found(let value) where !value.isEmpty:
            return value
        case .unavailable:
            return nil
        case .found, .notFound:
            break
        }
        guard let legacy = defaults.string(forKey: account), !legacy.isEmpty else { return nil }
        guard store.write(legacy, account: account) else {
            // Keep the legacy copy intact so nothing is lost, but fail closed.
            return nil
        }
        defaults.removeObject(forKey: account)
        return legacy
    }

    /// Existing token, or a fresh 256-bit one persisted to `store`. Fails
    /// closed: returns "" (API unusable, every request 401) if the Keychain is
    /// denied/unavailable or secure random bytes / persistence fail — never
    /// overwrites an existing Keychain item on ACL denial.
    static func apiToken(store: SecretStore, defaults: UserDefaults) -> String {
        switch store.readResult(account: "httpAPIToken") {
        case .found(let value) where !value.isEmpty:
            return value
        case .unavailable:
            return ""
        case .found, .notFound:
            break
        }
        if let migrated = secret(account: "httpAPIToken", store: store, defaults: defaults) {
            return migrated
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return ""
        }
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        guard store.write(token, account: "httpAPIToken") else {
            // Lost a race with the other process (app vs CLI), or the
            // Keychain is unavailable: adopt whatever is stored, else fail.
            return store.read(account: "httpAPIToken") ?? ""
        }
        return token
    }

    /// Bearer token for the HTTP control API, generated on first access and
    /// kept in the Keychain (shared with the CLI). Empty = unavailable; the
    /// API then rejects every request.
    public static var httpAPIToken: String {
        apiToken(store: secretStore, defaults: defaults)
    }

    /// Show the custom brightness/volume OSD overlay.
    /// Show the app in the Dock. A menu-bar app runs as an accessory — no Dock
    /// icon, no app-switcher entry — so this is the opt-in that makes it regular.
    @Storage(key: "showDockIcon", defaultValue: false)
    public static var showDockIcon: Bool

    /// Show a Dock icon briefly at launch, then drop back to accessory, so the app
    /// can be found in the Dock just after it opens without living there.
    @Storage(key: "briefDockIconAtStartup", defaultValue: false)
    public static var briefDockIconAtStartup: Bool

    /// The status item's icon. Persisted as the enum's raw SF Symbol name, like
    /// every other enum key; an unrecognized stored value degrades to the default
    /// rather than trapping.
    @Storage(key: "menuBarIcon", defaultValue: MenuBarIconStyle.default.rawValue)
    public static var menuBarIconRaw: String

    /// Typed view of `menuBarIconRaw`. The `@Storage` key above is the single
    /// persisted home; callers use this seam. The fallback is also what keeps the
    /// button drawable when the stored symbol cannot be resolved.
    public static var menuBarIcon: MenuBarIconStyle {
        get { MenuBarIconStyle(rawValue: menuBarIconRaw) ?? .default }
        set { menuBarIconRaw = newValue.rawValue }
    }

    /// Hide the status item while no display other than the built-in one is
    /// attached. Refused unless a Dock icon exists — see `MenuBarIconPolicy`,
    /// because hiding it with no Dock icon would leave the app unreachable.
    @Storage(key: "hideMenuBarIconWhenSingleDisplay", defaultValue: false)
    public static var hideMenuBarIconWhenSingleDisplay: Bool

    @Storage(key: "customOSDEnabled", defaultValue: true)
    public static var customOSDEnabled: Bool

    /// Persisted LG webOS client key scoped to a specific host so pairing keys
    /// are never leaked over cleartext `ws://` to a different host.
    public static func tvLGClientKey(forHost host: String) -> String {
        let normalized = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return "" }
        return secretStore.read(account: "tvLGClientKey.\(normalized)") ?? ""
    }

    public static func setTVLGClientKey(_ key: String, forHost host: String) {
        let normalized = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return }
        let account = "tvLGClientKey.\(normalized)"
        if key.isEmpty {
            secretStore.delete(account: account)
        } else {
            secretStore.write(key, account: account)
        }
    }

    /// Persisted LG webOS client key (legacy global accessor). Kept in the
    /// Keychain; new callers should use `tvLGClientKey(forHost:)`.
    public static var tvLGClientKey: String {
        get { secret(account: "tvLGClientKey", store: secretStore, defaults: defaults) ?? "" }
        set {
            if newValue.isEmpty {
                secretStore.delete(account: "tvLGClientKey")
            } else {
                secretStore.write(newValue, account: "tvLGClientKey")
            }
            defaults.removeObject(forKey: "tvLGClientKey")
        }
    }

    // MARK: EDID & config protection (Tier 4)

    /// Auto-apply a custom EDID when the display connects.
    @Storage(key: "autoApplyEDIDOverride", defaultValue: false)
    public static var autoApplyEDIDOverride: Bool

    /// Restore the factory EDID when the app quits (identity preservation).
    @Storage(key: "restoreFactoryEDIDOnQuit", defaultValue: true)
    public static var restoreFactoryEDIDOnQuit: Bool

    /// Re-apply the saved resolution/preset/brightness when a display reconnects.
    @Storage(key: "configProtectionEnabled", defaultValue: false)
    public static var configProtectionEnabled: Bool

    /// Persisted custom EDID per display identity (key: "edidOverride.<identity>", Data).
    public static func edidOverride(for identity: String) -> Data? {
        defaults.data(forKey: "edidOverride.\(identity)")
    }

    public static func setEDIDOverride(_ data: Data?, for identity: String) {
        if let data {
            defaults.set(data, forKey: "edidOverride.\(identity)")
        } else {
            defaults.removeObject(forKey: "edidOverride.\(identity)")
        }
    }

    /// The brightness FBD last set for a display, keyed by identity.
    ///
    /// This is the "stored control value" the startup policy acts on: what FBD believes
    /// the display is at, as opposed to what the display reports. **Absent** rather than
    /// zero for a display FBD has never driven, because 0 is a legitimate brightness and
    /// "never set" has to stay distinguishable from "fully dim".
    public static func storedBrightness(
        for identity: String,
        in defaults: UserDefaults = Settings.defaults
    ) -> Double? {
        defaults.object(forKey: "storedBrightness.\(identity)") as? Double
    }

    public static func setStoredBrightness(
        _ value: Double?,
        for identity: String,
        in defaults: UserDefaults = Settings.defaults
    ) {
        if let value {
            defaults.set(value, forKey: "storedBrightness.\(identity)")
        } else {
            defaults.removeObject(forKey: "storedBrightness.\(identity)")
        }
    }

    /// The rotation FBD last applied to a display, keyed by identity.
    ///
    /// Recorded because rotation cannot be **read**: there is no public API for it and no
    /// getter in the ledger, so what FBD applied is the only record of it — and therefore
    /// the only thing configuration protection can restore. A rotation applied by some
    /// other tool is invisible here, which is a real limitation and not a bug.
    public static func storedRotation(
        for identity: String,
        in defaults: UserDefaults = Settings.defaults
    ) -> Int? {
        defaults.object(forKey: "storedRotation.\(identity)") as? Int
    }

    public static func setStoredRotation(
        _ degrees: Int?,
        for identity: String,
        in defaults: UserDefaults = Settings.defaults
    ) {
        if let degrees {
            defaults.set(degrees, forKey: "storedRotation.\(identity)")
        } else {
            defaults.removeObject(forKey: "storedRotation.\(identity)")
        }
    }

    /// The colour profile FBD last applied, by path, keyed by identity.
    ///
    /// Stored as the profile's path rather than a URL object so the plist stays readable and
    /// a blob written elsewhere still decodes. Same reasoning as `storedRotation`: the
    /// current profile cannot be read back, so what FBD applied is the record.
    public static func storedColourProfile(
        for identity: String,
        in defaults: UserDefaults = Settings.defaults
    ) -> String? {
        defaults.string(forKey: "storedColourProfile.\(identity)")
    }

    public static func setStoredColourProfile(
        _ path: String?,
        for identity: String,
        in defaults: UserDefaults = Settings.defaults
    ) {
        if let path {
            defaults.set(path, forKey: "storedColourProfile.\(identity)")
        } else {
            defaults.removeObject(forKey: "storedColourProfile.\(identity)")
        }
    }

    /// Persisted layout anchors (JSON-encoded).
    private static let layoutAnchorsKey = "layoutAnchors.v1"

    public static func loadLayoutAnchors() -> [LayoutAnchor] {
        guard let data = defaults.data(forKey: layoutAnchorsKey),
              let anchors = try? JSONDecoder().decode([LayoutAnchor].self, from: data) else {
            return []
        }
        return anchors
    }

    public static func saveLayoutAnchors(_ anchors: [LayoutAnchor]) {
        if let data = try? JSONEncoder().encode(anchors) {
            defaults.set(data, forKey: layoutAnchorsKey)
        }
    }

    // MARK: App

    /// Launch at login (menu-bar setting; implemented in the app target).
    @Storage(key: "launchAtLogin", defaultValue: false)
    public static var launchAtLogin: Bool

    /// Keep the Mac awake while FBD runs, so a long transfer, render or presentation
    /// does not end with the display asleep. Held as a power assertion by the app
    /// process — see `KeepAwakeController` — so it necessarily ends with the app,
    /// which is why the toggle is app-side rather than in `fbdcli`.
    @Storage(key: "keepAwakeEnabled", defaultValue: false)
    public static var keepAwakeEnabled: Bool

    /// Match the GUI scale across a group's displays, by choosing the mode whose
    /// points-per-millimetre is closest to the reference display's. Off by default:
    /// it changes resolution, which moves every window on the display.
    @Storage(key: "uiScaleMatchingEnabled", defaultValue: false)
    public static var uiScaleMatchingEnabled: Bool

    /// How close counts as matched, as a percentage. 2% is a couple of hundredths of a
    /// point per millimetre at typical scales — below what the eye resolves across a
    /// desk, so a display inside it is left alone rather than moved for nothing.
    @Storage(key: "uiScaleMatchingTolerancePercent", defaultValue: 2.0)
    public static var uiScaleMatchingTolerancePercent: Double

    /// Show DDC-unavailable warning banner in the menu.
    @Storage(key: "showRosettaWarning", defaultValue: true)
    public static var showRosettaWarning: Bool

    /// Persisted rounded-corner radius per display identity (#21). 0 means "no
    /// mask" and is the default, so a display the user never touched never
    /// spawns an overlay.
    public static func cornerRadius(for identity: String) -> Double {
        defaults.double(forKey: "cornerRadius.\(identity)")
    }

    public static func setCornerRadius(_ radius: Double, for identity: String) {
        let key = "cornerRadius.\(identity)"
        if radius.isFinite && radius > 0 {
            defaults.set(radius, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    /// How a display is matched to its stored settings. Persisted as the enum's
    /// raw string, like every other enum key; an unrecognized stored value
    /// degrades to the default rather than trapping.
    @Storage(key: "displayIdentityMethod", defaultValue: DisplayIdentityMethod.default.rawValue)
    public static var displayIdentityMethodRaw: String

    /// Typed view of `displayIdentityMethodRaw`. The `@Storage` key above is the
    /// single persisted home; callers use this seam.
    ///
    /// Changing this re-keys every per-display setting. It is deliberately not
    /// migrated automatically: a silent re-key that guessed wrong would strand
    /// settings, so `DisplaySettingsTransfer` is an explicit step instead.
    public static var displayIdentityMethod: DisplayIdentityMethod {
        get { DisplayIdentityMethod(rawValue: displayIdentityMethodRaw) ?? .default }
        set { displayIdentityMethodRaw = newValue.rawValue }
    }

    /// Per-display persisted DDC feature availability (VCP codes), keyed by display identity.
    public static func ddcFeatures(for identity: String) -> Set<UInt8> {
        let key = "ddcFeatures.\(identity)"
        let raw = defaults.array(forKey: key) as? [Int] ?? []
        return Set(raw.compactMap { UInt8(exactly: $0) })
    }

    public static func setDDCFeatures(_ features: Set<UInt8>, for identity: String) {
        let key = "ddcFeatures.\(identity)"
        defaults.set(features.map { Int($0) }.sorted(), forKey: key)
    }

    public static func clearDDCFeatures(for identity: String) {
        defaults.removeObject(forKey: "ddcFeatures.\(identity)")
    }

    // MARK: Keyboard control target (BetterDisplay parity)

    /// Which screen the hardware brightness/volume media keys act on. Persisted
    /// as the enum's raw string through `defaults`, like every other key. An
    /// unrecognized stored value degrades to the default rather than trapping.
    @Storage(key: "keyboardControlTarget", defaultValue: KeyboardControlTarget.default.rawValue)
    public static var keyboardControlTargetRaw: String

    /// Typed view of `keyboardControlTargetRaw`. The `@Storage` key above is the
    /// single persisted home; callers use this seam.
    public static var keyboardControlTarget: KeyboardControlTarget {
        get { KeyboardControlTarget(rawValue: keyboardControlTargetRaw) ?? .default }
        set { keyboardControlTargetRaw = newValue.rawValue }
    }

    // MARK: Lock dim (screensaver / lock)

    /// Dim the display while the screen is locked or the screensaver is up.
    /// Read/written by `LockDimController` through `defaults`, so the app and
    /// the CLI share one copy.
    @Storage(key: "lockDimEnabled", defaultValue: false)
    public static var lockDimEnabled: Bool

    /// Brightness percentage (0…100) the display dims to while locked. Default
    /// matches `LockDimPolicy.defaultTargetPercent` — keep the two in sync.
    @Storage(key: "lockDimTargetPercent", defaultValue: 10)
    public static var lockDimTargetPercent: Double

    // MARK: Brightness preferences (BetterDisplay-parity model)

    /// Persisted *global* brightness-model preferences (JSON-encoded) — the
    /// knobs that shape the combined-brightness curve. These describe the
    /// model, not one monitor, so they are not per-display; they are stored
    /// through `defaults` (the single write path) like every other setting.
    ///
    /// Reads are normalised through `BrightnessPreferences.clamped()`, so a
    /// hand-edited or legacy blob can never surface an inverted or
    /// non-finite range; an absent blob yields `.standard`.
    private static let brightnessPreferencesKey = "brightnessPreferences.v1"

    public static var brightnessPreferences: BrightnessPreferences {
        get {
            guard let data = defaults.data(forKey: brightnessPreferencesKey),
                  let prefs = try? JSONDecoder().decode(BrightnessPreferences.self, from: data) else {
                return .standard
            }
            return prefs.clamped()
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue.clamped()) else { return }
            defaults.set(data, forKey: brightnessPreferencesKey)
        }
    }

    /// Compact one-line rendering of the brightness model for the masked
    /// settings dump, so a bug report carries the curve's shape without a JSON
    /// blob.
    static var debugBrightnessPreferences: String {
        let p = brightnessPreferences
        return "preferHardware=\(p.preferHardwareControl ? "on" : "off") "
            + "hardwareNits=\(Int(p.hardwareMinNits))-\(Int(p.hardwareMaxNits)) "
            + "hdrPeakNits=\(Int(p.hdrPeakSDRNits))/\(Int(p.hdrPeakHDRNits)) "
            + "softwareZero=\(Int(p.softwareZeroPercent))% "
            + "minHardware=\(Int(p.minHardwarePercent))% "
            + "switchover=\(Int(p.dimmingSwitchoverPercent))% "
            + "upscaleMax=\(Int(p.upscaleMaxPercent))% "
            + "startup=\(p.startupControlValuePolicy.rawValue)"
    }

    // MARK: Network devices (TV / AVR registry)

    /// Storage key for the saved network-device registry. Exposed so
    /// `NetworkDeviceRegistry` writes through this one path rather than a
    /// second one.
    static let networkDevicesKey = "networkDevices.v1"

    /// Storage key for the display → network-device attachments
    /// (`displayIdentity` → device name). Same single write path.
    static let networkDeviceAttachmentsKey = "networkDeviceAttachments.v1"

    /// Storage key for the HUD's style.
    static let osdStyleKey = "osdStyle.v1"
}

/// Property-wrapper helper backing a UserDefaults key.
@propertyWrapper
public struct Storage<T> {
    private let key: String
    private let defaultValue: T
    private let defaults: UserDefaults

    public init(key: String, defaultValue: T, suite: String = "dev.fisifla.fbd") {
        self.key = key
        self.defaultValue = defaultValue
        // Inside the app bundle, standard defaults already use the suite domain
        // (bundle id); using an explicit suite of the same name is broken.
        // Custom suites (tests) always use the suite.
        if suite == "dev.fisifla.fbd" && Bundle.main.bundleIdentifier == "dev.fisifla.fbd" {
            self.defaults = .standard
        } else {
            self.defaults = UserDefaults(suiteName: suite) ?? .standard
        }
    }

    public var wrappedValue: T {
        get { defaults.object(forKey: key) as? T ?? defaultValue }
        set { defaults.set(newValue, forKey: key) }
    }
}
