// The Bloodesk widget: a drop of blood that floats over every app, with small
// labels for what it heard, why it is acting and what it did.
//
// The widget holds no agent logic. It runs `bloodesk --events do ...` as a child,
// shows the events that come back, and answers its questions.
#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>
#import <Speech/Speech.h>
#include <mach-o/dyld.h>
#import "bloodesk_liquid.h"
#import "bloodesk_splash.h"

typedef NS_ENUM(NSInteger, Mood) { MoodIdle, MoodListening, MoodThinking, MoodActing, MoodAsking, MoodDone, MoodFailed };

static const CGFloat DROP_W = 50, DROP_H = 68, PAD = 22, GAP = 12;
static const CGFloat LABEL_MAX = 480, FIELD_W = 270;

static NSColor *rgb(int hex, CGFloat a) {
    return [NSColor colorWithSRGBRed:((hex >> 16) & 255) / 255.0 green:((hex >> 8) & 255) / 255.0 blue:(hex & 255) / 255.0 alpha:a];
}

@interface Note : NSObject
@property NSString *kind, *text;
@property NSString *lines;  // text with its final line breaks already in place
@property CGFloat wrapped;  // the width those breaks were made for
@property double shown;     // characters typed so far
@property CGFloat height;   // drawn height, easing towards the text's
@end
@implementation Note
@end

@interface DropView : NSView
@property(nonatomic) Mood mood;
@property NSMutableArray<Note *> *notes;
@property CGFloat voice;    // 0...1, live microphone level
@property CGFloat level;    // how full the drop is drawn
@property BOOL left, top;   // which side of the panel the drop sits on
@property double phase;     // seconds, drives the liquid
@property BOOL still;       // Reduce Motion
@property NSRect yesRect, noRect;
@property CGFloat roomW, roomH; // space for labels between the drop and the far screen edges
@property BOOL hearing;         // the microphone is on during a request
@property BOOL typingField;     // keep room for the text field
@property(copy) void (^onClick)(void);
@property(copy) void (^onMoved)(void);
@property(copy) void (^onAnswer)(BOOL yes);
@property(copy) NSMenu * (^onMenu)(void);
- (NSRect)dropRect;
- (NSRect)fieldRect;
- (BOOL)settled;
- (void)note:(NSString *)kind text:(NSString *)text;
- (void)step:(double)dt;
- (NSSize)fittingPanel;
- (BOOL)growing;
@end

// Kinds that Bloodesk says, as opposed to what it heard or did.
static BOOL types(NSString *kind) {
    return [@[ @"done", @"error", @"ask", @"why" ] containsObject:kind];
}

@implementation DropView {
    NSPoint _grab, _origin;
    BOOL _pressed, _dragged;
    CGFloat _stir, _tint;   // how lively the drop is, and how much its rim is coloured
}

- (instancetype)initWithFrame:(NSRect)f {
    if ((self = [super initWithFrame:f])) {
        _notes = [NSMutableArray array];
        _level = 1;
        _roomW = LABEL_MAX;
        _roomH = 800;
    }
    return self;
}

- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }

- (NSRect)dropRect {
    return NSMakeRect(_left ? PAD : self.bounds.size.width - PAD - DROP_W, _top ? self.bounds.size.height - PAD - DROP_H : PAD, DROP_W, DROP_H);
}

- (void)note:(NSString *)kind text:(NSString *)text {
    if (!text.length) return;
    Note *last = _notes.lastObject;
    // Speech arrives as a growing sentence and "Thinking" is only a placeholder:
    // both are replaced in place rather than stacked.
    if (last && (([kind isEqual:@"heard"] && [last.kind isEqual:@"heard"]) || [last.kind isEqual:@"think"])) {
        last.kind = kind;
        last.text = text;
        last.wrapped = 0;
        last.shown = types(kind) ? 0 : 1e9;
    } else {
        Note *n = [Note new];
        n.kind = kind;
        n.text = text;
        n.shown = types(kind) ? 0 : 1e9;
        [_notes addObject:n];
    }
    while (_notes.count > 5) [_notes removeObjectAtIndex:0];
    self.needsDisplay = YES;
}

- (void)step:(double)dt {
    _phase += dt;
    CGFloat want = _mood == MoodListening ? 0.34 + 0.6 * _voice : _mood == MoodFailed ? 0.16 : 1;
    for (Note *n in _notes) {
        [self wrap:n];
        double all = n.lines.length;
        // Long answers type faster, so none takes more than about four seconds.
        n.shown = _still || !types(n.kind) ? all : MIN(all, n.shown + dt * MAX(70, all / 4));
        CGFloat h = [self sizeOf:n text:[self typed:n]].height;
        n.height = _still || n.height == 0 ? h : n.height + (h - n.height) * MIN(1, dt * 18);
        if (fabs(h - n.height) < 0.5) n.height = h;
    }
    _level += (want - _level) * MIN(1, dt * (_mood == MoodListening ? 14 : 5));
    _stir += (self.stirred - _stir) * MIN(1, dt * 5);
    _tint += (self.tinted - _tint) * MIN(1, dt * 8);
    self.needsDisplay = YES;
}

- (CGFloat)stirred { return _mood == MoodThinking || _mood == MoodActing ? 1 : 0; }
- (CGFloat)tinted { return _mood == MoodAsking ? 1 : _mood == MoodListening ? 0.55 : 0; }

// Nothing about the drop itself is still changing.
- (BOOL)settled {
    return fabs(_level - (_mood == MoodFailed ? 0.16 : 1)) < 0.005 && fabs(_stir - self.stirred) < 0.01 && fabs(_tint - self.tinted) < 0.01;
}

// Liquid blood. While it works, beads pull away from the drop and fall back in.
- (void)drawDrop {
    NSRect d = NSInsetRect(self.dropRect, -PAD, -PAD);
    float t = _still ? 0 : (float)_phase, w = (float)d.size.width, h = (float)d.size.height;
    float squash = _pressed && !_dragged ? 3 : 0, swell = _mood == MoodListening ? 2.5f * (float)_voice : 0;
    Blob b[40];
    int n = liquid_drop(b, w / 2, h - (float)PAD + swell - 1.4f * (float)_stir * sinf(t * 2.6f), (float)DROP_W + swell - squash, (float)DROP_H - squash * 1.4f, 5 * (float)_stir * sinf(t * 1.9f));
    for (int k = 0; k < 6 && _stir > 0.02; k++) {
        float turn = k * 1.047f + t * 1.1f + .35f * sinf(t * .9f + k * 2), far = (float)_stir * (1 + .10f * sinf(t * 1.7f + k * 4));
        b[n++] = (Blob){ w / 2 + 34 * far * cosf(turn), h / 2 + 41 * far * sinf(turn), (float)_stir * (2 + .8f * (k % 3)) };
    }
    CGFloat scale = self.window ? self.window.backingScaleFactor : 2;
    float top = h - (float)PAD - (float)DROP_H * MIN(1, (float)_level);
    LiquidLook look = { .scale = (float)scale, .phase = t, .surface = _level > 0.985 ? 0 : top, .wave = _mood == MoodListening ? .8f + 2.4f * (float)_voice : .8f, .pitch = 1.3f, .tint = (float)_tint, .edge = 5 };
    // The rim carries state without relying on motion: amber asks, pale listens.
    BOOL pale = _mood == MoodListening;
    look.rim[0] = pale ? .97f : 1; look.rim[1] = pale ? .951f : .77f; look.rim[2] = pale ? .912f : .36f;
    CGImageRef img = liquid_image(b, n, 6, d.size, 1, look);
    CGContextRef cg = NSGraphicsContext.currentContext.CGContext;
    CGContextSaveGState(cg);
    CGContextSetShadowWithColor(cg, CGSizeMake(0, -2), 7, rgb(0x14020A, 0.45).CGColor);
    CGContextDrawImage(cg, d, img);
    CGContextRestoreGState(cg);
    CGImageRelease(img);
}

// Labels are drawn 30 times a second, so a style is made once and kept. macOS can fail
// to hand out a font, which must cost the font and not the app.
static NSDictionary *text_style(NSString *kind) {
    static NSMutableDictionary<NSString *, NSDictionary *> *made;
    if (!made) made = [NSMutableDictionary dictionary];
    if (made[kind]) return made[kind];
    NSMutableParagraphStyle *para = [NSMutableParagraphStyle new];
    BOOL wraps = [@[ @"done", @"error", @"ask", @"heard", @"failed" ] containsObject:kind];
    para.lineBreakMode = wraps ? NSLineBreakByWordWrapping : NSLineBreakByTruncatingTail;
    NSColor *c = [kind isEqual:@"did"] ? rgb(0xA2A2A2, 1) : [kind isEqual:@"failed"] || [kind isEqual:@"error"] ? rgb(0xFF7A88, 1) : [kind isEqual:@"ask"] ? rgb(0xFFC45C, 1) : [kind isEqual:@"heard"] ? rgb(0xE3E1DD, 1) : rgb(0xF2F2F2, 1);
    NSFontWeight weight = [kind isEqual:@"ask"] ? NSFontWeightSemibold : NSFontWeightRegular;
    NSFont *f = [NSFont monospacedSystemFontOfSize:11.5 weight:weight];
    NSMutableDictionary *style = [NSMutableDictionary dictionary];
    style[NSFontAttributeName] = f;
    style[NSForegroundColorAttributeName] = c;
    style[NSParagraphStyleAttributeName] = para;
    if (f) made[kind] = style;
    return style;
}

static NSString *decorated(Note *n) {
    if ([n.kind isEqual:@"did"]) return [@"✓  " stringByAppendingString:n.text];
    if ([n.kind isEqual:@"failed"] || [n.kind isEqual:@"error"]) return [@"!  " stringByAppendingString:n.text];
    return n.text;
}

// A flat, square box, like the ones on blood-lang.org.
- (void)box:(NSRect)r fill:(NSColor *)fill edge:(NSColor *)edge {
    [edge setFill];
    NSRectFill(r);
    [fill setFill];
    NSRectFill(NSInsetRect(r, 1, 1));
}

