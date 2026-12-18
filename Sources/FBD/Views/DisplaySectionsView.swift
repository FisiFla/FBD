import AppKit
import FBDCore
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// The per-display sections: Resolutions, XDR / HDR, Color Profile and EDID, each a section
/// header over flat checkmark rows. Each owns its subsystem's state and helpers:
/// - XDR upscale target (slider-local value + trailing debounce),
/// - EDID export/override/restore (controller + exported data + status),
/// - color profiles (controller + lazily loaded list).
@MainActor
struct DisplaySectionsView: View {
    @ObservedObject var display: Display
    @ObservedObject private var settings = SettingsObserver.shared
    /// Bumped after actions that other views read back (EDID / color-profile
    /// changes) so the whole row re-renders, e.g. the options menu's
    /// "Color Mode" checkmarks.
    @Binding var refreshTick: Int
    /// Bumped by the host's `.fbdDisplayUpdated` handler; any change
    /// here re-syncs the XDR upscale slider with the display's effective
    /// target.
    let xdrSyncRequest: Int
    /// False on the popover's display page, which lists resolutions itself (with refresh rates
    /// and a link to the All Modes page). Defaulted so the Settings call sites are unchanged.
    var showsResolutions = true

    // MARK: XDR upscale target (slider-local, trailing-debounced)

    /// XDR upscale target while the slider is being dragged (written through
    /// locally so the thumb tracks the finger; persisted via the controller,
    /// trailing-debounced so we don't hammer the WindowServer).
    @State private var upscaleTargetNits: Double = 0
    @State private var upscaleDebounceWorkItem: DispatchWorkItem?

    // MARK: EDID & color profile (Tier 4)

    /// Shared EDID controller so factory-EDID capture and quit-time restore
    /// stay consistent between AppCore and the per-display UI.
    private var edidController: EDIDController { EDIDController.shared }
    @State private var colorProfileController = ColorProfileController()
    @State private var confirmingEDIDOverride = false
    @State private var confirmingEDIDRestore = false
    /// Whether the resolution list is showing every mode rather than the curated few.
    /// Per-instance view state, so it resets when the panel is rebuilt — which is fine, the
    /// curated list is the default anyone wants on opening.
    @State private var showAllModes = false
    /// Exported EDID + parsed summary + cached hex dump shown inside the EDID disclosure.
    @State private var edidData: Data?
    @State private var edidHexText: String = ""
    @State private var edidSummary: EDIDParser.ParsedEDID?
    /// Last EDID action result ("…applied", "…failed") for inline feedback.
    @State private var edidStatus: String?
    @State private var edidStatusIsError = false
    /// Color profiles, loaded lazily once per row appearance.
    @State private var colorProfiles: [ColorProfile] = []
    @State private var colorProfilesLoaded = false

    // MARK: HiDPI smooth scaling

    /// The HiDPI override service. Held in @State like the EDID controller so
    /// the per-display state survives body evaluations.
    @State private var hiDPIService = HiDPIOverrideService.shared
    /// Whether a smooth-scaling override is installed for this display.
    @State private var hiDPIInstalled = false
    /// Last HiDPI action result for inline feedback.
    @State private var hiDPIStatus: String?
    @State private var hiDPIStatusIsError = false
    /// The number of scaled modes the ladder carries, shown as the status.
    @State private var hiDPIModeCount = 0

    var body: some View {
        VStack(alignment: .leading, spacing: FBDTheme.spacingL) {
            if showsResolutions && !display.modes.isEmpty {
                TitledSection("Resolutions") { resolutionsList }
            }
            if display.isXDRCapable || display.isHDRModeCapable {
                TitledSection("XDR / HDR") { xdrControls }
            }
            colorProfileControls
            if !display.isBuiltin {
                TitledSection("EDID") { edidControls }
            }
            // Hidden, not greyed: a display that cannot carry an override has
            // nothing to offer here.
            if hiDPIService.isSupported(for: display) {
                TitledSection("HiDPI") { hiDPIControls }
            }
            // Hidden, not greyed: the built-in panel's brightness reaches zero
            // on its own, so there is no floor for the blend to reach past.
            if !display.isBuiltin {
                TitledSection("Brightness blend") { floorBlendControls }
                TitledSection("Connection") { connectionControls }
            }
        }
        .onAppear {
            syncUpscaleTarget()
            loadColorProfilesIfNeeded()
            refreshHiDPIState()
        }
        .onChange(of: display.isXDRUpscaled) { upscaled in
            if upscaled { syncUpscaleTarget() }
        }
        .onChange(of: xdrSyncRequest) { _ in
            syncUpscaleTarget()
        }
    }

