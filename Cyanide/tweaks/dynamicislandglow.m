//
//  dynamicislandglow.m
//  Cyanide-rym
//
//  A persistent rim/glow overlay for the Dynamic Island, installed through
//  Cyanide's SpringBoard RemoteCall session.
//
//  The overlay is an ordinary transparent UIView added as a subview of
//  SpringBoard's Dynamic Island container (SBSystemApertureContainerView).
//  Its layer draws a border and matching shadow, and optional pulse animation.
//  Because it lives in SpringBoard's own view tree, it keeps working after
//  Cyanide closes and follows the island as SpringBoard resizes it. Turning it
//  off removes only our tagged overlay; no system view property is modified.
//
//  The Dynamic Island classes and view hierarchy were checked against SpringBoard
//  on iOS 27 (24A446): SBSystemApertureWindow hosts an
//  SBSystemApertureViewController, whose _primaryContainerView is an
//  SBSystemApertureContainerView. Older names and a geometry-based fallback are
//  kept so a small SpringBoard change does not take the tweak down.
//

#import "dynamicislandglow.h"
#import "remote_objc.h"
#import "sb_walk.h"
#import "../TaskRop/RemoteCall.h"
#import "../LogTextView.h"

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <ctype.h>
#import <math.h>
#import <string.h>

// ASCII "CIGL". Deliberately unusual so viewWithTag: cannot collide with a
// SpringBoard view tag.
static const NSInteger kDIGOverlayTag = 0x4349474C;
static const int kDIGMaxWindows = 64;

static void dig_apply_pulse(uint64_t layer, float baseOpacity, BOOL pulse);

static bool dig_send_double_main(uint64_t obj, const char *sel, double value)
{
    if (!r_is_objc_ptr(obj)) return false;
    r_msg2_main_raw(obj, sel,
                    &value, sizeof(value),
                    NULL, 0, NULL, 0, NULL, 0);
    return r_last_main_ok();
}

static bool dig_send_float_main(uint64_t obj, const char *sel, float value)
{
    if (!r_is_objc_ptr(obj)) return false;
    r_msg2_main_raw(obj, sel,
                    &value, sizeof(value),
                    NULL, 0, NULL, 0, NULL, 0);
    return r_last_main_ok();
}

static bool dig_send_size_main(uint64_t obj, const char *sel, CGSize value)
{
    if (!r_is_objc_ptr(obj)) return false;
    r_msg2_main_raw(obj, sel,
                    &value, sizeof(value),
                    NULL, 0, NULL, 0, NULL, 0);
    return r_last_main_ok();
}

static bool dig_send_rect_main(uint64_t obj, const char *sel, CGRect value)
{
    if (!r_is_objc_ptr(obj)) return false;
    r_msg2_main_raw(obj, sel,
                    &value, sizeof(value),
                    NULL, 0, NULL, 0, NULL, 0);
    return r_last_main_ok();
}

static bool dig_bool_main(uint64_t obj, const char *sel)
{
    if (!r_is_objc_ptr(obj)) return false;
    uint64_t v = r_msg2_main(obj, sel, 0, 0, 0, 0);
    return r_last_main_ok() && ((v & 0xff) != 0);
}

static bool dig_obj_is_class(uint64_t obj, uint64_t cls)
{
    if (!r_is_objc_ptr(obj) || !r_is_objc_ptr(cls)) return false;
    uint64_t v = r_msg2_main(obj, "isKindOfClass:", cls, 0, 0, 0);
    return r_last_main_ok() && ((v & 0xff) != 0);
}

static bool dig_obj_is_named_class(uint64_t obj, const char *name)
{
    if (!r_is_objc_ptr(obj) || !name) return false;
    uint64_t cls = r_class(name);
    return r_is_objc_ptr(cls) && dig_obj_is_class(obj, cls);
}

static bool dig_bounds(uint64_t view, CGRect *out)
{
    if (!r_is_objc_ptr(view) || !out) return false;
    memset(out, 0, sizeof(*out));
    return r_msg2_main_struct_ret(view, "bounds", out, sizeof(*out),
                                  NULL, 0, NULL, 0, NULL, 0, NULL, 0);
}

// Converts the view's bounds to window coordinates (toView:nil).
static bool dig_window_frame(uint64_t view, CGRect *out)
{
    if (!out) return false;
    CGRect bounds;
    if (!dig_bounds(view, &bounds)) return false;
    memset(out, 0, sizeof(*out));
    uint64_t nilView = 0;
    return r_msg2_main_struct_ret(view, "convertRect:toView:", out, sizeof(*out),
                                  &bounds, sizeof(bounds),
                                  &nilView, sizeof(nilView),
                                  NULL, 0, NULL, 0);
}

static bool dig_double_main(uint64_t obj, const char *sel, double *out)
{
    if (!r_is_objc_ptr(obj) || !out) return false;
    double value = 0.0;
    bool ok = r_msg2_main_struct_ret(obj, sel, &value, sizeof(value),
                                     NULL, 0, NULL, 0, NULL, 0, NULL, 0);
    if (ok) *out = value;
    return ok;
}

static bool dig_float_main(uint64_t obj, const char *sel, float *out)
{
    if (!r_is_objc_ptr(obj) || !out) return false;
    float value = 0.0f;
    bool ok = r_msg2_main_struct_ret(obj, sel, &value, sizeof(value),
                                     NULL, 0, NULL, 0, NULL, 0, NULL, 0);
    if (ok) *out = value;
    return ok;
}

static bool dig_int_main(uint64_t obj, const char *sel, int64_t *out)
{
    if (!r_is_objc_ptr(obj) || !out) return false;
    uint64_t value = r_msg2_main(obj, sel, 0, 0, 0, 0);
    bool ok = r_last_main_ok();
    if (ok && out) *out = (int64_t)value;
    return ok;
}

static bool dig_rect_main(uint64_t obj, const char *sel, CGRect *out)
{
    if (!r_is_objc_ptr(obj) || !out) return false;
    memset(out, 0, sizeof(*out));
    return r_msg2_main_struct_ret(obj, sel, out, sizeof(*out),
                                  NULL, 0, NULL, 0, NULL, 0, NULL, 0);
}

static void dig_class_name(uint64_t obj, char *out, size_t outLen)
{
    if (!out || outLen < 2) return;
    out[0] = '\0';
    if (!r_is_objc_ptr(obj)) return;
    uint64_t name = r_dlsym_call(R_TIMEOUT, "object_getClassName",
                                 obj, 0, 0, 0, 0, 0, 0, 0);
    if (!name) return;
    uint64_t copy = r_dlsym_call(R_TIMEOUT, "strdup",
                                 name, 0, 0, 0, 0, 0, 0, 0);
    if (!copy) return;
    if (!remote_read_string(copy, out, outLen)) out[0] = '\0';
    r_free(copy);
}

