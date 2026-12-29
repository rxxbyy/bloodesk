// See bloodesk_splash.h. The window ignores the mouse, so clicks go straight
// through to the app below, and it exists on screen only while something shows.
#import "bloodesk_splash.h"
#import "bloodesk_liquid.h"
#import <QuartzCore/QuartzCore.h>

static const float HEAD = 11, MELT = 5;
static const double FADE = 0.5; // seconds a stain takes to dry up
enum { STAINS = 700 };

typedef struct { float x, y, r; double born; float luck; } Stain;

@interface Caption : NSView
@property NSString *text;
@end
@implementation Caption
+ (NSDictionary *)style {
    NSMutableParagraphStyle *p = [NSMutableParagraphStyle new];
    p.lineSpacing = 2;
    NSMutableDictionary *style = [@{ NSForegroundColorAttributeName : [NSColor colorWithSRGBRed:.95 green:.95 blue:.95 alpha:1], NSParagraphStyleAttributeName : p } mutableCopy];
    style[NSFontAttributeName] = [NSFont monospacedSystemFontOfSize:12.5 weight:NSFontWeightMedium];
    return style;
}
+ (NSSize)sizeFor:(NSString *)s {
    NSSize z = [s boundingRectWithSize:NSMakeSize(300, 400) options:NSStringDrawingUsesLineFragmentOrigin attributes:self.style].size;
    return NSMakeSize(ceil(z.width) + 24, ceil(z.height) + 16);
}
- (void)drawRect:(NSRect)d {
    (void)d;
    [[NSColor colorWithSRGBRed:.04 green:.04 blue:.04 alpha:.96] setFill];
    NSRectFill(self.bounds);
    [[NSColor colorWithSRGBRed:.91 green:.196 blue:.298 alpha:1] setFill];
    NSRectFill(NSMakeRect(0, 0, 2, self.bounds.size.height));
    [_text drawWithRect:NSInsetRect(self.bounds, 12, 8) options:NSStringDrawingUsesLineFragmentOrigin attributes:Caption.style];
}
@end

@implementation Splash {
    NSPanel *_panel;
    CALayer *_layer;
    Caption *_caption;
    NSTimer *_tick;
    double _phase0;
    // The flight under way.
    CGPoint _a, _b, _head, _last;
    double _start, _length;
    BOOL _steady, _flying, _landed;
    Stain _stains[STAINS];
    int _count;
    uint32_t _seed;
    double _gone;    // how far it has travelled, which sets where the stain swells
    BOOL _ringing;
    CGRect _ring;
    double _ringAt;
}

- (instancetype)init {
    if ((self = [super init])) _start = _ringAt = -100;
    return self;
}

- (BOOL)ringing { return _ringing; }

static float luck(uint32_t *s) {
    *s = *s * 1664525u + 1013904223u;
    return (*s >> 8) / 16777216.0f;
}

- (void)stain:(CGPoint)p r:(float)r at:(double)t {
    if (_count == STAINS) { memmove(_stains, _stains + 1, (STAINS - 1) * sizeof *_stains); _count--; }
    float l = luck(&_seed);
    _stains[_count++] = (Stain){ (float)p.x, (float)p.y, r, t, l };
}

- (void)flyFrom:(CGPoint)a to:(CGPoint)b seconds:(double)s steady:(BOOL)steady {
    double now = CACurrentMediaTime();
    [self advance:now]; // finish leaving the stain of the flight before this one
    _a = _last = _head = a;
    _b = b;
    _start = now;
    _length = MAX(0.05, s);
    _steady = steady;
    _flying = YES;
    _landed = NO;
    if (_still) { _a = _last = _head = b; }
    [self showNear:b];
}

- (void)ring:(CGRect)r text:(NSString *)text from:(CGPoint)a {
    // A bare point gets a circle around it.
    _ring = r.size.width < 2 || r.size.height < 2 ? CGRectMake(CGRectGetMidX(r) - 20, CGRectGetMidY(r) - 20, 40, 40) : CGRectInset(r, -6, -6);
    CGPoint to = CGPointMake(CGRectGetMidX(_ring), CGRectGetMaxY(_ring));
    double d = hypot(to.x - a.x, to.y - a.y), s = _still ? 0 : MIN(0.65, 0.25 + d / 2600);
    [self flyFrom:a to:to seconds:s steady:NO];
    _ringing = YES;
    _ringAt = _start + s * 0.85;
    if (!_caption) _caption = [Caption new];
    _caption.text = text;
    _caption.hidden = YES;
    _caption.needsDisplay = YES;
}

