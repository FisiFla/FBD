/*
 FBD — runtime shims for SkyLight's system appearance (Dark Mode) functions.

 SkyLight is NOT linked by the package, so every symbol is resolved at runtime
 and a missing one reports false rather than failing to launch. This is the same
 discipline as the other private surfaces: never crash, always degrade.

 Selector ground truth: Crisp resolves the same three functions
 (Crisp/Services/CoreBrightnessService.swift) with these names and signatures:

   SLSGetAppearanceThemeLegacy(void) -> bool            (true = Dark Mode)
   SLSSetAppearanceThemeLegacy(bool) -> void
   SLSSetAppearanceThemeNotifying(bool on, bool notify) -> void

 Crisp prefers the notifying variant so the switch goes through the same
 crossfade Control Center uses; `animated` selects it here, falling back to the
 instant flip when it is absent.
 */

#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <stdbool.h>

#include "fbd_private_api.h"

typedef bool (*fbd_appearance_get_fn)(void);
typedef void (*fbd_appearance_set_fn)(bool);
typedef void (*fbd_appearance_set_notifying_fn)(bool, bool);

typedef struct {
    fbd_appearance_get_fn get;
    fbd_appearance_set_fn set;
    fbd_appearance_set_notifying_fn set_notifying;
} fbd_appearance_syms_t;

/* dlopen + dlsym once; thread-safe across concurrent callers. */
static const fbd_appearance_syms_t *fbd_appearance_syms(void) {
    static dispatch_once_t once;
    static fbd_appearance_syms_t syms = { NULL, NULL, NULL };
    dispatch_once(&once, ^{
        void *handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL);
        if (handle != NULL) {
            syms.get = (fbd_appearance_get_fn)dlsym(handle, "SLSGetAppearanceThemeLegacy");
            syms.set = (fbd_appearance_set_fn)dlsym(handle, "SLSSetAppearanceThemeLegacy");
            syms.set_notifying = (fbd_appearance_set_notifying_fn)dlsym(handle, "SLSSetAppearanceThemeNotifying");
        }
    });
    return &syms;
}

bool FBDAppearanceAvailable(void) {
    const fbd_appearance_syms_t *syms = fbd_appearance_syms();
    return syms->get != NULL && (syms->set != NULL || syms->set_notifying != NULL);
}

bool FBDAppearanceIsDark(bool *out) {
    const fbd_appearance_syms_t *syms = fbd_appearance_syms();
    if (syms->get == NULL || out == NULL) {
        return false;
    }
    *out = syms->get();
    return true;
}

bool FBDAppearanceSetDark(bool on, bool animated) {
    const fbd_appearance_syms_t *syms = fbd_appearance_syms();
    if (animated && syms->set_notifying != NULL) {
        syms->set_notifying(on, true);
        return true;
    }
    if (syms->set != NULL) {
        syms->set(on);
        return true;
    }
    if (syms->set_notifying != NULL) {
        syms->set_notifying(on, false);
        return true;
    }
    return false;
}