static bool dig_window_visible(uint64_t window)
{
    if (!r_is_objc_ptr(window)) return false;
    if (r_responds_main(window, "isHidden") && dig_bool_main(window, "isHidden")) return false;
    double alpha = 1.0;
    if (dig_double_main(window, "alpha", &alpha) && alpha <= 0.01) return false;
    CGRect frame = CGRectZero;
    if (dig_rect_main(window, "frame", &frame)) {
        if (frame.size.width <= 1.0 || frame.size.height <= 1.0) return false;
    }
    return true;
}

static bool dig_view_on_screen_in_window(uint64_t view, uint64_t window)
{
    if (!r_is_objc_ptr(view) || !r_is_objc_ptr(window)) return false;
    uint64_t owner = r_msg2_main(view, "window", 0, 0, 0, 0);
    if (owner != window) return false;
    uint64_t current = view;
    for (int depth = 0; depth < 16 && r_is_objc_ptr(current); depth++) {
        if (r_responds_main(current, "isHidden") && dig_bool_main(current, "isHidden")) return false;
        double alpha = 1.0;
        if (dig_double_main(current, "alpha", &alpha) && alpha <= 0.01) return false;
        if (current == window) return true;
        current = r_msg2_main(current, "superview", 0, 0, 0, 0);
    }
    return false;
}

#pragma mark - Windows

static void dig_add_window(uint64_t *out, int *count, int cap, uint64_t window)
{
    if (!out || !count || !r_is_objc_ptr(window)) return;
    for (int i = 0; i < *count; i++) {
        if (out[i] == window) return;
    }
    if (*count < cap) out[(*count)++] = window;
}

static void dig_append_windows_from_object(uint64_t object, uint64_t *out, int *count, int cap)
{
    if (!r_is_objc_ptr(object) || !r_responds_main(object, "windows")) return;
    uint64_t windows = r_msg2_main_retained(object, "windows");
    if (!r_is_objc_ptr(windows)) return;
    uint64_t n = r_msg2_main(windows, "count", 0, 0, 0, 0);
    if (n > 128) n = 128;
    for (uint64_t i = 0; i < n && *count < cap; i++) {
        uint64_t window = r_msg2_main(windows, "objectAtIndex:", i, 0, 0, 0);
        dig_add_window(out, count, cap, window);
    }
    r_release(windows);
}

static int dig_collect_windows(uint64_t *out, int cap)
{
    if (!out || cap <= 0) return 0;
    int count = 0;
    uint64_t appCls = r_class("UIApplication");
    if (!r_is_objc_ptr(appCls)) return 0;
    uint64_t app = r_msg2_main(appCls, "sharedApplication", 0, 0, 0, 0);
    if (!r_is_objc_ptr(app)) return 0;

    dig_append_windows_from_object(app, out, &count, cap);

    uint64_t scenes = r_msg2_main_retained(app, "connectedScenes");
    if (r_is_objc_ptr(scenes)) {
        uint64_t all = r_msg2_main_retained(scenes, "allObjects");
        if (r_is_objc_ptr(all)) {
            uint64_t n = r_msg2_main(all, "count", 0, 0, 0, 0);
            if (n > 128) n = 128;
            for (uint64_t i = 0; i < n && count < cap; i++) {
                uint64_t scene = r_msg2_main(all, "objectAtIndex:", i, 0, 0, 0);
                dig_append_windows_from_object(scene, out, &count, cap);
            }
            r_release(all);
        }
        r_release(scenes);
    }

    if (r_responds_main(app, "windowSceneManager")) {
        uint64_t manager = r_msg2_main(app, "windowSceneManager", 0, 0, 0, 0);
        if (r_is_objc_ptr(manager) && r_responds_main(manager, "embeddedDisplayWindowScene")) {
            uint64_t scene = r_msg2_main(manager, "embeddedDisplayWindowScene", 0, 0, 0, 0);
            dig_append_windows_from_object(scene, out, &count, cap);
        }
    }

    uint64_t mainScene = r_main_window_scene();
    dig_append_windows_from_object(mainScene, out, &count, cap);

    uint64_t assocKey = r_sel("cyanideDynamicIslandGlowWindow");
    if (assocKey) {
        uint64_t overlayWindow = r_dlsym_call(R_TIMEOUT, "objc_getAssociatedObject",
                                              app, assocKey, 0, 0, 0, 0, 0, 0);
        dig_add_window(out, &count, cap, overlayWindow);
    }
    return count;
}

#pragma mark - Dynamic Island lookup

static uint64_t dig_find_controller(uint64_t vc, uint64_t controllerCls, int depth)
{
    if (!r_is_objc_ptr(vc) || !r_is_objc_ptr(controllerCls) || depth > 4) return 0;
    if (dig_obj_is_class(vc, controllerCls)) return vc;

    uint64_t children = r_msg2_main_retained(vc, "childViewControllers");
    if (!r_is_objc_ptr(children)) return 0;
    uint64_t found = 0;
    uint64_t n = r_msg2_main(children, "count", 0, 0, 0, 0);
    if (n > 32) n = 32;
    for (uint64_t i = 0; i < n; i++) {
        uint64_t child = r_msg2_main(children, "objectAtIndex:", i, 0, 0, 0);
        found = dig_find_controller(child, controllerCls, depth + 1);
        if (found) break;
    }
    r_release(children);
    return found;
}

// Reads a view-valued getter first, then the matching ivar. Returns 0 when the
// property does not exist or is not a UIView.
static uint64_t dig_controller_view(uint64_t controller, const char *name)
{
    if (!r_is_objc_ptr(controller) || !name) return 0;
    uint64_t value = 0;
    if (r_responds_main(controller, name)) {
        value = r_msg2_main(controller, name, 0, 0, 0, 0);
        if (r_is_objc_ptr(value) && dig_obj_is_named_class(value, "UIView")) return value;
    }
    value = r_ivar_value(controller, name);
    if (r_is_objc_ptr(value) && dig_obj_is_named_class(value, "UIView")) return value;
    return 0;
}

static uint64_t dig_container_from_controller(uint64_t controller)
{
    if (!r_is_objc_ptr(controller)) return 0;
    static const char * const names[] = {
        "_primaryContainerView",
        "primaryContainerView",
        "_magiciansCurtainView",
        "_highLevelMagiciansCurtainView",
    };
    for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
        uint64_t view = dig_controller_view(controller, names[i]);
        if (r_is_objc_ptr(view)) return view;
    }
    return 0;
}

