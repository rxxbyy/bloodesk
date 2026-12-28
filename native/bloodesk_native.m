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

static void walk(AXUIElementRef el, int depth, Out *o, CFArrayRef attrs) {
    if (depth > MAX_DEPTH || g_count >= MAX_ELEMENTS || o->full) return;
    CFArrayRef vals = NULL;
    // One round trip per element instead of one per attribute.
    if (AXUIElementCopyMultipleAttributeValues(el, attrs, 0, &vals) != kAXErrorSuccess || !vals) return;
    CFTypeRef role = CFArrayGetValueAtIndex(vals, 0), title = CFArrayGetValueAtIndex(vals, 1);
    CFTypeRef desc = CFArrayGetValueAtIndex(vals, 2), value = CFArrayGetValueAtIndex(vals, 3);
    CFTypeRef pos = CFArrayGetValueAtIndex(vals, 4), size = CFArrayGetValueAtIndex(vals, 5);
    CFTypeRef enabled = CFArrayGetValueAtIndex(vals, 6), kids = CFArrayGetValueAtIndex(vals, 7);
    CFTypeRef subrole = CFArrayGetValueAtIndex(vals, 8);

    CGPoint p = CGPointZero;
    CGSize s = CGSizeZero;
    if (CFGetTypeID(pos) == AXValueGetTypeID()) AXValueGetValue(pos, kAXValueCGPointType, &p);
    if (CFGetTypeID(size) == AXValueGetTypeID()) AXValueGetValue(size, kAXValueCGSizeType, &s);
    int secure = has_text(subrole) && CFEqual(subrole, kAXSecureTextFieldSubrole);
    // A password field is listed so it can be focused; its value is never read out.
    CFTypeRef label = has_text(title) ? title : has_text(desc) ? desc : (!secure && has_text(value)) ? value : NULL;

    // An empty text field has nothing to show but is still somewhere to type.
    int editable = has_text(role) && (CFEqual(role, kAXTextAreaRole) || CFEqual(role, kAXTextFieldRole) || CFEqual(role, kAXComboBoxRole));
    if (!label && editable && !secure) label = CFSTR("(empty)");
    int checked = CFGetTypeID(value) == CFNumberGetTypeID() && [(__bridge NSNumber *)value intValue] == 1;

    if (has_text(role) && s.width > 0 && s.height > 0 && (label || secure)) {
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
            walk((AXUIElementRef)CFArrayGetValueAtIndex(kids, i), depth + 1, o, attrs);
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
                            @"AXSize", @"AXEnabled", @"AXChildren", @"AXSubrole" ];
        Out o = { out, 0, cap, 0 };
        walk(app, 0, &o, (__bridge CFArrayRef)attrs);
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
// what is really under the point. -3 if something else is.
int32_t bloodesk_click(int32_t pid, int64_t x, int64_t y) {
    if (!AXIsProcessTrusted()) return -1;
    CGPoint p = CGPointMake(x, y);
    AXUIElementRef sys = AXUIElementCreateSystemWide(), hit = NULL;
    pid_t owner = -1;
    if (AXUIElementCopyElementAtPosition(sys, (float)x, (float)y, &hit) == kAXErrorSuccess && hit) {
        AXUIElementGetPid(hit, &owner);
        CFRelease(hit);
    }
    CFRelease(sys);
    if (owner != pid) return -3;
    CGEventType steps[] = { kCGEventMouseMoved, kCGEventLeftMouseDown, kCGEventLeftMouseUp };
    for (int i = 0; i < 3; i++) {
        CGEventRef e = CGEventCreateMouseEvent(NULL, steps[i], p, kCGMouseButtonLeft);
        if (!e) return -2;
        CGEventPost(kCGSessionEventTap, e);
        CFRelease(e);
    }
    return 0;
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
        // Inserting at the selection needs no keystrokes at all.
        int inserted = AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute, (__bridge CFStringRef)s) == kAXErrorSuccess;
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
static _Atomic int g_listening = 0;
static CFMachPortRef g_tap;

static CGEventRef on_input(CGEventTapProxy proxy, CGEventType type, CGEventRef e, void *me) {
    (void)proxy; (void)me;
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        CGEventTapEnable(g_tap, true);
        return e;
    }
    if (CGEventGetIntegerValueField(e, kCGEventSourceUnixProcessID) != getpid()) g_person_ns = bloodesk_now_ns();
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
int32_t bloodesk_front(void) {
    @autoreleasepool {
        pid_t p = front_pid();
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

void bloodesk_set_events(int32_t on) {
    g_events = on;
    if (on) leave_with_parent();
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
