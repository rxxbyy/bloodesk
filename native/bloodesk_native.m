// Bloodesk native layer: the few macOS calls Blood cannot make on its own.
// Everything here is a flat C function over scalars and byte buffers.
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#include <stdint.h>
#include <string.h>
#include <time.h>
#include <libproc.h>
#include <signal.h>

#define MAX_ELEMENTS 4000
#define MAX_DEPTH 60

static AXUIElementRef g_elements[MAX_ELEMENTS];
static int64_t g_count = 0;

uint64_t bloodesk_now_ns(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

// Bit 0: Accessibility. Bit 1: Screen Recording. Never prompts.
int32_t bloodesk_permissions(void) {
    return (AXIsProcessTrusted() ? 1 : 0) | (CGPreflightScreenCaptureAccess() ? 2 : 0);
}

typedef struct { uint8_t *p; size_t len, cap; int full; } Out;

static void put(Out *o, const char *s, size_t n) {
    if (o->full || o->len + n > o->cap) { o->full = 1; return; }
    memcpy(o->p + o->len, s, n);
    o->len += n;
}

// Tabs and newlines are the record separators, so they become spaces. Long
// labels are cut on a character boundary.
static void put_text(Out *o, CFTypeRef v) {
    if (!v || CFGetTypeID(v) != CFStringGetTypeID()) return;
    NSString *s = (__bridge NSString *)v;
    if (s.length > 160) {
        s = [s substringWithRange:[s rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, 160)]];
    }
    const char *c = s.UTF8String;
    if (!c) return;
    for (; *c; c++) put(o, (*c == '\t' || *c == '\n' || *c == '\r') ? " " : c, 1);
}

static int has_text(CFTypeRef v) {
    return v && CFGetTypeID(v) == CFStringGetTypeID() && CFStringGetLength(v) > 0;
}

// `clip` is the part of the screen the element can show in. A long document says
// it is as tall as all its text, so its middle can be far outside the window.
static NSMutableSet<NSString *> *g_listed; // what this look has so far
static void walk(AXUIElementRef el, int depth, Out *o, CFArrayRef attrs, CGRect clip) {
    if (depth > MAX_DEPTH || g_count >= MAX_ELEMENTS || o->full) return;
    CFArrayRef vals = NULL;
    // One round trip per element instead of one per attribute.
    if (AXUIElementCopyMultipleAttributeValues(el, attrs, 0, &vals) != kAXErrorSuccess || !vals) return;
    CFTypeRef role = CFArrayGetValueAtIndex(vals, 0), title = CFArrayGetValueAtIndex(vals, 1);
    CFTypeRef desc = CFArrayGetValueAtIndex(vals, 2), value = CFArrayGetValueAtIndex(vals, 3);
    CFTypeRef pos = CFArrayGetValueAtIndex(vals, 4), size = CFArrayGetValueAtIndex(vals, 5);
    CFTypeRef enabled = CFArrayGetValueAtIndex(vals, 6), kids = CFArrayGetValueAtIndex(vals, 7);
    CFTypeRef subrole = CFArrayGetValueAtIndex(vals, 8), hint = CFArrayGetValueAtIndex(vals, 9);

    CGPoint p = CGPointZero;
    CGSize s = CGSizeZero;
    if (CFGetTypeID(pos) == AXValueGetTypeID()) AXValueGetValue(pos, kAXValueCGPointType, &p);
    if (CFGetTypeID(size) == AXValueGetTypeID()) AXValueGetValue(size, kAXValueCGSizeType, &s);
    CGRect whole = { p, s }, seen = CGRectIntersection(whole, clip);
    if (!CGRectIsNull(seen) && seen.size.width >= 1 && seen.size.height >= 1) { p = seen.origin; s = seen.size; }
    if (has_text(role) && s.width > 0 && s.height > 0) {
        // Menus, sheets and popovers may reach outside what they belong to.
        if (CFEqual(role, kAXMenuRole) || CFEqual(role, kAXSheetRole) || CFEqual(role, kAXPopoverRole) || CFEqual(role, kAXWindowRole)) clip = whole;
        else if (CFEqual(role, kAXScrollAreaRole)) clip = (CGRect){ p, s };
    }
    int secure = has_text(subrole) && CFEqual(subrole, kAXSecureTextFieldSubrole);
    // A password field is listed so it can be focused; its value is never read out.
    CFTypeRef label = has_text(title) ? title : has_text(desc) ? desc : (!secure && has_text(value)) ? value : NULL;

    // An empty text field has nothing to show but is still somewhere to type.
    int editable = has_text(role) && (CFEqual(role, kAXTextAreaRole) || CFEqual(role, kAXTextFieldRole) || CFEqual(role, kAXComboBoxRole));
    // Many fields on web pages are named only by the grey hint inside them.
    if (editable && !secure && !has_text(title) && !has_text(desc) && has_text(hint)) label = hint;
    if (!label && editable && !secure) label = CFSTR("(empty)");
    // "Subject: Lunch" rather than just "Subject", or what a field holds is lost.
    NSString *both = nil;
    if (!secure && label && label != value && has_text(value) && !CFEqual(label, value) &&
        has_text(role) && (editable || CFEqual(role, kAXStaticTextRole) || CFEqual(role, kAXPopUpButtonRole))) {
        both = [NSString stringWithFormat:@"%@: %@", (__bridge NSString *)label, (__bridge NSString *)value];
        label = (__bridge CFTypeRef)both;
    }
    int checked = CFGetTypeID(value) == CFNumberGetTypeID() && [(__bridge NSNumber *)value intValue] == 1;

    // A full-screen browser lists each tab four times, all in the same place.
    BOOL again = NO;
    if (has_text(role) && has_text(label) && s.width > 0 && s.height > 0) {
        NSString *key = [NSString stringWithFormat:@"%@\t%@\t%.0f %.0f %.0f %.0f", (__bridge NSString *)role, (__bridge NSString *)label, p.x, p.y, s.width, s.height];
        again = [g_listed containsObject:key];
        if (!again) [g_listed addObject:key];
    }
    if (!again && has_text(role) && s.width > 0 && s.height > 0 && (label || secure)) {
        char head[96];
        int on = !(CFGetTypeID(enabled) == CFBooleanGetTypeID() && !CFBooleanGetValue(enabled));
        size_t mark = o->len;
        int n = snprintf(head, sizeof head, "%lld\t%lld\t%lld\t%lld\t%lld\t%d\t%d\t%d\t", g_count,
                         (long long)p.x, (long long)p.y, (long long)s.width, (long long)s.height, on, secure, checked);
        put(o, head, (size_t)n);
        put_text(o, role);
        put(o, "\t", 1);
        put_text(o, label);
        put(o, "\n", 1);
        if (o->full) o->len = mark; // never hand back half a record
        else g_elements[g_count++] = (AXUIElementRef)CFRetain(el);
    }
    if (CFGetTypeID(kids) == CFArrayGetTypeID()) {
        for (CFIndex i = 0; i < CFArrayGetCount(kids); i++) {
            walk((AXUIElementRef)CFArrayGetValueAtIndex(kids, i), depth + 1, o, attrs, clip);
        }
    }
    CFRelease(vals);
}

