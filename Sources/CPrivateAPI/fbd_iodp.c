/*
 FBD — runtime shims for IOKit's IODP DPCD read path.

 The IODP family is exported by the *public* IOKit framework — the names are in its .tbd, which is
 why they were findable at all — but linking it would hard-link them, and a macOS that drops one
 would fail to launch rather than degrade. Every other private surface here resolves at runtime, so
 this does too.

 Shapes, from docs/PRIVATE_APIS.md: `IODPDeviceCreateWithService` takes the same IOService the DDC
 path already finds (the `DCPAVServiceProxy` / `IOAVService` node), and `IODPDeviceReadDPCD` is the
 AUX read — a 32-bit address, and a length the implementation itself clamps to 0x1000.

 **Read-only by construction.** Only the read is declared. `IODPDeviceWriteDPCD` and the
 retrain/set calls resolve on this macOS and are deliberately absent here: a wrong write can wedge
 the only attached display, and nothing FBD does needs one.

 No IOKit headers, deliberately: the only types crossing this boundary are plain integers, and the
 functions are reached through dlopen/dlsym rather than linked.
 */

#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <stdbool.h>
#include <stdint.h>

#include "fbd_private_api.h"

/* Verified against IOKit.framework (macOS 27 arm64):
   IODPDeviceCreateWithService(CFAllocatorRef allocator, io_service_t service) -> IODPDeviceRef (+1 CF). */
typedef void *(*fbd_iodp_create_fn)(CFAllocatorRef allocator, uint32_t service);
typedef int (*fbd_iodp_read_fn)(void *device, uint32_t address, uint8_t *buffer, uint32_t length);

typedef struct {
    fbd_iodp_create_fn create;
    fbd_iodp_read_fn read;
} fbd_iodp_syms_t;

static const fbd_iodp_syms_t *fbd_iodp_syms(void) {
    static dispatch_once_t once;
    static fbd_iodp_syms_t syms = { NULL, NULL };
    dispatch_once(&once, ^{
        void *handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_LOCAL);
        if (handle != NULL) {
            syms.create = (fbd_iodp_create_fn)dlsym(handle, "IODPDeviceCreateWithService");
            syms.read = (fbd_iodp_read_fn)dlsym(handle, "IODPDeviceReadDPCD");
        }
    });
    return &syms;
}

bool FBDIodpAvailable(void) {
    const fbd_iodp_syms_t *syms = fbd_iodp_syms();
    return syms->create != NULL && syms->read != NULL;
}

void *FBDIodpDeviceWithService(uint32_t service) {
    const fbd_iodp_syms_t *syms = fbd_iodp_syms();
    if (syms->create == NULL || service == 0) {
        return NULL;
    }
    return syms->create(kCFAllocatorDefault, service);
}

void FBDIodpDeviceRelease(void *device) {
    if (device != NULL) {
        CFRelease((CFTypeRef)device);
    }
}

int FBDIodpReadDPCD(void *device, uint32_t address, uint8_t *buffer, uint32_t length) {
    const fbd_iodp_syms_t *syms = fbd_iodp_syms();
    if (syms->read == NULL || device == NULL || buffer == NULL || length == 0) {
        return -1;
    }
    /* The status is the implementation's own and is passed through uninterpreted: -1 means "could
       not call it", 0 means success by the family's convention, anything else is the call's own
       refusal. Guessing a convention here would turn a refusal into a silent empty read. */
    return syms->read(device, address, buffer, length);
}
