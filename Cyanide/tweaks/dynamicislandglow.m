//
//  dynamicislandglow.m
//  Cyanide-rym
//
//  Dynamic Island Glow: draws a colored rim and soft outer glow around the
//  Dynamic Island on iOS 27.
//
//  Layout on iPhone 17 / iOS 27.0.1 (24A446), confirmed from a live SpringBoard:
//    - SBSystemApertureWindow (scene: SBSystemApertureCurtainWindowScene)
//        root: SBFTouchPassThroughView
//          SBSystemApertureCurtainViewController
//            _SBSystemApertureMagiciansCurtainView   <- compact pill, 125.3 x 36.7
//    - SBSystemApertureWindow (scene: SBSystemApertureWindowScene)
//        root: SBFTouchPassThroughView
//          SBSystemApertureViewController
//            _SBSystemApertureMagiciansCurtainView   <- compact pill, 125.3 x 36.7
//            _primaryContainerView (SBSystemApertureContainerView)
//                                                    <- expanded pill, 189.3 x 36.7
//
//  The compact (resting) island is drawn by the curtain view; the expanded one
//  by the primary container. Both get a tagged ring subview that follows their
//  size, plus a matching ring in their host window above the system's views.
//  No hooks, no injection: everything is ordinary UIKit views added through
//  RemoteCall. Turning the tweak off removes the tagged subviews.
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
static const int kDIGMaxTargets = 16;

static void dig_apply_pulse(uint64_t layer, float baseOpacity, BOOL pulse);

#pragma mark - Remote helpers

static bool dig_send_double_main(uint64_t obj, const char *sel, double value)
{
    if (!r_is_objc_ptr(obj)) return false;
    r_msg2_main_raw(obj, sel, &value, sizeof(value), NULL, 0, NULL, 0, NULL, 0);
    return r_last_main_ok();
}

static bool dig_send_float_main(uint64_t obj, const char *sel, float value)
{
    if (!r_is_objc_ptr(obj)) return false;
    r_msg2_main_raw(obj, sel, &value, sizeof(value), NULL, 0, NULL, 0, NULL, 0);
    return r_last_main_ok();
}

static bool dig_send_size_main(uint64_t obj, const char *sel, CGSize value)
{
    if (!r_is_objc_ptr(obj)) return false;
    r_msg2_main_raw(obj, sel, &value, sizeof(value), NULL, 0, NULL, 0, NULL, 0);
    return r_last_main_ok();
}

static bool dig_send_rect_main(uint64_t obj, const char *sel, CGRect value)
{
    if (!r_is_objc_ptr(obj)) return false;
    r_msg2_main_raw(obj, sel, &value, sizeof(value), NULL, 0, NULL, 0, NULL, 0);
    return r_last_main_ok();
}