    // MARK: - Resolutions

    private var resolutionsList: some View {
        // A short list with the mode in effect on it, and the rest one click away. The whole
        // list inline is not a list — this display reports 132 modes — and reaching a
        // resolution through the ⋯ submenu costs three clicks, so neither extreme is right.
        let offered = display.offeredModes
        let curated = ModeListLogic.curated(modes: offered, current: display.currentMode)
        return VStack(alignment: .leading, spacing: 0) {
            if offered.isEmpty {
                Text("No modes available")
                    .font(FBDTheme.Font.secondary)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(showAllModes ? offered : curated, id: \.self) { mode in
                    modeRow(mode)
                }
                if CuratedModes.hidesAnything(from: offered, current: display.currentMode) {
                    FBDListRow(
                        symbol: showAllModes ? "chevron.up" : "list.bullet",
                        title: showAllModes ? "Show Fewer" : "Show All \(offered.count) Modes"
                    ) {
                        showAllModes.toggle()
                    }
                }
            }
        }
    }

    /// One row of the resolution list: the mode, its refresh rate and HiDPI badge, and a
    /// checkmark when it is the mode in effect — the checkmark column Crisp's menus guidance
    /// asks for, on every row rather than only some.
    private func modeRow(_ mode: DisplayMode) -> some View {
        FBDListRow(
            symbol: "rectangle",
            verbatim: mode.label,
            value: modeDetail(mode),
            isChecked: mode == display.currentMode
        ) {
            DisplayController.shared.applyMode(mode, to: display)
        }
    }