// Lists the labelled elements of an app (pid 0: the frontmost one).
// Returns bytes written, or -1 without Accessibility access, -2 without an app.
int64_t bloodesk_snapshot(int32_t pid, uint8_t *out, size_t cap) {
    @autoreleasepool {
        for (int64_t i = 0; i < g_count; i++) CFRelease(g_elements[i]);
        g_count = 0;
        if (!AXIsProcessTrusted()) return -1;
        if (pid == 0) {
            NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
            if (!front) return -2;
            pid = front.processIdentifier;
        }
        AXUIElementRef app = AXUIElementCreateApplication(pid);
        AXUIElementSetMessagingTimeout(app, 0.25);
        NSArray *attrs = @[ @"AXRole", @"AXTitle", @"AXDescription", @"AXValue", @"AXPosition",
                            @"AXSize", @"AXEnabled", @"AXChildren", @"AXSubrole", @"AXPlaceholderValue" ];
        Out o = { out, 0, cap, 0 };
        g_listed = [NSMutableSet set];
        walk(app, 0, &o, (__bridge CFArrayRef)attrs, CGRectInfinite);
        CFRelease(app);
        return (int64_t)o.len;
    }
}

// Presses an element from the last snapshot through Accessibility: no pointer
// movement, and it works when the element is covered. 0 on success.
int32_t bloodesk_press(int64_t id) {
    if (id < 0 || id >= g_count) return -1;
    return AXUIElementPerformAction(g_elements[id], kAXPressAction) == kAXErrorSuccess ? 0 : -2;
}

int32_t bloodesk_focus(int64_t id) {
    if (id < 0 || id >= g_count) return -1;
    return AXUIElementSetAttributeValue(g_elements[id], kAXFocusedAttribute, kCFBooleanTrue) == kAXErrorSuccess ? 0 : -2;
}

// Mouse events are aimed at the screen, so first make sure the target app is
// what is really under the point.
static int owns(int32_t pid, CGPoint p) {
    AXUIElementRef sys = AXUIElementCreateSystemWide(), hit = NULL;
    pid_t owner = -1;
    if (AXUIElementCopyElementAtPosition(sys, (float)p.x, (float)p.y, &hit) == kAXErrorSuccess && hit) {
        AXUIElementGetPid(hit, &owner);
        CFRelease(hit);
    }
    CFRelease(sys);
    return owner == pid;
}

static void event_line(const char *kind, NSString *text);
static int g_events;

static void mouse(CGEventType type, CGPoint p, CGMouseButton button) {
    CGEventRef e = CGEventCreateMouseEvent(NULL, type, p, button);
    if (!e) return;
    CGEventPost(kCGSessionEventTap, e);
    CFRelease(e);
}

static BOOL is_role(AXUIElementRef el, CFStringRef role) {
    CFTypeRef r = NULL;
    BOOL yes = AXUIElementCopyAttributeValue(el, kAXRoleAttribute, &r) == kAXErrorSuccess && r && CFEqual(r, role);
    if (r) CFRelease(r);
    return yes;
}

static CGRect frame_of(AXUIElementRef el) {
    CGRect f = CGRectZero;
    CFTypeRef v = NULL;
    if (AXUIElementCopyAttributeValue(el, kAXPositionAttribute, &v) == kAXErrorSuccess && v) { AXValueGetValue(v, kAXValueCGPointType, &f.origin); CFRelease(v); }
    v = NULL;
    if (AXUIElementCopyAttributeValue(el, kAXSizeAttribute, &v) == kAXErrorSuccess && v) { AXValueGetValue(v, kAXValueCGSizeType, &f.size); CFRelease(v); }
    return f;
}

// A menu item last pointed at. Submenus open when the pointer rests on them, so
// resting there counts as doing the step.
static CGRect g_rest;

// Finds where to point for an element. Something in a closed menu is not on
// screen, so the answer is then the menu that leads to it. `x`, `y`, `w` and `h`
// are the part of the element that can show, from the snapshot. Writes
// "x y w h" and, for a menu, a tab and its name. Bytes written, -1 if it is not
// visible.
int64_t bloodesk_place(int32_t pid, int64_t id, int64_t x, int64_t y, int64_t w, int64_t h, uint8_t *out, size_t cap) {
    g_rest = CGRectZero;
    if (id < 0 || id >= g_count) return -1;
    @autoreleasepool {
        AXUIElementRef el = (AXUIElementRef)CFRetain(g_elements[id]);
        CGRect f = CGRectMake(x, y, w, h);
        NSString *via = nil;
        AXUIElementRef sys = AXUIElementCreateSystemWide();
        while (is_role(el, kAXMenuItemRole)) {
            // On screen only if it is what a pointer there would touch.
            AXUIElementRef hit = NULL;
            f = frame_of(el);
            BOOL open = f.size.height > 0 && AXUIElementCopyElementAtPosition(sys, (float)CGRectGetMidX(f), (float)CGRectGetMidY(f), &hit) == kAXErrorSuccess && hit && CFEqual(hit, el);
            if (hit) CFRelease(hit);
            if (open) break;
            // Up past the menu to the item that opens it.
            AXUIElementRef up = el;
            do {
                CFTypeRef parent = NULL;
                AXUIElementCopyAttributeValue(up, kAXParentAttribute, &parent);
                CFRelease(up);
                up = (AXUIElementRef)parent;
            } while (up && is_role(up, kAXMenuRole));
            if (!up) { CFRelease(sys); return -1; }
            el = up;
            f = frame_of(el);
            CFTypeRef t = NULL;
            AXUIElementCopyAttributeValue(el, kAXTitleAttribute, &t);
            via = has_text(t) ? [(__bridge NSString *)t copy] : @"this menu";
            if (t) CFRelease(t);
        }
        BOOL bar = is_role(el, kAXMenuBarItemRole);
        g_rest = is_role(el, kAXMenuItemRole) ? f : CGRectZero;
        CFRelease(sys);
        CFRelease(el);
        CGPoint mid = CGPointMake(CGRectGetMidX(f), CGRectGetMidY(f));
        CGDirectDisplayID d;
        uint32_t on = 0;
        if (f.size.width < 1 || f.size.height < 1 || CGGetDisplaysWithPoint(mid, 1, &d, &on) != kCGErrorSuccess || !on) return -1;
        // The menu bar can answer for another process; anything else must be the app's.
        if (!bar && !owns(pid, mid)) return -1;
        NSString *s = [NSString stringWithFormat:@"%.0f %.0f %.0f %.0f%@%@", f.origin.x, f.origin.y, f.size.width, f.size.height, via ? @"\t" : @"", via ?: @""];
        NSData *data = [s dataUsingEncoding:NSUTF8StringEncoding];
        if (data.length > cap) return -1;
        memcpy(out, data.bytes, data.length);
        return (int64_t)data.length;
    }
}