static bool dig_bool_main(uint64_t obj, const char *sel)
{
    if (!r_is_objc_ptr(obj)) return false;
    uint64_t v = r_msg2_main(obj, sel, 0, 0, 0, 0);
    return r_last_main_ok() && ((v & 0xff) != 0);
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

static bool dig_rect_main(uint64_t obj, const char *sel, CGRect *out)
{
    if (!r_is_objc_ptr(obj) || !out) return false;
    memset(out, 0, sizeof(*out));
    return r_msg2_main_struct_ret(obj, sel, out, sizeof(*out),
                                  NULL, 0, NULL, 0, NULL, 0, NULL, 0);
}

static bool dig_bounds(uint64_t view, CGRect *out)
{
    if (!r_is_objc_ptr(view) || !out) return false;
    memset(out, 0, sizeof(*out));
    return r_msg2_main_struct_ret(view, "bounds", out, sizeof(*out),
                                  NULL, 0, NULL, 0, NULL, 0, NULL, 0);
}

// Converts the view's bounds to its window's coordinates (toView:nil).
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

#pragma mark - Windows

static void dig_add_unique(uint64_t *out, int *count, int cap, uint64_t value)
{
    if (!out || !count || !r_is_objc_ptr(value)) return;
    for (int i = 0; i < *count; i++) {
        if (out[i] == value) return;
    }
    if (*count < cap) out[(*count)++] = value;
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
        dig_add_unique(out, count, cap, window);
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

    uint64_t mainScene = r_main_window_scene();
    dig_append_windows_from_object(mainScene, out, &count, cap);

    uint64_t keyWindow = r_responds_main(app, "keyWindow")
        ? r_msg2_main(app, "keyWindow", 0, 0, 0, 0) : 0;
    dig_add_unique(out, &count, cap, keyWindow);
    return count;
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
    for (int depth = 0; depth < 24 && r_is_objc_ptr(current); depth++) {
        if (r_responds_main(current, "isHidden") && dig_bool_main(current, "isHidden")) return false;
        double alpha = 1.0;
        if (dig_double_main(current, "alpha", &alpha) && alpha <= 0.01) return false;
        if (current == window) return true;
        current = r_msg2_main(current, "superview", 0, 0, 0, 0);
    }
    return false;
}

#pragma mark - Glow view

// Halo geometry. The system pill may be drawn by a view above or below the
// candidate, and its rounded mask can clip anything inside the view, so the
// glow is drawn strictly OUTSIDE the island's bounds: a ring view whose
// rounded-corner center is cut out of a solid colored background (a CAShapeLayer
// even-odd mask). The rim therefore traces the island's outer edge no matter
// which subview owns the pill, and the outer shadow extends the glow outward.
static CGRect dig_halo_frame_for_bounds(CGRect bounds, NSInteger width,
                                        double intensityPct, CGRect *holeOut)
{
    double grow = (double)width + 2.0 + intensityPct * 0.14;
    if (grow > 30.0) grow = 30.0;
    CGRect frame = CGRectInset(bounds, -grow, -grow);
    if (holeOut) {
        *holeOut = CGRectMake(bounds.origin.x + grow, bounds.origin.y + grow,
                              bounds.size.width, bounds.size.height);
    }
    return frame;
}

// Builds the view: a solid color layer with the island's rounded rectangle cut
// out with an even-odd CAShapeLayer mask, plus a matching colored shadow.
static uint64_t dig_make_halo(CGRect frame, CGRect hole, NSInteger width,
                              double intensityPct, uint64_t color, BOOL pulse)
{
    uint64_t UIViewCls = r_class("UIView");
    uint64_t UIColorCls = r_class("UIColor");
    if (!r_is_objc_ptr(UIViewCls) || !r_is_objc_ptr(UIColorCls)) return 0;

    uint64_t allocated = r_msg2_main(UIViewCls, "alloc", 0, 0, 0, 0);
    uint64_t view = r_is_objc_ptr(allocated) ? r_msg2_main(allocated, "init", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(view)) return 0;

    uint64_t clearColor = r_msg2_main(UIColorCls, "clearColor", 0, 0, 0, 0);
    r_msg2_main(view, "setUserInteractionEnabled:", 0, 0, 0, 0);
    r_msg2_main(view, "setOpaque:", 0, 0, 0, 0);
    r_msg2_main(view, "setTag:", (uint64_t)kDIGOverlayTag, 0, 0, 0);
    r_msg2_main(view, "setAutoresizingMask:", 0, 0, 0, 0);
    if (r_is_objc_ptr(clearColor)) r_msg2_main(view, "setBackgroundColor:", clearColor, 0, 0, 0);
    dig_send_rect_main(view, "setFrame:", frame);

    uint64_t layer = r_msg2_main(view, "layer", 0, 0, 0, 0);
    if (!r_is_objc_ptr(layer)) { r_release(view); return 0; }

    static const char kColorKey = 0;
    static const char kPathKey = 0;
    if (r_is_objc_ptr(color)) {
        r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject",
                     view, &kColorKey, color, 1, 0, 0, 0, 0);
    }
    uint64_t cgColor = r_is_objc_ptr(color) ? r_msg2_main(color, "CGColor", 0, 0, 0, 0) : 0;

    CGFloat cornerRadius = hole.size.height / 2.0;
    if (cornerRadius > hole.size.width / 2.0) cornerRadius = hole.size.width / 2.0;
    if (cornerRadius < 1.0) cornerRadius = 1.0;

    CGRect outerLocal = CGRectMake(0.0, 0.0, frame.size.width, frame.size.height);
    CGRect holeLocal = CGRectMake(hole.origin.x - frame.origin.x,
                                  hole.origin.y - frame.origin.y,
                                  hole.size.width, hole.size.height);
    double grow = holeLocal.origin.x;
    double outerRadius = cornerRadius + grow;

    // Ring fill: even-odd path of the outer rounded rect minus the island pill.
    uint64_t Class = r_class("UIBezierPath");
    uint64_t outerPath = 0, ringPath = 0;
    if (r_is_objc_ptr(Class)) {
        outerPath = r_msg2_main_raw(Class, "bezierPathWithRoundedRect:cornerRadius:",
                                    &outerLocal, sizeof(outerLocal),
                                    &outerRadius, sizeof(outerRadius),
                                    NULL, 0, NULL, 0);
        ringPath = r_msg2_main_raw(Class, "bezierPathWithRoundedRect:cornerRadius:",
                                   &outerLocal, sizeof(outerLocal),
                                   &outerRadius, sizeof(outerRadius),
                                   NULL, 0, NULL, 0);
        uint64_t innerPath = r_msg2_main_raw(Class, "bezierPathWithRoundedRect:cornerRadius:",
                                             &holeLocal, sizeof(holeLocal),
                                             &cornerRadius, sizeof(cornerRadius),
                                             NULL, 0, NULL, 0);
        if (r_is_objc_ptr(ringPath) && r_is_objc_ptr(innerPath)) {
            r_msg2_main(ringPath, "appendPath:", innerPath, 0, 0, 0);
        } else {
            ringPath = 0;
        }
    }
    if (r_is_objc_ptr(ringPath)) {
        uint64_t shapeCls = r_class("CAShapeLayer");
        uint64_t ringLayer = r_is_objc_ptr(shapeCls)
            ? r_msg2_main(shapeCls, "layer", 0, 0, 0, 0) : 0;
        if (r_is_objc_ptr(ringLayer)) {
            uint64_t ringCGPath = r_msg2_main(ringPath, "CGPath", 0, 0, 0, 0);
            if (ringCGPath) r_msg2_main(ringLayer, "setPath:", ringCGPath, 0, 0, 0);
            r_msg2_main(ringLayer, "setFillRule:", 1, 0, 0, 0);   // kCAFillRuleEvenOdd
            if (cgColor) r_msg2_main(ringLayer, "setFillColor:", cgColor, 0, 0, 0);
            dig_send_rect_main(ringLayer, "setFrame:", outerLocal);
            r_msg2_main(layer, "insertSublayer:atIndex:", ringLayer, 0, 0, 0);
        }
        r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject",
                     view, &kPathKey, ringPath, 1, 0, 0, 0, 0);
    }

    // Outer glow: a halo sublayer under the ring, filled with the outer rounded
    // rect (the island's pill area is the ring's hole, not covered), with a
    // colored shadow. Being a sublayer of its own, its shadow extends outside
    // the view and is not clipped by anything.
    double shadowRadius = 4.0 + (double)width * 1.5 + intensityPct * 0.12;
    if (shadowRadius > 36.0) shadowRadius = 36.0;
    float shadowOpacity = (float)intensityPct / 100.0f;
    uint64_t shapeCls2 = r_class("CAShapeLayer");
    uint64_t glowLayer = r_is_objc_ptr(shapeCls2)
        ? r_msg2_main(shapeCls2, "layer", 0, 0, 0, 0) : 0;
    if (r_is_objc_ptr(glowLayer) && r_is_objc_ptr(outerPath)) {
        uint64_t outerCGPath = r_msg2_main(outerPath, "CGPath", 0, 0, 0, 0);
        if (outerCGPath) {
            r_msg2_main(glowLayer, "setPath:", outerCGPath, 0, 0, 0);
            if (cgColor) {
                r_msg2_main(glowLayer, "setFillColor:", cgColor, 0, 0, 0);
                r_msg2_main(glowLayer, "setShadowColor:", cgColor, 0, 0, 0);
            }
            dig_send_rect_main(glowLayer, "setFrame:", outerLocal);
            r_msg2_main(layer, "addSublayer:", glowLayer, 0, 0, 0);
            uint64_t continuous = r_nsstr_retained("continuous");
            if (r_is_objc_ptr(continuous)) {
                r_msg2_main(glowLayer, "setCornerCurve:", continuous, 0, 0, 0);
                r_release(continuous);
            }
            dig_send_double_main(glowLayer, "setCornerRadius:", outerRadius);
            dig_send_float_main(glowLayer, "setShadowOpacity:", shadowOpacity);
            dig_send_double_main(glowLayer, "setShadowRadius:", shadowRadius);
            dig_send_size_main(glowLayer, "setShadowOffset:", CGSizeMake(0.0, 0.0));
            r_msg2_main(glowLayer, "setMasksToBounds:", 0, 0, 0, 0);
            dig_apply_pulse(glowLayer, shadowOpacity, pulse);
        }
    }
    // The outer glow sublayer is added before the ring sublayer so the solid
    // rim sits on top of its own shadow.
    dig_send_double_main(layer, "setZPosition:", 1000.0);
    return view;
}