// Settles every line break before typing starts, so words never jump to the
// next line halfway through. One-line kinds are cut with an ellipsis instead.
- (void)wrap:(Note *)n {
    CGFloat width = MIN(LABEL_MAX, _roomW) - 22;
    if (n.wrapped == width) return;
    n.wrapped = width;
    NSDictionary *style = text_style(n.kind);
    NSString *s = decorated(n);
    if ([style[NSParagraphStyleAttributeName] lineBreakMode] != NSLineBreakByWordWrapping) {
        NSString *cut = s;
        while (cut.length && [cut sizeWithAttributes:style].width > width) {
            s = [s substringToIndex:[s rangeOfComposedCharacterSequenceAtIndex:s.length - 1].location];
            cut = [s stringByAppendingString:@"…"];
        }
        n.lines = cut;
        return;
    }
    NSTextStorage *store = [[NSTextStorage alloc] initWithString:s attributes:style];
    NSLayoutManager *lay = [NSLayoutManager new];
    NSTextContainer *box = [[NSTextContainer alloc] initWithSize:NSMakeSize(width, 1e6)];
    box.lineFragmentPadding = 0;
    [lay addTextContainer:box];
    [store addLayoutManager:lay];
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    [lay enumerateLineFragmentsForGlyphRange:[lay glyphRangeForTextContainer:box] usingBlock:^(NSRect r, NSRect used, NSTextContainer *c, NSRange g, BOOL *stop) {
        (void)r; (void)used; (void)c; (void)stop;
        NSString *line = [s substringWithRange:[lay characterRangeForGlyphRange:g actualGlyphRange:NULL]];
        [lines addObject:[line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]];
    }];
    // Only an answer taller than the screen is ever shortened.
    NSUInteger most = (NSUInteger)MAX(3, (_roomH - 60) / 16);
    if (lines.count > most) {
        [lines removeObjectsInRange:NSMakeRange(most, lines.count - most)];
        lines[most - 1] = [lines[most - 1] stringByAppendingString:@"…"];
    }
    n.lines = [lines componentsJoinedByString:@"\n"];
}

- (NSString *)typed:(Note *)n {
    NSUInteger k = MIN((NSUInteger)n.shown, n.lines.length);
    if (k == 0 || k == n.lines.length) return k ? n.lines : @"";
    NSRange last = [n.lines rangeOfComposedCharacterSequenceAtIndex:k - 1]; // never half an emoji
    return [n.lines substringToIndex:NSMaxRange(last)];
}

- (BOOL)isAsking:(Note *)n { return [n.kind isEqual:@"ask"] && n == _notes.lastObject && n.shown >= n.lines.length; }

- (NSSize)sizeOf:(Note *)n text:(NSString *)s {
    NSSize t = [s.length ? s : @" " boundingRectWithSize:NSMakeSize(1e4, 1e5) options:NSStringDrawingUsesLineFragmentOrigin attributes:text_style(n.kind)].size;
    // The buttons arrive once the question is complete, so they never move.
    BOOL ask = [self isAsking:n];
    return NSMakeSize(MAX(ceil(t.width) + 22, ask ? 132 : 30), ceil(t.height) + 11 + (ask ? 32 : 0));
}

- (BOOL)growing {
    for (Note *n in _notes) {
        [self wrap:n];
        if (n.shown < n.lines.length || n.height != [self sizeOf:n text:n.lines].height) return YES;
    }
    return NO;
}

// The smallest panel that will hold every label once typed. Keeping it tight
// matters: the panel lies over other apps.
- (NSSize)fittingPanel {
    CGFloat w = _typingField ? FIELD_W : 0, h = 0;
    for (Note *n in _notes) {
        [self wrap:n];
        NSSize z = [self sizeOf:n text:n.lines];
        w = MAX(w, MAX(z.width, 132));
        h += z.height + 5 + ([n.kind isEqual:@"ask"] ? 32 : 0);
    }
    return NSMakeSize(PAD + DROP_W + (w > 0 ? GAP + w + 6 : PAD), MAX(DROP_H + 2 * PAD, PAD + 8 + MIN(h, _roomH) + 6));
}

- (void)drawNotes {
    _yesRect = _noRect = NSZeroRect;
    CGFloat H = self.bounds.size.height;
    NSRect d = self.dropRect;
    CGFloat edge = _left ? NSMaxX(d) + GAP : NSMinX(d) - GAP;
    CGFloat y = _top ? NSMaxY(d) - 8 : NSMinY(d) + 6;
    NSInteger age = 0;
    // The newest label sits level with the drop; older ones move away and dim.
    for (Note *n in _notes.reverseObjectEnumerator) {
        [self wrap:n];
        NSString *s = [self typed:n];
        NSDictionary *style = text_style(n.kind);
        BOOL typing = n.shown < n.lines.length, ask = _mood == MoodAsking && [self isAsking:n];
        CGFloat w = [self sizeOf:n text:s].width + (typing ? 10 : 0), h = n.height;
        if (h <= 0) continue;
        if (_top ? y - h < 0 : y + h > H) break;
        NSRect r = NSMakeRect(_left ? edge : edge - w, _top ? y - h : y, w, h);
        CGFloat alpha = MAX(0.74, 1 - 0.09 * age);
        CGContextRef cg = NSGraphicsContext.currentContext.CGContext;
        CGContextSaveGState(cg);
        CGContextSetAlpha(cg, alpha);
        CGContextBeginTransparencyLayer(cg, NULL);
        r = NSIntegralRect(r);
        [self box:r fill:rgb(0x0A0A0A, 1) edge:rgb(ask ? 0x6B4E1E : 0x2A2826, 1)];
        // A red edge on what Bloodesk itself says now.
        if (age == 0 && types(n.kind)) {
            [rgb(ask ? 0xFFC45C : 0xE8324C, 1) setFill];
            NSRectFill(NSMakeRect(_left ? NSMinX(r) : NSMaxX(r) - 2, NSMinY(r), 2, NSHeight(r)));
        }
        [NSGraphicsContext saveGraphicsState];
        NSRectClip(r);
        CGFloat tall = [self sizeOf:n text:s].height - 11 - ([self isAsking:n] ? 32 : 0);
        NSRect box = NSMakeRect(NSMinX(r) + 11, NSMaxY(r) - 5.5 - tall, w, tall);
        [s drawWithRect:box options:NSStringDrawingUsesLineFragmentOrigin attributes:style];
        if (typing) {
            NSString *line = [s componentsSeparatedByString:@"\n"].lastObject;
            [rgb(0xE8324C, 1) setFill];
            NSRectFill(NSMakeRect(NSMinX(box) + [line sizeWithAttributes:style].width + 1.5, NSMinY(box) + 1, 6, 12));
        }
        [NSGraphicsContext restoreGraphicsState];
        if (ask) {
            _yesRect = NSMakeRect(NSMinX(r) + 9, NSMinY(r) + 8, 54, 24);
            _noRect = NSMakeRect(NSMaxX(_yesRect) + 7, NSMinY(r) + 8, 54, 24);
            [self box:_yesRect fill:rgb(0xC81E37, 1) edge:rgb(0xF4475F, 1)];
            [self box:_noRect fill:rgb(0x131211, 1) edge:rgb(0x4A4643, 1)];
            NSMutableDictionary *b = [@{ NSForegroundColorAttributeName : NSColor.whiteColor } mutableCopy];
            b[NSFontAttributeName] = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightSemibold];
            for (int i = 0; i < 2; i++) {
                NSString *t = i ? @"No" : @"Yes";
                NSRect br = i ? _noRect : _yesRect;
                NSSize ts = [t sizeWithAttributes:b];
                [t drawAtPoint:NSMakePoint(NSMidX(br) - ts.width / 2, NSMidY(br) - ts.height / 2) withAttributes:b];
            }
        }
        CGContextEndTransparencyLayer(cg);
        CGContextRestoreGState(cg);
        y += (_top ? -1 : 1) * (h + 5);
        age++;
    }
}

// A dot in the drop whenever the microphone is open during a request.
- (void)drawHearing {
    CGFloat s = 7 + 5 * _voice;
    NSRect d = self.dropRect;
    [rgb(0xF7F2E8, 1) setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMidX(d) - s / 2, NSMinY(d) + 23 - s / 2, s, s)] fill];
}

- (NSRect)fieldRect {
    NSRect d = self.dropRect;
    return NSMakeRect(_left ? NSMaxX(d) + GAP : NSMinX(d) - GAP - FIELD_W, NSMidY(d) - 15, FIELD_W, 30);
}

- (void)drawField {
    [self box:self.fieldRect fill:rgb(0x0A0A0A, 1) edge:rgb(0x2A2826, 1)];
    NSMutableDictionary *mark = [@{ NSForegroundColorAttributeName : rgb(0xE8324C, 1) } mutableCopy];
    mark[NSFontAttributeName] = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
    [@"▸" drawAtPoint:NSMakePoint(NSMinX(self.fieldRect) + 9, NSMinY(self.fieldRect) + 7) withAttributes:mark];
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    [self drawDrop];
    [self drawNotes];
    if (_typingField) [self drawField];
    if (_hearing) [self drawHearing];
}

- (void)mouseDown:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    if (NSPointInRect(p, _yesRect)) { if (_onAnswer) _onAnswer(YES); return; }
    if (NSPointInRect(p, _noRect)) { if (_onAnswer) _onAnswer(NO); return; }
    if (!NSPointInRect(p, NSInsetRect(self.dropRect, -4, -4))) return;
    _grab = NSEvent.mouseLocation;
    _origin = self.window.frame.origin;
    _pressed = YES;
    _dragged = NO;
    self.needsDisplay = YES;
}

- (void)mouseDragged:(NSEvent *)e {
    (void)e;
    if (!_pressed) return;
    NSPoint m = NSEvent.mouseLocation;
    if (!_dragged && hypot(m.x - _grab.x, m.y - _grab.y) < 4) return;
    _dragged = YES;
    [self.window setFrameOrigin:NSMakePoint(_origin.x + m.x - _grab.x, _origin.y + m.y - _grab.y)];
}

- (void)mouseUp:(NSEvent *)e {
    (void)e;
    if (!_pressed) return;
    _pressed = NO;
    self.needsDisplay = YES;
    if (_dragged) { if (_onMoved) _onMoved(); }
    else if (_onClick) _onClick();
}

- (NSMenu *)menuForEvent:(NSEvent *)e {
    (void)e;
    return _onMenu ? _onMenu() : nil;
}

- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityButtonRole; }
- (NSString *)accessibilityLabel {
    NSArray *names = @[ @"idle", @"listening", @"thinking", @"working", @"waiting for your answer", @"done", @"stopped" ];
    Note *n = _notes.lastObject;
    return [NSString stringWithFormat:@"Bloodesk, %@%@%@", names[(NSUInteger)_mood], n ? @": " : @"", n ? n.text : @""];
}
- (BOOL)accessibilityPerformShowMenu {
    NSMenu *m = _onMenu ? _onMenu() : nil;
    dispatch_async(dispatch_get_main_queue(), ^{ [m popUpMenuPositioningItem:nil atLocation:self.dropRect.origin inView:self]; });
    return m != nil;
}
- (BOOL)accessibilityPerformPress { if (_onClick) _onClick(); return YES; }
@end

// Never becomes the active app, so the app the person is using stays in front
// and stays the target. It can still take typing for its own text field.
@interface DropPanel : NSPanel
@end
@implementation DropPanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

@interface Widget : NSObject <NSApplicationDelegate, NSTextFieldDelegate>
@end

@interface Widget ()
+ (BOOL)byName;
@property (atomic) SFSpeechAudioBufferRecognitionRequest *request; // the audio thread reads it
@end

static BOOL filler(NSString *s);
static BOOL ends_listening(NSString *s);

// How long the person has to be quiet before the planner may start, and before the
// request counts as finished.
static const CFTimeInterval GUESS_AFTER = 0.35, SAID_AFTER = 0.9;

