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

static uint64_t dig_find_container_fallback(uint64_t *windows, int windowCount)
{
    uint64_t containerCls = r_class("SBSystemApertureContainerView");
    if (!r_is_objc_ptr(containerCls)) return 0;

    uint64_t candidates[32];
    int candidateCount = 0;

    // Prefer views hosted by SBSystemApertureWindow. If that class is absent or
    // has no containers yet, try every window once.
    bool apertureClassExists = r_is_objc_ptr(r_class("SBSystemApertureWindow"));
    for (int pass = 0; pass < 2 && candidateCount == 0; pass++) {
        bool onlyAperture = (pass == 0 && apertureClassExists);
        for (int i = 0; i < windowCount && candidateCount < 32; i++) {
            if (onlyAperture && !dig_obj_is_named_class(windows[i], "SBSystemApertureWindow"))
                continue;
            int got = sb_collect_views_main(windows[i], containerCls,
                                            candidates + candidateCount,
                                            32 - candidateCount);
            if (got > 0) candidateCount += got;
        }
    }
    if (candidateCount == 0) return 0;

    double screenWidth = UIScreen.mainScreen.bounds.size.width;
    if (!(screenWidth >= 100.0 && screenWidth <= 2000.0)) screenWidth = 390.0;

    uint64_t best = 0;
    double bestScore = -1.0e9;
    for (int i = 0; i < candidateCount; i++) {
        uint64_t view = candidates[i];
        if (!r_is_objc_ptr(view)) continue;
        if (r_responds_main(view, "isHidden") && dig_bool_main(view, "isHidden")) continue;

        CGRect frame;
        if (!dig_window_frame(view, &frame)) continue;
        double w = frame.size.width;
        double h = frame.size.height;
        if (!(w >= 20.0 && h >= 10.0 && w <= 800.0 && h <= 320.0)) continue;

        double y = frame.origin.y;
        if (y < -30.0 || y > 110.0) continue;
        double dx = fabs((frame.origin.x + w / 2.0) - screenWidth / 2.0);
        double score = 1000.0 - dx * 4.0 - fabs(y - 16.0) * 2.0 + (w * h / 500.0);
        if (w <= 200.0 && h <= 70.0) score += 200.0;
        if (score > bestScore) {
            bestScore = score;
            best = view;
        }
    }
    return best;
}

static uint64_t dig_find_target(uint64_t *windows, int windowCount, NSString **sourceOut)
{
    if (sourceOut) *sourceOut = @"none";
    uint64_t controllerCls = r_class("SBSystemApertureViewController");
    if (r_is_objc_ptr(controllerCls)) {
        for (int i = 0; i < windowCount; i++) {
            uint64_t window = windows[i];
            if (!r_responds_main(window, "rootViewController")) continue;
            uint64_t root = r_msg2_main(window, "rootViewController", 0, 0, 0, 0);
            uint64_t controller = dig_find_controller(root, controllerCls, 0);
            if (!r_is_objc_ptr(controller)) continue;
            uint64_t target = dig_container_from_controller(controller);
            if (r_is_objc_ptr(target)) {
                if (sourceOut) *sourceOut = @"primary container";
                return target;
            }
        }
    }
    uint64_t fallback = dig_find_container_fallback(windows, windowCount);
    if (r_is_objc_ptr(fallback)) {
        if (sourceOut) *sourceOut = @"container by geometry";
        return fallback;
    }
    return 0;
}

#pragma mark - Overlay lifecycle

