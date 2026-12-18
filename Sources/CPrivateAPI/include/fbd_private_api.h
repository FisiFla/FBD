#ifndef FBD_PRIVATE_API_H
#define FBD_PRIVATE_API_H

/*
 FBD — typed declarations of macOS private APIs used by the app.
 Signatures verified against the macOS 27 dyld export trie (dyld_info -exports)
 and the FOSS implementations they are modelled on (lunar, displayplacer).

 Only the surface actually needed by FBD is declared here. Add per tier.
 */

#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#include <CoreGraphics/CoreGraphics.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>

#pragma mark - CoreDisplay — display info dictionary

CFDictionaryRef CoreDisplay_DisplayCreateInfoDictionary(CGDirectDisplayID display);

#pragma mark - CGS (CoreGraphicsServices) — display modes & configuration

struct CGSDisplayModeDescription {
    int displayModeNumber;
    int flags;
    int width;
    int height;
    int depth;
    int rowBytes;
    int bitsPerPixel;
    int bitsPerSample;
    int samplesPerPixel;
    int refreshRate;
    int horizontalResolution;
    int verticalResolution;
    char encoding[129];
    int version;
    int length;
    int fixPtRefreshRate;
    int ioModeInfoFlags;
    int ioDisplayModeNumber;
    int pixelsWide;
    int pixelsHigh;
    float resolution;
};
_Static_assert(sizeof(struct CGSDisplayModeDescription) == 212, "CGSDisplayModeDescription size mismatch");

CGError CGSGetDisplayList(int maxDisplays, CGDirectDisplayID *displays, int *count);
CGError CGSGetCurrentDisplayMode(CGDirectDisplayID display, int *modeNum);
CGError CGSGetNumberOfDisplayModes(CGDirectDisplayID display, int *nModes);
CGError CGSGetDisplayModeDescriptionOfLength(CGDirectDisplayID display, int idx, struct CGSDisplayModeDescription *desc, int length);
CGError CGSConfigureDisplayMode(CGDisplayConfigRef config, CGDirectDisplayID display, int modeNum);
CGError CGSConfigureDisplayEnabled(CGDisplayConfigRef config, CGDirectDisplayID display, bool enabled);

#pragma mark - DisplayServices — Apple display brightness

int DisplayServicesGetBrightness(CGDirectDisplayID display, float *brightness);
int DisplayServicesSetBrightness(CGDirectDisplayID display, float brightness);
int DisplayServicesGetLinearBrightness(CGDirectDisplayID display, float *brightness);
int DisplayServicesSetLinearBrightness(CGDirectDisplayID display, float brightness);
bool DisplayServicesCanChangeBrightness(CGDirectDisplayID display);
int DisplayServicesHasAmbientLightCompensation(CGDirectDisplayID display);
int DisplayServicesAmbientLightCompensationEnabled(CGDirectDisplayID display, bool *enabled);
int DisplayServicesEnableAmbientLightCompensation(CGDirectDisplayID display, bool enabled);
int DisplayServicesResetAmbientLight(CGDirectDisplayID display1, CGDirectDisplayID display2);
/* Explicit function-pointer typedef: the CFNotificationCallback import crashes
   the Swift compiler when passed a closure argument on this SDK. */
typedef void (*FBDDisplayServicesBrightnessChangeCallback)(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo);
int DisplayServicesRegisterForBrightnessChangeNotifications(CGDirectDisplayID display, void *observer, FBDDisplayServicesBrightnessChangeCallback callback);
int DisplayServicesUnregisterForBrightnessChangeNotifications(CGDirectDisplayID display, void *observer);

#pragma mark - IOAVService — DDC/EDID over I2C (Apple Silicon)

typedef struct __IOAVService *IOAVServiceRef;