@implementation Widget {
    DropPanel *_panel;
    DropView *_view;
    NSTimer *_tick;
    CFTimeInterval _last;
    AVAudioEngine *_engine;
    SFSpeechRecognizer *_recognizer;
    SFSpeechRecognitionTask *_speech;
    NSString *_heard;
    CFTimeInterval _heardAt, _quietAt;
    NSTask *_task;
    NSFileHandle *_answers;
    NSMutableData *_line;
    NSInteger _run;
    NSTextField *_field;
    BOOL _stopping, _ended;
    BOOL _session;  // listening until the person turns it off
    BOOL _resting;  // the last request is done and its conversation waits for more
    BOOL _hands;    // the microphone is on for the length of a request
    BOOL _unused;   // the conversation has had no request yet
    NSString *_guessed; // passed on early, in case nothing more is said
    CFTimeInterval _launchedAt;
    BOOL _finished; // it has nothing left to do, even if something is being said
    CFTimeInterval _calledAt; // when it was called by name alone, or clicked
    BOOL _held;     // the request is waiting for the end of what is being said
    CFTimeInterval _beganAt, _askedAt, _stirredAt;
    int _failures;
    BOOL _changing; // the person is saying a change to the request under way
    NSRunningApplication *_target; // the last app in use that is not Bloodesk
    Splash *_splash;
    CGPoint _spot;       // where the travelling drop last was
    CFTimeInterval _spotAt;
    NSInteger _pointed;  // counts rings, so an old timer never hides a new one
}

static OSStatus on_hotkey(EventHandlerCallRef h, EventRef e, void *me) {
    (void)h; (void)e;
    [(__bridge Widget *)me toggle];
    return noErr;
}

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    signal(SIGPIPE, SIG_IGN); // a request may end just as something is passed to it
    (void)n;
    _panel = [[DropPanel alloc] initWithContentRect:NSMakeRect(0, 0, 100, 112) styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
    _panel.level = NSStatusWindowLevel;
    _panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle;
    _panel.opaque = NO;
    _panel.backgroundColor = NSColor.clearColor;
    _panel.hasShadow = NO;
    _panel.hidesOnDeactivate = NO;
    _panel.becomesKeyOnlyIfNeeded = YES;
    _panel.title = @"Bloodesk";
    _view = [[DropView alloc] initWithFrame:NSMakeRect(0, 0, 100, 112)];
    _view.still = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    _panel.contentView = _view;
    __weak Widget *me = self;
    _splash = [Splash new];
    _splash.still = _view.still;
    // Clicking or scrolling moves things, so a ring would point at the wrong place.
    [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown | NSEventMaskScrollWheel handler:^(NSEvent *e) { (void)e; [me stopPointing]; }];
    _view.onClick = ^{ [me toggle]; };
    _view.onMoved = ^{ [me settle]; };
    _view.onAnswer = ^(BOOL yes) { [me answer:yes]; };
    _view.onMenu = ^{ return [me menu]; };

    NSRect s = NSScreen.mainScreen.visibleFrame;
    NSString *saved = [NSUserDefaults.standardUserDefaults stringForKey:@"drop"];
    NSPoint at = saved ? NSPointFromString(saved) : NSMakePoint(NSMaxX(s) - PAD - DROP_W, NSMinY(s) + PAD);
    [self placeDropAt:at];
    [_panel orderFrontRegardless];

    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(activated:) name:NSWorkspaceDidActivateApplicationNotification object:nil];
    [self yieldFocus];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ [self trace:@"launch"]; });

    // Nobody is there to talk to it while the Mac is locked.
    NSDistributedNotificationCenter *lock = NSDistributedNotificationCenter.defaultCenter;
    [lock addObserver:self selector:@selector(locked) name:@"com.apple.screenIsLocked" object:nil];
    [lock addObserver:self selector:@selector(unlocked) name:@"com.apple.screenIsUnlocked" object:nil];
    // Plugging in headphones stops the microphone.
    [NSNotificationCenter.defaultCenter addObserverForName:AVAudioEngineConfigurationChangeNotification object:nil queue:nil usingBlock:^(NSNotification *c) {
        (void)c;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ [me microphoneChanged]; });
    }];
    if (NSProcessInfo.processInfo.environment[@"BLOODESK_WIDGET_SESSION"]) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [me toggle]; });

    EventTypeSpec spec = { kEventClassKeyboard, kEventHotKeyPressed };
    InstallApplicationEventHandler(on_hotkey, 1, &spec, (__bridge void *)self, NULL);
    EventHotKeyRef ref;
    RegisterEventHotKey(kVK_Space, controlKey | optionKey, (EventHotKeyID){ 'BLDK', 1 }, GetApplicationEventTarget(), 0, &ref);
    [self say:@"think" text:@"Click me and speak, or press ⌃⌥Space"];
    [self clearAfter:6];
    // For testing without a microphone: BLOODESK_WIDGET_SAY is treated as heard speech.
    // BLOODESK_WIDGET_CHANGE is then said as a change, five seconds in.
    NSString *change = NSProcessInfo.processInfo.environment[@"BLOODESK_WIDGET_CHANGE"];
    if (change) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [me pause];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [me start:change]; });
    });
    // BLOODESK_WIDGET_HEAR="/a.wav;/b.wav" prints what each recording is heard as, then quits.
    NSString *files = NSProcessInfo.processInfo.environment[@"BLOODESK_WIDGET_HEAR"];
    if (files) [self hearFiles:[[files componentsSeparatedByString:@";"] mutableCopy]];
    NSString *test = NSProcessInfo.processInfo.environment[@"BLOODESK_WIDGET_SAY"];
    if (test.length) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [self start:test]; });
}

#pragma mark Which app to work in

static BOOL usable(NSRunningApplication *a) {
    return a && !a.terminated && a.processIdentifier != getpid() && a.activationPolicy == NSApplicationActivationPolicyRegular;
}

- (void)trace:(NSString *)when {
    if (NSProcessInfo.processInfo.environment[@"BLOODESK_WIDGET_TRACE"]) fprintf(stderr, "%s | target %s | front %s\n", when.UTF8String, self.target.bundleIdentifier.UTF8String, NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier.UTF8String);
}

- (void)activated:(NSNotification *)n {
    NSRunningApplication *a = n.userInfo[NSWorkspaceApplicationKey];
    if (usable(a)) _target = a;
    [self trace:@"switch"];
}

// The app in front, else the last one used, else the owner of the top window.
- (NSRunningApplication *)target {
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    if (usable(front)) return _target = front;
    if (usable(_target)) return _target;
    NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    for (NSDictionary *w in windows) {
        if ([w[(__bridge NSString *)kCGWindowLayer] intValue] != 0) continue;
        NSRunningApplication *a = [NSRunningApplication runningApplicationWithProcessIdentifier:[w[(__bridge NSString *)kCGWindowOwnerPID] intValue]];
        if (usable(a)) return _target = a;
    }
    return nil;
}

// Opening Bloodesk makes it the active app. Give the keyboard straight back.
- (void)yieldFocus {
    NSRunningApplication *a = self.target;
    if (a && NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier == getpid()) {
        [NSApp yieldActivationToApplication:a];
        [a activateFromApplication:NSRunningApplication.currentApplication options:0];
    }
}

- (void)applicationDidBecomeActive:(NSNotification *)n {
    (void)n;
    dispatch_async(dispatch_get_main_queue(), ^{ [self yieldFocus]; });
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {
    (void)app; (void)visible;
    [_panel orderFrontRegardless];
    [self yieldFocus];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ [self trace:@"reopen"]; });
    return NO;
}

#pragma mark Placement

// Puts the drop at a screen point, keeps it on screen, and lays the labels out
// towards the middle so they are never cut off.
- (void)placeDropAt:(NSPoint)p {
    NSScreen *screen = NSScreen.mainScreen;
    for (NSScreen *s in NSScreen.screens) if (NSPointInRect(p, s.frame)) screen = s;
    NSRect v = screen.visibleFrame;
    p.x = MIN(MAX(p.x, NSMinX(v) + 6), NSMaxX(v) - DROP_W - 6);
    p.y = MIN(MAX(p.y, NSMinY(v) + 6), NSMaxY(v) - DROP_H - 6);
    _view.left = p.x + DROP_W / 2 < NSMidX(v);
    _view.top = p.y + DROP_H / 2 > NSMidY(v);
    _view.roomW = (_view.left ? NSMaxX(v) - p.x - DROP_W : p.x - NSMinX(v)) - GAP - 12;
    _view.roomH = (_view.top ? p.y + DROP_H - NSMinY(v) : NSMaxY(v) - p.y) - 24;
    [self fitWithDropAt:p];
}

// Resizes the panel around its labels while the drop stays where it is.
- (void)fitWithDropAt:(NSPoint)p {
    NSSize z = _view.fittingPanel;
    CGFloat x = _view.left ? PAD : z.width - PAD - DROP_W, y = _view.top ? z.height - PAD - DROP_H : PAD;
    [_panel setFrame:NSMakeRect(p.x - x, p.y - y, z.width, z.height) display:NO];
    _view.needsDisplay = YES;
}

- (NSPoint)dropPoint {
    NSPoint o = _panel.frame.origin, d = _view.dropRect.origin;
    return NSMakePoint(o.x + d.x, o.y + d.y);
}

- (void)settle {
    NSPoint p = NSMakePoint(_panel.frame.origin.x + _view.dropRect.origin.x, _panel.frame.origin.y + _view.dropRect.origin.y);
    [self placeDropAt:p];
    p = NSMakePoint(_panel.frame.origin.x + _view.dropRect.origin.x, _panel.frame.origin.y + _view.dropRect.origin.y);
    [NSUserDefaults.standardUserDefaults setObject:NSStringFromPoint(p) forKey:@"drop"];
}

- (void)setMood:(Mood)m {
    _view.mood = m;
    // Draws only while something is moving, so an idle drop costs nothing.
    if (!_tick) {
        _last = CACurrentMediaTime();
        _tick = [NSTimer timerWithTimeInterval:1.0 / 30 target:self selector:@selector(tick) userInfo:nil repeats:YES];
        [NSRunLoop.mainRunLoop addTimer:_tick forMode:NSRunLoopCommonModes];
    }
    NSAccessibilityPostNotification(_view, NSAccessibilityTitleChangedNotification);
}