static double dig_candidate_score(uint64_t view, uint64_t window,
                                   CGRect *frameOut, bool *visibleOut, bool *topOut)
{
    if (frameOut) *frameOut = CGRectZero;
    if (visibleOut) *visibleOut = false;
    if (topOut) *topOut = false;
    if (!r_is_objc_ptr(view)) return -1.0e9;

    CGRect frame = CGRectZero;
    if (!dig_window_frame(view, &frame)) return -1.0e9;
    if (frameOut) *frameOut = frame;

    double screenWidth = UIScreen.mainScreen.bounds.size.width;
    if (!(screenWidth >= 100.0 && screenWidth <= 2000.0)) screenWidth = 390.0;
    double w = frame.size.width, h = frame.size.height;
    bool reasonable = (w >= 15.0 && h >= 8.0 && w <= 800.0 && h <= 320.0);
    bool top = reasonable && frame.origin.y >= -40.0 && frame.origin.y <= 120.0;

    bool visible = r_is_objc_ptr(window) &&
        dig_window_visible(window) &&
        dig_view_on_screen_in_window(view, window);
    if (visibleOut) *visibleOut = visible;
    if (topOut) *topOut = top;

    double dx = fabs((frame.origin.x + w / 2.0) - screenWidth / 2.0);
    double score = 0.0;
    if (visible) score += 10000.0;
    if (top) score += 1000.0 - dx * 4.0 - fabs(frame.origin.y - 16.0) * 2.0;
    if (w <= 220.0 && h <= 80.0) score += 200.0;
    if (visible && !top) score -= 5000.0;
    return score;
}

static void dig_log_candidate(const char *kind, uint64_t target, uint64_t window,
                              CGRect frame, bool visible, bool top, double score)
{
    char targetClass[96] = {0}, windowClass[96] = {0};
    dig_class_name(target, targetClass, sizeof(targetClass));
    dig_class_name(window, windowClass, sizeof(windowClass));
    double level = 0.0;
    bool haveLevel = dig_double_main(window, "windowLevel", &level);
    printf("[DIG] candidate kind=%s window=%s level=%.1f target=%s target=0x%llx window=0x%llx frame=(%.1f,%.1f %.1fx%.1f) visible=%d top=%d score=%.1f\n",
           kind ?: "?",
           windowClass[0] ? windowClass : "?",
           haveLevel ? level : 0.0,
           targetClass[0] ? targetClass : "?",
           (unsigned long long)target,
           (unsigned long long)window,
           frame.origin.x, frame.origin.y, frame.size.width, frame.size.height,
           visible ? 1 : 0, top ? 1 : 0, score);
}

static uint64_t dig_find_target(uint64_t *windows, int windowCount,
                                uint64_t *windowOut, CGRect *frameOut,
                                NSString **sourceOut)
{
    if (windowOut) *windowOut = 0;
    if (frameOut) *frameOut = CGRectZero;
    if (sourceOut) *sourceOut = @"none";

    uint64_t apertureClass = r_class("SBSystemApertureWindow");
    bool hasApertureClass = r_is_objc_ptr(apertureClass);

    uint64_t best = 0, bestWindow = 0;
    CGRect bestFrame = CGRectZero;
    double bestScore = -1.0e9;
    const char *bestSource = NULL;

    uint64_t controllerCls = r_class("SBSystemApertureViewController");
    if (r_is_objc_ptr(controllerCls)) {
        for (int i = 0; i < windowCount; i++) {
            uint64_t window = windows[i];
            if (hasApertureClass && !dig_obj_is_class(window, apertureClass)) continue;
            if (!r_responds_main(window, "rootViewController")) continue;
            uint64_t root = r_msg2_main(window, "rootViewController", 0, 0, 0, 0);
            uint64_t controller = dig_find_controller(root, controllerCls, 0);
            if (!r_is_objc_ptr(controller)) continue;
            uint64_t target = dig_container_from_controller(controller);
            if (!r_is_objc_ptr(target)) continue;

            uint64_t targetWindow = r_msg2_main(target, "window", 0, 0, 0, 0);
            if (!r_is_objc_ptr(targetWindow)) targetWindow = window;
            CGRect frame = CGRectZero;
            bool visible = false, top = false;
            double score = dig_candidate_score(target, targetWindow, &frame, &visible, &top);
            dig_log_candidate("controller", target, targetWindow, frame, visible, top, score);
            if (score > bestScore) {
                bestScore = score;
                best = target;
                bestWindow = targetWindow;
                bestFrame = frame;
                bestSource = "primary container";
            }
        }
    }

    uint64_t containerCls = r_class("SBSystemApertureContainerView");
    if (r_is_objc_ptr(containerCls)) {
        uint64_t candidates[32];
        int candidateCount = 0;
        for (int i = 0; i < windowCount && candidateCount < 32; i++) {
            uint64_t window = windows[i];
            if (hasApertureClass && !dig_obj_is_class(window, apertureClass)) continue;
            int got = sb_collect_views_main(window, containerCls,
                                            candidates + candidateCount,
                                            32 - candidateCount);
            if (got > 0) candidateCount += got;
        }
        for (int i = 0; i < candidateCount; i++) {
            uint64_t target = candidates[i];
            uint64_t targetWindow = r_msg2_main(target, "window", 0, 0, 0, 0);
            if (!r_is_objc_ptr(targetWindow)) continue;
            CGRect frame = CGRectZero;
            bool visible = false, top = false;
            double score = dig_candidate_score(target, targetWindow, &frame, &visible, &top);
            dig_log_candidate("container", target, targetWindow, frame, visible, top, score);
            if (score > bestScore) {
                bestScore = score;
                best = target;
                bestWindow = targetWindow;
                bestFrame = frame;
                bestSource = "container by geometry";
            }
        }
    }

    if (!r_is_objc_ptr(best)) return 0;
    if (windowOut) *windowOut = bestWindow;
    if (frameOut) *frameOut = bestFrame;
    if (sourceOut) *sourceOut = [NSString stringWithUTF8String:bestSource ?: "target"];
    return best;
}

#pragma mark - Overlay lifecycle

