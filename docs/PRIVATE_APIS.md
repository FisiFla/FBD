# FBD — Private API registry

Every private API used by FBD, its verification source, and the tier that consumes it.
Signatures were verified against the macOS 27 dyld export trie (`dyld_info -exports`),
and FOSS implementations (lunar, displayplacer).

## Declared in `Sources/CPrivateAPI/include/fbd_private_api.h`

| API | Source | Used by | Tier |
|---|---|---|---|
| `CGSGetDisplayList` | displayplacer | CGSAPI | 1 |
| `CGSGetCurrentDisplayMode` | displayplacer | CGSAPI / ResolutionController | 1 |
| `CGSGetNumberOfDisplayModes` | displayplacer | CGSAPI | 1 |
| `CGSGetDisplayModeDescriptionOfLength` (struct `CGSDisplayModeDescription`, 212 B) | displayplacer `CDStructures.h` | CGSAPI | 1 |
| `CGSConfigureDisplayMode` | displayplacer | CGSAPI / ResolutionController | 1 |
| `CGSConfigureDisplayEnabled` | displayplacer | (declared; used in Tier 3 soft-disconnect) | 3 |
| `DisplayServicesGetBrightness / SetBrightness` | lunar Bridge.h, dyld exports | DisplayServicesAPI / AppleController | 1 |
| `DisplayServicesGetLinearBrightness / SetLinearBrightness` | lunar Bridge.h | AppleController | 1 |
| `DisplayServicesCanChangeBrightness` | lunar Bridge.h | AppleController | 1 |
| `DisplayServicesHasAmbientLightCompensation` | lunar Bridge.h | AppleController | 1 |
| `DisplayServicesAmbientLightCompensationEnabled / EnableAmbientLightCompensation` | lunar Bridge.h | AppleController | 1 |
| `DisplayServicesResetAmbientLight` | lunar Bridge.h | (declared; auto-brightness reset) | 2 |
| `DisplayServicesRegisterForBrightnessChangeNotifications` (+unregister) | lunar Bridge.h | (declared; brightness sync owns a global registry) | 2 |
| `IOAVServiceCreateWithService` | IOKit dyld exports | IOAVServiceAPI / ExternalController (DDC audit: `docs/ddc-equivalence.md`) | 1 |
| `IOAVServiceReadI2C / WriteI2C` | lunar arm64 path | IOAVServiceAPI / DDCController (DDC audit: `docs/ddc-equivalence.md`) | 1 |
| `IOAVServiceCopyEDID` | IOKit dyld exports | IOAVServiceAPI (Tier 4 EDID) | 4 |
| `SLSMainConnectionID` | yabai/skhd headers | SkyLightAPI | 1 |
| `SLSDetectDisplays` | IOKit dyld exports | SkyLightAPI / ResolutionController | 1 |

## Tier 2 declared (verified by live probe on macOS 27)