static int dig_remove_overlays(uint64_t *windows, int windowCount)
{
    int removed = 0;
    for (int i = 0; i < windowCount; i++) {
        for (int pass = 0; pass < 8; pass++) {
            uint64_t overlay = r_msg2_main(windows[i], "viewWithTag:", (uint64_t)kDIGOverlayTag, 0, 0, 0);
            if (!r_is_objc_ptr(overlay)) break;
            r_msg2_main(overlay, "removeFromSuperview", 0, 0, 0, 0);
            removed++;
        }
    }
    return removed;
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

    NSString *source = @"none";
    uint64_t target = dig_find_target(windows, windowCount, &source);
    if (!r_is_objc_ptr(target)) {
        printf("[DIG] Dynamic Island container not found (windows=%d fundamental class missing or island not built)\n",
               windowCount);
        log_user("[DIG] The Dynamic Island could not be found on this SpringBoard build. Nothing changed.\n");
        return false;
    }
    int oldRemoved = dig_remove_overlays(windows, windowCount);

    CGRect bounds;
    if (!dig_bounds(target, &bounds) || bounds.size.width < 1.0 || bounds.size.height < 1.0) {
        printf("[DIG] Dynamic Island container has empty bounds\n");
        log_user("[DIG] The Dynamic Island container was found but has no size yet. Wait a moment and run again.\n");
        return false;
    }

    uint64_t UIViewCls = r_class("UIView");
    uint64_t UIColorCls = r_class("UIColor");
    if (!r_is_objc_ptr(UIViewCls) || !r_is_objc_ptr(UIColorCls)) return false;

    uint64_t allocated = r_msg2_main(UIViewCls, "alloc", 0, 0, 0, 0);
    uint64_t overlay = r_is_objc_ptr(allocated)
        ? r_msg2_main(allocated, "init", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(overlay)) {
        printf("[DIG] Could not create overlay view\n");
        return false;
    }

    r_msg2_main(overlay, "setUserInteractionEnabled:", 0, 0, 0, 0);
    r_msg2_main(overlay, "setOpaque:", 0, 0, 0, 0);
    r_msg2_main(overlay, "setTag:", (uint64_t)kDIGOverlayTag, 0, 0, 0);
    // UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight
    r_msg2_main(overlay, "setAutoresizingMask:", (uint64_t)(2 | 16), 0, 0, 0);
    CGRect overlayFrame = CGRectMake(0.0, 0.0, bounds.size.width, bounds.size.height);
    dig_send_rect_main(overlay, "setFrame:", overlayFrame);

    uint64_t clearColor = r_msg2_main(UIColorCls, "clearColor", 0, 0, 0, 0);
    if (r_is_objc_ptr(clearColor)) {
        r_msg2_main(overlay, "setBackgroundColor:", clearColor, 0, 0, 0);
    }

    uint64_t color = r_msg2_main_raw(UIColorCls, "colorWithRed:green:blue:alpha:",
                                     &r, sizeof(r), &g, sizeof(g), &b, sizeof(b), &a, sizeof(a));
    if (r_is_objc_ptr(color)) color = r_msg2_main(color, "retain", 0, 0, 0, 0);
    if (!r_is_objc_ptr(color)) {
        printf("[DIG] Could not create UIColor (%.3f, %.3f, %.3f, %.3f)\n", r, g, b, a);
        r_release(overlay);
        return false;
    }

    uint64_t layer = r_msg2_main(overlay, "layer", 0, 0, 0, 0);
    uint64_t cgColor = r_is_objc_ptr(layer) ? r_msg2_main(color, "CGColor", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(layer) || !cgColor) {
        printf("[DIG] Could not get overlay layer/CGColor\n");
        r_release(color);
        r_release(overlay);
        return false;
    }

    double cornerRadius = 1000.0; // CALayer clamps to half the smaller side, so it follows resizes
    float shadowOpacity = (float)intensityPct / 100.0f;
    double shadowRadius = 3.0 + (double)width * 2.0 + ((double)intensityPct / 100.0) * 3.0;
    if (shadowRadius > 36.0) shadowRadius = 36.0;

    r_msg2_main(layer, "setMasksToBounds:", 0, 0, 0, 0);
    uint64_t continuous = r_nsstr_retained("continuous");
    if (r_is_objc_ptr(continuous)) {
        r_msg2_main(layer, "setCornerCurve:", continuous, 0, 0, 0);
        r_release(continuous);
    }
    dig_send_double_main(layer, "setCornerRadius:", cornerRadius);
    dig_send_double_main(layer, "setBorderWidth:", (double)width);
    r_msg2_main(layer, "setBorderColor:", cgColor, 0, 0, 0);
    r_msg2_main(layer, "setShadowColor:", cgColor, 0, 0, 0);
    dig_send_float_main(layer, "setShadowOpacity:", shadowOpacity);
    dig_send_double_main(layer, "setShadowRadius:", shadowRadius);
    dig_send_size_main(layer, "setShadowOffset:", CGSizeMake(0.0, 0.0));
    dig_send_double_main(layer, "setZPosition:", 1000.0);

    r_msg2_main(overlay, "setHidden:", 0, 0, 0, 0);
    r_msg2_main(target, "addSubview:", overlay, 0, 0, 0);
    r_msg2_main(target, "bringSubviewToFront:", overlay, 0, 0, 0);
    dig_apply_pulse(layer, shadowOpacity, pulse);
    r_release(color);
    r_release(overlay);

    printf("[DIG] applied source=%s windows=%d oldRemoved=%d target=0x%llx bounds=%.1fx%.1f color=#%02X%02X%02X width=%ld intensity=%ld pulse=%d\n",
           source.UTF8String ?: "unknown",
           windowCount,
           oldRemoved,
           (unsigned long long)target,
           bounds.size.width,
           bounds.size.height,
           (unsigned)lround(r * 255.0),
           (unsigned)lround(g * 255.0),
           (unsigned)lround(b * 255.0),
           (long)width,
           (long)intensityPct,
           pulse ? 1 : 0);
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
    int removed = dig_remove_overlays(windows, windowCount);
    printf("[DIG] stop removed=%d windows=%d\n", removed, windowCount);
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
