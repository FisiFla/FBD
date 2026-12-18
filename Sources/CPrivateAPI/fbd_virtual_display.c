/*
 FBD — runtime shims for the SLVirtualDisplay ObjC API (macOS 26+).
 Signature ground truth: method type encodings dumped from SkyLight on macOS 27:

   -[SLVirtualDisplayConfiguration initWithName:vendorID:productID:serialNumber:sizeInMillimeters:maximumSizeInPixels:chromaticities:error:]
       @104@0:8@16Q24Q32Q40{?=ff}48{?=II}56{?={?=ff}{?=ff}{?=ff}{?=ff}}64^@96
   -[SLVirtualDisplayMode initWithSizeInPixels:sizeInPoints:refreshRate:error:]
       @44@0:8{?=II}16{?=II}24f32^@36
   -[SLVirtualDisplaySettings initWithNativeMode:preferredMode:optionalModes:rotations:error:]
       @56@0:8@16@24@32Q40^@48
   -[SLVirtualDisplay initWithConfiguration:error:]  @32@0:8@16^@24
   -[SLVirtualDisplay displayID]  I16@0:8
   -[SLVirtualDisplay applySettings:error:]  B32@0:8@16^@24
   -[SLVirtualDisplay destroy]  v16@0:8

 NOTE: structs are NOT CGSize — millimeters is {float,float}, pixels are
 {uint32,uint32}, refreshRate is a float, chromaticities is 4×{float,float}.
 Variadic objc_msgSend calls pass structs on the stack while the ObjC ABI
 expects registers, so every call uses an exact non-variadic cast.
 */

#include <objc/message.h>
#include <objc/objc.h>
#include <objc/runtime.h>
#include <stdbool.h>
#include <stdint.h>

#include "fbd_private_api.h"

typedef void *fbd_id;

static SEL fbd_sel(const char *s) { return sel_registerName(s); }
static fbd_id fbd_alloc(fbd_id cls) { return ((fbd_id (*)(fbd_id, SEL))objc_msgSend)(cls, fbd_sel("alloc")); }

fbd_id FBDVDConfigCreate(fbd_id cls, fbd_id name, uint64_t vendor, uint64_t product, uint64_t serial,
                         fbd_point mm, fbd_size_i maxPixels, fbd_chromaticities chroma, void **err) {
    fbd_id inst = fbd_alloc(cls);
    if (!inst) { return NULL; }
    typedef fbd_id (*Fn)(fbd_id, SEL, fbd_id, uint64_t, uint64_t, uint64_t, fbd_point, fbd_size_i, fbd_chromaticities, void **);
    return ((Fn)objc_msgSend)(inst, fbd_sel("initWithName:vendorID:productID:serialNumber:sizeInMillimeters:maximumSizeInPixels:chromaticities:error:"),
        name, vendor, product, serial, mm, maxPixels, chroma, err);
}

fbd_id FBDVDModeCreate(fbd_id cls, fbd_size_i pixels, fbd_size_i points, float refresh, void **err) {
    fbd_id inst = fbd_alloc(cls);
    if (!inst) { return NULL; }
    typedef fbd_id (*Fn)(fbd_id, SEL, fbd_size_i, fbd_size_i, float, void **);
    return ((Fn)objc_msgSend)(inst, fbd_sel("initWithSizeInPixels:sizeInPoints:refreshRate:error:"), pixels, points, refresh, err);
}

fbd_id FBDVDSettingsCreate(fbd_id cls, fbd_id native, fbd_id preferred, fbd_id optionalModes, uint64_t rotations, void **err) {
    fbd_id inst = fbd_alloc(cls);
    if (!inst) { return NULL; }
    typedef fbd_id (*Fn)(fbd_id, SEL, fbd_id, fbd_id, fbd_id, uint64_t, void **);
    return ((Fn)objc_msgSend)(inst, fbd_sel("initWithNativeMode:preferredMode:optionalModes:rotations:error:"), native, preferred, optionalModes, rotations, err);
}

fbd_id FBDVDCreate(fbd_id cls, fbd_id config, void **err) {
    fbd_id inst = fbd_alloc(cls);
    if (!inst) { return NULL; }
    typedef fbd_id (*Fn)(fbd_id, SEL, fbd_id, void **);
    return ((Fn)objc_msgSend)(inst, fbd_sel("initWithConfiguration:error:"), config, err);
}

uint32_t FBDVDDisplayID(fbd_id vd) {
    if (!vd) { return 0; }
    typedef uint32_t (*Fn)(fbd_id, SEL);
    return ((Fn)objc_msgSend)(vd, fbd_sel("displayID"));
}

bool FBDVDApplySettings(fbd_id vd, fbd_id settings, void **err) {
    if (!vd || !settings) { return false; }
    typedef BOOL (*Fn)(fbd_id, SEL, fbd_id, void **);
    return ((Fn)objc_msgSend)(vd, fbd_sel("applySettings:error:"), settings, err) != NO;
}