static NSString *one_line(NSString *s) {
    return [[s componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "];
}

// Lets the planner start during the pause that shows whether the person is done.
- (void)guessSoFar {
    if (!_task || !_resting) return;
    NSString *so_far = _hands ? [self meant:_heard] : _heard;
    if (!so_far.length || ends_listening(so_far) || (_unused && filler(so_far))) return;
    so_far = one_line(so_far);
    if ([so_far isEqual:_guessed]) return;
    _guessed = so_far;
    [self tell:[@"guess " stringByAppendingString:so_far]];
}

- (void)tick {
    CFTimeInterval now = CACurrentMediaTime();
    // Listening can go on for hours, so silence is not drawn: the drop comes to
    // rest a second after the last sound and wakes with the next.
    if (_view.voice > 0.1 || _view.mood != MoodListening || _view.growing) _stirredAt = now;
    if (_hands && _view.mood == MoodListening && !_heard.length && now - _stirredAt > 1) { _last = now; return; }
    [_view step:now - _last];
    _last = now;
    if (_heard.length && now - _heardAt > GUESS_AFTER) [self guessSoFar];
    if (_view.mood == MoodListening && !_hands) {
        if (_heard.length ? now - _heardAt > SAID_AFTER : now - _quietAt > 8) [self finishListening];
        return;
    }
    if (_hands && _heard.length && now - _heardAt > (_view.mood == MoodAsking ? 0.7 : SAID_AFTER)) [self passOn];
    BOOL moving = _hands || _view.mood == MoodThinking || _view.mood == MoodActing;
    if (!moving && !_view.growing && _view.settled) {
        [_tick invalidate];
        _tick = nil;
    }
}

- (void)say:(NSString *)kind text:(NSString *)text {
    NSPoint p = self.dropPoint;
    [_view note:kind text:text];
    [self fitWithDropAt:p];
}

- (void)clearNotes {
    NSPoint p = self.dropPoint;
    [_view.notes removeAllObjects];
    [self fitWithDropAt:p];
}

- (void)clearAfter:(double)seconds {
    NSInteger run = ++_run;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (run != self->_run) return;
        // Not while the person is still reading with the pointer on it.
        if (NSPointInRect(NSEvent.mouseLocation, self->_panel.frame)) { [self clearAfter:1.5]; return; }
        [self clearNotes];
        [self setMood:self->_session && self->_hands ? MoodListening : MoodIdle];
    });
}

- (void)endWith:(NSString *)kind text:(NSString *)text {
    if (_hands && !_session) [self closeMicrophone];
    if (NSProcessInfo.processInfo.environment[@"BLOODESK_WIDGET_SAY"]) fprintf(stderr, "end | %s: %s\n", kind.UTF8String, text.UTF8String);
    if (_changing) { // the change came to nothing, so the paused request stops too
        _changing = NO;
        _ended = YES;
        [_task terminate];
    }
    [self say:kind text:text];
    [self setMood:[kind isEqual:@"done"] ? MoodDone : MoodFailed];
    [self clearAfter:5 + MIN(4, text.length / 70.0) + text.length * 0.07];
    if (_session && !_engine) [self openHands];
}

- (BOOL)busy { return _task && !_resting; }

- (void)toggle {
    if (_view.mood == MoodListening && !_hands) { [self finishListening]; return; }
    if (_changing) { [self stop]; return; }
    if (self.busy) [self pause];
    else if (_session) { [self endSession]; return; }
    else _session = Widget.handsFree;
    [self listen];
}

// Ends only the listening: work under way goes on.
- (void)endSession {
    _session = NO;
    [self closeMicrophone];
    if (self.busy && !_finished) return;
    _resting = _task != nil; // so its end is not reported as a failure
    [_task terminate];
    [self clearNotes];
    [self say:@"why" text:@"Stopped listening"];
    [self setMood:MoodIdle];
    [self clearAfter:2.5];
}

static NSString *plain(NSString *s) {
    s = [s.lowercaseString stringByFoldingWithOptions:NSDiacriticInsensitiveSearch locale:nil];
    return [[s componentsSeparatedByCharactersInSet:NSCharacterSet.letterCharacterSet.invertedSet] componentsJoinedByString:@" "];
}

static BOOL ends_listening(NSString *s) {
    NSString *p = [plain(s) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    return [@[ @"stop listening", @"bloodesk stop listening", @"deja de escuchar", @"deja de escucharme", @"para de escuchar", @"ya no escuches" ] containsObject:p];
}

// Whether every word of a short remark is one of `words`.
static BOOL only(NSString *s, NSString *words) {
    NSArray *known = [words componentsSeparatedByString:@" "];
    NSUInteger n = 0;
    for (NSString *w in [plain(s) componentsSeparatedByString:@" "]) {
        if (!w.length) continue;
        if (![known containsObject:w]) return NO;
        n++;
    }
    return n > 0 && n <= 4;
}

// What was said to Bloodesk by name: the words after it, or nil if it was not called.
// The name is made up, so the usual ways it is misheard count too, the looser ones only
// after a greeting. Anything else is taken as talk between people.
static NSString *called(NSString *s) {
    NSArray *before = [@"hey hi hello ok okay so and oye hola eh ey y hoy voy soy el en a" componentsSeparatedByString:@" "];
    NSArray *names = [@"bloodesk blooddesk bloodesks blooddesks blodesk bloddesk bluedesk bloodisk blooddisk" componentsSeparatedByString:@" "];
    NSArray *loose = [@"blood bloodtest blooddes" componentsSeparatedByString:@" "];
    NSMutableArray<NSString *> *words = [NSMutableArray array];
    NSMutableArray<NSValue *> *spots = [NSMutableArray array];
    [s enumerateSubstringsInRange:NSMakeRange(0, s.length) options:NSStringEnumerationByWords usingBlock:^(NSString *w, NSRange at, NSRange around, BOOL *stop) {
        (void)around;
        [words addObject:[plain(w) stringByReplacingOccurrencesOfString:@" " withString:@""]];
        [spots addObject:[NSValue valueWithRange:at]];
        *stop = words.count == 6;
    }];
    BOOL greeted = NO;
    for (NSUInteger i = 0; i < words.count && i <= 3; i++) {
        for (NSUInteger n = 2; n >= 1; n--) {
            if (i + n > words.count) continue;
            NSString *name = [[words subarrayWithRange:NSMakeRange(i, n)] componentsJoinedByString:@""];
            if (![names containsObject:name] && !(greeted && [loose containsObject:name])) continue;
            NSString *rest = [s substringFromIndex:NSMaxRange(spots[i + n - 1].rangeValue)];
            NSMutableCharacterSet *edge = [NSCharacterSet.whitespaceAndNewlineCharacterSet mutableCopy];
            [edge addCharactersInString:@",.:;!?…"];
            return [rest stringByTrimmingCharactersInSet:edge];
        }
        if (![before containsObject:words[i]]) return nil;
        greeted = greeted || [@[ @"hey", @"oye", @"hola", @"ok", @"okay" ] containsObject:words[i]];
    }
    return nil;
}

// Of the recogniser's guesses, the first that has the name, else its best one.
static NSString *guess(SFSpeechRecognitionResult *r) {
    if (Widget.byName) for (SFTranscription *t in r.transcriptions) if (called(t.formattedString)) return t.formattedString;
    return r.bestTranscription.formattedString;
}

// Said to nobody in particular, with nothing under way to answer.
static BOOL filler(NSString *s) {
    NSArray *idle = @[ @"", @"ok", @"okay", @"yes", @"no", @"thanks", @"thank", @"you", @"stop", @"si", @"gracias", @"para", @"ya", @"vale", @"eh", @"mm", @"mmm", @"hmm", @"uh", @"um" ];
    for (NSString *w in [plain(s) componentsSeparatedByString:@" "]) if (![idle containsObject:w]) return NO;
    return YES;
}

// Holds the request under way until the person has said what to change.
- (void)pause {
    if (_hands) [self closeMicrophone]; // it opens again for the change itself
    _changing = YES;
    [self tell:@"hold"];
}

- (void)tell:(NSString *)line {
    [_answers writeData:[[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding] error:nil];
}

#pragma mark Listening

- (void)listen {
    [self hideField];
    if (!NSBundle.mainBundle.infoDictionary[@"NSSpeechRecognitionUsageDescription"]) {
        [self endWith:@"error" text:@"Listening needs Bloodesk.app. Right-click to type instead."];
        return;
    }
    [SFSpeechRecognizer requestAuthorization:^(SFSpeechRecognizerAuthorizationStatus s) {
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL mic) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (s == SFSpeechRecognizerAuthorizationStatusAuthorized && mic) {
                    if (!self->_session || self->_changing) { [self openMicrophone]; if (!self->_changing) [self prepare]; return; }
                    self->_run++;
                    [self clearNotes];
                    [self openMicrophone:YES];
                    self->_calledAt = CACurrentMediaTime(); // a click calls it too
                    if (!self->_hands) {
                        self->_session = NO;
                        [self endWith:@"error" text:[NSString stringWithFormat:@"Listening could not start in %@. Check the microphone and that Dictation is on for it.", self.language]];
                        return;
                    }
                    [self say:@"heard" text:@"Listening…"];
                    [self setMood:MoodListening];
                    [self prepare];
                    [self rehearse:@"listen"];
                }
                else { self->_session = NO; [self endWith:@"error" text:@"Allow Microphone and Speech Recognition for Bloodesk in System Settings, or right-click to type."]; }
            });
        }];
    }];
}

static BOOL hears(NSString *locale) {
    return [[SFSpeechRecognizer alloc] initWithLocale:[NSLocale localeWithLocaleIdentifier:locale]].supportsOnDeviceRecognition;
}

// A menu choice names a language, not a country: use the variant this Mac can
// recognise by itself, trying the person's own regions first.
- (NSString *)language {
    NSArray<NSString *> *mine = NSLocale.preferredLanguages;
    NSString *pick = NSProcessInfo.processInfo.environment[@"BLOODESK_WIDGET_LANGUAGE"] ?: [NSUserDefaults.standardUserDefaults stringForKey:@"language"];
    if (!pick) return mine.firstObject ?: @"en-US";
    NSString *base = [pick componentsSeparatedByString:@"-"].firstObject;
    NSArray *usual = [base isEqual:@"es"] ? @[ @"es-MX", @"es-ES", @"es-US" ] : @[ @"en-US", @"en-GB" ];
    for (NSString *l in [mine arrayByAddingObjectsFromArray:usual])
        if ([[l componentsSeparatedByString:@"-"].firstObject isEqual:base] && hears(l)) return l;
    return usual.firstObject;
}

// Why recognition failed, in words the person can act on. Nil means silence.
static NSString *speech_problem(NSError *e) {
    if (!e || ([e.domain isEqual:@"kAFAssistantErrorDomain"] && e.code == 1110)) return nil;
    if ([e.domain isEqual:@"kLSRErrorDomain"] && e.code == 201) return @"Dictation is off. Turn it on in System Settings > Keyboard.";
    return [NSString stringWithFormat:@"Speech recognition failed: %@ (%@ %ld)", e.localizedDescription, e.domain, (long)e.code];
}

// `hands` keeps it open for a whole request, where failing is not an error: the
// request goes on and the drop still takes clicks.
- (void)openMicrophone { [self openMicrophone:NO]; }