// Takes the pointer to `p` in a moment short enough not to be waited for, and
// tells the widget, which draws the drop that travels with it. From the terminal,
// or with Reduce Motion, the pointer simply jumps.
static void glide(CGPoint p) {
    CGEventRef e = CGEventCreate(NULL);
    CGPoint a = e ? CGEventGetLocation(e) : p;
    if (e) CFRelease(e);
    double far = hypot(p.x - a.x, p.y - a.y), ms = MIN(220, 80 + far * 0.15);
    if (g_events && far > 3 && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
        event_line("move", [NSString stringWithFormat:@"%.0f %.0f %.0f %.0f %.0f 0", a.x, a.y, p.x, p.y, ms]);
        uint64_t start = bloodesk_now_ns();
        for (;;) {
            double t = (double)(bloodesk_now_ns() - start) / 1e6 / ms, k = 1 - pow(1 - MIN(1, t), 3);
            if (t >= 1) break;
            mouse(kCGEventMouseMoved, CGPointMake(a.x + (p.x - a.x) * k, a.y + (p.y - a.y) * k), kCGMouseButtonLeft);
            usleep(7000);
        }
    } else if (g_events) event_line("move", [NSString stringWithFormat:@"%.0f %.0f %.0f %.0f 0 0", p.x, p.y, p.x, p.y]);
    mouse(kCGEventMouseMoved, p, kCGMouseButtonLeft);
}

// Shows the drop going to something about to be pressed without the pointer.
// Costs no time: nothing waits for it.
void bloodesk_reach(int32_t pid, int64_t x, int64_t y) {
    if (g_events && owns(pid, CGPointMake(x, y))) event_line("reach", [NSString stringWithFormat:@"%lld %lld", x, y]);
}


static NSString *copy_text(AXUIElementRef el, CFStringRef attr);
int32_t bloodesk_click(int32_t pid, int64_t x, int64_t y, int32_t right);

static BOOL in_page(AXUIElementRef el) {
    id up = (__bridge id)el;
    for (int i = 0; i < 60 && up; i++) {
        if ([copy_text((__bridge AXUIElementRef)up, kAXRoleAttribute) isEqual:@"AXWebArea"]) return YES;
        CFTypeRef next = NULL;
        if (AXUIElementCopyAttributeValue((__bridge AXUIElementRef)up, kAXParentAttribute, &next) != kAXErrorSuccess) next = NULL;
        up = CFBridgingRelease(next);
    }
    return NO;
}

// Whether a click at a point would land on a listed element: on it or on something
// inside it, unless that is a control of its own.
int32_t bloodesk_hits(int32_t pid, int64_t n, int64_t x, int64_t y) {
    @autoreleasepool {
        if (n < 0 || n >= g_count) return 0;
        id owner = CFBridgingRelease(AXUIElementCreateApplication(pid));
        AXUIElementSetMessagingTimeout((__bridge AXUIElementRef)owner, 0.25);
        AXUIElementRef at = NULL;
        if (AXUIElementCopyElementAtPosition((__bridge AXUIElementRef)owner, x, y, &at) != kAXErrorSuccess || !at) return 0;
        id up = CFBridgingRelease(at);
        for (int i = 0; i < 8 && up; i++) {
            if (CFEqual((__bridge CFTypeRef)up, g_elements[n])) return 1;
            NSString *r = copy_text((__bridge AXUIElementRef)up, kAXRoleAttribute);
            if ([@[ @"AXButton", @"AXLink", @"AXCheckBox", @"AXRadioButton", @"AXPopUpButton", @"AXMenuButton", @"AXMenuItem", @"AXTextField", @"AXComboBox" ] containsObject:r ?: @""]) return 0;
            CFTypeRef next = NULL;
            if (AXUIElementCopyAttributeValue((__bridge AXUIElementRef)up, kAXParentAttribute, &next) != kAXErrorSuccess) next = NULL;
            up = CFBridgingRelease(next);
        }
        return 0;
    }
}

int32_t bloodesk_on_page(int64_t id) { return id >= 0 && id < g_count && in_page(g_elements[id]); }

// Clicks something in a web page with the mouse, as pages can ignore a press while
// saying it worked, such as on a video whose buttons are hidden until the pointer is
// there. 1 if it did, 0 if a press is the better way.
int32_t bloodesk_click_in_page(int32_t pid, int64_t id, int64_t x, int64_t y) {
    if (id < 0 || id >= g_count || !in_page(g_elements[id]) || !owns(pid, CGPointMake(x, y))) return 0;
    glide(CGPointMake(x, y));
    for (int i = 0; i < 5; i++) {
        usleep(30000);
        if (bloodesk_hits(pid, id, x, y)) return bloodesk_click(pid, x, y, 0) == 0;
    }
    return 0;
}