/* Allocator first, per m1ddc; the old one-argument form passed the service as the allocator. */ IOAVServiceRef IOAVServiceCreateWithService(CFAllocatorRef allocator, io_service_t service);
/* Out-parameter form returning the raw EDID bytes, per MonitorControl/Lunar; the old
   one-argument form let the API write through whatever pointer was in the second register. */
IOReturn IOAVServiceCopyEDID(IOAVServiceRef service, CFDataRef *edid);
/* From disassembly (macOS 27, arm64e): a 32-bit mode plus optional raw EDID bytes, passed to
   IOConnectCallMethod selector 23. The meaning of `mode` is unknown; see setVirtualEDID. */
kern_return_t IOAVServiceSetVirtualEDIDMode(IOAVServiceRef service, uint32_t mode, CFDataRef edid);
/* 5-argument form, per m1ddc (github.com/waydabber/m1ddc, sources/i2c.m):
   chipAddress = I2C device (0x37 DDC, 0x50 EDID); offset/dataAddress = the byte put on the
   wire after it (0x51 for DDC/CI). The old 4-argument declaration dropped one of them. */
kern_return_t IOAVServiceReadI2C(IOAVServiceRef service, uint32_t chipAddress, uint32_t offset, void *outputBuffer, uint32_t outputBufferSize);
kern_return_t IOAVServiceWriteI2C(IOAVServiceRef service, uint32_t chipAddress, uint32_t dataAddress, void *inputBuffer, uint32_t inputBufferSize);

#pragma mark - SkyLight — minimal Tier 1 surface

int SLSMainConnectionID(void);
/* Verified against SkyLight.framework (macOS 27 arm64): 2 args (displayID, rotation) — no cid.
   Use public CGDisplayRotation(displayID) to read current rotation in degrees. */
CGError SLSSetDisplayRotation(CGDirectDisplayID displayID, int rotation);
CGError SLSDetectDisplays(int cid);

#pragma mark - SkyLight — mode capabilities (Tier 2 → 3)

/* Signatures verified against SkyLight.framework (macOS 27 arm64) and hardware:
   SLSGetDisplayModeMinRefreshRate takes a 3rd float* out-parameter and returns CGError.
   The mode argument is an IODisplayModeID (CGDisplayMode.ioDisplayModeID), NOT a CGS
   mode number — passing the CGS number silently yields 0/false. The queries require a
   live WindowServer connection; call them on-demand only. */
CGError SLSGetDisplayModeMinRefreshRate(CGDirectDisplayID displayID, int32_t modeNumber, float *minRefreshRate);
int SLSIsDisplayModeVRR(CGDirectDisplayID displayID, int32_t modeNumber);
int SLSIsDisplayModeProMotion(CGDirectDisplayID displayID, int32_t modeNumber);

#pragma mark - SkyLight — display presets + HDR mode (Tier 2, verified on macOS 27)

/* Signatures verified against SkyLight.framework (macOS 27 arm64):
   CopyPresetData(display, index) confirmed by XDR-Enabler; validity/writability/
   factory-default confirmed by probe on macOS 27 (presets 0–10 valid, 11–15 blank &
   writable on built-in XDR). NOTE: SLSDisplayGetPresetCount returns status 51 on
   macOS 27 — enumeration uses IsPresetValid/CopyPresetData. */
int SLSDisplayIsPresetValid(CGDirectDisplayID displayID, int presetIndex);
int SLSDisplayIsPresetWritable(CGDirectDisplayID displayID, int presetIndex);
int SLSDisplayGetFactoryDefaultPresetIndex(CGDirectDisplayID displayID);
int SLSDisplayGetActivePresetIndex(CGDirectDisplayID displayID);
int SLSDisplaySetActivePresetIndex(CGDirectDisplayID displayID, int presetIndex);
CFDictionaryRef SLSDisplayCopyPresetData(CGDirectDisplayID displayID, int presetIndex);
CFDictionaryRef SLSDisplayCopyActivePreset(CGDirectDisplayID displayID);
CGError SLSDisplaySetPresetData(CGDirectDisplayID displayID, int presetIndex, CFDictionaryRef data);
/* SLSDisplaySetUnderscan takes a 32-bit float underscan value in s0, not a bool. */
int SLSDisplaySupportsHDRMode(CGDirectDisplayID displayID);
CGError SLSDisplaySetUnderscan(CGDirectDisplayID displayID, float underscan);
int SLSDisplayIsHDRModeEnabled(CGDirectDisplayID displayID);
int SLSDisplaySetHDRModeEnabled(CGDirectDisplayID displayID, bool enabled);