static int dig_remove_overlays(uint64_t *windows, int windowCount, uint64_t app)
{
    int removed = 0;
    uint64_t oldKeyNew = r_sel("cyanideDynamicIslandGlowWindows");
    if (oldKeyNew && r_is_objc_ptr(app)) {
        uint64_t oldHolders = r_dlsym_call(R_TIMEOUT, "objc_getAssociatedObject",
                                           app, oldKeyNew, 0, 0, 0, 0, 0, 0);
        if (r_is_objc_ptr(oldHolders)) {
            uint64_t n = r_msg2_main(oldHolders, "count", 0, 0, 0, 0);
            for (uint64_t i = 0; i < n && i < 32; i++) {
                uint64_t w = r_msg2_main(oldHolders, "objectAtIndex:", i, 0, 0, 0);
                if (r_is_objc_ptr(w)) {
                    r_msg2_main(w, "setHidden:", 1, 0, 0, 0);
                    r_msg2_main(w, "removeFromSuperview", 0, 0, 0, 0);
                    removed++;
                }
            }
            r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject",
                         app, oldKeyNew, 0, 1, 0, 0, 0, 0);
        }
    }
    uint64_t assocKey = r_sel("cyanideDynamicIslandGlowWindow");
    if (assocKey && r_is_objc_ptr(app)) {
        uint64_t overlayWindow = r_dlsym_call(R_TIMEOUT, "objc_getAssociatedObject",
                                              app, assocKey, 0, 0, 0, 0, 0, 0);
        if (r_is_objc_ptr(overlayWindow)) {
            r_msg2_main(overlayWindow, "setHidden:", 1, 0, 0, 0);
            r_msg2_main(overlayWindow, "removeFromSuperview", 0, 0, 0, 0);
            r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject",
                         app, assocKey, 0, 1, 0, 0, 0, 0);
            removed++;
        }
    }
    for (int i = 0; i < windowCount; i++) {
        uint64_t window = windows[i];
        if (!r_is_objc_ptr(window)) continue;
        int64_t windowTag = 0;
        if (dig_int_main(window, "tag", &windowTag) && windowTag == kDIGOverlayTag) {
            r_msg2_main(window, "setHidden:", 1, 0, 0, 0);
            r_msg2_main(window, "removeFromSuperview", 0, 0, 0, 0);
            removed++;
            continue;
        }
        for (int pass = 0; pass < 16; pass++) {
            uint64_t overlay = r_msg2_main(window, "viewWithTag:", (uint64_t)kDIGOverlayTag, 0, 0, 0);
            if (!r_is_objc_ptr(overlay) || overlay == window) break;
            r_msg2_main(overlay, "removeFromSuperview", 0, 0, 0, 0);
            removed++;
        }
    }
    return removed;
}

static void dig_set_container_border(uint64_t target, uint64_t cgColor,
                                     double width, float shadowOpacity,
                                     double shadowRadius, bool enable)
{
    if (!r_is_objc_ptr(target)) return;
    uint64_t layer = r_msg2_main(target, "layer", 0, 0, 0, 0);
    if (!r_is_objc_ptr(layer)) return;
    if (!enable) {
        dig_send_double_main(layer, "setBorderWidth:", 0.0);
        dig_send_float_main(layer, "setShadowOpacity:", 0.0f);
        dig_send_double_main(layer, "setShadowRadius:", 0.0);
        return;
    }
    uint64_t continuous = r_nsstr_retained("continuous");
    if (r_is_objc_ptr(continuous)) {
        r_msg2_main(layer, "setCornerCurve:", continuous, 0, 0, 0);
        r_release(continuous);
    }
    r_msg2_main(layer, "setMasksToBounds:", 0, 0, 0, 0);
    dig_send_double_main(layer, "setCornerRadius:", 1000.0);
    dig_send_double_main(layer, "setBorderWidth:", width);
    if (cgColor) {
        r_msg2_main(layer, "setBorderColor:", cgColor, 0, 0, 0);
        r_msg2_main(layer, "setShadowColor:", cgColor, 0, 0, 0);
    }
    dig_send_float_main(layer, "setShadowOpacity:", shadowOpacity);
    dig_send_double_main(layer, "setShadowRadius:", shadowRadius);
    dig_send_size_main(layer, "setShadowOffset:", CGSizeMake(0.0, 0.0));
}

static bool dig_contains_ci(const char *haystack, const char *needle)
{
    if (!haystack || !needle || !needle[0]) return false;
    size_t needleLen = strlen(needle);
    for (const char *p = haystack; *p; p++) {
        size_t i = 0;
        while (i < needleLen && p[i] &&
               tolower((unsigned char)p[i]) == tolower((unsigned char)needle[i])) {
            i++;
        }
        if (i == needleLen) return true;
    }
    return false;
}

static uint64_t dig_make_glow_view(CGRect frame, uint64_t color, uint64_t cgColor,
                                   NSInteger width, NSInteger intensityPct, BOOL pulse)
{
    uint64_t UIViewCls = r_class("UIView");
    uint64_t UIColorCls = r_class("UIColor");
    if (!r_is_objc_ptr(UIViewCls) || !r_is_objc_ptr(UIColorCls)) return 0;
    uint64_t allocated = r_msg2_main(UIViewCls, "alloc", 0, 0, 0, 0);
    uint64_t view = r_is_objc_ptr(allocated) ? r_msg2_main(allocated, "init", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(view)) return 0;

    r_msg2_main(view, "setUserInteractionEnabled:", 0, 0, 0, 0);
    r_msg2_main(view, "setOpaque:", 0, 0, 0, 0);
    r_msg2_main(view, "setTag:", (uint64_t)kDIGOverlayTag, 0, 0, 0);
    r_msg2_main(view, "setAutoresizingMask:", 0, 0, 0, 0);
    uint64_t clearColor = r_msg2_main(UIColorCls, "clearColor", 0, 0, 0, 0);
    if (r_is_objc_ptr(clearColor)) r_msg2_main(view, "setBackgroundColor:", clearColor, 0, 0, 0);
    dig_send_rect_main(view, "setFrame:", frame);

    uint64_t layer = r_msg2_main(view, "layer", 0, 0, 0, 0);
    if (!r_is_objc_ptr(layer)) { r_release(view); return 0; }

    float shadowOpacity = (float)intensityPct / 100.0f;
    double shadowRadius = 3.0 + (double)width * 2.0 + ((double)intensityPct / 100.0) * 3.0;
    if (shadowRadius > 36.0) shadowRadius = 36.0;
    r_msg2_main(layer, "setMasksToBounds:", 0, 0, 0, 0);
    uint64_t continuous = r_nsstr_retained("continuous");
    if (r_is_objc_ptr(continuous)) {
        r_msg2_main(layer, "setCornerCurve:", continuous, 0, 0, 0);
        r_release(continuous);
    }
    dig_send_double_main(layer, "setCornerRadius:", 1000.0);
    dig_send_double_main(layer, "setBorderWidth:", (double)width);
    if (cgColor) {
        r_msg2_main(layer, "setBorderColor:", cgColor, 0, 0, 0);
        r_msg2_main(layer, "setShadowColor:", cgColor, 0, 0, 0);
    }
    dig_send_float_main(layer, "setShadowOpacity:", shadowOpacity);
    dig_send_double_main(layer, "setShadowRadius:", shadowRadius);
    dig_send_size_main(layer, "setShadowOffset:", CGSizeMake(0.0, 0.0));
    dig_send_double_main(layer, "setZPosition:", 1000.0);
    dig_apply_pulse(layer, shadowOpacity, pulse);
    return view;
}