// -1 no access, -3 another app is under the point.
int32_t bloodesk_click(int32_t pid, int64_t x, int64_t y, int32_t right) {
    if (!AXIsProcessTrusted()) return -1;
    CGPoint p = CGPointMake(x, y);
    if (!owns(pid, p)) return -3;
    CGMouseButton b = right ? kCGMouseButtonRight : kCGMouseButtonLeft;
    glide(p);
    if (!owns(pid, p)) return -3; // something may have come up on the way
    mouse(right ? kCGEventRightMouseDown : kCGEventLeftMouseDown, p, b);
    mouse(right ? kCGEventRightMouseUp : kCGEventLeftMouseUp, p, b);
    return 0;
}

// Turns the wheel over a point, in pixels: positive dy shows what is below,
// positive dx what is to the right.
int32_t bloodesk_scroll(int32_t pid, int64_t x, int64_t y, int64_t dx, int64_t dy) {
    if (!AXIsProcessTrusted()) return -1;
    CGPoint p = CGPointMake(x, y);
    if (!owns(pid, p)) return -3;
    glide(p);
    if (!owns(pid, p)) return -3;
    const int steps = 10; // small turns, because some apps ignore one big one
    for (int i = 0; i < steps; i++) {
        int32_t sy = (int32_t)(dy * (i + 1) / steps - dy * i / steps), sx = (int32_t)(dx * (i + 1) / steps - dx * i / steps);
        CGEventRef e = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 2, -sy, -sx);
        if (!e) return -2;
        CGEventSetLocation(e, p);
        CGEventPost(kCGSessionEventTap, e);
        CFRelease(e);
        usleep(8000);
    }
    return 0;
}

// Drags from one point to another inside the same app.
int32_t bloodesk_drag(int32_t pid, int64_t x, int64_t y, int64_t tx, int64_t ty) {
    if (!AXIsProcessTrusted()) return -1;
    CGPoint a = CGPointMake(x, y), b = CGPointMake(tx, ty);
    if (!owns(pid, a) || !owns(pid, b)) return -3;
    glide(a);
    if (!owns(pid, a) || !owns(pid, b)) return -3;
    mouse(kCGEventLeftMouseDown, a, kCGMouseButtonLeft);
    usleep(60000);
    const int steps = 24;
    // Each step really takes about 10 ms.
    if (g_events) event_line("move", [NSString stringWithFormat:@"%.0f %.0f %.0f %.0f %d 1", a.x, a.y, b.x, b.y, steps * 10]);
    for (int i = 1; i <= steps; i++) {
        double t = (double)i / steps;
        mouse(kCGEventLeftMouseDragged, CGPointMake(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t), kCGMouseButtonLeft);
        usleep(8000);
    }
    usleep(60000);
    mouse(kCGEventLeftMouseUp, b, kCGMouseButtonLeft);
    return 0;
}

// Opens an element's context menu through Accessibility. 0 on success.
int32_t bloodesk_menu(int64_t id) {
    if (id < 0 || id >= g_count) return -1;
    return AXUIElementPerformAction(g_elements[id], CFSTR("AXShowMenu")) == kAXErrorSuccess ? 0 : -2;
}

// Keyboard events go straight to one app's queue, never to "whatever has
// focus", so they cannot land in another app.
static void send_key(pid_t pid, CGKeyCode code, uint64_t flags, const unichar *text, NSUInteger n) {
    for (int down = 1; down >= 0; down--) {
        CGEventRef e = CGEventCreateKeyboardEvent(NULL, code, down);
        if (!e) return;
        CGEventSetFlags(e, flags);
        if (n) CGEventKeyboardSetUnicodeString(e, n, text);
        CGEventPostToPid(pid, e);
        CFRelease(e);
    }
}

static int64_t give(NSString *s, uint8_t *out, size_t cap) {
    NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
    if (d.length > cap) return -1;
    memcpy(out, d.bytes, d.length);
    return (int64_t)d.length;
}

static NSString *copy_text(AXUIElementRef el, CFStringRef attr) {
    CFTypeRef v = NULL;
    if (AXUIElementCopyAttributeValue(el, attr, &v) != kAXErrorSuccess || !v) return nil;
    if (CFGetTypeID(v) != CFStringGetTypeID()) { CFRelease(v); return nil; }
    return CFBridgingRelease(v);
}

static NSUInteger occurrences(NSString *hay, NSString *needle) {
    return hay.length && needle.length ? [hay componentsSeparatedByString:needle].count - 1 : 0;
}

// Types into the app's focused element, then reads it back.
// 0: seen in the element. 1: sent, but could not be confirmed.
// -1 no access, -2 nothing focused or bad text, -3 password field.
int32_t bloodesk_type(int32_t pid, const uint8_t *text, size_t len) {
    @autoreleasepool {
        if (!AXIsProcessTrusted()) return -1;
        NSString *s = [[NSString alloc] initWithBytes:text length:len encoding:NSUTF8StringEncoding];
        if (!s.length) return -2;
        AXUIElementRef app = AXUIElementCreateApplication(pid);
        AXUIElementSetMessagingTimeout(app, 0.5);
        CFTypeRef focused = NULL;
        AXError err = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute, &focused);
        CFRelease(app);
        if (err != kAXErrorSuccess || !focused) return -2;
        AXUIElementRef el = (AXUIElementRef)focused;
        if ([copy_text(el, kAXSubroleAttribute) isEqualToString:(__bridge NSString *)kAXSecureTextFieldSubrole]) {
            CFRelease(focused);
            return -3;
        }
        // Text about to be replaced does not count, or typing the same words over
        // themselves would look as if nothing had arrived.
        NSUInteger before = occurrences(copy_text(el, kAXValueAttribute), s), going = occurrences(copy_text(el, kAXSelectedTextAttribute), s);
        before -= MIN(before, going);
        // Inserting at the selection needs no keystrokes at all. Chromium says yes to
        // it inside web pages and then drops the text, so those get keystrokes.
        int inserted = !in_page(el) && AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute, (__bridge CFStringRef)s) == kAXErrorSuccess;
        int32_t result = 1;
        for (int attempt = inserted ? 0 : 1; attempt < 2; attempt++) {
            if (attempt == 1) {
                for (NSUInteger i = 0; i < s.length;) {
                    NSRange r = [s rangeOfComposedCharacterSequencesForRange:NSMakeRange(i, MIN((NSUInteger)16, s.length - i))];
                    unichar buf[64];
                    NSUInteger n = MIN(r.length, (NSUInteger)64);
                    [s getCharacters:buf range:NSMakeRange(r.location, n)];
                    send_key(pid, 0, 0, buf, n);
                    i = r.location + n;
                }
            }
            for (int i = 0; i < 30; i++) {
                if (occurrences(copy_text(el, kAXValueAttribute), s) > before) { result = 0; break; }
                usleep(10000);
            }
            // An accepted insert that cannot be read back may still have
            // happened, so typing it again could duplicate the text.
            if (result == 0 || inserted) break;
        }
        CFRelease(focused);
        return result;
    }
}