- (void)openMicrophone:(BOOL)hands {
    if (_engine || (!hands && _task && !_changing)) return;
    SFSpeechRecognizer *rec = [[SFSpeechRecognizer alloc] initWithLocale:[NSLocale localeWithLocaleIdentifier:self.language]];
    // Speech stays on this Mac. If that is not possible, do not quietly send it away.
    if (!rec.available || !rec.supportsOnDeviceRecognition) {
        if (!hands) [self endWith:@"error" text:[NSString stringWithFormat:@"On-device speech is not ready for %@. Turn on Dictation for it, or right-click to choose another language.", self.language]];
        return;
    }
    _recognizer = rec;
    _engine = [AVAudioEngine new];
    AVAudioInputNode *mic = _engine.inputNode;
    if (hands && [mic setVoiceProcessingEnabled:YES error:nil]) {
        // Takes what this Mac is playing out of what the microphone hears, so a
        // video cannot answer for the person. Leaves other sound as loud as it was.
        mic.voiceProcessingOtherAudioDuckingConfiguration = (AVAudioVoiceProcessingOtherAudioDuckingConfiguration){ .enableAdvancedDucking = NO, .duckingLevel = AVAudioVoiceProcessingOtherAudioDuckingLevelMin };
    }
    AVAudioFormat *fmt = [mic outputFormatForBus:0];
    if (fmt.sampleRate <= 0 || fmt.channelCount == 0) {
        _engine = nil;
        if (!hands) [self endWith:@"error" text:@"No microphone found."];
        return;
    }
    BOOL rehearsed = NSProcessInfo.processInfo.environment[@"BLOODESK_WIDGET_SPEAK"] != nil;
    __weak Widget *me = self;
    AVAudioFormat *mono = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:fmt.sampleRate channels:1];
    [mic installTapOnBus:0 bufferSize:1024 format:fmt block:^(AVAudioPCMBuffer *b, AVAudioTime *when) {
        (void)when;
        float *x = b.floatChannelData ? b.floatChannelData[0] : NULL, sum = 0;
        if (hands && x && fmt.channelCount > 1) { // the cleaned-up voice is in the first channel
            AVAudioPCMBuffer *one = [[AVAudioPCMBuffer alloc] initWithPCMFormat:mono frameCapacity:b.frameLength];
            one.frameLength = b.frameLength;
            for (AVAudioFrameCount i = 0; i < b.frameLength; i++) one.floatChannelData[0][i] = x[i * b.stride];
            b = one;
            x = one.floatChannelData[0];
        }
        if (!rehearsed) [me.request appendAudioPCMBuffer:b];
        for (AVAudioFrameCount i = 0; x && i < b.frameLength; i++) sum += x[i] * x[i];
        float db = 20 * log10f(sqrtf(sum / MAX(1u, b.frameLength)) + 1e-6f);
        CGFloat v = MIN(1, MAX(0, (db + 50) / 38));
        dispatch_async(dispatch_get_main_queue(), ^{ [me voice:v]; });
    }];
    NSError *err = nil;
    [_engine prepare];
    if (![_engine startAndReturnError:&err]) {
        [self closeMicrophone];
        if (!hands) [self endWith:@"error" text:@"The microphone could not start."];
        return;
    }
    _hands = _view.hearing = hands;
    _failures = 0;
    if (!hands) {
        _run++;
        [self clearNotes];
        [self say:@"heard" text:@"Listening…"];
        [self setMood:MoodListening];
    }
    [self listenAfresh];
}

// Starts on the next thing said, with the microphone already open.
- (void)listenAfresh {
    SFSpeechRecognitionTask *old = _speech;
    SFSpeechAudioBufferRecognitionRequest *was = self.request, *req = [SFSpeechAudioBufferRecognitionRequest new];
    req.requiresOnDeviceRecognition = YES;
    req.shouldReportPartialResults = YES;
    req.contextualStrings = @[ @"Bloodesk" ];
    self.request = req;
    [was endAudio];
    [old cancel];
    _heard = _guessed = nil;
    _quietAt = _heardAt = CACurrentMediaTime();
    __weak Widget *me = self;
    _speech = [_recognizer recognitionTaskWithRequest:req resultHandler:^(SFSpeechRecognitionResult *r, NSError *e) {
        NSString *text = guess(r);
        dispatch_async(dispatch_get_main_queue(), ^{
            [me heard:text from:req];
            if (e) [me speechFailed:e from:req];
        });
    }];
}

// Hands-free: something was said and then a pause. The request decides what it
// means; this only says when it began.
- (void)passOn {
    NSString *meant = [self meant:_heard];
    if (!meant.length) {
        if (NSProcessInfo.processInfo.environment[@"BLOODESK_WIDGET_SPEAK"]) fprintf(stderr, "%s\n", meant ? "called" : "ignored");
        if (_held) [self tell:@"drop"];
        _held = NO;
        [self listenAfresh];
        if (!meant) [self rehearse:@"ignored"];
        if (!meant) { if (!self.busy && [_view.notes.lastObject.kind isEqual:@"heard"]) [self clearAfter:0.5]; return; }
        _calledAt = CACurrentMediaTime();
        if (!self.busy) { [self say:@"heard" text:@"Yes?"]; [self clearAfter:8]; }
        [self rehearse:@"called"];
        return;
    }
    _calledAt = 0;
    NSString *text = [[meant componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "];
    BOOL early = _view.mood == MoodAsking && _beganAt < _askedAt + 0.3;
    if (ends_listening(text)) { [self endSession]; return; }
    [self listenAfresh];
    if (_session && (!_task || (_unused && _resting)) && filler(text)) {
        if (_held) [self tell:@"drop"];
        _held = NO;
        [self clearAfter:0.5];
        return;
    }
    if (_session && !_task) { [self start:text]; return; }
    _unused = NO;
    _resting = _finished = NO;
    _held = NO;
    if (!early) [self say:@"heard" text:text]; // else it would push the question's buttons away
    if (NSProcessInfo.processInfo.environment[@"BLOODESK_WIDGET_SAY"]) fprintf(stderr, "%s | %s\n", early ? "early" : "passed on", text.UTF8String);
    [self tell:[early ? @"early " : @"heard " stringByAppendingString:text]];
    if (_view.mood == MoodIdle || _view.mood == MoodDone || _view.mood == MoodListening) [self setMood:MoodThinking];
}

// Only what starts with its name is for Bloodesk.
+ (BOOL)byName { return NSProcessInfo.processInfo.environment[@"BLOODESK_WIDGET_NAME"] || [NSUserDefaults.standardUserDefaults boolForKey:@"byName"]; }

- (void)switchByName {
    [NSUserDefaults.standardUserDefaults setBool:!Widget.byName forKey:@"byName"];
    if (_held) [self tell:@"drop"];
    _held = NO;
    _calledAt = 0;
    if (_hands) [self listenAfresh];
}

// What an open microphone heard, if it was meant for Bloodesk, without the name.
// Nil is everything else, which is neither shown nor passed on. An answer to its
// question and a plain stop need no name, nor does what follows a click or the name
// alone. An empty string is the name alone.
- (NSString *)meant:(NSString *)text {
    if (!Widget.byName || ends_listening(text)) return text;
    NSString *rest = called(text);
    if (rest) return rest;
    if (_beganAt < _calledAt + 8) return text;
    if (_view.mood == MoodAsking && only(text, @"yes yeah yep sure ok okay go ahead do it no nope nah don t si claro vale dale adelante hazlo confirmo acepto por favor please gracias")) return text;
    if (self.busy && !only(text, @"no") && only(text, @"no blood stop cancel para parate detente alto basta cancela")) return text;
    return nil;
}

+ (BOOL)handsFree { return ![NSUserDefaults.standardUserDefaults boolForKey:@"clickToTalk"]; }

- (void)switchHandsFree {
    BOOL on = Widget.handsFree;
    [NSUserDefaults.standardUserDefaults setBool:on forKey:@"clickToTalk"];
    if (on && _session) [self endSession];
    else if (on && _hands) [self closeMicrophone];
    else if (!on && self.busy && !_changing) [self openHands];
}

// Only with permissions already given: a request is no time for a new prompt.
- (void)openHands {
    // A test that brings its own words must not hear the room.
    NSDictionary *env = NSProcessInfo.processInfo.environment;
    if (env[@"BLOODESK_WIDGET_SAY"] && !env[@"BLOODESK_WIDGET_SPEAK"]) return;
    if (!Widget.handsFree || !NSBundle.mainBundle.infoDictionary[@"NSSpeechRecognitionUsageDescription"]) return;
    if (SFSpeechRecognizer.authorizationStatus != SFSpeechRecognizerAuthorizationStatusAuthorized) return;
    if ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio] != AVAuthorizationStatusAuthorized) return;
    [self openMicrophone:YES];
}

- (void)voice:(CGFloat)v {
    if (_hands || _view.mood == MoodListening) _view.voice += (v - _view.voice) * 0.5;
}

- (void)heard:(NSString *)text from:(SFSpeechAudioBufferRecognitionRequest *)req {
    if (req != self.request || !text.length || [text isEqual:_heard]) return;
    if (!_heard) _beganAt = CACurrentMediaTime();
    _heard = text;
    _heardAt = CACurrentMediaTime();
    _failures = 0;
    if (!_hands) { [self say:@"heard" text:text]; return; }
    text = [self meant:text];
    if (!text.length) return;
    if (!self.busy) { // show it growing, as nothing else is being shown
        _run++;
        if (![_view.notes.lastObject.kind isEqual:@"heard"]) [self clearNotes];
        [self say:@"heard" text:text];
    }
    // Hold the next step until it is clear what was said. A question waits anyway.
    if (!_held && _view.mood != MoodAsking) {
        _held = YES;
        [self tell:@"hold"];
    }
}

// Words already heard still count, so a late error does not discard them.
- (void)speechFailed:(NSError *)e from:(SFSpeechAudioBufferRecognitionRequest *)req {
    if (req != self.request || _heard.length) return;
    NSString *why = speech_problem(e);
    if (_hands) { // silence ends a recognition now and then; just start the next
        if (!why && CACurrentMediaTime() - _quietAt > 2) _failures = 0;
        if (++_failures > (why ? 3 : 60)) {
            BOOL was = _session;
            _session = NO;
            [self closeMicrophone];
            if (was && !self.busy) [self endWith:@"error" text:why ?: @"Listening stopped by itself. Click to start again."];
            return;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), dispatch_get_main_queue(), ^{
            if (self->_hands && req == self.request && !self->_heard.length) [self listenAfresh];
        });
        return;
    }
    if (!why) return;
    [self closeMicrophone];
    [self endWith:@"error" text:why];
}

- (void)locked {
    if (_session && _hands) [self closeMicrophone];
}

- (void)unlocked {
    if (_session && !_engine && !_changing) [self openHands];
}

- (void)microphoneChanged {
    if (!_hands || _engine.running) return;
    [self closeMicrophone];
    [self openHands];
}

- (void)closeMicrophone {
    if (_engine) {
        [_engine.inputNode removeTapOnBus:0];
        [_engine stop];
    }
    if (_held) [self tell:@"drop"];
    _held = _hands = _view.hearing = NO;
    [self.request endAudio];
    [_speech cancel];
    _engine = nil;
    self.request = nil;
    _speech = nil;
    _view.voice = 0;
    _view.needsDisplay = YES;
}

- (void)finishListening {
    NSString *text = _heard;
    [self closeMicrophone];
    if (text.length) [self start:text];
    else [self endWith:@"error" text:_changing ? @"Stopped." : @"I did not hear anything."];
}