static bool dig_add_halo_to_view(uint64_t candidate, uint64_t color,
                                 NSInteger width, NSInteger intensityPct,
                                 BOOL pulse)
{
    if (!r_is_objc_ptr(candidate)) return false;
    CGRect bounds;
    if (!dig_bounds(candidate, &bounds)) return false;
    if (bounds.size.width < 8.0 || bounds.size.height < 6.0) return false;
    CGRect hole = CGRectZero;
    CGRect haloFrame = dig_halo_frame_for_bounds(bounds, width, intensityPct, &hole);

    uint64_t halo = dig_make_halo(haloFrame, hole, width, intensityPct, color, pulse);
    if (!r_is_objc_ptr(halo)) return false;
    r_msg2_main(candidate, "addSubview:", halo, 0, 0, 0);
    r_msg2_main(candidate, "bringSubviewToFront:", halo, 0, 0, 0);
    uint64_t superview = r_msg2_main(halo, "superview", 0, 0, 0, 0);
    r_release(halo);
    return superview == candidate;
}

static bool dig_add_halo_to_window(uint64_t window, uint64_t sourceView,
                                   uint64_t color, NSInteger width,
                                   NSInteger intensityPct, BOOL pulse)
{
    if (!r_is_objc_ptr(window) || !r_is_objc_ptr(sourceView)) return false;
    CGRect sourceFrame;
    if (!dig_window_frame(sourceView, &sourceFrame)) return false;
    if (sourceFrame.size.width < 8.0 || sourceFrame.size.height < 6.0) return false;
    // A window's own coordinate space is its scene; convertRect:toView:nil
    // already yields window coordinates (origin included).
    CGRect hole = CGRectZero;
    CGRect haloFrame = dig_halo_frame_for_bounds(sourceFrame, width, intensityPct, &hole);

    uint64_t halo = dig_make_halo(haloFrame, hole, width, intensityPct, color, pulse);
    if (!r_is_objc_ptr(halo)) return false;
    r_msg2_main(window, "addSubview:", halo, 0, 0, 0);
    r_msg2_main(window, "bringSubviewToFront:", halo, 0, 0, 0);
    uint64_t superview = r_msg2_main(halo, "superview", 0, 0, 0, 0);
    r_release(halo);
    return superview == window;
}