- (void)hideRing {
    if (!_ringing) return;
    _ringing = NO;
    _caption.hidden = YES;
    double now = CACurrentMediaTime();
    // It dries up like any other stain.
    if (!_still && now > _ringAt) {
        int n = [self perimeter:NULL];
        Blob *b = malloc((size_t)n * sizeof(Blob));
        [self perimeter:b];
        int skip = MAX(1, n / (STAINS / 2));
        for (int i = 0; i < n; i += skip) [self stain:CGPointMake(b[i].x, b[i].y) r:2.6f at:now];
        free(b);
    }
}

// Moves the head along and stains the way it came.
- (void)advance:(double)now {
    if (!_flying) return;
    double t = MIN(1, MAX(0, (now - _start) / _length)), e = _steady ? t : 1 - pow(1 - t, 3);
    _head = CGPointMake(_a.x + (_b.x - _a.x) * e, _a.y + (_b.y - _a.y) * e);
    double far = hypot(_head.x - _last.x, _head.y - _last.y);
    int n = (int)(far / 3.5);
    for (int i = 1; i <= n; i++) {
        double k = (double)i / n, w = luck(&_seed), s = _gone + far * k;
        // Swells and thins as it goes, and never runs quite straight.
        double fat = .5 + .24 * sin(s * .019) + .16 * sin(s * .047 + 2) + .10 * sin(s * .121 + 4), off = 1.5 * sin(s * .011 + 1) + .7 * sin(s * .037) + 1.1 * (w - .5);
        [self stain:CGPointMake(_last.x + (_head.x - _last.x) * k - off * (_head.y - _last.y) / far, _last.y + (_head.y - _last.y) * k + off * (_head.x - _last.x) / far) r:(float)(HEAD * (.17 + .50 * fat)) at:now];
        if (w > .90) [self stain:CGPointMake(_last.x + (_head.x - _last.x) * k + 26 * (luck(&_seed) - .5), _last.y + (_head.y - _last.y) * k + 26 * (luck(&_seed) - .5)) r:1.9f at:now];
    }
    if (n) { _last = _head; _gone += far; }
    if (t >= 1) { _flying = NO; _landed = YES; }
}

// Evenly spaced places around the ring, starting at the middle of its bottom
// edge. Returns how many; fills `out` if given.
- (int)perimeter:(Blob *)out {
    float w = (float)_ring.size.width, h = (float)_ring.size.height, c = MIN(9, MIN(w, h) / 2), arc = c * (float)M_PI_2;
    if (fabsf(w - 40) < .1f && fabsf(h - 40) < .1f) { c = 20; arc = c * (float)M_PI_2; }
    float sides[] = { w / 2 - c, arc, h - 2 * c, arc, w - 2 * c, arc, h - 2 * c, arc, w / 2 - c }, total = 0;
    for (int i = 0; i < 9; i++) total += sides[i];
    int n = MAX(24, MIN(1400, (int)(total / 3)));
    if (!out) return n;
    float x0 = (float)_ring.origin.x, y0 = (float)_ring.origin.y, x1 = x0 + w, y1 = y0 + h;
    for (int i = 0; i < n; i++) {
        float s = total * i / n;
        int k = 0;
        while (k < 8 && s > sides[k]) s -= sides[k++];
        float q = c > 0 ? s / c : 0, x = 0, y = 0;
        switch (k) {
            case 0: x = x0 + w / 2 + s; y = y1; break;
            case 1: x = x1 - c + c * sinf(q); y = y1 - c + c * cosf(q); break;
            case 2: x = x1; y = y1 - c - s; break;
            case 3: x = x1 - c + c * cosf(q); y = y0 + c - c * sinf(q); break;
            case 4: x = x1 - c - s; y = y0; break;
            case 5: x = x0 + c - c * sinf(q); y = y0 + c - c * cosf(q); break;
            case 6: x = x0; y = y0 + c + s; break;
            case 7: x = x0 + c - c * cosf(q); y = y1 - c + c * sinf(q); break;
            default: x = x0 + c + s; y = y1; break;
        }
        out[i] = (Blob){ x, y, 2.7f };
    }
    return n;
}