static bool dig_view_frame_in_host(uint64_t view, uint64_t hostWindow, CGRect fallback, CGRect *out)
{
    if (!out) return false;
    *out = fallback;
    if (!r_is_objc_ptr(view)) return false;
    CGRect bounds;
    if (!dig_bounds(view, &bounds)) return false;
    if (r_is_objc_ptr(hostWindow)) {
        CGRect converted = CGRectZero;
        uint64_t hostArg = hostWindow;
        if (r_msg2_main_struct_ret(view, "convertRect:toView:", &converted, sizeof(converted),
                                   &bounds, sizeof(bounds), &hostArg, sizeof(hostArg),
                                   NULL, 0, NULL, 0)) {
            if (converted.size.width >= 1.0 && converted.size.height >= 1.0) {
                *out = converted;
                return true;
            }
        }
    }
    return false;
}

static bool dig_attach_glow_to_window(uint64_t hostWindow, uint64_t sourceView,
                                      CGRect screenFallback, uint64_t color, uint64_t cgColor,
                                      NSInteger width, NSInteger intensityPct, BOOL pulse)
{
    if (!r_is_objc_ptr(hostWindow)) return false;
    CGRect frame = screenFallback;
    dig_view_frame_in_host(sourceView, hostWindow, screenFallback, &frame);
    if (frame.size.width < 1.0 || frame.size.height < 1.0) return false;
    (void)color;
    uint64_t glow = dig_make_glow_view(CGRectMake(0.0, 0.0, frame.size.width, frame.size.height),
                                       color, cgColor, width, intensityPct, pulse);
    if (!r_is_objc_ptr(glow)) return false;
    r_msg2_main(hostWindow, "addSubview:", glow, 0, 0, 0);
    r_msg2_main(hostWindow, "bringSubviewToFront:", glow, 0, 0, 0);
    uint64_t superview = r_msg2_main(glow, "superview", 0, 0, 0, 0);
    char hostClass[96] = {0};
    dig_class_name(hostWindow, hostClass, sizeof(hostClass));
    printf("[DIG] attach host=%s host=0x%llx frame=(%.1f,%.1f %.1fx%.1f) super=%d\n",
           hostClass[0] ? hostClass : "?",
           (unsigned long long)hostWindow,
           frame.origin.x, frame.origin.y, frame.size.width, frame.size.height,
           superview == hostWindow ? 1 : 0);
    r_release(glow);
    return superview == hostWindow;
}

static uint64_t dig_make_overlay_window(uint64_t scene, uint64_t app, CGRect frame,
                                        uint64_t color, uint64_t cgColor,
                                        NSInteger width, NSInteger intensityPct, BOOL pulse,
                                        uint64_t holders)
{
    uint64_t UIWindowCls = r_class("UIWindow");
    uint64_t UIColorCls = r_class("UIColor");
    if (!r_is_objc_ptr(UIWindowCls) || !r_is_objc_ptr(UIColorCls)) return 0;
    if (frame.size.width < 1.0 || frame.size.height < 1.0) return 0;

    uint64_t allocated = r_msg2_main(UIWindowCls, "alloc", 0, 0, 0, 0);
    uint64_t win = 0;
    if (r_is_objc_ptr(allocated)) {
        win = r_is_objc_ptr(scene)
            ? r_msg2_main(allocated, "initWithWindowScene:", scene, 0, 0, 0)
            : r_msg2_main(allocated, "init", 0, 0, 0, 0);
    }
    if (!r_is_objc_ptr(win)) return 0;

    uint64_t clearColor = r_msg2_main(UIColorCls, "clearColor", 0, 0, 0, 0);
    if (r_is_objc_ptr(clearColor)) r_msg2_main(win, "setBackgroundColor:", clearColor, 0, 0, 0);
    r_msg2_main(win, "setUserInteractionEnabled:", 0, 0, 0, 0);
    r_msg2_main(win, "setMultipleTouchEnabled:", 0, 0, 0, 0);
    r_msg2_main(win, "setExclusiveTouch:", 0, 0, 0, 0);
    static const char * const ignoreSelectors[] = {
        "_setWindowIgnoresHitTest:",
        "setWindowIgnoresHitTest:",
        "_setIgnoresHitTesting:",
        "setIgnoresHitTesting:",
        "setIgnoresHitTest:",
    };
    for (size_t i = 0; i < sizeof(ignoreSelectors) / sizeof(ignoreSelectors[0]); i++) {
        if (r_responds_main(win, ignoreSelectors[i]))
            r_msg2_main(win, ignoreSelectors[i], 1, 0, 0, 0);
    }
    r_msg2_main(win, "setTag:", (uint64_t)kDIGOverlayTag, 0, 0, 0);
    dig_send_rect_main(win, "setFrame:", frame);
    dig_send_double_main(win, "setWindowLevel:", 1090.0);

    (void)color;
    uint64_t glow = dig_make_glow_view(CGRectMake(0.0, 0.0, frame.size.width, frame.size.height),
                                       color, cgColor, width, intensityPct, pulse);
    if (r_is_objc_ptr(glow)) {
        r_msg2_main(win, "addSubview:", glow, 0, 0, 0);
        r_release(glow);
    }
    r_msg2_main(win, "setHidden:", 0, 0, 0, 0);
    if (r_is_objc_ptr(holders)) r_msg2_main(holders, "addObject:", win, 0, 0, 0);

    uint64_t inScene = 0;
    if (r_is_objc_ptr(scene)) {
        uint64_t sceneWindows = r_msg2_main_retained(scene, "windows");
        if (r_is_objc_ptr(sceneWindows)) {
            uint64_t n = r_msg2_main(sceneWindows, "count", 0, 0, 0, 0);
            for (uint64_t i = 0; i < n && i < 128; i++) {
                uint64_t w = r_msg2_main(sceneWindows, "objectAtIndex:", i, 0, 0, 0);
                if (w == win) { inScene = 1; break; }
            }
            r_release(sceneWindows);
        }
    }
    int inApp = 0;
    if (r_is_objc_ptr(app)) {
        uint64_t appWindows = r_msg2_main_retained(app, "windows");
        if (r_is_objc_ptr(appWindows)) {
            uint64_t n = r_msg2_main(appWindows, "count", 0, 0, 0, 0);
            for (uint64_t i = 0; i < n && i < 128; i++) {
                uint64_t w = r_msg2_main(appWindows, "objectAtIndex:", i, 0, 0, 0);
                if (w == win) { inApp = 1; break; }
            }
            r_release(appWindows);
        }
    }
    char sceneClass[96] = {0};
    dig_class_name(scene, sceneClass, sizeof(sceneClass));
    bool hidden = r_responds_main(win, "isHidden") && dig_bool_main(win, "isHidden");
    printf("[DIG] overlayWindow win=0x%llx scene=%s scene=0x%llx frame=(%.1f,%.1f %.1fx%.1f) hidden=%d inScene=%llu inApp=%d\n",
           (unsigned long long)win,
           sceneClass[0] ? sceneClass : "?",
           (unsigned long long)scene,
           frame.origin.x, frame.origin.y, frame.size.width, frame.size.height,
           hidden ? 1 : 0, (unsigned long long)inScene, inApp);
    if (!r_is_objc_ptr(holders)) r_release(win);
    return win;
}