    private func modeDetail(_ mode: DisplayMode) -> String? {
        let parts = [mode.refreshLabel, mode.isHiDPI ? String(localized: "HiDPI") : ""].filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: - EDID (Tier 4)

    private var edidControls: some View {
        VStack(alignment: .leading, spacing: FBDTheme.spacingS) {
            VStack(alignment: .leading, spacing: 0) {
                FBDListRow(symbol: "square.and.arrow.up", title: "Export EDID…") { exportEDID() }
                FBDListRow(symbol: "square.and.arrow.down", title: "Apply override…", role: .destructive) {
                    confirmingEDIDOverride = true
                }
                FBDListRow(symbol: "arrow.uturn.backward", title: "Restore factory") { confirmingEDIDRestore = true }
            }
            .fbdConfirmation(
                "Apply an EDID override?",
                isPresented: $confirmingEDIDOverride,
                confirm: "Choose file…",
                message: "A wrong EDID can leave the display unusable until it is restored or FBD is launched in safe mode."
            ) {
                applyOverrideFromFile()
            }
            .fbdConfirmation(
                "Restore the factory EDID?",
                isPresented: $confirmingEDIDRestore,
                confirm: "Restore factory"
            ) {
                restoreFactoryEDID()
            }

            if let edidSummary {
                summaryRow("Manufacturer", edidSummary.manufacturer)
                summaryRow("Product code", "\(edidSummary.productCode) (0x\(String(format: "%04X", edidSummary.productCode)))")
                summaryRow("Serial", "\(edidSummary.serialNumber)")
                summaryRow("Year", edidSummary.weekOfManufacture == 0
                    ? "\(edidSummary.yearOfManufacture)"
                    : "Week \(edidSummary.weekOfManufacture), \(edidSummary.yearOfManufacture)")
                summaryRow("Name", edidSummary.monitorName ?? "—")
                if let timing = edidSummary.preferredTiming {
                    summaryRow("Preferred timing", "\(timing.width)×\(timing.height)")
                } else {
                    summaryRow("Preferred timing", "—")
                }
                summaryRow("Checksum", edidSummary.isChecksumValid ? "valid" : "INVALID")
            }

            if let edidData {
                Text("Hex dump (\(edidData.count) bytes)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ScrollView([.vertical, .horizontal]) {
                    Text(edidHexText)
                        .font(.system(.caption2, design: .monospaced))
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 110)
                FBDListRow(symbol: "square.and.arrow.down.on.square", title: "Save to file…") { saveEDIDToFile() }
            }

            if let edidStatus {
                Text(edidStatus)
                    .font(.caption)
                    .foregroundStyle(edidStatusIsError ? Color.red : Color.secondary)
            }

            if let saved = edidController.savedOverride(for: display) {
                Text("Override saved (\(saved.count) bytes) — auto-applies on connect")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("No saved override")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - HiDPI smooth scaling

    private var hiDPIControls: some View {
        VStack(alignment: .leading, spacing: FBDTheme.spacingS) {
            VStack(alignment: .leading, spacing: 0) {
                FBDListRow(symbol: "arrow.up.left.and.arrow.down.right", title: "Install smooth scaling") {
                    installSmoothScaling()
                }
                if hiDPIInstalled {
                    FBDListRow(symbol: "arrow.uturn.backward", title: "Remove smooth scaling", role: .destructive) {
                        removeSmoothScaling()
                    }
                }
            }

            Text(hiDPIExplanation)
                .font(.caption)
                .foregroundStyle(.secondary)

            if let hiDPIStatus {
                Text(hiDPIStatus)
                    .font(.caption)
                    .foregroundStyle(hiDPIStatusIsError ? Color.red : Color.secondary)
            }
        }
    }

    /// What installing will do, said plainly.
    ///
    /// The password is mentioned only when one is really asked for: a button
    /// that claims it will prompt and then does not is a small lie, and one
    /// that prompts when it has nothing to write is a worse one.
    private var hiDPIExplanation: String {
        let count = hiDPIModeCount
        if hiDPIInstalled {
            return String(localized: "Smooth scaling is installed (\(count) scaled modes). Removing it restores the display's own modes.")
        }
        if hiDPIService.smoothScalingWouldPrompt(for: display) {
            return String(localized: "Installs \(count) scaled modes between the native size and half of it. macOS will ask for an administrator password.")
        }
        return String(localized: "Installs \(count) scaled modes between the native size and half of it.")
    }

    private func refreshHiDPIState() {
        guard hiDPIService.isSupported(for: display) else { return }
        hiDPIInstalled = hiDPIService.isInstalled(for: display)
        hiDPIModeCount = hiDPIService.ladder(for: display)?.count ?? 0
    }

    private func installSmoothScaling() {
        switch hiDPIService.installSmoothScaling(for: display) {
        case .success:
            hiDPIStatusIsError = false
            hiDPIStatus = String(localized: "Smooth scaling installed.")
        case .failure(let error):
            hiDPIStatusIsError = true
            hiDPIStatus = hiDPIMessage(for: error)
        }
        refreshHiDPIState()
    }

    private func removeSmoothScaling() {
        switch hiDPIService.removeSmoothScaling(for: display) {
        case .success:
            hiDPIStatusIsError = false
            hiDPIStatus = String(localized: "Smooth scaling removed.")
        case .failure(let error):
            hiDPIStatusIsError = true
            hiDPIStatus = hiDPIMessage(for: error)
        }
        refreshHiDPIState()
    }

    // MARK: - Below-floor brightness blend

    /// Whether the below-floor blend is on for this display.
    ///
    /// The blend reaches past the panel's own floor in software, so it only
    /// makes sense for a display that has one.
    private var floorBlendEnabled: Bool {
        Settings.floorBlend(for: display.identityKey).isEnabled
    }

    private var floorBlendControls: some View {
        VStack(alignment: .leading, spacing: FBDTheme.spacingS) {
            FBDListRow(
                symbol: "circle.lefthalf.filled",
                title: "Below-floor blend",
                isChecked: floorBlendEnabled
            ) {
                toggleFloorBlend()
            }

            Text("Reaches the bottom of the brightness slider in software. Needs Screen Recording permission.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func toggleFloorBlend() {
        var blend = Settings.floorBlend(for: display.identityKey)
        blend.isEnabled.toggle()
        Settings.setFloorBlend(blend, for: display.identityKey)
        DisplayController.shared.setFloorBlend(blend.isEnabled, threshold: nil, for: display)
        refreshTick += 1
    }

    // MARK: - Connection

    /// A controller for the remembered-disconnect memory.
    ///
    /// The memory is a store of its own, so a fresh controller reads and
    /// writes the same defaults the app does.
    private var disconnectMemory: DisconnectController {
        DisconnectController()
    }

    /// Whether the display is currently in use.
    private var isConnected: Bool {
        display.isActive
    }

    /// Whether the display is remembered as "keep it off".
    private var remembersDisconnect: Bool {
        disconnectMemory.isDisconnectRemembered(for: display)
    }

    private var connectionControls: some View {
        VStack(alignment: .leading, spacing: 0) {
            FBDListRow(
                symbol: "display",
                title: isConnected ? "Disconnect display" : "Reconnect display",
                role: isConnected ? .destructive : nil
            ) {
                toggleConnection()
            }
            FBDListRow(
                symbol: "pin",
                title: "Remember this display as off",
                isChecked: remembersDisconnect
            ) {
                toggleRememberDisconnect()
            }
        }
    }

    private func toggleConnection() {
        if isConnected {
            DisplayController.shared.setDisplayConnected(false, remember: remembersDisconnect, for: display)
        } else {
            // Reconnecting forgets the memory: the display is on, so there is
            // nothing left to remember.
            DisplayController.shared.setDisplayConnected(true, remember: false, for: display)
        }
    }

    private func toggleRememberDisconnect() {
        let controller = disconnectMemory
        if controller.isDisconnectRemembered(for: display) {
            controller.forgetDisconnect(for: display)
        } else {
            controller.rememberDisconnect(for: display)
        }
        refreshTick += 1
    }

    private func hiDPIMessage(for error: HiDPIOverrideError) -> String {
        switch error {
        case .privilegeDeclined:
            return String(localized: "The administrator password was not entered — nothing was changed.")
        case .executionFailed(let message):
            return String(localized: "Failed: \(message)")
        case .unsupportedDisplay:
            return String(localized: "This display cannot carry a smooth-scaling override.")
        }
    }

    private func summaryRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(minWidth: 72, idealWidth: 96, alignment: .leading)
            Text(value)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(.caption)
    }

    private func exportEDID() {
        guard let data = edidController.exportEDID(for: display) else {
            edidStatus = String(localized: "Could not read EDID for this display")
            edidStatusIsError = true
            return
        }
        edidData = data
        edidHexText = hexDump(data)
        edidSummary = EDIDParser.parse(data)
        edidStatus = String(localized: "Exported \(data.count)-byte EDID")
        edidStatusIsError = false
    }

    private func saveEDIDToFile() {
        guard let edidData else { return }
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.title = "Save EDID"
        panel.nameFieldStringValue = "FBD-EDID-\(display.identityKey).bin"
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [UTType(filenameExtension: "bin") ?? .data]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try edidData.write(to: url)
                edidStatus = String(localized: "Saved to \(url.lastPathComponent)")
                edidStatusIsError = false
            } catch {
                edidStatus = String(localized: "Save failed: \(error.localizedDescription)")
                edidStatusIsError = true
            }
        }
    }

    private func applyOverrideFromFile() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "Choose EDID file"
        panel.allowedContentTypes = [UTType(filenameExtension: "bin") ?? .data]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            guard let data = try? Data(contentsOf: url) else {
                edidStatus = String(localized: "Could not read \(url.lastPathComponent)")
                edidStatusIsError = true
                return
            }
            if edidController.applyOverride(data, for: display) {
                edidData = data
                edidHexText = hexDump(data)
                edidSummary = EDIDParser.parse(data)
                edidStatus = String(localized: "Override applied (\(data.count) bytes)")
                edidStatusIsError = false
            } else {
                edidStatus = edidController.isAvailable
                    ? String(localized: "Failed to apply override")
                    : String(localized: "Failed — EDID override requires Apple Silicon")
                edidStatusIsError = true
            }
            refreshTick += 1
        }
    }

    private func restoreFactoryEDID() {
        // Pass the current export (or fetch one) as the caller-provided
        // original; the controller prefers its own factory capture.
        let original = edidData ?? edidController.exportEDID(for: display)
        if edidController.restoreFactory(originalEDID: original, for: display) {
            edidStatus = String(localized: "Factory EDID restored")
            edidStatusIsError = false
        } else {
            edidStatus = edidController.isAvailable
                ? String(localized: "Failed to restore factory EDID")
                : String(localized: "Failed — EDID override requires Apple Silicon")
            edidStatusIsError = true
        }
        refreshTick += 1
    }

    /// 16 bytes per line, offset + hex + ASCII gutter.
    private func hexDump(_ data: Data) -> String {
        let bytes = [UInt8](data)
        var lines: [String] = []
        var offset = 0
        while offset < bytes.count {
            let chunk = bytes[offset..<min(offset + 16, bytes.count)]
            let hex = chunk.map { String(format: "%02X", $0) }.joined(separator: " ")
            let ascii = chunk.map { byte -> Character in
                (32...126).contains(byte) ? Character(UnicodeScalar(byte)) : "."
            }
            lines.append(String(format: "%04X  %-47@  %@", offset, hex, String(ascii)))
            offset += 16
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Color profile (Tier 4)

    /// Always visible once profiles exist for this display. Selection is the
    /// display's current default profile URL; picking one applies it.
    private var colorProfileControls: some View {
        Group {
            if !colorProfiles.isEmpty {
                TitledSection("Color Profile") {
                    // Read once per render: each read is a ColorSync query.
                    let current = colorProfileBinding.wrappedValue
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(colorProfiles) { profile in
                            FBDListRow(
                                symbol: "paintpalette",
                                verbatim: profile.name,
                                isChecked: profile.url == current
                            ) {
                                colorProfileBinding.wrappedValue = profile.url
                            }
                        }
                        FBDListRow(symbol: "arrow.uturn.backward", title: "Restore Default") {
                            if colorProfileController.restoreDefault(for: display) {
                                refreshTick += 1
                            }
                        }
                        .disabled(current == nil)
                    }
                }
            }
        }
    }

    /// get = current default; set = apply (matches the Binding get/set pattern
    /// used by the mute/XDR toggles).
    private var colorProfileBinding: Binding<URL?> {
        Binding(
            get: { colorProfileController.defaultProfile(for: display) },
            set: { url in
                guard let url else { return }
                if colorProfileController.applyProfile(url, for: display) {
                    refreshTick += 1
                }
            }
        )
    }

    /// Load profiles once per row appearance; empty result keeps the picker hidden.
    private func loadColorProfilesIfNeeded() {
        guard !colorProfilesLoaded else { return }
        colorProfilesLoaded = true
        colorProfiles = colorProfileController.profiles(for: display)
    }

    // MARK: - XDR / HDR controls

    private var xdrControls: some View {
        VStack(alignment: .leading, spacing: FBDTheme.spacingS) {
            if display.isXDRCapable {
                xdrUpscaleControls
            }

            if display.isHDRModeCapable {
                Toggle("HDR mode", isOn: Binding(
                    get: { display.isHDRModeEnabled },
                    set: { DisplayController.shared.setHDRMode($0, on: display) }
                ))
                .toggleStyle(.fbdTrailingSwitch)
                .controlSize(.small)
                .padding(.horizontal, FBDTheme.spacingM)
            }
        }
    }

    @ViewBuilder
    private var xdrUpscaleControls: some View {
        Toggle("XDR upscaling", isOn: Binding(
            get: { display.isXDRUpscaled },
            set: { on in
                if on {
                    DisplayController.shared.setXDRUpscaleTarget(Int(Settings.xdrUpscaleTargetNits), on: display)
                } else {
                    DisplayController.shared.disableXDRUpscaling(on: display)
                }
            }
        ))
        .toggleStyle(.fbdTrailingSwitch)
        .controlSize(.small)
        // Non-row controls sit on the rows' inset so they line up with the icon chips.
        .padding(.horizontal, FBDTheme.spacingM)

        if display.isXDRUpscaled {
            upscaleSlider
                .padding(.horizontal, FBDTheme.spacingM)
            Text("Upscaled to \(display.xdrUpscaleTargetNits ?? Settings.xdrUpscaleTargetNits) nits")
                .font(FBDTheme.Font.secondary)
                .foregroundStyle(.secondary)
                .padding(.horizontal, FBDTheme.spacingM)
        }

        if !validPresets.isEmpty {
            Text("Preset")
                .font(FBDTheme.Font.secondary)
                .foregroundStyle(.secondary)
                .padding(.top, FBDTheme.spacingXS)
                .padding(.horizontal, FBDTheme.spacingM)
            let active = presetBinding.wrappedValue
            VStack(alignment: .leading, spacing: 0) {
                ForEach(validPresets) { preset in
                    FBDListRow(
                        symbol: "sun.max",
                        verbatim: preset.name,
                        isChecked: preset.index == active
                    ) {
                        presetBinding.wrappedValue = preset.index
                    }
                }
            }
        }
    }

    private var upscaleSlider: some View {
        Group {
            if let range = upscaleRange {
                HStack(spacing: 8) {
                    Text("Target")
                        .font(FBDTheme.Font.secondary)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .leading)
                    FDBSlider(
                        value: Binding(
                            get: { upscaleTargetNits },
                            set: { newValue in
                                upscaleTargetNits = newValue
                                scheduleUpscaleTargetWrite(Int(newValue))
                            }
                        ),
                        in: range,
                        accessibilityLabel: String(localized: "XDR upscale target for \(display.name)"),
                        // A closure returning a String is verbatim, so this one has to look its own
                        // text up — `String(localized:)` uses the same `%lld nits` key SwiftUI
                        // generates for the interpolated `Text` sites.
                        valueText: { String(localized: "\(Int($0.rounded())) nits") }
                    )
                    Text("\(Int(upscaleTargetNits)) nits")
                        .font(FBDTheme.Font.secondary)
                        .monospacedDigit()
                        .frame(width: 64, alignment: .trailing)
                }
            }
        }
    }

    private var validPresets: [XDRPreset] {
        display.presets.filter { $0.isValid }
    }

    /// Slider bounds from the first valid preset: min slider brightness…HDR max.
    private var upscaleRange: ClosedRange<Double>? {
        guard let preset = validPresets.first,
              preset.maxHDRLuminance > preset.minSliderBrightness else { return nil }
        return Double(preset.minSliderBrightness)...Double(preset.maxHDRLuminance)
    }

    private var presetBinding: Binding<Int> {
        Binding(
            get: { display.activePresetIndex ?? SkyLightAPI.factoryDefaultPresetIndex(for: display.id) },
            set: { DisplayController.shared.selectPreset($0, on: display) }
        )
    }

    /// Keep the slider's local value in sync with the display's effective
    /// target, clamped to the slider range.
    private func syncUpscaleTarget() {
        guard display.isXDRUpscaled, let range = upscaleRange else { return }
        let raw = Double(display.xdrUpscaleTargetNits ?? Settings.xdrUpscaleTargetNits)
        upscaleTargetNits = min(max(raw, range.lowerBound), range.upperBound)
    }

    /// Trailing-debounced write of the upscale target: the slider drags at
    /// ~60 Hz and every change re-applies, but SLS preset writes are coalesced
    /// to one write 150 ms after the drag settles.
    private func scheduleUpscaleTargetWrite(_ nits: Int) {
        upscaleDebounceWorkItem?.cancel()
        let workItem = DispatchWorkItem {
            Task { @MainActor in
                DisplayController.shared.setXDRUpscaleTarget(nits, on: display)
            }
        }
        upscaleDebounceWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150), execute: workItem)
    }
}