int32_t bloodesk_key(int32_t pid, int32_t code, uint64_t flags) {
    if (!AXIsProcessTrusted()) return -1;
    if (pid <= 0) return -2;
    send_key(pid, (CGKeyCode)code, flags, NULL, 0);
    return 0;
}

// The person's own input. A listener sees every event with the process that sent
// it, so Bloodesk's own clicks and keys are told apart for certain. It keeps only
// the time, never what was typed.
static _Atomic uint64_t g_person_ns = 0;
static _Atomic uint64_t g_pressed_ns = 0; // the last click or key press alone
static _Atomic int g_pressed_key = 0;
static _Atomic int g_listening = 0;
static CFMachPortRef g_tap;

static CGEventRef on_input(CGEventTapProxy proxy, CGEventType type, CGEventRef e, void *me) {
    (void)proxy; (void)me;
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        CGEventTapEnable(g_tap, true);
        return e;
    }
    if (CGEventGetIntegerValueField(e, kCGEventSourceUnixProcessID) != getpid()) {
        uint64_t now = bloodesk_now_ns();
        g_person_ns = now;
        if (type == kCGEventKeyDown || type == kCGEventLeftMouseDown || type == kCGEventRightMouseDown || type == kCGEventLeftMouseDragged) {
            g_pressed_key = type == kCGEventKeyDown;
            g_pressed_ns = now;
        }
    }
    return e;
}

// Starts the listener. 0 on success; without it the idle clock is used.
int32_t bloodesk_watch_person(void) {
    if (g_listening) return 0;
    CGEventMask want = 0;
    CGEventType types[] = { kCGEventMouseMoved, kCGEventLeftMouseDown, kCGEventRightMouseDown, kCGEventOtherMouseDown, kCGEventLeftMouseDragged,
                            kCGEventRightMouseDragged, kCGEventScrollWheel, kCGEventKeyDown, kCGEventFlagsChanged };
    for (size_t i = 0; i < sizeof types / sizeof *types; i++) want |= CGEventMaskBit(types[i]);
    g_tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionListenOnly, want, on_input, NULL);
    if (!g_tap) return -1;
    g_listening = 1;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
        CFRunLoopSourceRef src = CFMachPortCreateRunLoopSource(NULL, g_tap, 0);
        CFRunLoopAddSource(CFRunLoopGetCurrent(), src, kCFRunLoopCommonModes);
        CFRunLoopRun();
    });
    return 0;
}

// Milliseconds since the person last touched the mouse or keyboard.
int64_t bloodesk_user_idle_ms(void) {
    if (g_listening) return g_person_ns ? (int64_t)((bloodesk_now_ns() - g_person_ns) / 1000000) : INT32_MAX;
    // The system clock also counts Bloodesk's own events, stamped up to half a
    // second early, so this may stop a run that nobody interrupted.
    return (int64_t)(CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateHIDSystemState, kCGAnyInputEventType) * 1000);
}

// True while any app holds secure input, which is how macOS marks a focused
// password field.
int32_t bloodesk_secure_input(void) { return IsSecureEventInputEnabled() ? 1 : 0; }

static pid_t front_pid(void) {
    // NSWorkspace only refreshes from the run loop, which a command-line tool must turn itself.
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, false);
    return NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
}

// Pid of the app in front, or -1.
// Where the cursor is, for deciding what Return would do: "search" or "address", then
// a tab and what is typed there. 0 for anything else, a password field included.
int64_t bloodesk_typing_place(int32_t pid, uint8_t *out, size_t cap) {
    @autoreleasepool {
        AXUIElementRef app = AXUIElementCreateApplication(pid);
        AXUIElementSetMessagingTimeout(app, 0.5);
        CFTypeRef focused = NULL;
        AXError err = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute, &focused);
        CFRelease(app);
        if (err != kAXErrorSuccess || !focused) return 0;
        id el = CFBridgingRelease(focused);
        AXUIElementRef e = (__bridge AXUIElementRef)el;
        NSString *role = copy_text(e, kAXRoleAttribute), *sub = copy_text(e, kAXSubroleAttribute);
        if (![@[ @"AXTextField", @"AXComboBox", @"AXSearchField" ] containsObject:role ?: @""] || [sub isEqual:@"AXSecureTextField"]) return 0;
        NSString *value = [[copy_text(e, kAXValueAttribute) ?: @"" componentsSeparatedByCharactersInSet:NSCharacterSet.controlCharacterSet] componentsJoinedByString:@" "];
        BOOL page = NO, bar = NO;
        id up = el;
        for (int i = 0; i < 60 && up; i++) {
            NSString *r = copy_text((__bridge AXUIElementRef)up, kAXRoleAttribute);
            if ([r isEqual:@"AXWebArea"]) page = YES;
            if ([r isEqual:@"AXToolbar"]) bar = YES;
            if ([r isEqual:@"AXSheet"]) return 0;
            CFTypeRef next = NULL;
            if (AXUIElementCopyAttributeValue((__bridge AXUIElementRef)up, kAXParentAttribute, &next) != kAXErrorSuccess) next = NULL;
            up = CFBridgingRelease(next);
        }
        NSString *place = [sub isEqual:@"AXSearchField"] || [role isEqual:@"AXSearchField"] ? @"search" : nil;
        for (NSString *k in @[ @"AXTitle", @"AXDescription", @"AXPlaceholderValue" ]) {
            NSString *t = [copy_text(e, (__bridge CFStringRef)k).lowercaseString stringByFoldingWithOptions:NSDiacriticInsensitiveSearch locale:nil];
            if (!page && bar && ([t containsString:@"address"] || [t containsString:@"direccion"])) place = @"address";
            else if (page && !place && ([t hasPrefix:@"search"] || [t hasPrefix:@"busca"])) place = @"search";
        }
        return place ? give([NSString stringWithFormat:@"%@\t%@", place, value], out, cap) : 0;
    }
}