#pragma mark Running a request

- (void)start:(NSString *)text {
    BOOL change = _changing && _task;
    _changing = NO; // if the request ended meanwhile, this is a new one
    if (change) {
        [self clearNotes];
        [self say:@"heard" text:text];
        [self tell:[@"go " stringByAppendingString:[[text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "]]];
        [self setMood:MoodThinking];
        [self openHands];
        return;
    }
    NSString *only = NSProcessInfo.processInfo.environment[@"BLOODESK_WIDGET_ONLY"];
    if (_task && _resting && (!only || [self.target.bundleIdentifier isEqual:only])) { // the same conversation goes on
        _resting = _finished = _unused = NO;
        _run++;
        [self clearNotes];
        [self say:@"heard" text:text];
        [self tell:[@"go " stringByAppendingString:[[text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "]]];
        [self setMood:MoodThinking];
        return;
    }
    if (_task) return;
    [self stopPointing];
    NSRunningApplication *front = self.target;
    _run++;
    [self clearNotes];
    [self say:@"heard" text:text];
    if (!front) { [self endWith:@"error" text:@"Open the app you want to use first."]; return; }
    // A test must never run in whatever app happens to be in front.
    if (only && ![front.bundleIdentifier isEqual:only]) { [self endWith:@"error" text:@"Test skipped: another app is in front."]; return; }
    if (!AXIsProcessTrusted()) {
        AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef) @{ (__bridge NSString *)kAXTrustedCheckOptionPrompt : @YES });
        [self endWith:@"error" text:@"Turn on Accessibility for Bloodesk in System Settings, then ask again."];
        return;
    }
    // Seeing the app is optional, so ask once per build and carry on without it.
    if (!CGPreflightScreenCaptureAccess()) {
        NSString *build = [[NSFileManager.defaultManager attributesOfItemAtPath:NSBundle.mainBundle.executablePath error:nil].fileModificationDate description] ?: @"";
        if (![[NSUserDefaults.standardUserDefaults stringForKey:@"askedToSee"] isEqual:build]) {
            [NSUserDefaults.standardUserDefaults setObject:build forKey:@"askedToSee"];
            CGRequestScreenCaptureAccess();
            [self endWith:@"error" text:@"Allow Screen Recording for Bloodesk so it can see this app, then ask again. Without it, Bloodesk uses labels only."];
            return;
        }
    }
    if (![self launch:@[ _session ? @"--stay" : @"--events", @"--pid", @(front.processIdentifier).stringValue, @"do", text ]]) { [self endWith:@"error" text:@"Bloodesk could not start."]; return; }
    [self setMood:MoodThinking];
    [self openHands];
}

// Has the planner up and waiting before there is anything to ask it. Asks for no
// permissions and says nothing if it cannot: the request itself will.
- (void)prepare {
    if (_task || !AXIsProcessTrusted() || !CGPreflightScreenCaptureAccess()) return;
    NSRunningApplication *front = self.target;
    NSString *only = NSProcessInfo.processInfo.environment[@"BLOODESK_WIDGET_ONLY"];
    if (!front || (only && ![front.bundleIdentifier isEqual:only])) return;
    if ([self launch:@[ @"--stay", @"--pid", @(front.processIdentifier).stringValue, @"ready" ]]) _resting = _unused = YES;
}

- (BOOL)launch:(NSArray<NSString *> *)arguments {
    char path[4096];
    uint32_t cap = sizeof path;
    if (_NSGetExecutablePath(path, &cap) != 0) return NO;
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:@(path)];
    t.arguments = arguments;
    // Apps opened from Finder get a bare PATH, which would hide `claude`.
    NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
    env[@"PATH"] = Widget.path;
    NSString *planner = [NSUserDefaults.standardUserDefaults stringForKey:@"agent"];
    if (planner) env[@"BLOODESK_AGENT"] = planner;
    if (Widget.careful && !env[@"BLOODESK_MODEL"]) env[@"BLOODESK_MODEL"] = @"opus";
    t.environment = env;
    NSPipe *out = [NSPipe pipe], *in = [NSPipe pipe];
    t.standardOutput = out;
    t.standardInput = in;
    t.standardError = NSFileHandle.fileHandleWithNullDevice;
    _answers = in.fileHandleForWriting;
    _line = [NSMutableData data];
    _stopping = _ended = _resting = _finished = _unused = NO;
    _guessed = nil;
    _launchedAt = CACurrentMediaTime();
    __weak Widget *me = self;
    out.fileHandleForReading.readabilityHandler = ^(NSFileHandle *h) {
        NSData *d = h.availableData;
        if (!d.length) h.readabilityHandler = nil;
        dispatch_async(dispatch_get_main_queue(), ^{ d.length ? [me read:d from:t] : [me closed:t]; });
    };
    NSError *err = nil;
    if (![t launchAndReturnError:&err]) return NO;
    _task = t;
    return YES;
}

- (void)read:(NSData *)d from:(NSTask *)t {
    if (t != _task) return;
    [_line appendData:d];
    for (;;) {
        NSRange nl = [_line rangeOfData:[NSData dataWithBytes:"\n" length:1] options:0 range:NSMakeRange(0, _line.length)];
        if (nl.location == NSNotFound) return;
        NSString *s = [[NSString alloc] initWithData:[_line subdataWithRange:NSMakeRange(0, nl.location)] encoding:NSUTF8StringEncoding];
        [_line replaceBytesInRange:NSMakeRange(0, nl.location + 1) withBytes:NULL length:0];
        NSRange tab = [s rangeOfString:@"\t"];
        if (s && tab.location != NSNotFound) [self event:[s substringToIndex:tab.location] text:[s substringFromIndex:tab.location + 1]];
    }
}

- (void)hearFiles:(NSMutableArray<NSString *> *)files {
    if (!files.count) { [NSApp terminate:nil]; return; }
    NSString *file = files[0];
    [files removeObjectAtIndex:0];
    if (!_recognizer) _recognizer = [[SFSpeechRecognizer alloc] initWithLocale:[NSLocale localeWithLocaleIdentifier:self.language]];
    SFSpeechURLRecognitionRequest *req = [[SFSpeechURLRecognitionRequest alloc] initWithURL:[NSURL fileURLWithPath:file]];
    req.requiresOnDeviceRecognition = YES;
    req.shouldReportPartialResults = NO;
    req.contextualStrings = @[ @"Bloodesk" ];
    _speech = [_recognizer recognitionTaskWithRequest:req resultHandler:^(SFSpeechRecognitionResult *r, NSError *e) {
        if (!e && !r.isFinal) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            fprintf(stderr, "%s | %s\n", file.lastPathComponent.UTF8String, e ? e.localizedDescription.UTF8String : guess(r).UTF8String);
            NSString *to = called(guess(r));
            if (Widget.byName && !e) fprintf(stderr, "    %s%s\n", to ? "for Bloodesk: " : "ignored", to ? to.UTF8String : "");
            [self hearFiles:files];
        });
    }];
}

// For testing: BLOODESK_WIDGET_SPEAK="ask=/a.wav;did=/b.wav" plays each file into
// the recogniser, instead of the microphone, the first time that event arrives.
- (void)rehearse:(NSString *)when {
    static NSMutableSet *used;
    if (!used) used = [NSMutableSet set];
    for (NSString *part in [NSProcessInfo.processInfo.environment[@"BLOODESK_WIDGET_SPEAK"] componentsSeparatedByString:@";"]) {
        NSArray *p = [part componentsSeparatedByString:@"="];
        if (p.count != 2 || ![p[0] isEqual:when] || [used containsObject:part]) continue;
        [used addObject:part];
        AVAudioFile *f = [[AVAudioFile alloc] initForReading:[NSURL fileURLWithPath:p[1]] error:nil];
        if (!f) { fprintf(stderr, "no such recording: %s\n", [p[1] UTF8String]); return; }
        __weak Widget *me = self;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            usleep(600000);
            for (;;) {
                AVAudioPCMBuffer *b = [[AVAudioPCMBuffer alloc] initWithPCMFormat:f.processingFormat frameCapacity:2048];
                if (![f readIntoBuffer:b error:nil] || !b.frameLength) break;
                [me.request appendAudioPCMBuffer:b];
                usleep((useconds_t)(1e6 * b.frameLength / f.processingFormat.sampleRate));
            }
        });
        return;
    }
}

#pragma mark Drawing over the app

- (void)stopPointing { [_splash hideRing]; }

// Where the next journey starts: where the last one ended, or the drop itself.
- (CGPoint)setOut {
    if (CACurrentMediaTime() - _spotAt < 4) return _spot;
    NSPoint p = self.dropPoint;
    return CGPointMake(p.x + DROP_W / 2, NSMaxY(NSScreen.screens.firstObject.frame) - p.y - DROP_H / 2);
}

// "x y x y ms steady" follows the real pointer.
- (void)follow:(NSArray<NSString *> *)n {
    if (n.count != 6) return;
    [_splash hideRing];
    _spot = CGPointMake(n[2].doubleValue, n[3].doubleValue);
    _spotAt = CACurrentMediaTime();
    [_splash flyFrom:CGPointMake(n[0].doubleValue, n[1].doubleValue) to:_spot seconds:n[4].doubleValue / 1000 steady:n[5].intValue == 1];
}

// "x y" goes to something pressed without the pointer.
- (void)reach:(NSArray<NSString *> *)n {
    if (n.count != 2) return;
    [_splash hideRing];
    CGPoint from = self.setOut;
    _spot = CGPointMake(n[0].doubleValue, n[1].doubleValue);
    _spotAt = CACurrentMediaTime();
    [_splash flyFrom:from to:_spot seconds:MIN(0.4, 0.16 + hypot(_spot.x - from.x, _spot.y - from.y) / 4000) steady:NO];
}

// "x y w h words" points something out.
- (void)point:(NSString *)text {
    NSArray<NSString *> *n = [text componentsSeparatedByString:@" "];
    if (n.count < 4) return;
    CGRect r = CGRectMake(n[0].doubleValue, n[1].doubleValue, n[2].doubleValue, n[3].doubleValue);
    CGPoint from = self.setOut;
    _spot = CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r));
    _spotAt = CACurrentMediaTime();
    [_splash ring:r text:[[n subarrayWithRange:NSMakeRange(4, n.count - 4)] componentsJoinedByString:@" "] from:from];
    _pointed++;
}