static void dig_apply_pulse(uint64_t layer, float baseOpacity, BOOL pulse)
{
    if (!r_is_objc_ptr(layer)) return;

    uint64_t keyString = r_nsstr_retained("cyanideIslandGlowPulse");
    if (!r_is_objc_ptr(keyString)) return;

    if (!pulse || baseOpacity <= 0.0f) {
        r_msg2_main(layer, "removeAnimationForKey:", keyString, 0, 0, 0);
        r_release(keyString);
        return;
    }

    uint64_t pathString = r_nsstr_retained("shadowOpacity");
    uint64_t animCls = r_class("CABasicAnimation");
    uint64_t numberCls = r_class("NSNumber");
    if (!r_is_objc_ptr(pathString) || !r_is_objc_ptr(animCls) || !r_is_objc_ptr(numberCls)) {
        if (r_is_objc_ptr(pathString)) r_release(pathString);
        r_release(keyString);
        return;
    }

    uint64_t animation = r_msg2_main(animCls, "animationWithKeyPath:", pathString, 0, 0, 0);
    if (r_is_objc_ptr(animation)) {
        double from = baseOpacity * 0.35;
        if (from < 0.04) from = 0.04;
        double to = baseOpacity;
        uint64_t fromNumber = r_msg2_main_raw(numberCls, "numberWithDouble:",
                                              &from, sizeof(from),
                                              NULL, 0, NULL, 0, NULL, 0);
        uint64_t toNumber = r_msg2_main_raw(numberCls, "numberWithDouble:",
                                            &to, sizeof(to),
                                            NULL, 0, NULL, 0, NULL, 0);
        if (r_is_objc_ptr(fromNumber)) r_msg2_main(animation, "setFromValue:", fromNumber, 0, 0, 0);
        if (r_is_objc_ptr(toNumber)) r_msg2_main(animation, "setToValue:", toNumber, 0, 0, 0);

        dig_send_double_main(animation, "setDuration:", 1.6);
        r_msg2_main(animation, "setAutoreverses:", 1, 0, 0, 0);
        dig_send_float_main(animation, "setRepeatCount:", 1.0e12f);
        r_msg2_main(layer, "addAnimation:forKey:", animation, keyString, 0, 0);
    }

    r_release(pathString);
    r_release(keyString);
}

static bool dig_parse_color(NSString *raw, double *redOut, double *greenOut,
                            double *blueOut, double *alphaOut)
{
    if (!redOut || !greenOut || !blueOut || !alphaOut) return false;
    *redOut = 0.0;
    *greenOut = 0.898;
    *blueOut = 1.0;
    *alphaOut = 1.0;
    if (![raw isKindOfClass:NSString.class]) return false;

    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *s = [[raw stringByTrimmingCharactersInSet:ws] copy];
    if ([s hasPrefix:@"#"]) s = [s substringFromIndex:1];
    if (s.length == 3) {
        unichar chars[6];
        for (NSUInteger i = 0; i < 3; i++) {
            unichar c = [s characterAtIndex:i];
            chars[i * 2] = c;
            chars[i * 2 + 1] = c;
        }
        s = [NSString stringWithCharacters:chars length:6];
    }
    if (s.length != 6 && s.length != 8) return false;
    for (NSUInteger i = 0; i < s.length; i++) {
        if (!isxdigit((unsigned char)[s characterAtIndex:i])) return false;
    }
    NSScanner *scanner = [NSScanner scannerWithString:s];
    unsigned int value = 0;
    if (![scanner scanHexInt:&value] || !scanner.isAtEnd) return false;

    if (s.length == 6) {
        *redOut = (double)((value >> 16) & 0xff) / 255.0;
        *greenOut = (double)((value >> 8) & 0xff) / 255.0;
        *blueOut = (double)(value & 0xff) / 255.0;
        *alphaOut = 1.0;
    } else {
        *redOut = (double)((value >> 24) & 0xff) / 255.0;
        *greenOut = (double)((value >> 16) & 0xff) / 255.0;
        *blueOut = (double)((value >> 8) & 0xff) / 255.0;
        *alphaOut = (double)(value & 0xff) / 255.0;
    }
    return true;
}