// Everything wet at this moment. The caller frees the result.
- (Blob *)blobsAt:(double)now count:(int *)count {
    [self advance:now];
    int room = STAINS + 1600, n = 0, kept = 0;
    Blob *b = malloc((size_t)room * sizeof(Blob));
    if (_flying || (_landed && now - _start - _length < .38)) {
        double after = _flying ? 0 : (now - _start - _length) / .38;
        // A little below the pointer's tip, so the pointer itself stays readable.
        b[n++] = (Blob){ (float)_head.x + 3, (float)_head.y + 5, HEAD * (float)(1 - after * after) };
        if (_landed && !_still) for (int i = 0; i < 7; i++) {
            float w = i * .9f + .4f, d = (12 + 5 * (i % 3)) * (float)(1 - pow(1 - after, 2)) + 4;
            b[n++] = (Blob){ (float)_head.x + 3 + d * cosf(w), (float)_head.y + 5 + d * sinf(w) + 9 * (float)(after * after), (2.7f - .5f * (i % 3)) * (float)(1 - after) };
        }
    }
    for (int i = 0; i < _count; i++) {
        Stain s = _stains[i];
        double age = (now - s.born) / (FADE * (.35 + .11 * s.r) * (.85 + .15 * s.luck));
        if (age >= 1) continue;
        _stains[kept++] = s;
        // It thins, beads up and runs a little before it is gone.
        if (n < room) b[n++] = (Blob){ s.x + 2, s.y + 4 + 9 * s.luck * (float)(age * age), s.r * (float)pow(1 - age, .75) };
    }
    _count = kept;
    if (_ringing && now >= _ringAt) {
        double grown = _still ? 1 : MIN(1, (now - _ringAt) / .45);
        float t = _still ? 0 : (float)(now - _ringAt);
        int total = [self perimeter:NULL];
        Blob *p = malloc((size_t)total * sizeof(Blob));
        [self perimeter:p];
        for (int i = 0; i < total; i++) {
            float along = (float)MIN(i, total - i) / (total / 2.0f), at = i * 3.0f;
            if (along > 1 - pow(1 - grown, 2) + 1e-3) continue;
            p[i].r += .7f * sinf(at * .075f + t * 2.1f) + .45f * sinf(at * .19f - t * 1.7f);
            if (n < room) b[n++] = p[i];
        }
        free(p);
        // Drips along the bottom edge, one after another.
        if (grown >= 1 && !_still) for (int i = 0; i < 3 && n + 5 < room; i++) {
            float turn = fmodf(t / 2.3f + i * .37f, 1), x = (float)(_ring.origin.x + _ring.size.width * (.24 + .27 * i));
            for (int k = 0; k < 4; k++) b[n++] = (Blob){ x, (float)CGRectGetMaxY(_ring) + 13 * turn * turn * (1 - k * .22f), (3.1f - .4f * k) * (turn < .75f ? 1 : (1 - turn) * 4) };
        }
    }
    *count = n;
    return b;
}

// Draws the liquid of one moment inside `room` and says where it goes.
- (CGImageRef)imageAt:(double)now room:(CGRect)room scale:(CGFloat)scale frame:(CGRect *)frame CF_RETURNS_RETAINED {
    int n = 0;
    Blob *b = [self blobsAt:now count:&n];
    CGRect box = CGRectNull;
    for (int i = 0; i < n; i++) box = CGRectUnion(box, CGRectInset(CGRectMake(b[i].x, b[i].y, 0, 0), -b[i].r - 6, -b[i].r - 6));
    box = CGRectIntersection(box, room);
    if (n == 0 || CGRectIsNull(box) || box.size.width < 2 || box.size.height < 2) { free(b); return NULL; }
    box = CGRectIntegral(box);
    for (int i = 0; i < n; i++) { b[i].x -= box.origin.x; b[i].y -= box.origin.y; }
    if (box.size.width * box.size.height > 700000) scale = 1; // a whole window: keep it quick
    LiquidLook look = { .scale = (float)scale, .phase = _still ? 0 : (float)fmod(now, 600), .pitch = 1.3f, .edge = 4 };
    CGImageRef img = liquid_image(b, n, MELT, box.size, 1, look);
    free(b);
    *frame = box;
    return img;
}