// An empty folder for an ACP agent to be in, instead of wherever Bloodesk is.
int64_t bloodesk_workspace(uint8_t *out, size_t cap) {
    @autoreleasepool {
        NSString *d = [NSTemporaryDirectory() stringByAppendingPathComponent:@"bloodesk-agent"];
        if (![NSFileManager.defaultManager createDirectoryAtPath:d withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions : @0700 } error:nil]) return -1;
        d = d.stringByResolvingSymlinksInPath;
        const char *s = d.fileSystemRepresentation;
        size_t n = strlen(s);
        if (n > cap) return -1;
        memcpy(out, s, n);
        return (int64_t)n;
    }
}

int32_t bloodesk_front(void) {
    @autoreleasepool {
        pid_t p = front_pid();
        // A test must never move on to whatever app the person switches to.
        const char *only = getenv("BLOODESK_WIDGET_ONLY");
        if (only && ![[NSRunningApplication runningApplicationWithProcessIdentifier:p].bundleIdentifier isEqual:@(only)]) return -1;
        return p > 0 ? p : -1;
    }
}

static int has_window(pid_t pid) {
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    AXUIElementSetMessagingTimeout(app, 0.25);
    CFTypeRef w = NULL;
    int ok = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute, &w) == kAXErrorSuccess && w;
    if (w) CFRelease(w);
    CFRelease(app);
    return ok;
}

// Brings an app forward and waits until it is in front with a window ready:
// windows on another desktop cannot be read until then. 0 on success.
int32_t bloodesk_bring_front(int32_t pid) {
    @autoreleasepool {
        NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
        if (!app) return -1;
        if (front_pid() != pid) [app activateWithOptions:0];
        int steady = 0;
        for (int i = 0; i < 200; i++) {
            steady = (front_pid() == pid && has_window(pid)) ? steady + 1 : 0;
            if (steady == 2) return 0;
            usleep(5000);
        }
        return front_pid() == pid ? 0 : -2; // in front, but may have no window at all
    }
}

// Pid of a running app by name (any case), or -1. Accepts the name shown on
// screen, which is translated, and the app's own file name, which is not.
int32_t bloodesk_pid_of(const uint8_t *name, size_t len) {
    @autoreleasepool {
        NSString *want = [[NSString alloc] initWithBytes:name length:len encoding:NSUTF8StringEncoding];
        if (!want) return -1;
        for (NSRunningApplication *a in NSWorkspace.sharedWorkspace.runningApplications) {
            NSString *file = a.bundleURL.lastPathComponent.stringByDeletingPathExtension;
            if ((a.localizedName && [a.localizedName caseInsensitiveCompare:want] == NSOrderedSame) ||
                (file && [file caseInsensitiveCompare:want] == NSOrderedSame)) return a.processIdentifier;
        }
        return -1;
    }
}

static BOOL same(NSString *a, NSString *b) {
    return a.length && [a compare:b options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch] == NSOrderedSame;
}

// Finds an installed app by the name on screen, which is translated, or its file
// name, which is not. Writes "bundle id, shown name, file name, path" separated
// by tabs and returns the bytes written, or -1.
// The words of an app's name, plain and without accents. Numbers alone are versions.
static NSArray<NSString *> *name_words(NSString *s, BOOL numbers) {
    s = [s.lowercaseString stringByFoldingWithOptions:NSDiacriticInsensitiveSearch locale:nil];
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *w in [s componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet])
        if (w.length && (numbers || [w rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location != NSNotFound)) [out addObject:w];
    return out;
}

static BOOL has_words(NSArray<NSString *> *all, NSArray<NSString *> *some) {
    return [[NSString stringWithFormat:@" %@ ", [all componentsJoinedByString:@" "]] containsString:[NSString stringWithFormat:@" %@ ", [some componentsJoinedByString:@" "]]];
}

// Finds an app by its name or a part of it that fits only one app, whatever its
// version. Otherwise gives similar names, with their length as a negative number.
int64_t bloodesk_app_find(const uint8_t *name, size_t len, uint8_t *out, size_t cap) {
    @autoreleasepool {
        NSString *want = [[NSString alloc] initWithBytes:name length:len encoding:NSUTF8StringEncoding];
        if ([want.pathExtension isEqual:@"app"]) want = want.stringByDeletingPathExtension;
        if (!want.length) return -1;
        NSMutableArray<NSURL *> *apps = [NSMutableArray array];
        for (NSRunningApplication *a in NSWorkspace.sharedWorkspace.runningApplications)
            if (a.activationPolicy == NSApplicationActivationPolicyRegular && a.bundleURL) [apps addObject:a.bundleURL];
        NSFileManager *fm = NSFileManager.defaultManager;
        for (NSString *dir in @[ @"/Applications", @"/System/Applications", @"/System/Applications/Utilities", @"/Applications/Utilities", [NSHomeDirectory() stringByAppendingPathComponent:@"Applications"] ])
            for (NSURL *u in [fm contentsOfDirectoryAtURL:[NSURL fileURLWithPath:dir] includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles error:nil])
                if ([u.pathExtension isEqual:@"app"]) [apps addObject:u];
        NSMutableArray<NSArray<NSString *> *> *rows = [NSMutableArray array];
        for (NSURL *u in apps) {
            NSString *file = u.lastPathComponent.stringByDeletingPathExtension, *shown = nil;
            MDItemRef item = MDItemCreateWithURL(NULL, (__bridge CFURLRef)u);
            if (item) {
                shown = CFBridgingRelease(MDItemCopyAttribute(item, kMDItemDisplayName));
                CFRelease(item);
            }
            if ([shown.pathExtension isEqual:@"app"]) shown = shown.stringByDeletingPathExtension;
            if (!shown.length) shown = file;
            NSArray *row = @[ [NSBundle bundleWithURL:u].bundleIdentifier ?: @"", shown, file, u.path ];
            if (same(shown, want) || same(file, want)) return give([row componentsJoinedByString:@"\t"], out, cap);
            [rows addObject:row];
        }
        NSArray<NSString *> *words = name_words(want, YES), *plain = name_words(want, NO);
        if (!plain.count) return -1;
        NSMutableSet *fits = [NSMutableSet set];
        NSMutableOrderedSet *near = [NSMutableOrderedSet orderedSet];
        NSArray<NSString *> *best = nil;
        for (NSArray<NSString *> *row in rows) {
            NSArray *shown = name_words(row[1], YES), *file = name_words(row[2], YES);
            NSString *core = [name_words(row[2], NO) componentsJoinedByString:@""];
            if (has_words(shown, words) || has_words(file, words) || [core isEqual:[plain componentsJoinedByString:@""]]) {
                [fits addObject:core];
                if (!best || [row[2] localizedStandardCompare:best[2]] == NSOrderedDescending) best = row; // the newest version
            }
            for (NSString *w in plain) if (w.length > 1 && ([shown containsObject:w] || [file containsObject:w]) && near.count < 8) [near addObject:row[1]];
        }
        if (fits.count == 1) return give([best componentsJoinedByString:@"\t"], out, cap);
        int64_t len = near.count ? give([near.array componentsJoinedByString:@", "], out, cap) : -1;
        return len > 0 ? -len - 1 : -1;
    }
}