bool dynamicislandglow_apply_in_session(NSString *hexColor,
                                        NSInteger width,
                                        NSInteger intensityPct,
                                        BOOL pulse)
{
    double r = 0.0, g = 0.898, b = 1.0, a = 1.0;
    if (!dig_parse_color(hexColor, &r, &g, &b, &a)) {
        printf("[DIG] invalid color '%s', using #00E5FF\n",
               hexColor.UTF8String ?: "(nil)");
        r = 0.0; g = 0.898; b = 1.0; a = 1.0;
    }
    if (width < 1) width = 1;
    if (width > 20) width = 20;
    if (intensityPct < 0) intensityPct = 0;
    if (intensityPct > 100) intensityPct = 100;
    if (a <= 0.0) a = 1.0;

    uint64_t windows[kDIGMaxWindows];
    int windowCount = dig_collect_windows(windows, kDIGMaxWindows);
    if (windowCount == 0) {
        log_user("[DIG] No SpringBoard windows found. Nothing changed.\n");
        return false;
    }
    uint64_t appCls = r_class("UIApplication");
    uint64_t app = r_is_objc_ptr(appCls) ? r_msg2_main(appCls, "sharedApplication", 0, 0, 0, 0) : 0;
    uint64_t UIColorCls = r_class("UIColor");
    uint64_t clearColor = r_is_objc_ptr(UIColorCls) ? r_msg2_main(UIColorCls, "clearColor", 0, 0, 0, 0) : 0;

    // Old overlay windows/holders and subviews are removed first.
    uint64_t oldKey = r_sel("cyanideDynamicIslandGlowWindows");
    if (oldKey && r_is_objc_ptr(app)) {
        uint64_t oldHolders = r_dlsym_call(R_TIMEOUT, "objc_getAssociatedObject",
                                           app, oldKey, 0, 0, 0, 0, 0, 0);
        if (r_is_objc_ptr(oldHolders)) {
            uint64_t n = r_msg2_main(oldHolders, "count", 0, 0, 0, 0);
            for (uint64_t i = 0; i < n && i < 32; i++) {
                uint64_t w = r_msg2_main(oldHolders, "objectAtIndex:", i, 0, 0, 0);
                if (r_is_objc_ptr(w)) {
                    r_msg2_main(w, "setHidden:", 1, 0, 0, 0);
                    r_msg2_main(w, "removeFromSuperview", 0, 0, 0, 0);
                }
            }
        }
    }
    int oldRemoved = dig_remove_overlays(windows, windowCount, app);

    NSString *source = @"none";
    uint64_t overlayWindow = 0;
    CGRect islandFrame = CGRectZero;
    uint64_t target = dig_find_target(windows, windowCount, &overlayWindow, &islandFrame, &source);
    if (!r_is_objc_ptr(target)) {
        printf("[DIG] Dynamic Island container not found (windows=%d fundamental class missing or island not built)\n",
               windowCount);
        log_user("[DIG] The Dynamic Island could not be found on this SpringBoard build. Nothing changed.\n");
        return false;
    }
    if (!r_is_objc_ptr(overlayWindow)) overlayWindow = r_msg2_main(target, "window", 0, 0, 0, 0);
    if (!(islandFrame.size.width >= 1.0 && islandFrame.size.height >= 1.0)) {
        if (!dig_window_frame(target, &islandFrame)) {
            CGRect bounds; dig_bounds(target, &bounds);
            islandFrame = CGRectMake(0.0, 0.0, bounds.size.width, bounds.size.height);
        }
    }
    // islandFrame is in the island window's coordinate space. The overlay
    // windows below use screen coordinates, which match when the island window
    // is at the screen origin; add its origin only if it is offset.
    uint64_t hostWindowForFrame = overlayWindow;
    CGRect hostFrame = CGRectZero;
    if (dig_rect_main(hostWindowForFrame, "frame", &hostFrame) &&
        (hostFrame.origin.x != 0.0 || hostFrame.origin.y != 0.0)) {
        islandFrame.origin.x += hostFrame.origin.x;
        islandFrame.origin.y += hostFrame.origin.y;
    }
    if (islandFrame.size.width < 1.0 || islandFrame.size.height < 1.0) {
        CGRect bounds; dig_bounds(target, &bounds);
        islandFrame = CGRectMake(0.0, 0.0, bounds.size.width, bounds.size.height);
    }

    uint64_t color = r_msg2_main_raw(UIColorCls, "colorWithRed:green:blue:alpha:",
                                     &r, sizeof(r), &g, sizeof(g), &b, sizeof(b), &a, sizeof(a));
    if (r_is_objc_ptr(color)) color = r_msg2_main(color, "retain", 0, 0, 0, 0);
    if (!r_is_objc_ptr(color) || !r_is_objc_ptr(clearColor)) {
        printf("[DIG] Could not create colors (%.3f, %.3f, %.3f, %.3f)\n", r, g, b, a);
        if (r_is_objc_ptr(color)) r_release(color);
        return false;
    }
    uint64_t cgColor = r_is_objc_ptr(color) ? r_msg2_main(color, "CGColor", 0, 0, 0, 0) : 0;
    if (!cgColor) {
        printf("[DIG] Could not get CGColor\n");
        r_release(color);
        return false;
    }

    float shadowOpacity = (float)intensityPct / 100.0f;
    double shadowRadius = 3.0 + (double)width * 2.0 + ((double)intensityPct / 100.0) * 3.0;
    if (shadowRadius > 36.0) shadowRadius = 36.0;

    uint64_t NSMutableArrayCls = r_class("NSMutableArray");
    uint64_t holders = r_is_objc_ptr(NSMutableArrayCls)
        ? r_msg2_main(NSMutableArrayCls, "array", 0, 0, 0, 0) : 0;
    if (r_is_objc_ptr(holders)) {
        r_msg2_main(holders, "retain", 0, 0, 0, 0);
    }

    // 1. Dump every window so a future log shows which scenes/windows exist.
    uint64_t keyWindow = (r_is_objc_ptr(app) && r_responds_main(app, "keyWindow"))
        ? r_msg2_main(app, "keyWindow", 0, 0, 0, 0) : 0;
    for (int i = 0; i < windowCount; i++) {
        uint64_t w = windows[i];
        char wc[96] = {0}, sc[96] = {0};
        dig_class_name(w, wc, sizeof(wc));
        double level = 0.0;
        bool haveLevel = dig_double_main(w, "windowLevel", &level);
        bool hidden = r_responds_main(w, "isHidden") && dig_bool_main(w, "isHidden");
        double alpha = 1.0;
        dig_double_main(w, "alpha", &alpha);
        CGRect wf = CGRectZero;
        dig_rect_main(w, "frame", &wf);
        uint64_t scene = r_msg2_main(w, "windowScene", 0, 0, 0, 0);
        dig_class_name(scene, sc, sizeof(sc));
        printf("[DIG] window[%d] class=%s level=%s%.1f hidden=%d alpha=%.2f frame=(%.1f,%.1f %.1fx%.1f) scene=%s key=%d apertureish=%d\n",
               i, wc[0] ? wc : "?", haveLevel ? "" : "?", level,
               hidden ? 1 : 0, alpha,
               wf.origin.x, wf.origin.y, wf.size.width, wf.size.height,
               sc[0] ? sc : "?", w == keyWindow ? 1 : 0,
               dig_contains_ci(wc, "aperture") || dig_contains_ci(wc, "curtain") ? 1 : 0);
    }

    // 2. Put the border on the primary container layer (follows resizes).
    dig_set_container_border(target, cgColor, (double)width, shadowOpacity, shadowRadius, true);

    // 3. Find every visible island-like view across ALL windows (not just
    // SBSystemApertureWindow): containers and magicians curtain covers.
    static const char * const candidateClassNames[] = {
        "SBSystemApertureContainerView",
        "_SBSystemApertureMagiciansCurtainView",
    };
    for (size_t ci = 0; ci < sizeof(candidateClassNames) / sizeof(candidateClassNames[0]); ci++) {
        uint64_t cls = r_class(candidateClassNames[ci]);
        if (!r_is_objc_ptr(cls)) continue;
        for (int wi = 0; wi < windowCount; wi++) {
            uint64_t window = windows[wi];
            uint64_t found[16];
            int got = sb_collect_views_main(window, cls, found, 16);
            for (int k = 0; k < got; k++) {
                uint64_t view = found[k];
                uint64_t viewWindow = r_msg2_main(view, "window", 0, 0, 0, 0);
                if (!r_is_objc_ptr(viewWindow)) viewWindow = window;
                CGRect frame = CGRectZero;
                bool visible = false, top = false;
                double score = dig_candidate_score(view, viewWindow, &frame, &visible, &top);
                dig_log_candidate(candidateClassNames[ci], view, viewWindow, frame, visible, top, score);
                if (!visible) continue;
                dig_set_container_border(view, cgColor, (double)width, shadowOpacity, shadowRadius, true);
                // Draw in the window hosting this visible candidate as well.
                dig_attach_glow_to_window(viewWindow, view, islandFrame, color, cgColor,
                                          width, intensityPct, pulse);
            }
        }
    }

    // 4. Overlay directly in the primary container's host window.
    dig_attach_glow_to_window(overlayWindow, target, islandFrame, color, cgColor,
                              width, intensityPct, pulse);

    // 5. Add subviews to every visible aperture/curtain window and the key
    // window (covers window stacking differences between scenes).
    for (int i = 0; i < windowCount; i++) {
        uint64_t w = windows[i];
        if (!r_is_objc_ptr(w)) continue;
        char wc[96] = {0};
        dig_class_name(w, wc, sizeof(wc));
        bool apertureish = dig_contains_ci(wc, "aperture") || dig_contains_ci(wc, "curtain");
        bool hidden = r_responds_main(w, "isHidden") && dig_bool_main(w, "isHidden");
        double alpha = 1.0;
        dig_double_main(w, "alpha", &alpha);
        if (hidden || alpha <= 0.01) continue;
        if (apertureish) {
            dig_attach_glow_to_window(w, 0, islandFrame, color, cgColor,
                                      width, intensityPct, pulse);
        }
    }
    if (r_is_objc_ptr(keyWindow)) {
        dig_attach_glow_to_window(keyWindow, 0, islandFrame, color, cgColor,
                                  width, intensityPct, pulse);
    }

    // 6. Dedicated click-through overlay windows, in the island window's scene
    // and in the main scene, above the island level.
    uint64_t scenes[4] = {0};
    int sceneCount = 0;
    if (r_is_objc_ptr(overlayWindow)) {
        uint64_t s = r_msg2_main(overlayWindow, "windowScene", 0, 0, 0, 0);
        if (r_is_objc_ptr(s)) scenes[sceneCount++] = s;
    }
    if (r_is_objc_ptr(keyWindow)) {
        uint64_t s = r_msg2_main(keyWindow, "windowScene", 0, 0, 0, 0);
        if (r_is_objc_ptr(s)) {
            bool dup = false;
            for (int i = 0; i < sceneCount; i++) if (scenes[i] == s) dup = true;
            if (!dup && sceneCount < 4) scenes[sceneCount++] = s;
        }
    }
    uint64_t mainScene = r_main_window_scene();
    if (r_is_objc_ptr(mainScene)) {
        bool dup = false;
        for (int i = 0; i < sceneCount; i++) if (scenes[i] == mainScene) dup = true;
        if (!dup && sceneCount < 4) scenes[sceneCount++] = mainScene;
    }
    for (int i = 0; i < sceneCount; i++) {
        dig_make_overlay_window(scenes[i], app, islandFrame, color, cgColor,
                                width, intensityPct, pulse, holders);
    }
    if (r_is_objc_ptr(holders) && r_is_objc_ptr(app)) {
        uint64_t newKey = r_sel("cyanideDynamicIslandGlowWindows");
        if (newKey) {
            r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject",
                         app, newKey, holders, 1, 0, 0, 0, 0);
        }
        r_release(holders);
    }

    // 7. Diagnostics: read back container border and report what was attached.
    double containerBorder = -1.0;
    float containerShadow = -1.0f;
    uint64_t targetLayer = r_msg2_main(target, "layer", 0, 0, 0, 0);
    bool haveContainerBorder = r_is_objc_ptr(targetLayer) &&
        dig_double_main(targetLayer, "borderWidth", &containerBorder);
    bool haveContainerShadow = r_is_objc_ptr(targetLayer) &&
        dig_float_main(targetLayer, "shadowOpacity", &containerShadow);
    char targetClass[96] = {0}, hostClass[96] = {0};
    dig_class_name(target, targetClass, sizeof(targetClass));
    dig_class_name(overlayWindow, hostClass, sizeof(hostClass));
    printf("[DIG] applied mode=multi source=%s windows=%d oldRemoved=%d target=%s target=0x%llx bounds=%.1fx%.1f host=%s host=0x%llx islandFrame=(%.1f,%.1f %.1fx%.1f) cborder=%s%.1f cshadow=%s%.2f color=#%02X%02X%02X width=%ld intensity=%ld pulse=%d\n",
           source.UTF8String ?: "unknown",
           windowCount,
           oldRemoved,
           targetClass[0] ? targetClass : "?",
           (unsigned long long)target,
           islandFrame.size.width,
           islandFrame.size.height,
           hostClass[0] ? hostClass : "?",
           (unsigned long long)overlayWindow,
           islandFrame.origin.x, islandFrame.origin.y,
           islandFrame.size.width, islandFrame.size.height,
           haveContainerBorder ? "" : "?", containerBorder,
           haveContainerShadow ? "" : "?", containerShadow,
           (unsigned)lround(r * 255.0),
           (unsigned)lround(g * 255.0),
           (unsigned)lround(b * 255.0),
           (long)width,
           (long)intensityPct,
           pulse ? 1 : 0);

    r_release(color);
    log_user("[DIG] Dynamic Island Glow is on (width %ld pt, intensity %ld%%, pulse %s).\n",
             (long)width, (long)intensityPct, pulse ? "on" : "off");
    return true;
}