void FBDVDDestroy(fbd_id vd) {
    if (!vd) { return; }
    typedef void (*Fn)(fbd_id, SEL);
    ((Fn)objc_msgSend)(vd, fbd_sel("destroy"));
}

#pragma mark - Legacy CGVirtualDisplay ObjC shims (CoreGraphics.framework)

fbd_id FBDCGVDDescriptorCreate(fbd_id cls, fbd_id name, uint32_t vendor, uint32_t product, uint32_t serial,
                               uint32_t maxPixelsWide, uint32_t maxPixelsHigh, CGSize sizeInMillimeters,
                               CGPoint redPrimary, CGPoint greenPrimary, CGPoint bluePrimary, CGPoint whitePoint) {
    fbd_id inst = fbd_alloc(cls);
    if (!inst) { return NULL; }
    inst = ((fbd_id (*)(fbd_id, SEL))objc_msgSend)(inst, fbd_sel("init"));
    if (!inst) { return NULL; }
    ((void (*)(fbd_id, SEL, fbd_id))objc_msgSend)(inst, fbd_sel("setName:"), name);
    ((void (*)(fbd_id, SEL, uint32_t))objc_msgSend)(inst, fbd_sel("setVendorID:"), vendor);
    ((void (*)(fbd_id, SEL, uint32_t))objc_msgSend)(inst, fbd_sel("setProductID:"), product);
    ((void (*)(fbd_id, SEL, uint32_t))objc_msgSend)(inst, fbd_sel("setSerialNum:"), serial);
    ((void (*)(fbd_id, SEL, uint32_t))objc_msgSend)(inst, fbd_sel("setMaxPixelsWide:"), maxPixelsWide);
    ((void (*)(fbd_id, SEL, uint32_t))objc_msgSend)(inst, fbd_sel("setMaxPixelsHigh:"), maxPixelsHigh);
    ((void (*)(fbd_id, SEL, CGSize))objc_msgSend)(inst, fbd_sel("setSizeInMillimeters:"), sizeInMillimeters);
    ((void (*)(fbd_id, SEL, CGPoint))objc_msgSend)(inst, fbd_sel("setRedPrimary:"), redPrimary);
    ((void (*)(fbd_id, SEL, CGPoint))objc_msgSend)(inst, fbd_sel("setGreenPrimary:"), greenPrimary);
    ((void (*)(fbd_id, SEL, CGPoint))objc_msgSend)(inst, fbd_sel("setBluePrimary:"), bluePrimary);
    ((void (*)(fbd_id, SEL, CGPoint))objc_msgSend)(inst, fbd_sel("setWhitePoint:"), whitePoint);
    return inst;
}

fbd_id FBDCGVDCreate(fbd_id cls, fbd_id descriptor) {
    fbd_id inst = fbd_alloc(cls);
    if (!inst) { return NULL; }
    typedef fbd_id (*Fn)(fbd_id, SEL, fbd_id);
    return ((Fn)objc_msgSend)(inst, fbd_sel("initWithDescriptor:"), descriptor);
}

uint32_t FBDCGVDDisplayID(fbd_id display) {
    if (!display) { return 0; }
    typedef uint32_t (*Fn)(fbd_id, SEL);
    return ((Fn)objc_msgSend)(display, fbd_sel("displayID"));
}

fbd_id FBDCGVDModeCreate(fbd_id cls, uint32_t width, uint32_t height, double refreshRate) {
    fbd_id inst = fbd_alloc(cls);
    if (!inst) { return NULL; }
    typedef fbd_id (*Fn)(fbd_id, SEL, uint32_t, uint32_t, double);
    return ((Fn)objc_msgSend)(inst, fbd_sel("initWithWidth:height:refreshRate:"), width, height, refreshRate);
}

fbd_id FBDCGVDSettingsCreate(fbd_id cls, uint32_t hiDPI, fbd_id modes) {
    fbd_id inst = fbd_alloc(cls);
    if (!inst) { return NULL; }
    inst = ((fbd_id (*)(fbd_id, SEL))objc_msgSend)(inst, fbd_sel("init"));
    if (!inst) { return NULL; }
    ((void (*)(fbd_id, SEL, uint32_t))objc_msgSend)(inst, fbd_sel("setHiDPI:"), hiDPI);
    ((void (*)(fbd_id, SEL, fbd_id))objc_msgSend)(inst, fbd_sel("setModes:"), modes);
    return inst;
}

bool FBDCGVDApplySettings(fbd_id display, fbd_id settings) {
    if (!display || !settings) { return false; }
    typedef BOOL (*Fn)(fbd_id, SEL, fbd_id);
    return ((Fn)objc_msgSend)(display, fbd_sel("applySettings:"), settings) != NO;
}