/* Test helper (used by unit tests only): build a CGSDisplayModeDescription. */
static inline struct CGSDisplayModeDescription fbd_make_test_mode(int modeNumber, int flags, int width, int height, int pixelsWide, int pixelsHigh, int fixPtRefreshRate, const char *encoding) {
    struct CGSDisplayModeDescription desc;
    memset(&desc, 0, sizeof(desc));
    desc.displayModeNumber = modeNumber;
    desc.flags = flags;
    desc.width = width;
    desc.height = height;
    desc.pixelsWide = pixelsWide;
    desc.pixelsHigh = pixelsHigh;
    desc.fixPtRefreshRate = fixPtRefreshRate;
    if (encoding) {
        strncpy(desc.encoding, encoding, sizeof(desc.encoding) - 1);
    }
    return desc;
}

#pragma mark - SLVirtualDisplay runtime shims (macOS 26+; see fbd_virtual_display.c)

typedef struct { float x, y; } fbd_point;
typedef struct { uint32_t w, h; } fbd_size_i;
typedef struct { fbd_point red, green, blue, white; } fbd_chromaticities;

void *FBDVDConfigCreate(void *cls, void *name, uint64_t vendor, uint64_t product, uint64_t serial,
                        fbd_point mm, fbd_size_i maxPixels, fbd_chromaticities chroma, void **err);
void *FBDVDModeCreate(void *cls, fbd_size_i pixels, fbd_size_i points, float refresh, void **err);
void *FBDVDSettingsCreate(void *cls, void *native, void *preferred, void *optionalModes, uint64_t rotations, void **err);
void *FBDVDCreate(void *cls, void *config, void **err);
uint32_t FBDVDDisplayID(void *vd);
bool FBDVDApplySettings(void *vd, void *settings, void **err);
void FBDVDDestroy(void *vd);

#pragma mark - CoreBrightness — Night Shift & True Tone (private ObjC, fbd_nightshift.c)

/* Selector ground truth: Lunar's CoreBrightness headers (CBBlueLightClient.h,
   CBTrueToneClient.h). Objects are created with alloc/init and handed to
   Swift as +1 (takeRetainedValue). CoreBrightness is not linked — call
   FBDLoadCoreBrightness() before NSClassFromString. */
bool FBDLoadCoreBrightness(void);
void *FBDNightShiftCreate(void *cls);
bool FBDNightShiftSupportsBlueLightReduction(void *cls);
bool FBDNightShiftGetStrength(void *client, float *strength);
bool FBDNightShiftSetStrength(void *client, float strength, bool commit);

#pragma mark - System appearance (Dark Mode)

/* SkyLight's appearance theme — the switch Control Center flips. Read/toggle
   system dark mode; symbols and signatures taken from Crisp's implementation
   (Crisp/Services/CoreBrightnessService.swift), which resolves the same three:

     SLSGetAppearanceThemeLegacy() -> bool
     SLSSetAppearanceThemeLegacy(bool) -> void
     SLSSetAppearanceThemeNotifying(bool on, bool notify) -> void

   Resolved at runtime via dlopen/dlsym so a missing symbol degrades cleanly. */

/* True when the appearance can be read *and* written here. */
bool FBDAppearanceAvailable(void);

/* Reads the current appearance into *out. False when it could not be read. */
bool FBDAppearanceIsDark(bool *out);