static CGFloat main_height(void) { return NSMaxY(NSScreen.screens.firstObject.frame); }

- (void)showNear:(CGPoint)p {
    if (!_panel) {
        _panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 10, 10) styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
        _panel.level = NSPopUpMenuWindowLevel + 1; // also over an open menu
        _panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle;
        _panel.opaque = NO;
        _panel.backgroundColor = NSColor.clearColor;
        _panel.hasShadow = NO;
        _panel.hidesOnDeactivate = NO;
        _panel.ignoresMouseEvents = YES;
        _panel.accessibilityElement = NO;
        _panel.contentView.wantsLayer = YES;
        _panel.contentView.accessibilityElement = NO;
        _layer = [CALayer layer];
        [_panel.contentView.layer addSublayer:_layer];
    }
    NSPoint at = NSMakePoint(p.x, main_height() - p.y);
    NSScreen *screen = NSScreen.screens.firstObject;
    for (NSScreen *s in NSScreen.screens) if (NSPointInRect(at, s.frame)) screen = s;
    [_panel setFrame:screen.frame display:NO];
    [_panel orderFrontRegardless];
    if (!_tick) {
        _tick = [NSTimer timerWithTimeInterval:1.0 / 60 target:self selector:@selector(tick) userInfo:nil repeats:YES];
        [NSRunLoop.mainRunLoop addTimer:_tick forMode:NSRunLoopCommonModes];
    }
}

- (void)placeCaptionIn:(NSRect)area {
    NSSize z = [Caption sizeFor:_caption.text];
    // In window coordinates, y up.
    CGFloat low = area.size.height - (CGRectGetMaxY(_ring) - (main_height() - NSMaxY(area))), high = low + _ring.size.height;
    CGFloat x = CGRectGetMidX(_ring) - NSMinX(area) - z.width / 2, y = low - 22 - z.height;
    if (y < 8) y = high + 12;
    if (y + z.height > area.size.height - 8) y = low + 22; // no room outside: just inside
    x = MIN(MAX(x, 8), area.size.width - z.width - 8);
    _caption.frame = NSMakeRect(round(x), round(y), z.width, z.height);
}

- (void)tick {
    double now = CACurrentMediaTime();
    // A ring that is only waiting needs fewer pictures than a drop in flight.
    static int beat;
    if (_ringing && !_flying && !_count && now - _ringAt > .6 && (_still || ++beat % 5)) return;
    NSRect area = _panel.frame;
    CGRect room = CGRectMake(NSMinX(area), main_height() - NSMaxY(area), area.size.width, area.size.height), at = CGRectZero;
    CGImageRef img = [self imageAt:now room:room scale:_panel.backingScaleFactor frame:&at];
    [CATransaction begin];
    CATransaction.disableActions = YES;
    _layer.contents = (__bridge id)img;
    _layer.frame = CGRectMake(at.origin.x - room.origin.x, room.size.height - (at.origin.y - room.origin.y) - at.size.height, at.size.width, at.size.height);
    [CATransaction commit];
    if (img) CGImageRelease(img);
    if (_ringing && _caption.hidden && now >= _ringAt && _caption.text.length) {
        [self placeCaptionIn:area];
        if (!_caption.superview) [_panel.contentView addSubview:_caption];
        _caption.hidden = NO;
    }
    if (!img && !_flying && !_ringing) {
        [_tick invalidate];
        _tick = nil;
        [_panel orderOut:nil];
    }
}

- (void)drawAt:(double)t size:(NSSize)size {
    CGRect at = CGRectZero;
    CGImageRef img = [self imageAt:_start + t room:CGRectMake(0, 0, size.width, size.height) scale:2 frame:&at];
    CGContextRef cg = NSGraphicsContext.currentContext.CGContext;
    if (img) CGContextDrawImage(cg, CGRectMake(at.origin.x, size.height - CGRectGetMaxY(at), at.size.width, at.size.height), img);
    if (img) CGImageRelease(img);
    if (_ringing && _start + t >= _ringAt) {
        [self placeCaptionIn:NSMakeRect(0, main_height() - size.height, size.width, size.height)];
        CGContextSaveGState(cg);
        CGContextTranslateCTM(cg, _caption.frame.origin.x, _caption.frame.origin.y);
        [_caption drawRect:_caption.bounds];
        CGContextRestoreGState(cg);
    }
}
@end
