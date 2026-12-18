/*
 FBD — runtime shims for the CoreBrightness private ObjC classes
 CBBlueLightClient (Night Shift) and CBTrueToneClient (True Tone),
 plus a dlopen helper that makes the private framework resolvable by
 NSClassFromString (CoreBrightness is NOT linked by the package).

 Selector ground truth: Lunar's CoreBrightness headers (Shifty-derived),
 mirrored in /tmp/lunar/Lunar/Headers:

   -[CBBlueLightClient init]
   -[CBBlueLightClient setStrength:commit:]   (float, BOOL)
   -[CBBlueLightClient getStrength:]          (float *)
   +[CBBlueLightClient supportsBlueLightReduction]   (BOOL)
   -[CBTrueToneClient init]
   -[CBTrueToneClient available]              (BOOL)
   -[CBTrueToneClient enabled]                (BOOL)
   -[CBTrueToneClient setEnabled:]            (BOOL)

 Lunar usage (GammaControl.swift) confirms getStrength: is single-argument
 and strength is a 0…1 float.

 Every call uses an exact non-variadic objc_msgSend cast: variadic calls
 pass floats/structs on the stack while the ObjC ABI expects registers.
 */

#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <objc/message.h>
#include <objc/objc.h>
#include <objc/runtime.h>
#include <stdbool.h>

#include "fbd_private_api.h"

typedef void *fbd_id;

static SEL fbd_sel(const char *s) { return sel_registerName(s); }

/* Load CoreBrightness once so NSClassFromString can resolve its classes. */
bool FBDLoadCoreBrightness(void) {
    static dispatch_once_t once;
    static bool loaded = false;
    dispatch_once(&once, ^{
        void *handle = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness",
                              RTLD_LAZY | RTLD_LOCAL);
        loaded = handle != NULL;
    });
    return loaded;
}

#pragma mark - CBBlueLightClient (Night Shift)

/* alloc/init. Returns a +1 object (Swift takes ownership via takeRetainedValue). */
fbd_id FBDNightShiftCreate(fbd_id cls) {
    if (!cls) { return NULL; }
    fbd_id inst = ((fbd_id (*)(fbd_id, SEL))objc_msgSend)(cls, fbd_sel("alloc"));
    if (!inst) {
        return NULL;
    }
    return ((fbd_id (*)(fbd_id, SEL))objc_msgSend)(inst, fbd_sel("init"));
}

bool FBDNightShiftSupportsBlueLightReduction(fbd_id cls) {
    if (!cls) { return false; }
    typedef BOOL (*Fn)(fbd_id, SEL);
    return ((Fn)objc_msgSend)(cls, fbd_sel("supportsBlueLightReduction")) != NO;
}

bool FBDNightShiftGetStrength(fbd_id client, float *strength) {
    if (!client || !strength) { return false; }
    typedef BOOL (*Fn)(fbd_id, SEL, float *);
    return ((Fn)objc_msgSend)(client, fbd_sel("getStrength:"), strength) != NO;
}

bool FBDNightShiftSetStrength(fbd_id client, float strength, bool commit) {
    if (!client) { return false; }
    typedef BOOL (*Fn)(fbd_id, SEL, float, BOOL);
    return ((Fn)objc_msgSend)(client, fbd_sel("setStrength:commit:"), strength, commit ? YES : NO) != NO;
}

#pragma mark - CBTrueToneClient (True Tone)

fbd_id FBDTrueToneCreate(fbd_id cls) {
    if (!cls) { return NULL; }
    fbd_id inst = ((fbd_id (*)(fbd_id, SEL))objc_msgSend)(cls, fbd_sel("alloc"));
    if (!inst) {
        return NULL;
    }
    return ((fbd_id (*)(fbd_id, SEL))objc_msgSend)(inst, fbd_sel("init"));
}

bool FBDTrueToneIsAvailable(fbd_id client) {
    if (!client) { return false; }
    typedef BOOL (*Fn)(fbd_id, SEL);
    return ((Fn)objc_msgSend)(client, fbd_sel("available")) != NO;
}

bool FBDTrueToneIsEnabled(fbd_id client) {
    if (!client) { return false; }
    typedef BOOL (*Fn)(fbd_id, SEL);
    return ((Fn)objc_msgSend)(client, fbd_sel("enabled")) != NO;
}

bool FBDTrueToneSetEnabled(fbd_id client, bool enabled) {
    if (!client) { return false; }
    typedef BOOL (*Fn)(fbd_id, SEL, BOOL);
    return ((Fn)objc_msgSend)(client, fbd_sel("setEnabled:"), enabled ? YES : NO) != NO;
}