// Opens an app, or switches to it if it is running. Returns its pid or -1.
int32_t bloodesk_app_open(const uint8_t *path, size_t len) {
    @autoreleasepool {
        NSString *p = [[NSString alloc] initWithBytes:path length:len encoding:NSUTF8StringEncoding];
        if (!p.length) return -1;
        NSWorkspaceOpenConfiguration *k = [NSWorkspaceOpenConfiguration configuration];
        k.activates = YES;
        k.promptsUserIfNeeded = YES;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block pid_t pid = -1;
        [NSWorkspace.sharedWorkspace openApplicationAtURL:[NSURL fileURLWithPath:p] configuration:k completionHandler:^(NSRunningApplication *a, NSError *e) {
            if (a && !e) pid = a.processIdentifier;
            dispatch_semaphore_signal(done);
        }];
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC)) != 0) return -1;
        return pid;
    }
}

// 1 if the running app has this bundle id.
int32_t bloodesk_app_is(int32_t pid, const uint8_t *bundle, size_t len) {
    @autoreleasepool {
        NSString *b = [[NSString alloc] initWithBytes:bundle length:len encoding:NSUTF8StringEncoding];
        NSString *is = [NSRunningApplication runningApplicationWithProcessIdentifier:pid].bundleIdentifier;
        return b && is && [is caseInsensitiveCompare:b] == NSOrderedSame;
    }
}

int64_t bloodesk_app_bundle(int32_t pid, uint8_t *out, size_t cap) {
    @autoreleasepool {
        NSData *d = [[NSRunningApplication runningApplicationWithProcessIdentifier:pid].bundleIdentifier dataUsingEncoding:NSUTF8StringEncoding];
        if (!d.length || d.length > cap) return 0;
        memcpy(out, d.bytes, d.length);
        return (int64_t)d.length;
    }
}

// The name of a running app as the person sees it.
int64_t bloodesk_app_name(int32_t pid, uint8_t *out, size_t cap) {
    @autoreleasepool {
        NSData *d = [[NSRunningApplication runningApplicationWithProcessIdentifier:pid].localizedName dataUsingEncoding:NSUTF8StringEncoding];
        if (!d.length || d.length > cap) return 0;
        memcpy(out, d.bytes, d.length);
        return (int64_t)d.length;
    }
}

void bloodesk_sleep_ms(int64_t ms) { if (ms > 0) usleep((useconds_t)(ms * 1000)); }

// Asks macOS to show its own Accessibility prompt, which also adds the
// responsible app to the list. Only the person can turn the switch on.
int32_t bloodesk_request_access(void) {
    @autoreleasepool {
        NSDictionary *o = @{ (__bridge NSString *)kAXTrustedCheckOptionPrompt : @YES };
        return AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)o) ? 1 : 0;
    }
}

// When the person last answered one of Bloodesk's own questions. That input is an
// answer, not a takeover; anything later is.
static uint64_t g_answered_ns = 0;
void bloodesk_note_answer(void) { g_answered_ns = bloodesk_now_ns(); }
uint64_t bloodesk_answered_ns(void) { return g_answered_ns; }

// Progress goes to the terminal as plain lines, or, when the widget is
// listening, to stdout as "kind<TAB>text" with one event per line.
static int g_events = 0;

static void event_line(const char *kind, NSString *text) {
    fprintf(stdout, "%s\t%s\n", kind, text.UTF8String);
    fflush(stdout);
}

// An agent must never outlive the widget that shows what it is doing and lets
// the person stop it. The planner it started goes at the same moment.
static void leave(void) {
    pid_t kids[32];
    int n = proc_listchildpids(getpid(), kids, sizeof kids);
    for (int i = 0; i < n && i < 32; i++) if (kids[i] > 1) kill(kids[i], SIGKILL); // it can miss SIGTERM while starting
    _exit(1);
}

static void leave_with_parent(void) {
    pid_t parent = getppid();
    static dispatch_source_t gone;
    gone = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, (uintptr_t)parent, DISPATCH_PROC_EXIT,
                                  dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0));
    dispatch_source_set_event_handler(gone, ^{ leave(); });
    dispatch_resume(gone);
    // Stop in the widget arrives as SIGTERM.
    static dispatch_source_t stop;
    signal(SIGTERM, SIG_IGN);
    stop = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0));
    dispatch_source_set_event_handler(stop, ^{ leave(); });
    dispatch_resume(stop);
    if (getppid() != parent || parent == 1) leave(); // it left before we were watching
}

// What the widget passes on from the person, one line each: "y" or "n" answers a
// question, "hold" means something is being said, "go TEXT" is a change they made
// on purpose, "heard TEXT" came from the open microphone, "early TEXT" too but
// began before the latest question was up, "guess TEXT" is what has been heard so far
// of something that may not be finished, and "drop" means it was nothing.
static NSCondition *g_inbox;
static int g_held, g_reply = -1;
static NSString *g_note, *g_guess;
static int g_dropped;
static int g_how; // 0 on purpose, 1 heard, 2 early