bool dynamicislandglow_stop_in_session(void)
{
    uint64_t windows[kDIGMaxWindows];
    int windowCount = dig_collect_windows(windows, kDIGMaxWindows);
    if (windowCount == 0) {
        printf("[DIG] stop: no SpringBoard windows\n");
        return false;
    }
    uint64_t appCls = r_class("UIApplication");
    uint64_t app = r_is_objc_ptr(appCls) ? r_msg2_main(appCls, "sharedApplication", 0, 0, 0, 0) : 0;
    static const char * const resetClasses[] = {
        "SBSystemApertureContainerView",
        "_SBSystemApertureMagiciansCurtainView",
    };
    int resets = 0;
    for (size_t ci = 0; ci < sizeof(resetClasses) / sizeof(resetClasses[0]); ci++) {
        uint64_t cls = r_class(resetClasses[ci]);
        if (!r_is_objc_ptr(cls)) continue;
        for (int wi = 0; wi < windowCount; wi++) {
            uint64_t found[16];
            int got = sb_collect_views_main(windows[wi], cls, found, 16);
            for (int k = 0; k < got; k++) {
                dig_set_container_border(found[k], 0, 0.0, 0.0f, 0.0, false);
                resets++;
            }
        }
    }
    int removed = dig_remove_overlays(windows, windowCount, app);
    printf("[DIG] stop removed=%d windows=%d borderResets=%d\n", removed, windowCount, resets);
    if (removed > 0) {
        log_user("[DIG] Dynamic Island Glow is off.\n");
    }
    return true;
}

void dynamicislandglow_forget_remote_state(void)
{
    // The overlay and its tag live entirely in SpringBoard; Cyanide caches no
    // pointers or state for this tweak.
}