| API | Status on macOS 27 | Used by |
|---|---|---|
| `SLSDisplayCopyPresetData(display, index)` | ✅ reads work; 4 factory presets + blank slots 11–15 on built-in XDR | SkyLightAPI / XDRNativeController |
| `SLSDisplaySetPresetData(display, index, dict)` | ⚠️ **write-protected** — returns `CGError` and silently no-ops on valid AND blank slots (readback unchanged); `makeValidWithSettings:` (MonitorPanel) also restricted | XDRNativeController (self-tests, falls back to software upscaling) |
| `SLSDisplaySetActivePresetIndex(display, index)` | ✅ works (preset switch verified live) | XDRNativeController / preset picker |
| `SLSDisplayGetActivePresetIndex(display)` | ❌ 1-arg signature (`CGDirectDisplayID`); returns -1 on macOS 27 — use `SLSDisplayCopyActivePreset` + uniqueID match instead | SkyLightAPI.activePresetIndex |
| `SLSDisplaySetActivePresetIndex` / `SLSDisplayCopyPresetData` | ✅ preset SWITCHING works on macOS 27 (live-verified 2026-08-02: `fbdcli preset <id> <index>` activates factory presets); only `SLSDisplaySetPresetData` (preset REWRITE) is write-protected | XDRNativeController, `fbdcli preset` |
| `SLSDisplayCopyActivePreset(display)` | ✅ returns active preset dict | SkyLightAPI |
| `SLSGetAppearanceThemeLegacy()` / `SLSSetAppearanceThemeLegacy(bool)` / `SLSSetAppearanceThemeNotifying(bool, bool)` | ✅ **live-verified 2026-10-14**: all three resolve in `SkyLight.framework`, and `fbdcli dark-mode on` / `off` both flip the system appearance (read back through the getter). Symbol names taken from Crisp's `CoreBrightnessService.swift`, which resolves the same three; the Notifying variant is preferred so the switch crossfades like Control Center's. Reached through `Sources/CPrivateAPI/fbd_appearance.c` — never declared in Swift | DarkModeController / `fbdcli dark-mode` |
| `SLSDisplayIsPresetValid / IsPresetWritable` | ✅ 2-arg confirmed (11–15 blank & writable) | SkyLightAPI |
| `SLSDisplayGetFactoryDefaultPresetIndex` | ✅ returns 0 | SkyLightAPI |
| `SLSDisplaySupportsHDRMode / IsHDRModeEnabled / SetHDRModeEnabled` | reports 0 for built-in XDR (external HDR displays expected true) | XDRNativeController |
| Preset data keys (`PresetHostMaxPotentialEDRHeadroom`, `PresetMaxHDRLuminance`, `PresetMaxSDRLuminance`, `PresetHostMaxSliderBrightness`, `PresetHostMinSliderBrightness`, `PresetName`, `PresetValid`, …) | ✅ read live from the built-in XDR (47–48 keys per preset) | SkyLightAPI / XDRPreset |
| `DisplayServicesRegisterForBrightnessChangeNotifications` (+unregister) | ✅ `void *observer` token + `CFDictionaryRef userInfo["value"]`; bridged via `BrightnessCallbackRegistry` | BrightnessChangeObserver |
| `SLSGetDisplayModeMinRefreshRate(display, modeID, float *outRate)` | ✅ 3-arg `CGError` signature (confirmed via SkyLight disassembly on macOS 27.3; earlier 2-arg declaration corrupted arm64 register/return state) | SkyLightAPI.modeCapabilities |
| `SLSSetDisplayRotation(displayID, rotation)` | ⚠️ 2-arg signature (no `cid` argument; confirmed via SkyLight disassembly on macOS 27.3); returns error on built-in panel and on external `DELL S2725QC` (macOS 27.2.1, 2026-12-18) | SkyLightAPI / DisplayController / rotation submenu |
| `SLSDisplaySetUnderscan(displayID, float scale)` | ⚠️ 2-arg `CGError` + `float` signature (confirmed via SkyLight disassembly); `UnderscanController` fails closed until verified on TV hardware | SkyLightAPI / UnderscanController |
| `IODPDeviceCreateWithService(CFAllocatorRef, io_service_t)` | ✅ 2-arg CF-create signature (confirmed via IOKit disassembly; caller releases via `CFRelease`) | `fbd_iodp.c` / IODPAPI |
| `CGVirtualDisplay*` (`CoreGraphics.framework`, ObjC runtime via `FBDCGVD*` shims) | ⚠️ legacy fallback (macOS 13–15); classes live in `CoreGraphics.framework` (not `VirtualDisplay.framework`), reached via `NSClassFromString` — shim create/active/destroy live-verified on macOS 27.2.1 (2026-12-18); macOS 13–15 host still unverified | `fbd_virtual_display.c` / CGVirtualDisplayAPI |

## Tier 5 (verified)

| API | Status | Used by |
|---|---|---|
| `CBBlueLightClient` (CoreBrightness, ObjC runtime + C shims): `setStrength:commit:`, `getStrength:`, `supportsBlueLightReduction` | ✅ live-verified (strength round-trip 0–100 %) | NightShiftController |
| `CBTrueToneClient`: `available`, `enabled`, `setEnabled:` | ✅ live-verified 2026-10-20 on macOS 27.0.1 (built-in XDR panel): `available` = true, `enabled` reads back, `setEnabled:` round-trips (off → on, read back after each write). The "unavailable on macOS 26.3+" note came from Lunar's `CBTrueToneClient.h` and does not hold on macOS 27 | TrueToneController |
| Sparkle 2.9.5 (public, SPM) | ✅ linked; SUFeedURL configured (repo appcast), updater active when signed | UpdaterController |
| `CoreDisplay_DisplayCreateInfoDictionary` | ✅ live-verified (rich display info; no IODisplayEDID for built-in panel on macOS 27) | EDIDController fallback |