// Reads the descriptor directly: a thread waiting inside stdio holds a lock that
// exit() needs, so a finished request would never close.
static void read_inbox(void) {
    NSMutableData *got = [NSMutableData data];
    char part[4096];
    for (;;) {
        @autoreleasepool {
            NSRange nl = [got rangeOfData:[NSData dataWithBytes:"\n" length:1] options:0 range:NSMakeRange(0, got.length)];
            if (nl.location == NSNotFound) {
                ssize_t k = read(STDIN_FILENO, part, sizeof part);
                if (k < 0 && errno == EINTR) continue;
                if (k <= 0) break;
                [got appendBytes:part length:(size_t)k];
                continue;
            }
            NSString *s = [[NSString alloc] initWithData:[got subdataWithRange:NSMakeRange(0, nl.location)] encoding:NSUTF8StringEncoding];
            [got replaceBytesInRange:NSMakeRange(0, nl.location + 1) withBytes:NULL length:0];
            [g_inbox lock];
            if ([s isEqual:@"y"] || [s isEqual:@"n"]) g_reply = [s isEqual:@"y"];
            else if ([s isEqual:@"hold"]) g_held = 1;
            else if ([s isEqual:@"drop"]) { g_held = 0; g_guess = nil; g_dropped = 1; }
            else if ([s hasPrefix:@"guess "]) { g_guess = [s substringFromIndex:6]; g_dropped = 0; }
            else {
                NSArray *how = @[ @"go ", @"heard ", @"early " ];
                for (int i = 0; i < 3; i++) {
                    if (![s hasPrefix:how[i]]) continue;
                    NSString *t = [s substringFromIndex:[how[i] length]];
                    // Two things said before either was read belong together, and
                    // count as the less certain of the two.
                    g_how = g_note ? MAX(g_how, i) : i;
                    g_note = g_note ? [NSString stringWithFormat:@"%@. %@", g_note, t] : t;
                    g_held = g_dropped = 0;
                    g_guess = nil;
                }
            }
            [g_inbox broadcast];
            [g_inbox unlock];
        }
    }
    leave(); // the widget is gone
}

// Waits for the answer to a question: 1 yes, 0 no, 2 something was said, which
// bloodesk_note has.
int32_t bloodesk_reply(void) {
    [g_inbox lock];
    while (g_reply < 0 && !g_note) [g_inbox wait];
    int r = g_reply >= 0 ? g_reply : 2;
    g_reply = -1;
    [g_inbox unlock];
    return r;
}

// Drops an answer given before the question was asked.
void bloodesk_reply_clear(void) {
    [g_inbox lock];
    g_reply = -1;
    [g_inbox unlock];
}

// 1 as soon as the person is saying, or has said, something; 0 after `ms`.
int32_t bloodesk_spoken(int64_t ms) {
    if (!g_inbox) return 0;
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:ms / 1000.0];
    [g_inbox lock];
    while (!g_held && !g_note && [g_inbox waitUntilDate:until]) {}
    int r = g_held || g_note;
    [g_inbox unlock];
    return r;
}

// Waits for the next thing while there is no request. Copies a guess at what is being
// said and gives its length, or -1 once something was said for good, -2 if it came to
// nothing, 0 after `ms`.
int64_t bloodesk_next(int64_t ms, uint8_t *out, size_t cap) {
    if (!g_inbox) return 0;
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:ms / 1000.0];
    [g_inbox lock];
    while (!g_note && !g_guess && !g_dropped && [g_inbox waitUntilDate:until]) {}
    int64_t r = g_note ? -1 : g_dropped ? -2 : 0;
    NSString *guess = r ? nil : g_guess;
    g_guess = nil;
    g_dropped = 0;
    [g_inbox unlock];
    return guess ? give(guess, out, cap) : r;
}

// Copies what the person said, waiting up to `ms` for them to finish, and
// forgets it if `take` is set. Bytes written, 0 if it was nothing, -1 if they
// are still going.
int64_t bloodesk_note(int64_t ms, int32_t take, uint8_t *out, size_t cap) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:ms / 1000.0];
    [g_inbox lock];
    while (!g_note && g_held && [g_inbox waitUntilDate:until]) {}
    int going = !g_note && g_held;
    NSData *d = [g_note dataUsingEncoding:NSUTF8StringEncoding];
    if (take) g_note = nil;
    [g_inbox unlock];
    if (going) return -1;
    if (!d.length || d.length > cap) return 0;
    memcpy(out, d.bytes, d.length);
    return (int64_t)d.length;
}

// Waits up to `ms` for the person to do what they were shown. 1 once they have
// clicked, typed or rested on a menu item, and then been still for a moment, 2 if they are saying
// something, 0 if nothing happened.
int32_t bloodesk_step(int64_t ms) {
    uint64_t start = bloodesk_now_ns(), end = start + (uint64_t)ms * 1000000;
    while (bloodesk_now_ns() < end) {
        if (bloodesk_spoken(50)) return 2;
        if (!g_inbox) usleep(50000);
        uint64_t at = g_pressed_ns, now = bloodesk_now_ns();
        // Typing goes on for a while; a click is over at once, and long enough
        // passes for a press on the drop itself to arrive as speech instead.
        if (at > start && now - at > (g_pressed_key ? 1600000000ull : 700000000ull)) return 1;
        if (g_rest.size.width > 0 && g_person_ns > start && now - g_person_ns > 900000000ull) {
            CGEventRef e = CGEventCreate(NULL);
            BOOL in = e && CGRectContainsPoint(g_rest, CGEventGetLocation(e));
            if (e) CFRelease(e);
            if (in) return 1;
        }
    }
    return 0;
}

// How the latest note came in: 0 on purpose, 1 heard, 2 heard early.
int32_t bloodesk_note_how(void) {
    [g_inbox lock];
    int h = g_how;
    [g_inbox unlock];
    return h;
}

void bloodesk_set_events(int32_t on) {
    g_events = on;
    if (!on) return;
    leave_with_parent();
    g_inbox = [NSCondition new];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{ read_inbox(); });
}
int32_t bloodesk_events(void) { return g_events; }

void bloodesk_report(const uint8_t *kind, size_t kind_len, const uint8_t *text, size_t len) {
    FILE *f = g_events ? stdout : stderr;
    if (g_events) {
        fwrite(kind, 1, kind_len, f);
        fputc('\t', f);
        for (size_t i = 0; i < len; i++) fputc(text[i] == '\n' || text[i] == '\r' || text[i] == '\t' ? ' ' : text[i], f);
    } else {
        fputs("  ", f);
        fwrite(text, 1, len, f);
    }
    fputc('\n', f);
    fflush(f);
}