#pragma mark - Pulse animation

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

#pragma mark - Color parsing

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

#pragma mark - Cleanup

static int dig_remove_rings_in_window(uint64_t window)
{
    if (!r_is_objc_ptr(window)) return 0;
    int removed = 0;
    for (int pass = 0; pass < 32; pass++) {
        uint64_t ring = r_msg2_main(window, "viewWithTag:", (uint64_t)kDIGOverlayTag, 0, 0, 0);
        if (!r_is_objc_ptr(ring) || ring == window) break;
        r_msg2_main(ring, "removeFromSuperview", 0, 0, 0, 0);
        removed++;
    }
    return removed;
}

static void dig_clear_legacy_overlay_windows(uint64_t app, uint64_t *windows, int windowCount)
{
    if (!r_is_objc_ptr(app)) return;
    static const char * const keys[] = {
        "cyanideDynamicIslandGlowWindows",
        "cyanideDynamicIslandGlowWindow",
    };
    for (size_t k = 0; k < sizeof(keys) / sizeof(keys[0]); k++) {
        uint64_t sel = r_sel(keys[k]);
        if (!sel) continue;
        uint64_t value = r_dlsym_call(R_TIMEOUT, "objc_getAssociatedObject",
                                      app, sel, 0, 0, 0, 0, 0, 0);
        if (!r_is_objc_ptr(value)) continue;
        if (dig_obj_is_named_class(value, "NSArray") || dig_obj_is_named_class(value, "NSMutableArray")) {
            uint64_t n = r_msg2_main(value, "count", 0, 0, 0, 0);
            for (uint64_t i = 0; i < n && i < 32; i++) {
                uint64_t w = r_msg2_main(value, "objectAtIndex:", i, 0, 0, 0);
                if (r_is_objc_ptr(w)) {
                    r_msg2_main(w, "setHidden:", 1, 0, 0, 0);
                    r_msg2_main(w, "removeFromSuperview", 0, 0, 0, 0);
                }
            }
        } else if (dig_obj_is_named_class(value, "UIWindow")) {
            r_msg2_main(value, "setHidden:", 1, 0, 0, 0);
            r_msg2_main(value, "removeFromSuperview", 0, 0, 0, 0);
        }
        r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject", app, sel, 0, 1, 0, 0, 0, 0);
    }
    for (int i = 0; i < windowCount; i++) {
        uint64_t w = windows[i];
        if (!r_is_objc_ptr(w)) continue;
        if (!dig_obj_is_named_class(w, "UIWindow")) continue;
        if (!dig_obj_is_named_class(w, "SBSystemApertureWindow") &&
            !dig_obj_is_named_class(w, "SBWindow")) continue;
    }
}