## Removed / superseded private symbols

- `IOMobileFramebuffer*`: removed from `fbd_private_api.h` and `Package.swift` (entitlement-gated `kIOReturnNotPrivileged`, never reachable from unentitled builds).
- `VirtualDisplay.framework` fabricated C typedefs (`CGVirtualDisplayCreate`, etc.): replaced by real `CoreGraphics.framework` ObjC runtime shims (`FBDCGVD*`) in `Sources/CPrivateAPI/fbd_virtual_display.c`.
- `ColorSyncDeviceSetCustomProfiles` and `IOAVServiceSetVirtualEDIDMode`: already declared and wired in Tier 4 (`ColorProfileController`, `EDIDController`).

## DisplayPort link / DPCD / DSC — located 2026-10-14

Finding these symbols was blocked on *identifying* them. They are **all exported by the public
`IOKit.framework`**, so they are reached exactly like the `IOAVService*` set already declared
above — the same linkage, no `dlopen`, no ObjC runtime.

Names were read from the SDK stub (`$(xcrun --show-sdk-path)/System/Library/Frameworks/IOKit.framework/IOKit.tbd`
— `.tbd` files are plain-text symbol lists), then each was confirmed against the **running** OS with
`dlsym`, because an SDK stub only proves the SDK knew the name. Probe: `dlopen` IOKit + `dlsym` per
name on macOS 27.0.1 → **49 of 55 resolved**. Also present in the MacOSX26.5 and MacOSX27.0 stubs,
so this is not a one-release API.

**Read-only getters — the subset row #24 should use.** None of these write to the sink or put
anything on the AUX channel:

| Symbol | Serves |
|---|---|
| `IODPDeviceGetRevisionMajor` / `GetRevisionMinor` | decoded DPCD revision |
| `IODPLinkBandwidth`, `IODPVideoBandwidth`, `IODPLinkRateScalar` | link bandwidth |
| `IODPLinkRateEnum`, `IODPLinkRateIsStandard`, `IODPLinkRateIsUHBR` | link rate, incl. UHBR |
| `IODPDeviceGetMaxLaneCount` / `GetMaxLinkRate`, `IODPControllerGetMin/MaxLaneCount` | capability limits |
| `IODPDeviceGetLinkTrainingData`, `IODPDeviceGetSymbolErrorCount`, `IODPServiceGetSymbolErrorCount` | link health |
| `IODPDeviceGetSupportsDownspread`, `GetSupportsEnhancedMode` | sink capability flags |
| `IODPDeviceReadDPCD` | raw DPCD reads (the AUX path row #24 names) |
| `IOAVServiceGetLinkData` / `GetLinkDataWithSource`, `IOAVVideoInterfaceGetLinkData` | link data off the AVService |
| `IOAVVideoInterfaceCopyDisplayAttributes`, `IOAVServiceCopyProperties` / `CopyProperty` | already-parsed property dictionaries |
| `IOAVDSCCapabilitiesGetMaxSlicesPerLine`, `IOAVDSCCapabilitiesGetPeakPixelRateForMode`, `IOAVDSCModeForPixelEncoding`, `IOAVVideoColorMinimumBitsPerPixelDSC` (+ `kIOAVDSCCapabilitiesNone` / `kIOAVDSCHintsNone` / `kIOAVDSCParametersNone`) | DSC capability + PPS inputs |

`IOAVServiceGetDevice` walks AVService → Device; `IODPDeviceGetAVDevice` / `GetController` walk back.
Entry points are `IODPDeviceCreateWithService` / `IODPServiceCreateWithService` /
`IODPPortCreateWithService`, taking the same `IOService` the DDC path already finds.
`IOAVCopyFirstMatchingIOAVObjectOfType` and `IODPDeviceGetService` do **not** exist (probed), so
discovery must stay on service matching.

**`IODPDeviceReadDPCD` is used as of 2026-10-14**, through `Sources/CPrivateAPI/fbd_iodp.c` and
`IODPAPI` (`fbdcli dpcd <display>`, row 24). The shim declares **only** the read; everything in the
"deliberately not used" list below stays unused by policy. One caveat from the first live attempt: the
read declines at *service* discovery on the built-in panel, because `IOAVServiceAPI`'s registry walk is
tuned for external displays, so a read proven end-to-end needs an external DisplayPort display.

**Deliberately not used — these drive the link, and a wrong value can wedge the only attached
display:** `IODPDeviceWriteDPCD`, `IODPControllerSetLaneCount` / `SetLinkRate` / `SetMin*` / `SetMax*` /
`SetDriveSettings` / `SetScramblingInhibited` / `SetQualityPattern` / `SetSupports*`,
`IODPServiceRetrainLink`, `IOAVServiceRetrainFRL` / `SetFRLMaxRate` / `SetFRLMinRate` /
`SetFRLRecovery`. All of them resolve on macOS 27.0.1 — resolving is not permission to call them.

**Tiling has no symbol.** `IODPDeviceGetTiling`, `IOAVVideoLinkTiling` and `IOAVDisplayTiling` all
fail to resolve, and nothing matching `tiling` appears in the tbd. That facet is reachable only by
decoding raw DPCD over AUX via `IODPDeviceReadDPCD` — a different, and here untested, job.

**Outstanding unknown — signatures.** The tbd yields names, not prototypes, and the on-disk framework
is `Resources` + `_CodeSignature` only (the code lives in the dyld shared cache), so a disassembly
pass needs that image extracted from the cache first. Until then, treat only the prototypes already
declared in `fbd_private_api.h` as known. **Nothing in this section has been *called*** — every claim
is symbol resolution. Per the row's own plan, the pure DPCD/DSC byte parsers should land first: they
are unit-testable with no hardware and no AUX traffic, which is where most of the value and the risk
sit.

## Signatures recovered from the dyld shared cache — 2026-10-14

The DPCD family was located but its **signatures** were not, and that is what blocked
reading anything. They can be read off this machine after all; the earlier search came
up empty because of the tool, not the data. `nm` cannot parse a shared cache (`not
recognized as a valid object file`), but the cache **retains symbol tables**, so LLDB
resolves a cache-resident symbol by name and disassembles it:

```
xcrun lldb --batch \
  -o "run list" \
  -o "image lookup -n IODPDeviceReadDPCD" \
  -o "disassemble -n IODPDeviceReadDPCD" \
  -o "quit" ./.build/debug/fbdcli
```

`image lookup` is what showed these are real and addressable — `IODPDeviceReadDPCD` sits
at `IOKit[0x184d8b0d0]` (`__TEXT.__text + 130744`). What follows are **prototypes** read
from register usage, which is an interface fact rather than code: no instruction
sequence or decompilation is reproduced here.

| Symbol | Arity | Evidence |
|---|---|---|
| `IODPDeviceGetRevisionMajor` | 1 argument → 32-bit | `ldr w0, [x0, #0x24]` then `ret` |
| `IODPDeviceReadDPCD` | 4 arguments | `w1` stored as an address; `cmp w3, #0x1000` then `csel`, so the length clamps at 4096 — the DPCD read cap |
| `IODPDeviceWriteDPCD` | 4 arguments | the mirror of the above with the same clamp. **The one never to call** |
| `IOAVServiceCopyProperties` | 1 argument → copy | `ldr w0, [x0, #0x10]`; a conventional Copy-returning getter over an opaque handle |
| `IOAVVideoLinkBandwidth` | 1 argument | `ldr w19, [x0, #0x6c]`, then `lsr x9, x9, #16` — the AV family's 16.16 fixed-point arithmetic |
| `IODPLinkBandwidth` | 2 arguments | compares `x1` against `0x2540BE400`, `0x324A9A700`, `0x4A817C800` — 10, 13.5 and 20 Gbps, i.e. UHBR10 / 13.5 / 20 |

So row #24's read path is now **signature-known**: `IODPDeviceReadDPCD(device, address,
buffer, length)`, capped at 4096 bytes, reachable after `IODPDeviceCreateWithService` on
the same `IOService` the DDC path already finds. **Nothing has been called.** This
removes the "signatures unknown" blocker; it does not remove the caution around a write
to the only attached display.

## The DisplayPort link-data path — located, and deliberately not called (issue #19)

BetterDisplay 5 reads the DisplayPort link data (DPCD / DSC / link bandwidth / tiling)
through a pair of IOKit entry points that BetterDisplay 4.3.5 did not use. Both are
exported by the **public** `IOKit.framework`, so they are reached the same way as the
`IOAVService*` set above — the same `dlopen`/`dlsym` pattern, no ObjC runtime.

| Symbol | Measured on macOS 27.0.1 | What it is |
|---|---|---|
| `IOAVVideoInterfaceCreateWithService` | resolves (`dlsym`) | the video-interface wrapper for a display's service |
| `IOAVVideoInterfaceGetLinkData` | resolves (`dlsym`) | the link-data read — **structure not publicly described** |
| `IOAVVideoInterfaceGetLinkDataWithSource` | resolves (`dlsym`) | the same, with the source |
| `IOAVServiceGetLinkData` / `WithSource` | resolve (`dlsym`) | the service-level equivalent |
| `IOAVVideoInterfaceCopyProperties` / `CopyDisplayAttributes` | resolve (`dlsym`) | the video-interface property dictionaries |
| `IOAVServiceCopyProperties` / `CopyProperty` | resolve (`dlsym`) | the service property dictionaries |

**Resolved is not called.** Three things stopped the call, and all three are measured:

1. **The return structure of `IOAVVideoInterfaceGetLinkData` is not statically visible.**
   No public header describes it, and the framework lives in the dyld shared cache, so a
   field could only be guessed at. A guessed bandwidth or DSC flag in a bug report is
   worse than no number at all, so FBD reports those fields as unavailable.
2. **`IOAVVideoInterfaceCreateWithService` raised a kernel trap (SIGTRAP)** when handed
   this repository's machine's only display node (`AppleCLCD2` / `DCPAVServiceProxy`).
   `IOAVServiceCreateWithService` traps on the same nodes. Creating an interface is
   therefore not free, and the machine has no external display attached to try it on.
3. **The supporting keys are not in the CoreDisplay info dictionary.** Measured on the
   built-in panel: `CoreDisplay_DisplayCreateInfoDictionary` returns 40+ keys, and none
   of `_connectionMode`, `_connectionTypeDescription`, `_connectionStatusActiveProbe`,
   `_tunnelControlDescription`, `_lastCECReport`, `_hdmiInputCount` or `_macInputNumber`
   is among them. They belong to the AV video-interface / service property dictionary,
   which is exactly the dictionary the unreachable entry point would produce.

So FBD declares a **probe only** — `FBDVideoLinkDataAvailable()` in
`Sources/CPrivateAPI/fbd_linkdata.c`, wrapped by `VideoLinkDataAPI` in
`Sources/FBDCore/PrivateAPI/`. It answers one question safely: *is the entry point present
on this macOS at all?* A report can then say "present here, but its result cannot be
read", which is a very different statement from "this feature does not exist".

| API | How verified | macOS versions |
|---|---|---|
| `IOAVVideoInterfaceCreateWithService` / `IOAVVideoInterfaceGetLinkData` | `dlsym` against a live `dlopen` of `IOKit.framework` — **resolution only, never called** | 27.0.1 |

The link facts therefore appear in every report as **unavailable, with the reason**:
"IOAVVideoInterfaceGetLinkData resolves here but returns a structure that no public
header describes, so its fields cannot be read safely". The connection facts
(`_connectionMode` and friends) appear as unavailable for the related reason that the
dictionary holding them is never read.

What the report *does* carry is what can be measured: the DPCD capability block read
over AUX through `IODPDeviceReadDPCD` (already declared above, and already the subject of
`fbdcli dpcd`), the DSC block inside it, the lane-status registers, and the
**capability bandwidth** computed from the sink's maximum link rate and lane count. Tiling
has no symbol at all and FBD does not decode the DPCD tiling registers, so tiling is
reported as unavailable too.

## Mode creation does not exist (rows #22, #27)

Those rows were carried as "symbol unsettled". Settled: **absent**. `SLSAddDisplayMode`,
`SLSDisplayModeDescription` and `SLSSetDisplayMode` return zero matches on macOS 27,
checked the same way as above; only `SLSConfigureDisplayMode` exists, and FBD already uses
it through `CGSAPI`. Creating a display mode needs a *different* mechanism from the one
those rows' route assumed, so they are blocked on design rather than on a name.

## DDC/CI transport — audited component by component

`docs/ddc-equivalence.md` compares FBD's DDC/CI transport with the transport of
[didriksg/Crisp](https://github.com/didriksg/Crisp) v1.7.1 (`242a8ce`), component by
component: the private symbol, the wire framing, the reply validation, the read cache, the
read quarantine, the write cadence, the bus contention and the display↔channel matching.

The claim it supports is **code-verified equivalence**, never hardware verification: the
audit itself compares source. The transport has since been run against a real DDC monitor
on a second Apple Silicon Mac (2026-10-28, below); what that run does not prove is that the
*repo's* smoke harness (`scripts/ddc-smoke.sh`, issue #26) was the thing that ran.
The symbols it relies on are the ones already listed above — `IOAVServiceCreateWithService`,
`IOAVServiceReadI2C`, `IOAVServiceWriteI2C` — and no new private symbol was declared for the
hardening work (issue #25).

## HiDPI override — the re-enumeration needs no private symbol

The HiDPI ladder feature (issue #27) writes a `scale-resolutions` override and then asks the
window server to re-read the display. That last step needs `IOServiceRequestProbe`, which
looked like a private symbol when the work was scoped. It is not: it is declared in the
public SDK (`IOKit/IOKitLib.h`), next to `IODisplayCreateInfoDictionary`
(`IOKit/graphics/IOGraphicsLib.h`) and `kIODisplayOnlyPreferredName`. FBD calls both
directly from `Sources/FBDCore/PrivateAPI/IOServiceProbeAPI.swift` — the folder name is
about the layer, not about the symbols.

So the HiDPI ladder adds **no** entry to the table above. The privileged part of the feature
(`do shell script "…" with administrator privileges`) is not a private API either: it is the
documented, user-visible administrator prompt. ADR 0005 records why the command model is
kept separate from that executor.

The claim this feature supports is *implemented, and since 2026-10-28 verified on
hardware*: the ladder was installed through the administrator prompt on a second Apple
Silicon Mac with an external monitor and the display re-enumerated with a HiDPI mode (see
below).

## Live-verified on this machine — 2026-10-20

Everything in this section was **measured** on this machine (M1 Max, macOS 27.0.1,
built-in XDR panel), not taken from a header comment, from another project or from
a release note:

- **Apple brightness** — `DisplayServices`: read 46.7 %, wrote 60 %, read 60 %, restored 46.7 %.
- **Resolution** — 132 modes enumerated; the current mode re-applied through the mode write path.
- **Night Shift** — strength 50 % → 0 % → 50 %, read back after each write.
- **Display presets** — the built-in XDR panel switched preset 0 → 1 → 0, read back after each switch.
- **Virtual screens** — the app created a virtual screen from a persisted config at launch (`SLVirtualDisplay`).
- **Software overlay** — a full-screen filter applied and cleared (the overlay the below-floor blend and the software boost ride on). The first captured frame is the real desktop (average RGB `0.123 0.119 0.124`), `contrast 0` produces the uniform `0.502` grey the shader must produce, and turning the filter off restores the desktop exactly — no stuck overlay and no stale filter left behind.
- **Below-floor blend** — a 5 % request reads back **5 %** (not the panel's floor) and the screen is dimmed with it (average RGB `0.053` against `0.15` for the desktop); raising the slider above the threshold unpins the hardware and the read-back follows.
- **OSD** — the transient HUD showed.
- **PiP** — ScreenCaptureKit enumerated the displays, windows and apps (the stream itself was not started).
- **True Tone** — `CBTrueToneClient`: `available` true, `enabled` read back, `setEnabled:` round-tripped (off → on, read back after each write).
- **HiDPI override** — the generated install script ran against a temporary root: the plist is written, `plutil -lint` accepts it, a repeated install is byte-identical and leaves no staging file behind, and the removal takes exactly that file away (`Tests/FBDCoreTests/HiDPIOverrideInstallScriptTests.swift`).

Two measured facts that change a claim made elsewhere:

- The **True Tone** row above was inherited from a note in Lunar's `CBTrueToneClient.h`
  ("not controllable from third parties since macOS 26.3"). Measured here, `setEnabled:` is
  accepted and reads back, so the note does not hold on this macOS: FBD's toggle is live-verified.
- The **XDR native preset rewrite** is refused on macOS 26 and later. The controller's own
  self-test detects the rejected write (`XDRNativeController.setUpscaleTarget` returns false),
  so the upscaling falls back to the software boost overlay — which needs Screen Recording and
  lives in an overlay session that does not outlive a one-shot `fbdcli` run.

Still unverified here, because this machine cannot show them: the remembered-disconnect /
docked-built-in / ambient-sync behaviours (they need a display that can be unplugged and
docked) and screen rotation on an external display.

## Live-verified on a second machine — 2026-10-28

A second Apple Silicon Mac with an external monitor attached. The four paths that this
repository had only ever reasoned about, or measured without the hardware that exercises
them, ran there:

- **DDC/CI on an external monitor** — the monitor answered VCP reads and accepted VCP writes
  through `IOAVServiceCreateWithService` / `IOAVServiceReadI2C` / `IOAVServiceWriteI2C`, the
  path the audit in [ddc-equivalence.md](ddc-equivalence.md) compares with Crisp. One monitor
  and one run: a second display is still a second set of quirks.
- **EDID** — the external monitor's EDID is read where the built-in panel on macOS 27 exposes
  none.
- **Below-floor blend** — a request below the monitor's own hardware brightness floor engaged
  the software blend, and the screen followed the request below that floor instead of
  stopping at it.
- **HiDPI smooth scaling** — the privileged install wrote the `scale-resolutions` override,
  the display re-enumerated, and the HiDPI mode rendered smoothly.

What this does **not** turn into a verified claim: DDC/CI under Rosetta (still unsupported by
design), the repository's own `scripts/ddc-smoke.sh` as the harness that produced these
results, a DDC reply from a second monitor, and the connection behaviours above.

## Live-verified on a third machine — 2026-12-18

Apple M5 Pro (`Mac17,8`), macOS 27.2.1 (`26B131`), built-in XDR Retina display (`id 1`) plus
two external `DELL S2725QC` monitors (`id 4` landscape `5120x2880@120` HiDPI, `id 5` portrait
`2880x5120@120` HiDPI):

- **Remembered disconnects** — `DisconnectController` soft-disconnected and remembered
  `DELL S2725QC (2)` (`active: [1, 4]`), a simulated replug brought it back (`[1, 4, 5]`), a
  fresh `DisconnectController` over the same store automatically disconnected it again
  (`active: [1, 4]`), and `setEnabled(true)` restored it (`[1, 4, 5]`), cleared the remembered
  entry, and kept it active on subsequent evaluation. Live verification also uncovered that a
  soft-disconnected display drops out of `CGGetOnlineDisplayList` on macOS 27; `DisconnectController`
  now forgets remembered entries after `SkyLightAPI.detectDisplays()` (with direct CG identity
  fallback) as well as before `CGSAPI.setEnabled`.
- **Docked built-in** — `BuiltInDisconnectGuard.builtInDisconnectAllowed` returned `true` on
  `Mac17,8`. Turning `dockedBuiltInOffEnabled` on disabled the built-in display (`active: [4, 5]`,
  `builtInDisabledByUs = true`); turning it back off automatically re-enabled the built-in
  display (`active: [1, 4, 5]`, `builtInDisabledByUs = false`). Live verification caught that
  the soft-disconnected built-in panel also leaves `CGGetOnlineDisplayList`; `CoreGraphicsDisplayTopology`
  now falls back to `CGSAPI.displayList()` and `DisconnectController` persists
  `builtInDisabledDisplayID` so recovery succeeds even if the panel disappears from display lists.
- **Ambient brightness sync** — with `DELL S2725QC (1)` opted in as a follower, writing `0.10`
  (60 nits on the 600-nit built-in ceiling) via `DisplayServicesAPI.setBrightness` triggered
  `BrightnessChangeObserver` → `DisplayController.syncAmbientBrightness` → DDC VCP `0x10` write
  on `display 4`, read back at `60.0 %` (exact match for the 100-nit default external ceiling),
  then both displays restored to baseline (`68.1 %` / `80.0 %`).
- **`CGVirtualDisplay` ObjC shims (`FBDCGVD*`)** — all four `CGVirtualDisplay*` classes resolved
  in `CoreGraphics.framework`; `CGVirtualDisplayAPI.create` brought up an active `960×540` HiDPI
  logical (`1920×1080` backing) display (`displayID=10`), and `destroy()` removed it cleanly.
  Note: this proves the shim on macOS 27.2.1, not on a macOS 13–15 host.
- **XDR upscaling & presets (re-confirmed)** — `SLSDisplaySetPresetData` remains write-protected
  on macOS 27.2.1 (`XDRNativeController.setUpscaleTarget(800)` returned `false` with presets
  0–31 unchanged); preset switching (`0 → 1 → 0`) read back cleanly.
- **`scripts/ddc-smoke.sh` on two monitors** — read-only run passed `10/10` across both
  `DELL S2725QC` units (384-byte EDID, MCCS 2.1 / 37 VCP codes, brightness/contrast/volume).
  `--write-test` passed brightness round-trip on `display 4` (`80.0 → 90 → 90.0`, restored
  `80.0`), while `display 5` ignored VCP `0x10` writes (read back `75.0` after writing `85`).
- **External display rotation** — `SLSSetDisplayRotation(4, 90)` returned a non-zero error on
  `DELL S2725QC (1)` (`CGDisplayRotation` stayed `0°`), matching the built-in panel refusal.

## Notes

- **Nothing new was added to this ledger by the BetterDisplay-parity work.** Every new controller seam
  in that change is built on public APIs plus symbols already listed above: the brightness model
  uses the existing `DisplayServices`/`SkyLight` paths through `CombinedBrightness` and
  `XDRBoostPlanner`, configuration protection re-applies through `ResolutionController`,
  `SkyLightAPI` and `DisplayController`, connection management goes through the existing
  `CGSConfigureDisplayEnabled` chokepoint, and the reminder of the change (safe mode, lock dim,
  mode favourites, keyboard-control target, group sync policy) is pure logic over `Settings`.
  No private symbol was newly declared, so there is nothing to record here — this note exists so a
  future reader does not go looking for a missing entry.

- ObjC classes are always reached via `NSClassFromString` + runtime messaging (never static link). Class names verified at runtime via `NSClassFromString` on macOS 27.
- `CGVirtualDisplay*` classes live in `CoreGraphics.framework` (macOS 13–15 legacy fallback via `NSClassFromString` in `fbd_virtual_display.c`), not a separate `VirtualDisplay.framework`. macOS 26+ uses the SkyLight `SLVirtualDisplay` path (`VirtualDisplayAPI`).
- DDC (IOAVService) is Apple Silicon only and **does not work under Rosetta** — guarded by `IOAVServiceAPI.isAppleSilicon` and `IOAVServiceAPI.isRunningUnderRosetta`. The transport's reply validation, read cache, read quarantine and topology hold are audited against didriksg/Crisp v1.7.1 in `docs/ddc-equivalence.md`.
- **Built-in display disconnect is a hardware hazard, not an API one.** On Macs with the base M3 chip (M3 MacBook Air, entry-level M3 MacBook Pro) Apple repurposed the built-in panel's connection for clamshell two-display support, so a soft-disconnected built-in display may not come back without a reboot. `CGSConfigureDisplayEnabled` is fine there; the machine is not. `BuiltInDisconnectGuard` refuses the disconnect on that hardware unless `Settings.allowBuiltInDisconnectOnAffectedMacs` is set. BetterDisplay ships the same guard (`_displayAllowDisconnectM3Builtin`, waydabber/BetterDisplay#4723).
- **Mode capability queries are declared and wired** — `SLSGetDisplayModeMinRefreshRate`, `SLSIsDisplayModeVRR`, `SLSIsDisplayModeProMotion` (Tier 2→3, live-verified on macOS 27). Two traps worth keeping:
  - The mode argument is an **`IODisplayModeID`** (`CGDisplayCopyDisplayMode(_:).ioDisplayModeID`), **not** the CGS `displayModeNumber` that `CGSGetDisplayModeDescriptionOfLength` reports. A wrong number returns 0/false silently rather than erroring, so a bad mapping is indistinguishable from "this display has no VRR".
  - The queries require a **live WindowServer connection** and **crash a process that has none** — observed as signal 11 under xctest. They are therefore queried on demand (once per `fbdcli info`) and deliberately *not* stored on every `DisplayMode`, because populating models is a path the test suite exercises.
- Direct linkage of `DisplayServices`/`SkyLight`/`CoreDisplay` uses `-F/System/Library/PrivateFrameworks` unsafeFlags in `Package.swift` (same pattern as lunar/displayplacer).