- (void)event:(NSString *)kind text:(NSString *)text {
    if ([kind isEqual:@"move"]) { [self follow:[text componentsSeparatedByString:@" "]]; return; }
    if ([kind isEqual:@"reach"]) { [self reach:[text componentsSeparatedByString:@" "]]; return; }
    if ([kind isEqual:@"show"]) {
        if (NSProcessInfo.processInfo.environment[@"BLOODESK_WIDGET_SAY"]) fprintf(stderr, "show | %s\n", text.UTF8String);
        if (!_ended) [self point:text];
        return;
    }
    if ([kind isEqual:@"did"]) [self rehearse:@"did"];
    if (NSProcessInfo.processInfo.environment[@"BLOODESK_WIDGET_SAY"]) fprintf(stderr, "%s | %s\n", kind.UTF8String, text.UTF8String);
    if ([kind isEqual:@"time"] || _ended) return;
    if (_changing) { // do not talk over the person
        if ([kind isEqual:@"done"] || [kind isEqual:@"error"]) _ended = YES;
        return;
    }
    if ([kind isEqual:@"rest"]) {
        if (!_session) { _ended = YES; [_task terminate]; }
        // Something said meanwhile is already on its way to the next request.
        else _resting = !_held;
        _finished = YES;
        [self endWith:@"done" text:text];
        NSInteger ring = _pointed;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (ring == self->_pointed) [self stopPointing]; });
        [self rehearse:@"rest"];
        return;
    }
    if (_resting && [kind isEqual:@"done"]) { _ended = YES; return; } // it waited long enough
    _resting = _finished = NO;
    if ([kind isEqual:@"paused"]) {
        [self say:@"why" text:text];
        [self setMood:MoodIdle];
        return;
    }
    if ([kind isEqual:@"done"] || [kind isEqual:@"error"]) {
        _ended = YES;
        if ([kind isEqual:@"error"]) [self stopPointing];
        // The last ring stays long enough to read the answer beside it.
        NSInteger ring = _pointed;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (ring == self->_pointed) [self stopPointing]; });
        [self endWith:kind text:text];
        // It should close by itself. If not, it must not block the next request.
        NSTask *t = _task;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (t.running) [t terminate]; });
        return;
    }
    if ([kind isEqual:@"answered"]) { // by voice, so the question is still showing
        [self dropQuestion];
        [self say:@"why" text:text];
        [self setMood:MoodActing];
        return;
    }
    if ([kind isEqual:@"ask"]) { _askedAt = CACurrentMediaTime(); [self rehearse:@"ask"]; }
    [self say:kind text:text];
    [self setMood:[kind isEqual:@"think"] ? MoodThinking : [kind isEqual:@"ask"] ? MoodAsking : MoodActing];
}

- (void)closed:(NSTask *)t {
    if (t != _task) return;
    _task = nil;
    _answers = nil;
    BOOL rested = _resting;
    _resting = NO;
    if (rested) {
        // It waits ten minutes. One that ends at once would only do so again.
        if (_session && CACurrentMediaTime() - _launchedAt > 60) [self prepare];
        return;
    }
    static BOOL again;
    NSString *next = NSProcessInfo.processInfo.environment[@"BLOODESK_WIDGET_NEXT"]; // for testing: a second request
    if (next && !again) {
        again = YES;
        fprintf(stderr, "closed | ready for the next request\n");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [self start:next]; });
    }
    if (_changing) return; // what is being said becomes a new request
    if (!_ended) [self endWith:@"error" text:_stopping ? @"Stopped." : @"Bloodesk ended unexpectedly."];
}

- (void)dropQuestion {
    for (Note *n in _view.notes.copy) if ([n.kind isEqual:@"ask"]) [_view.notes removeObject:n];
}

- (void)answer:(BOOL)yes {
    if (_view.mood != MoodAsking) return;
    if (NSProcessInfo.processInfo.environment[@"BLOODESK_WIDGET_SAY"]) {
        NSEvent *e = NSApp.currentEvent;
        fprintf(stderr, "answer | %s, from event type %ld sent by process %lld\n", yes ? "yes" : "no", (long)e.type, e.CGEvent ? CGEventGetIntegerValueField(e.CGEvent, kCGEventSourceUnixProcessID) : -1);
    }
    [self tell:yes ? @"y" : @"n"];
    [self dropQuestion];
    [self say:@"why" text:yes ? @"You said yes" : @"You said no"];
    [self setMood:MoodActing];
}

- (void)stop {
    _stopping = YES;
    [self stopPointing];
    [self closeMicrophone];
    [self hideField];
    if (_changing) { [self endWith:@"error" text:@"Stopped."]; return; }
    [_task terminate];
}

#pragma mark Typing and menu

- (void)showField {
    if (_engine && !_hands) return;
    if (self.busy && !_changing) [self pause];
    [self clearNotes];
    _run++;
    [self hideField];
    if (!_changing) [self prepare];
    NSPoint at = self.dropPoint;
    _view.typingField = YES;
    [self fitWithDropAt:at];
    NSRect box = _view.fieldRect;
    NSFont *mono = [NSFont monospacedSystemFontOfSize:12.5 weight:NSFontWeightRegular] ?: [NSFont systemFontOfSize:12.5];
    _field = [[NSTextField alloc] initWithFrame:NSMakeRect(NSMinX(box) + 24, NSMinY(box) + 6, NSWidth(box) - 32, 18)];
    _field.placeholderAttributedString = [[NSAttributedString alloc] initWithString:_changing ? @"what should I change?" : @"what should I do?" attributes:mono ? @{ NSFontAttributeName : mono, NSForegroundColorAttributeName : rgb(0x8A8784, 1) } : nil];
    _field.bordered = NO;
    _field.drawsBackground = NO;
    _field.focusRingType = NSFocusRingTypeNone;
    _field.textColor = rgb(0xF2F2F2, 1);
    _field.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    _field.cell.scrollable = YES;
    _field.font = mono;
    _field.delegate = self;
    _field.target = self;
    _field.action = @selector(typed);
    [_view addSubview:_field];
    [_panel makeKeyAndOrderFront:nil];
    [_panel makeFirstResponder:_field];
    _view.needsDisplay = YES;
}

- (void)hideField {
    [_field removeFromSuperview];
    _field = nil;
    if (_view.typingField) {
        NSPoint at = self.dropPoint;
        _view.typingField = NO;
        [self fitWithDropAt:at];
    }
    [_panel resignKeyWindow];
}

- (void)typed {
    NSString *t = [_field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!_field || !t.length) return;
    [self hideField];
    [self start:t];
}

- (BOOL)control:(NSControl *)c textView:(NSTextView *)v doCommandBySelector:(SEL)s {
    (void)c; (void)v;
    if (s != @selector(cancelOperation:)) return NO;
    if (_changing) [self stop];
    else [self hideField];
    return YES;
}

- (void)pickLanguage:(NSMenuItem *)i {
    if (i.representedObject) [NSUserDefaults.standardUserDefaults setObject:i.representedObject forKey:@"language"];
    else [NSUserDefaults.standardUserDefaults removeObjectForKey:@"language"];
}

#pragma mark Who plans

+ (NSString *)path {
    NSString *home = NSHomeDirectory();
    return [NSString stringWithFormat:@"/opt/homebrew/bin:/usr/local/bin:%@/.local/bin:%@/.opencode/bin:%@/.bun/bin:%@", home, home, home, NSProcessInfo.processInfo.environment[@"PATH"] ?: @"/usr/bin:/bin"];
}

// Agents known to speak ACP that are on this Mac: name, then command.
+ (NSArray<NSArray<NSString *> *> *)agents {
    NSArray *known = @[
        @[ @"Gemini CLI", @"gemini --acp" ], @[ @"OpenCode", @"opencode acp" ], @[ @"GitHub Copilot", @"copilot --acp --stdio" ],
        @[ @"Codex", @"codex-acp" ], @[ @"Goose", @"goose acp" ], @[ @"Kimi", @"kimi acp" ], @[ @"Auggie", @"auggie --acp" ],
        @[ @"Junie", @"junie --acp true" ], @[ @"Kiro", @"kiro-cli acp" ], @[ @"Hermes", @"hermes acp" ], @[ @"Grok", @"grok agent stdio" ],
    ];
    NSMutableArray *here = [NSMutableArray array];
    for (NSArray<NSString *> *a in known) {
        NSString *tool = [a[1] componentsSeparatedByString:@" "][0];
        for (NSString *dir in [Widget.path componentsSeparatedByString:@":"]) {
            if (![NSFileManager.defaultManager isExecutableFileAtPath:[dir stringByAppendingPathComponent:tool]]) continue;
            [here addObject:a];
            break;
        }
    }
    return here;
}

- (void)planWith:(NSString *)command named:(NSString *)name {
    if (self.busy) return;
    [NSUserDefaults.standardUserDefaults setBool:command && !command.length forKey:@"careful"];
    if (command.length) [NSUserDefaults.standardUserDefaults setObject:command forKey:@"agent"];
    else [NSUserDefaults.standardUserDefaults removeObjectForKey:@"agent"];
    [_task terminate]; // the finished conversation was with the old one
    _task = nil;
    _answers = nil;
    _resting = NO;
    [self clearNotes];
    [self say:@"why" text:[NSString stringWithFormat:@"%@ plans from now on", name]];
    [self clearAfter:4];
    if (_session) [self prepare];
}

- (void)pickAgent:(NSMenuItem *)i { [self planWith:i.representedObject named:i.title]; }

+ (BOOL)careful { return [NSUserDefaults.standardUserDefaults boolForKey:@"careful"]; }

- (void)typeAgent {
    NSAlert *a = [NSAlert new];
    a.messageText = @"Which agent should plan?";
    a.informativeText = @"Type the command that starts it as an ACP agent, such as “opencode acp”. What you say, the target app's text and its pictures will go to that agent.";
    [a addButtonWithTitle:@"Use It"];
    [a addButtonWithTitle:@"Cancel"];
    NSTextField *f = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)];
    f.stringValue = [NSUserDefaults.standardUserDefaults stringForKey:@"agent"] ?: @"";
    a.accessoryView = f;
    a.window.initialFirstResponder = f;
    NSRunningApplication *front = self.target;
    [NSApp activate];
    BOOL use = [a runModal] == NSAlertFirstButtonReturn;
    [front activateWithOptions:0];
    NSString *t = [f.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (use && t.length) [self planWith:t named:[NSString stringWithFormat:@"“%@”", t]];
}

- (NSMenu *)agentMenu {
    NSMenu *m = [NSMenu new];
    m.autoenablesItems = NO;
    NSString *now = [NSUserDefaults.standardUserDefaults stringForKey:@"agent"];
    if (!now && Widget.careful) now = @""; // no other agent, but Claude's bigger model
    NSMutableArray *all = [@[ @[ @"Claude Code" ], @[ @"Claude Code With Opus (Slower)", @"" ] ] mutableCopy];
    [all addObjectsFromArray:Widget.agents];
    BOOL listed = now == nil;
    for (NSArray *a in all) if (a.count > 1 && [now isEqual:a[1]]) listed = YES;
    if (!listed) [all addObject:@[ now, now ]];
    for (NSArray *a in all) {
        NSMenuItem *i = [m addItemWithTitle:a[0] action:@selector(pickAgent:) keyEquivalent:@""];
        i.target = self;
        i.representedObject = a.count > 1 ? a[1] : nil;
        i.state = (a.count > 1 ? [now isEqual:a[1]] : now == nil) ? NSControlStateValueOn : NSControlStateValueOff;
        i.enabled = !self.busy;
    }
    [m addItem:NSMenuItem.separatorItem];
    NSMenuItem *i = [m addItemWithTitle:@"Other ACP Agent…" action:@selector(typeAgent) keyEquivalent:@""];
    i.target = self;
    i.enabled = !self.busy;
    return m;
}