#pragma mark - Public API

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

    // Remove previous rings (in candidate views and in their windows) and any
    // overlay windows from older builds.
    int oldRemoved = 0;
    for (int i = 0; i < windowCount; i++) {
        oldRemoved += dig_remove_rings_in_window(windows[i]);
    }
    dig_clear_legacy_overlay_windows(app, windows, windowCount);

    uint64_t UIColorCls = r_class("UIColor");
    if (!r_is_objc_ptr(UIColorCls)) return false;
    uint64_t color = r_msg2_main_raw(UIColorCls, "colorWithRed:green:blue:alpha:",
                                     &r, sizeof(r), &g, sizeof(g), &b, sizeof(b), &a, sizeof(a));
    if (r_is_objc_ptr(color)) color = r_msg2_main(color, "retain", 0, 0, 0, 0);
    if (!r_is_objc_ptr(color)) {
        printf("[DIG] Could not create color (%.3f, %.3f, %.3f, %.3f)\n", r, g, b, a);
        if (r_is_objc_ptr(color)) r_release(color);
        return false;
    }

    // Only SpringBoard's aperture windows host the Dynamic Island.
    uint64_t apertureWindows[kDIGMaxWindows];
    int apertureCount = 0;
    for (int i = 0; i < windowCount; i++) {
        char wc[96] = {0};
        dig_class_name(windows[i], wc, sizeof(wc));
        if (dig_contains_ci(wc, "SBSystemApertureWindow")) {
            dig_add_unique(apertureWindows, &apertureCount, kDIGMaxWindows, windows[i]);
        }
    }
    if (apertureCount == 0) {
        printf("[DIG] No SBSystemApertureWindow found (windows=%d)\n", windowCount);
        log_user("[DIG] SpringBoard has no Dynamic Island window on this build. Nothing changed.\n");
        r_release(color);
        return false;
    }

    // Collect every visible island-drawing view: primary containers and
    // magicians curtain covers (compact pill).
    uint64_t targets[kDIGMaxTargets];
    int targetCount = 0;

    uint64_t controllerCls = r_class("SBSystemApertureViewController");
    if (r_is_objc_ptr(controllerCls)) {
        for (int i = 0; i < apertureCount && targetCount < kDIGMaxTargets; i++) {
            uint64_t window = apertureWindows[i];
            if (!r_responds_main(window, "rootViewController")) continue;
            uint64_t root = r_msg2_main(window, "rootViewController", 0, 0, 0, 0);
            if (!r_is_objc_ptr(root)) continue;
            // The controller can be the root or a child behind a capture shim.
            uint64_t stack[16];
            int depth = 0;
            stack[depth++] = root;
            while (depth > 0 && targetCount < kDIGMaxTargets) {
                uint64_t vc = stack[--depth];
                if (dig_obj_is_class(vc, controllerCls)) {
                    static const char * const viewNames[] = {
                        "_primaryContainerView",
                        "_magiciansCurtainView",
                        "_highLevelMagiciansCurtainView",
                    };
                    for (size_t n = 0; n < sizeof(viewNames) / sizeof(viewNames[0]); n++) {
                        uint64_t view = 0;
                        if (r_responds_main(vc, viewNames[n])) {
                            view = r_msg2_main(vc, viewNames[n], 0, 0, 0, 0);
                        } else {
                            view = r_ivar_value(vc, viewNames[n]);
                        }
                        if (!r_is_objc_ptr(view) || !dig_obj_is_named_class(view, "UIView")) continue;
                        uint64_t owner = r_msg2_main(view, "window", 0, 0, 0, 0);
                        if (!dig_window_visible(owner) || !dig_view_on_screen_in_window(view, owner)) continue;
                        dig_add_unique(targets, &targetCount, kDIGMaxTargets, view);
                    }
                    continue;
                }
                uint64_t children = r_msg2_main_retained(vc, "childViewControllers");
                if (!r_is_objc_ptr(children)) continue;
                uint64_t n = r_msg2_main(children, "count", 0, 0, 0, 0);
                if (n > 16) n = 16;
                for (uint64_t j = 0; j < n && depth < 16; j++) {
                    stack[depth++] = r_msg2_main(children, "objectAtIndex:", j, 0, 0, 0);
                }
                r_release(children);
            }
        }
    }

    static const char * const candidateClassNames[] = {
        "SBSystemApertureContainerView",
        "_SBSystemApertureMagiciansCurtainView",
    };
    for (size_t ci = 0; ci < sizeof(candidateClassNames) / sizeof(candidateClassNames[0]); ci++) {
        uint64_t cls = r_class(candidateClassNames[ci]);
        if (!r_is_objc_ptr(cls)) continue;
        for (int i = 0; i < apertureCount && targetCount < kDIGMaxTargets; i++) {
            uint64_t window = apertureWindows[i];
            uint64_t found[kDIGMaxTargets];
            int got = sb_collect_views_main(window, cls, found, kDIGMaxTargets);
            for (int k = 0; k < got && targetCount < kDIGMaxTargets; k++) {
                uint64_t view = found[k];
                uint64_t owner = r_msg2_main(view, "window", 0, 0, 0, 0);
                if (!r_is_objc_ptr(owner)) owner = window;
                if (!dig_window_visible(owner) || !dig_view_on_screen_in_window(view, owner)) continue;
                dig_add_unique(targets, &targetCount, kDIGMaxTargets, view);
            }
        }
    }

    // Apply rings to every visible island view. The view-level ring follows
    // the view's bounds (compact pill -> expanded pill); the window-level ring
    // sits above SpringBoard's own subviews in that window.
    int viewRings = 0, windowRings = 0;
    for (int i = 0; i < targetCount; i++) {
        uint64_t view = targets[i];
        uint64_t owner = r_msg2_main(view, "window", 0, 0, 0, 0);
        if (!r_is_objc_ptr(owner)) continue;
        CGRect bounds = CGRectZero;
        dig_bounds(view, &bounds);
        CGRect frame = CGRectZero;
        dig_window_frame(view, &frame);

        bool viewOK = dig_add_halo_to_view(view, color, width, intensityPct, pulse);
        bool windowOK = dig_add_halo_to_window(owner, view, color, width, intensityPct, pulse);
        if (viewOK) viewRings++;
        if (windowOK) windowRings++;

        char cls[96] = {0}, ownerCls[96] = {0};
        dig_class_name(view, cls, sizeof(cls));
        dig_class_name(owner, ownerCls, sizeof(ownerCls));
        printf("[DIG] ring view=%s view=0x%llx owner=%s owner=0x%llx bounds=(%.1f,%.1f %.1fx%.1f) frame=(%.1f,%.1f %.1fx%.1f) inView=%d inWindow=%d\n",
               cls[0] ? cls : "?",
               (unsigned long long)view,
               ownerCls[0] ? ownerCls : "?",
               (unsigned long long)owner,
               bounds.origin.x, bounds.origin.y, bounds.size.width, bounds.size.height,
               frame.origin.x, frame.origin.y, frame.size.width, frame.size.height,
               viewOK ? 1 : 0, windowOK ? 1 : 0);
    }

    printf("[DIG] applied mode=rings apertureWindows=%d targets=%d viewRings=%d windowRings=%d oldRemoved=%d color=#%02X%02X%02X width=%ld intensity=%ld pulse=%d\n",
           apertureCount,
           targetCount,
           viewRings,
           windowRings,
           oldRemoved,
           (unsigned)lround(r * 255.0),
           (unsigned)lround(g * 255.0),
           (unsigned)lround(b * 255.0),
           (long)width,
           (long)intensityPct,
           pulse ? 1 : 0);
    r_release(color);

    if (viewRings == 0 && windowRings == 0) {
        log_user("[DIG] Dynamic Island views were found but no ring could be added. Nothing changed.\n");
        return false;
    }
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
    dig_clear_legacy_overlay_windows(app, windows, windowCount);

    int removed = 0;
    for (int i = 0; i < windowCount; i++) {
        removed += dig_remove_rings_in_window(windows[i]);
    }
    printf("[DIG] stop removed=%d windows=%d\n", removed, windowCount);
    if (removed > 0) {
        log_user("[DIG] Dynamic Island Glow is off.\n");
    }
    return true;
}

void dynamicislandglow_forget_remote_state(void)
{
    // The rings and their tag live entirely in SpringBoard; Cyanide caches no
    // pointers or state for this tweak.
}