/* Sets the appearance; `animated` prefers the crossfade Control Center uses
   when that entry point exists. False when neither setter is present. */
bool FBDAppearanceSetDark(bool on, bool animated);
void *FBDTrueToneCreate(void *cls);
bool FBDTrueToneIsAvailable(void *client);
bool FBDTrueToneIsEnabled(void *client);
bool FBDTrueToneSetEnabled(void *client, bool enabled);

#pragma mark - Legacy CGVirtualDisplay ObjC shims (CoreGraphics.framework, macOS 13–15)

/* Verified against CoreGraphics.framework ObjC method encodings:
   CGVirtualDisplayDescriptor, CGVirtualDisplay, CGVirtualDisplayMode,
   CGVirtualDisplaySettings are Objective-C classes exported by CoreGraphics. */
void *FBDCGVDDescriptorCreate(void *cls, void *name, uint32_t vendor, uint32_t product, uint32_t serial,
                              uint32_t maxPixelsWide, uint32_t maxPixelsHigh, CGSize sizeInMillimeters,
                              CGPoint redPrimary, CGPoint greenPrimary, CGPoint bluePrimary, CGPoint whitePoint);
void *FBDCGVDCreate(void *cls, void *descriptor);
uint32_t FBDCGVDDisplayID(void *display);
void *FBDCGVDModeCreate(void *cls, uint32_t width, uint32_t height, double refreshRate);
void *FBDCGVDSettingsCreate(void *cls, uint32_t hiDPI, void *modes);
bool FBDCGVDApplySettings(void *display, void *settings);

#pragma mark - IODP (DisplayPort AUX / DPCD), read-only

/* Runtime-resolved like everything above: these are exported by IOKit, but linking them would make
   the app fail to launch on a macOS that drops one. **Only the read is declared** — the write and
   retrain symbols resolve on this macOS and are deliberately left out, because a wrong write there
   can wedge the only attached display.

   `service` is an `io_service_t` (a mach port, so a 32-bit integer) — the `DCPAVServiceProxy` /
   `IOAVService` node the DDC path already finds. `FBDIodpDeviceWithService` returns a +1 object, or
   NULL. `FBDIodpReadDPCD` reports false when the entry point is missing or the call refused; the
   bytes it wrote are the caller's to judge. */

bool FBDIodpAvailable(void);
void *FBDIodpDeviceWithService(uint32_t service);
void FBDIodpDeviceRelease(void *device);
/* Read `length` DPCD bytes at `address` into `buffer`. Returns the implementation's own status —
   0 on success, by the family's convention (`IOAVServiceReadI2C` in this codebase reads it the same
   way) — or -1 when the entry point is missing, so the caller can tell the two apart. */
int FBDIodpReadDPCD(void *device, uint32_t address, uint8_t *buffer, uint32_t length);

#pragma mark - DisplayPort link data (probe only — never called)

/* BetterDisplay 5 reads the DisplayPort link data (DPCD / DSC / link bandwidth / tiling) through
   a pair of IOKit entry points that 4.3.5 did not use:

     IOAVVideoInterfaceCreateWithService
     IOAVVideoInterfaceGetLinkData

   Both resolve in IOKit on macOS 27.0.1 (measured with dlsym; see docs/PRIVATE_APIS.md).

   **Neither is called, and this declaration exists so that neither is called by accident.**
   `IOAVVideoInterfaceGetLinkData` returns a structure that no public header describes, so its
   fields cannot be decoded safely — a wrong guess would put invented numbers into a bug report.
   `IOAVVideoInterfaceCreateWithService` was measured raising a kernel trap (SIGTRAP) when handed
   the only display this repository's machine has.

   What this answers is one question honestly: *is the entry point present on this macOS?* A
   report can then say "present here, but its result cannot be read" instead of implying the
   feature is absent. False when the framework or either symbol is missing. */
bool FBDVideoLinkDataAvailable(void);

#endif /* FBD_PRIVATE_API_H */