- (NSMenu *)menu {
    NSMenu *m = [NSMenu new];
    m.autoenablesItems = NO;
    NSMenuItem *i;
    if (self.busy) {
        i = [m addItemWithTitle:@"Stop" action:@selector(stop) keyEquivalent:@""];
        i.target = self;
    }
    i = [m addItemWithTitle:self.busy ? @"Say a Change" : _session ? @"Stop Listening" : @"Listen" action:@selector(toggle) keyEquivalent:@""];
    i.target = self;
    i.enabled = !_changing;
    if (self.busy && _session) [m addItemWithTitle:@"Stop Listening" action:@selector(endSession) keyEquivalent:@""].target = self;
    i = [m addItemWithTitle:self.busy ? @"Type a Change…" : @"Type a Request…" action:@selector(showField) keyEquivalent:@""];
    i.target = self;
    i.enabled = !_changing && (!_engine || _hands);
    NSMenu *lang = [NSMenu new];
    NSString *now = [NSUserDefaults.standardUserDefaults stringForKey:@"language"];
    for (NSArray *l in @[ @[ @"Same as Mac" ], @[ @"English", @"en" ], @[ @"Español", @"es" ] ]) {
        NSMenuItem *li = [lang addItemWithTitle:l[0] action:@selector(pickLanguage:) keyEquivalent:@""];
        li.target = self;
        li.representedObject = l.count > 1 ? l[1] : nil;
        li.state = (l.count > 1 ? [now hasPrefix:l[1]] : now == nil) ? NSControlStateValueOn : NSControlStateValueOff;
    }
    i = [m addItemWithTitle:@"Keep Listening" action:@selector(switchHandsFree) keyEquivalent:@""];
    i.target = self;
    i.state = Widget.handsFree ? NSControlStateValueOn : NSControlStateValueOff;
    i = [m addItemWithTitle:@"Only When Called “Bloodesk”" action:@selector(switchByName) keyEquivalent:@""];
    i.target = self;
    i.state = Widget.byName ? NSControlStateValueOn : NSControlStateValueOff;
    i.enabled = Widget.handsFree;
    [m addItemWithTitle:@"Listen In" action:nil keyEquivalent:@""].submenu = lang;
    [m addItemWithTitle:@"Plan With" action:nil keyEquivalent:@""].submenu = self.agentMenu;
    [m addItem:NSMenuItem.separatorItem];
    i = [m addItemWithTitle:@"Quit Bloodesk" action:@selector(terminate:) keyEquivalent:@""];
    i.target = NSApp;
    return m;
}

- (void)applicationWillTerminate:(NSNotification *)n {
    (void)n;
    [self closeMicrophone];
    [_task terminate];
}
@end

int32_t bloodesk_in_bundle(void) { return [NSBundle.mainBundle.bundlePath hasSuffix:@".app"] ? 1 : 0; }

int32_t bloodesk_widget_run(void) {
    if (!NSThread.isMainThread) return -1;
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        app.activationPolicy = NSApplicationActivationPolicyAccessory;
        static Widget *w;
        w = [Widget new];
        app.delegate = w;
        [app run];
    }
    return 0;
}

// Draws a view over a half light, half dark backdrop.
static NSBitmapImageRep *blank_shot(NSSize canvas, CGFloat scale, void (^draw)(void)) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)(canvas.width * scale) pixelsHigh:(NSInteger)(canvas.height * scale) bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    rep.size = canvas;
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    [rgb(0xF3F1EE, 1) setFill];
    NSRectFill(NSMakeRect(0, 0, canvas.width, canvas.height));
    [rgb(0x23262B, 1) setFill];
    NSRectFill(NSMakeRect(0, 0, canvas.width, canvas.height / 2));
    draw();
    [NSGraphicsContext restoreGraphicsState];
    return rep;
}

static NSBitmapImageRep *draw_shot(DropView *v, NSSize canvas, CGFloat scale) {
    return blank_shot(canvas, scale, ^{ [v drawRect:v.bounds]; });
}

#define LONG_ANSWER @"The picture shows a small harbour at dusk. Four fishing boats, two red and two blue, are tied to a wooden pier, and their lamps are already lit. Behind them a row of white houses climbs a green hill, with a stone lighthouse at the top. The sky fades from orange near the water to deep violet, and the whole scene is reflected in the calm sea. A person in a yellow raincoat is walking a dog along the pier."

// Draws each state to a PNG, and one whole request to typing.gif.
int32_t bloodesk_widget_shots(const uint8_t *dir, size_t len) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSString *d = [[NSString alloc] initWithBytes:dir length:len encoding:NSUTF8StringEncoding];
        NSArray *said = @[ @"heard", @"Write a haiku about wind and make it bold" ];
        NSArray *states = @[
            @[ @"idle", @(MoodIdle), @[] ],
            @[ @"listening", @(MoodListening), @[ said ] ],
            @[ @"thinking", @(MoodThinking), @[ said, @[ @"think", @"Thinking" ] ] ],
            @[ @"acting", @(MoodActing), @[ @[ @"why", @"Put the cursor in the page" ], @[ @"did", @"clicked \"Untitled\"" ], @[ @"why", @"Select everything to format it" ], @[ @"did", @"pressed cmd+a" ], @[ @"why", @"Make the poem bold" ] ] ],
            @[ @"asking", @(MoodAsking), @[ @[ @"why", @"The message is ready" ], @[ @"ask", @"Press \"Send\"?" ] ] ],
            @[ @"done", @(MoodDone), @[ @[ @"did", @"pressed \"Bold\"" ], @[ @"done", @"Your haiku is on the page, all in bold." ] ] ],
            @[ @"failed", @(MoodFailed), @[ @[ @"did", @"pressed \"Bold\"" ], @[ @"error", @"You took over, so Bloodesk stopped." ] ] ],
            @[ @"topleft", @(MoodActing), @[ @[ @"did", @"pressed cmd+a" ], @[ @"why", @"Make the poem bold" ] ] ],
            @[ @"long", @(MoodDone), @[ @[ @"heard", @"Describe what is in the picture" ], @[ @"done", LONG_ANSWER ] ] ],
            @[ @"longtopleft", @(MoodDone), @[ @[ @"heard", @"Describe what is in the picture" ], @[ @"done", LONG_ANSWER ] ] ],
            @[ @"typing", @(MoodDone), @[ @[ @"heard", @"Describe what is in the picture" ], @[ @"done", LONG_ANSWER ] ] ],
            @[ @"narrow", @(MoodAsking), @[ @[ @"did", @"clicked \"A label that is far too long for the room there is\"" ], @[ @"ask", @"Type this into \"Message\"? Hello Ana, the report is ready 🙂 and I will bring it tomorrow." ] ] ],
        ];
        for (NSArray *s in states) {
            DropView *v = [[DropView alloc] initWithFrame:NSZeroRect];
            v.mood = [s[1] integerValue];
            v.voice = 0.5;
            v.left = v.top = [s[0] hasSuffix:@"topleft"];
            v.hearing = v.mood == MoodThinking || v.mood == MoodActing || v.mood == MoodAsking;
            if ([s[0] isEqual:@"narrow"]) v.roomW = 200;
            for (NSArray *n in s[2]) [v note:n[0] text:n[1]];
            for (int i = 0; i < ([s[0] isEqual:@"typing"] ? 48 : 200); i++) [v step:1 / 30.0];
            v.frameSize = v.fittingPanel;
            NSBitmapImageRep *rep = draw_shot(v, v.bounds.size, 2);
            NSString *f = [d stringByAppendingPathComponent:[s[0] stringByAppendingString:@".png"]];
            if (![[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:f atomically:YES]) return -1;
        }

        // The travelling drop, then a ring around a button.
        NSSize table = NSMakeSize(640, 360);
        Splash *sp = [Splash new];
        [sp flyFrom:CGPointMake(600, 320) to:CGPointMake(130, 90) seconds:0.24 steady:NO];
        for (int i = 0; i < 160; i++) {
            if (i == 60) [sp ring:CGRectMake(300, 150, 120, 26) text:@"Pick a size here" from:CGPointMake(130, 90)];
            double t = (i < 60 ? i : i - 60) / 60.0;
            NSBitmapImageRep *rep = blank_shot(table, 2, ^{
                [rgb(0xD8D4CE, 1) setFill];
                NSRectFill(NSMakeRect(300, table.height - 176, 120, 26));
                [sp drawAt:t size:table];
            });
            if (i == 6 || i == 11 || i == 18 || i == 26 || i == 34 || i == 72 || i == 84 || i == 140)
                [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[d stringByAppendingPathComponent:[NSString stringWithFormat:@"trail%03d.png", i]] atomically:YES];
        }

        // One request from start to finish, at 15 frames a second.
        NSArray *script = @[
            @[ @0.0, @(MoodListening), @"heard", @"Listening…" ], @[ @0.8, @(MoodListening), @"heard", @"Describe" ], @[ @1.2, @(MoodListening), @"heard", @"Describe what is in" ],
            @[ @1.6, @(MoodListening), @"heard", @"Describe what is in the picture" ], @[ @2.6, @(MoodThinking), @"think", @"Thinking" ], @[ @4.0, @(MoodDone), @"done", LONG_ANSWER ],
        ];
        DropView *v = [[DropView alloc] initWithFrame:NSMakeRect(0, 0, 580, 260)];
        NSURL *gif = [NSURL fileURLWithPath:[d stringByAppendingPathComponent:@"typing.gif"]];
        const int fps = 15, frames = 11 * fps;
        CGImageDestinationRef out = CGImageDestinationCreateWithURL((__bridge CFURLRef)gif, CFSTR("com.compuserve.gif"), frames, NULL);
        if (!out) return -1;
        NSString *key = (__bridge NSString *)kCGImagePropertyGIFDictionary;
        CGImageDestinationSetProperties(out, (__bridge CFDictionaryRef) @{ key : @{ (__bridge NSString *)kCGImagePropertyGIFLoopCount : @0 } });
        NSUInteger next = 0;
        for (int i = 0; i < frames; i++) {
            @autoreleasepool {
                double t = (double)i / fps;
                while (next < script.count && [script[next][0] doubleValue] <= t) {
                    v.mood = [script[next][1] integerValue];
                    [v note:script[next][2] text:script[next][3]];
                    next++;
                }
                v.voice = v.mood == MoodListening ? 0.45 + 0.4 * sin(t * 9) * sin(t * 3.1) : 0;
                [v step:1.0 / fps];
                CGImageDestinationAddImage(out, draw_shot(v, v.bounds.size, 1.5).CGImage, (__bridge CFDictionaryRef) @{ key : @{ (__bridge NSString *)kCGImagePropertyGIFDelayTime : @(1.0 / fps) } });
            }
        }
        BOOL ok = CGImageDestinationFinalize(out);
        CFRelease(out);
        if (!ok) return -1;
    }
    return 0;
}
