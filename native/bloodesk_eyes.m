// Bloodesk's eyes: a short recording of one app's windows, kept in memory only.
//
// ScreenCaptureKit delivers a frame when something changes. The newest frame is
// kept sharp; small copies of earlier ones go into a ring covering the last few
// seconds. Nothing is written to disk and nothing leaves until Blood asks.
#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <CoreMedia/CoreMedia.h>
#import <ImageIO/ImageIO.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>

extern uint64_t bloodesk_now_ns(void);

#define MS 1000000ull
static const uint64_t WINDOW_NS = 8000 * MS; // how far back the recording goes
static const uint64_t STEP_NS = 100 * MS;    // at most ten small frames a second
static const CGFloat SHARP = 1280, SMALL = 640;
static const int EARLIER = 3;                // small frames sent with a sharp one
static const CGFloat NOISE = 600;            // a blinking caret is not a change

@interface BloodeskFrame : NSObject
@property NSData *jpeg;
@property uint64_t at;
@end
@implementation BloodeskFrame
@end

// Everything below is touched only on this queue.
static dispatch_queue_t eyes(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("bloodesk.eyes", dispatch_queue_attr_make_with_qos_class(NULL, QOS_CLASS_USER_INTERACTIVE, 0)); });
    return q;
}

static NSMutableArray<BloodeskFrame *> *g_ring;
static CVPixelBufferRef g_now, g_sent; // newest frame, and the one Claude last saw
static CGRect g_display;               // screen points the frames cover
static CGRect g_sent_crop;             // part of the screen in the sent picture
static CGFloat g_sent_scale = 1;       // picture pixels per screen point
static uint64_t g_changed, g_kept, g_looked;
static pid_t g_pid;
static int g_state; // 0 off, 1 starting, 2 running, -1 failed

static void keep(CVPixelBufferRef *slot, CVPixelBufferRef b) {
    if (b) CVPixelBufferRetain(b);
    if (*slot) CVPixelBufferRelease(*slot);
    *slot = b;
}

// The part of the display the app's windows cover, menus and sheets included.
static CGRect app_area(void) {
    if (!g_pid) return g_display;
    CGRect all = CGRectNull;
    NSArray *list = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    for (NSDictionary *w in list) {
        CGRect r;
        if ([w[(__bridge NSString *)kCGWindowOwnerPID] intValue] != g_pid) continue;
        if (CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(__bridge NSString *)kCGWindowBounds], &r)) all = CGRectUnion(all, r);
    }
    all = CGRectIntegral(CGRectIntersection(all, g_display));
    return CGRectIsEmpty(all) ? g_display : all;
}

// Cuts `area` (screen points) out of a frame, shrinks its long side to at most
// `limit` and compresses it.
static NSData *picture(CVPixelBufferRef b, CGRect area, CGFloat limit, CGFloat *scale, CGSize *size) {
    size_t bw = CVPixelBufferGetWidth(b), bh = CVPixelBufferGetHeight(b);
    CGFloat px = bw / g_display.size.width;
    CGFloat s = MIN(px, limit / MAX(area.size.width, area.size.height));
    size_t w = (size_t)MAX(1, floor(area.size.width * s)), h = (size_t)MAX(1, floor(area.size.height * s));
    NSMutableData *out = [NSMutableData data];
    CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CVPixelBufferLockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    CGContextRef src = CGBitmapContextCreate(CVPixelBufferGetBaseAddress(b), bw, bh, 8, CVPixelBufferGetBytesPerRow(b), rgb,
                                             (CGBitmapInfo)kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
    CGImageRef full = src ? CGBitmapContextCreateImage(src) : NULL;
    CVPixelBufferUnlockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    CGRect cut = CGRectMake((area.origin.x - g_display.origin.x) * px, (area.origin.y - g_display.origin.y) * px, area.size.width * px, area.size.height * px);
    CGImageRef part = full ? CGImageCreateWithImageInRect(full, cut) : NULL;
    CGContextRef dst = CGBitmapContextCreate(NULL, w, h, 8, 0, rgb, (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
    if (part && dst) {
        CGContextSetInterpolationQuality(dst, kCGInterpolationMedium);
        CGContextDrawImage(dst, CGRectMake(0, 0, w, h), part);
        CGImageRef img = CGBitmapContextCreateImage(dst);
        CGImageDestinationRef d = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)out, CFSTR("public.jpeg"), 1, NULL);
        CGImageDestinationAddImage(d, img, (__bridge CFDictionaryRef) @{ (__bridge NSString *)kCGImageDestinationLossyCompressionQuality : @0.7 });
        CGImageDestinationFinalize(d);
        CFRelease(d);
        CGImageRelease(img);
    }
    if (dst) CGContextRelease(dst);
    if (part) CGImageRelease(part);
    if (full) CGImageRelease(full);
    if (src) CGContextRelease(src);
    CGColorSpaceRelease(rgb);
    if (scale) *scale = s;
    if (size) *size = CGSizeMake(w, h);
    return out.length ? out : nil;
}

static void forget(void) {
    [g_ring removeAllObjects];
    keep(&g_now, NULL);
    keep(&g_sent, NULL);
}

// One new frame. `changed` is how much of the screen was redrawn, in points.
static void take_frame(CVPixelBufferRef b, CGFloat changed, uint64_t at) {
    // While a password field has the keyboard, see nothing and remember nothing.
    if (IsSecureEventInputEnabled()) { forget(); return; }
    BOOL first = g_now == NULL;
    keep(&g_now, b);
    if (!first && changed < NOISE) return;
    g_changed = at;
    while (g_ring.count && at - g_ring.firstObject.at > WINDOW_NS) [g_ring removeObjectAtIndex:0];
    if (!first && at - g_kept < STEP_NS) return;
    BloodeskFrame *f = [BloodeskFrame new];
    f.jpeg = picture(b, app_area(), SMALL, NULL, NULL);
    f.at = at;
    if (!f.jpeg) return;
    [g_ring addObject:f];
    g_kept = at;
}

@interface BloodeskStream : NSObject <SCStreamOutput, SCStreamDelegate>
@property SCStream *stream;
@end
static BloodeskStream *g_stream; // the one in use; late news from older ones is ignored

@implementation BloodeskStream
- (void)stream:(SCStream *)s didOutputSampleBuffer:(CMSampleBufferRef)sb ofType:(SCStreamOutputType)type {
    if (type != SCStreamOutputTypeScreen || s != g_stream.stream) return;
    NSDictionary *info = ((__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(sb, NO)).firstObject;
    CVPixelBufferRef b = CMSampleBufferGetImageBuffer(sb);
    if (!b || [info[SCStreamFrameInfoStatus] integerValue] != SCFrameStatusComplete) return;
    CGFloat area = 0;
    NSArray *dirty = info[SCStreamFrameInfoDirtyRects];
    for (id r in dirty) {
        CGRect c = CGRectZero;
        if ([r isKindOfClass:NSDictionary.class]) CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)r, &c);
        else if ([r isKindOfClass:NSValue.class]) c = [r rectValue];
        area += c.size.width * c.size.height;
    }
    take_frame(b, dirty ? area : INFINITY, bloodesk_now_ns());
}
- (void)stream:(SCStream *)s didStopWithError:(NSError *)e {
    (void)e;
    dispatch_async(eyes(), ^{ if (g_stream.stream == s) { g_state = -1; forget(); } });
}
@end

void bloodesk_eyes_stop(void);

// Starts watching one app, instead of any other, and returns at once. -1 without Screen Recording.
int32_t bloodesk_eyes_start(int32_t pid) {
    if (!CGPreflightScreenCaptureAccess()) return -1;
    bloodesk_eyes_stop();
    dispatch_sync(eyes(), ^{
        forget();
        g_ring = [NSMutableArray array];
        g_pid = pid;
        g_state = 1;
        g_looked = 0;
    });
    void (^failed)(void) = ^{ dispatch_async(eyes(), ^{ if (g_pid == pid) g_state = -1; }); };
    [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:YES completionHandler:^(SCShareableContent *c, NSError *e) {
        SCRunningApplication *app = nil;
        for (SCRunningApplication *a in c.applications) if (a.processID == pid) app = a;
        // The display holding the app's largest window.
        SCDisplay *display = nil;
        CGFloat best = 0;
        for (SCWindow *w in c.windows) {
            if (w.owningApplication.processID != pid || w.windowLayer != 0) continue;
            for (SCDisplay *d in c.displays) {
                CGRect r = CGRectIntersection(w.frame, d.frame);
                CGFloat size = CGRectIsNull(r) ? 0 : r.size.width * r.size.height;
                if (size > best) { best = size; display = d; }
            }
        }
        if (e || !app || !display) { failed(); return; }
        // Only this app's windows are drawn; everything else stays black.
        SCContentFilter *only = [[SCContentFilter alloc] initWithDisplay:display includingApplications:@[ app ] exceptingWindows:@[]];
        SCStreamConfiguration *k = [SCStreamConfiguration new];
        k.width = (size_t)display.width;
        k.height = (size_t)display.height;
        k.pixelFormat = kCVPixelFormatType_32BGRA;
        k.colorSpaceName = kCGColorSpaceSRGB;
        k.minimumFrameInterval = CMTimeMake(1, 30); // fast enough to notice the screen settling
        k.queueDepth = 6;                           // two frames are held on to
        k.showsCursor = NO;
        BloodeskStream *g = [BloodeskStream new];
        g.stream = [[SCStream alloc] initWithFilter:only configuration:k delegate:g];
        NSError *err = nil;
        __block BOOL wanted;
        dispatch_sync(eyes(), ^{
            wanted = g_pid == pid && g_state == 1; // the agent may have moved on to another app
            if (wanted) { g_display = display.frame; g_stream = g; }
        });
        if (!wanted) return;
        if (![g.stream addStreamOutput:g type:SCStreamOutputTypeScreen sampleHandlerQueue:eyes() error:&err]) { failed(); return; }
        [g.stream startCaptureWithCompletionHandler:^(NSError *x) { dispatch_async(eyes(), ^{ if (g_stream == g) g_state = x ? -1 : 2; }); }];
    }];
    return 0;
}

void bloodesk_eyes_stop(void) {
    __block BloodeskStream *g;
    dispatch_sync(eyes(), ^{ g = g_stream; g_stream = nil; g_state = 0; forget(); });
    [g.stream stopCaptureWithCompletionHandler:nil];
}

// Waits until the app has stopped redrawing, or `max_ms` at most.
void bloodesk_eyes_settle(int64_t max_ms) {
    uint64_t t0 = bloodesk_now_ns();
    __block BOOL on;
    dispatch_sync(eyes(), ^{ on = g_state == 2 && g_now; });
    if (!on) { usleep(150000); return; }
    for (;;) {
        uint64_t now = bloodesk_now_ns();
        __block uint64_t last;
        dispatch_sync(eyes(), ^{ last = g_changed; });
        if ((now - t0 >= 100 * MS && (last > now || now - last >= 80 * MS)) || now - t0 >= (uint64_t)max_ms * MS) return;
        usleep(8000);
    }
}

static void add_image(NSMutableString *s, NSString *title, NSData *jpeg) {
    [s appendFormat:@"{\"type\":\"text\",\"text\":\"%@\"},{\"type\":\"image\",\"source\":{\"type\":\"base64\",\"media_type\":\"image/jpeg\",\"data\":\"%@\"}},", title, [jpeg base64EncodedStringWithOptions:0]];
}

// Writes what happened since the last look as message parts, each followed by a
// comma: up to three small earlier frames, then the screen now. Returns the
// bytes written, 0 when there is nothing to see, -1 when watching has failed,
// which happens when the app had no window yet.
int64_t bloodesk_eyes_frames(uint8_t *out, size_t cap) {
    @autoreleasepool {
        for (int i = 0; i < 100; i++) { // the first frame may still be on its way
            __block BOOL wait;
            dispatch_sync(eyes(), ^{ wait = !g_now && g_state > 0 && !IsSecureEventInputEnabled(); });
            if (!wait) break;
            usleep(10000);
        }
        __block int64_t n = 0;
        dispatch_sync(eyes(), ^{
            if (g_state == -1) { n = -1; return; }
            if (IsSecureEventInputEnabled()) forget();
            if (!g_now) return;
            uint64_t now = bloodesk_now_ns();
            NSMutableArray<BloodeskFrame *> *old = [NSMutableArray array];
            // The last frame in the ring is the change the sharp picture shows.
            for (NSUInteger i = 0; i + 1 < g_ring.count; i++)
                if (g_looked && g_ring[i].at > g_looked && now - g_ring[i].at <= WINDOW_NS) [old addObject:g_ring[i]];
            NSMutableString *s = [NSMutableString string];
            NSUInteger want = MIN(old.count, (NSUInteger)EARLIER);
            for (NSUInteger i = 0; i < want; i++) {
                BloodeskFrame *f = old[want == 1 ? old.count - 1 : i * (old.count - 1) / (want - 1)];
                add_image(s, [NSString stringWithFormat:@"Earlier, %.1f s ago, small:", (now - f.at) / 1e9], f.jpeg);
            }
            CGSize size;
            CGFloat scale;
            CGRect area = app_area();
            NSData *sharp = picture(g_now, area, SHARP, &scale, &size);
            if (!sharp) return;
            add_image(s, [NSString stringWithFormat:@"Screen now, %.0fx%.0f pixels:", size.width, size.height], sharp);
            NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
            if (d.length > cap) return;
            memcpy(out, d.bytes, d.length);
            n = (int64_t)d.length;
            keep(&g_sent, g_now);
            g_sent_crop = area;
            g_sent_scale = scale;
            g_looked = now;
        });
        return n;
    }
}

static BOOL on_picture(int64_t x, int64_t y) {
    return g_sent && x >= 0 && y >= 0 && x < g_sent_crop.size.width * g_sent_scale && y < g_sent_crop.size.height * g_sent_scale;
}

// How different two frames are around a point: mean per colour channel, 0...255.
static double difference(CVPixelBufferRef a, CVPixelBufferRef b, CGPoint p) {
    long w = (long)CVPixelBufferGetWidth(a), h = (long)CVPixelBufferGetHeight(a);
    if ((long)CVPixelBufferGetWidth(b) != w || (long)CVPixelBufferGetHeight(b) != h) return 255;
    double px = w / g_display.size.width, sum = 0;
    long cx = (long)((p.x - g_display.origin.x) * px), cy = (long)((p.y - g_display.origin.y) * px), r = (long)(14 * px), n = 0;
    CVPixelBufferLockBaseAddress(a, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferLockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    const uint8_t *pa = CVPixelBufferGetBaseAddress(a), *pb = CVPixelBufferGetBaseAddress(b);
    size_t ra = CVPixelBufferGetBytesPerRow(a), rb = CVPixelBufferGetBytesPerRow(b);
    for (long y = MAX(0, cy - r); y < MIN(h, cy + r); y++)
        for (long x = MAX(0, cx - r); x < MIN(w, cx + r); x++)
            for (int c = 0; c < 3; c++, n++) sum += abs(pa[y * (long)ra + x * 4 + c] - pb[y * (long)rb + x * 4 + c]);
    CVPixelBufferUnlockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferUnlockBaseAddress(a, kCVPixelBufferLock_ReadOnly);
    return n ? sum / n : 255;
}

// Whether a point in the last sent picture can still be acted on.
// 0 yes, -1 not on the picture, -2 the screen looks different there now.
int32_t bloodesk_eyes_check(int64_t x, int64_t y) {
    __block int32_t r = 0;
    dispatch_sync(eyes(), ^{
        if (!on_picture(x, y)) { r = -1; return; }
        CGPoint p = CGPointMake(g_sent_crop.origin.x + x / g_sent_scale, g_sent_crop.origin.y + y / g_sent_scale);
        if (!g_now || (g_now != g_sent && difference(g_sent, g_now, p) > 10)) r = -2;
    });
    return r;
}

// Whether a point keeps changing by itself, as in a video: different in each of four
// looks over a third of a second, which is longer than a window takes to come up.
int32_t bloodesk_eyes_moving(int64_t x, int64_t y) {
    __block CVPixelBufferRef was = NULL;
    __block int32_t moving = 1;
    for (int i = 0; i < 5 && moving; i++) {
        if (i) usleep(90000);
        dispatch_sync(eyes(), ^{
            if (!g_now || !on_picture(x, y)) { moving = 0; return; }
            CGPoint p = CGPointMake(g_sent_crop.origin.x + x / g_sent_scale, g_sent_crop.origin.y + y / g_sent_scale);
            if (was && (was == g_now || difference(was, g_now, p) <= 2)) moving = 0;
            keep(&was, g_now);
        });
    }
    if (was) CVPixelBufferRelease(was);
    return moving;
}

// Picture pixels to screen points.
int64_t bloodesk_eyes_x(int64_t x) {
    __block int64_t r;
    dispatch_sync(eyes(), ^{ r = llround(g_sent_crop.origin.x + (x + 0.5) / g_sent_scale); });
    return r;
}
int64_t bloodesk_eyes_y(int64_t y) {
    __block int64_t r;
    dispatch_sync(eyes(), ^{ r = llround(g_sent_crop.origin.y + (y + 0.5) / g_sent_scale); });
    return r;
}

// Uses a saved picture as the screen, for rehearsing. 0 on success.
int32_t bloodesk_eyes_load(const uint8_t *path, size_t len) {
    @autoreleasepool {
        NSString *p = [[NSString alloc] initWithBytes:path length:len encoding:NSUTF8StringEncoding];
        CGImageSourceRef src = p ? CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:p], NULL) : NULL;
        CGImageRef img = src ? CGImageSourceCreateImageAtIndex(src, 0, NULL) : NULL;
        if (src) CFRelease(src);
        if (!img) return -1;
        size_t w = CGImageGetWidth(img), h = CGImageGetHeight(img);
        CVPixelBufferRef b = NULL;
        CVPixelBufferCreate(NULL, w, h, kCVPixelFormatType_32BGRA, NULL, &b);
        if (!b) { CGImageRelease(img); return -1; }
        CVPixelBufferLockBaseAddress(b, 0);
        CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef x = CGBitmapContextCreate(CVPixelBufferGetBaseAddress(b), w, h, 8, CVPixelBufferGetBytesPerRow(b), rgb, (CGBitmapInfo)kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
        CGContextDrawImage(x, CGRectMake(0, 0, w, h), img);
        CGContextRelease(x);
        CGColorSpaceRelease(rgb);
        CVPixelBufferUnlockBaseAddress(b, 0);
        CGImageRelease(img);
        dispatch_sync(eyes(), ^{
            g_ring = [NSMutableArray array];
            g_pid = 0;
            g_display = CGRectMake(0, 0, w, h);
            take_frame(b, INFINITY, bloodesk_now_ns());
        });
        CVPixelBufferRelease(b);
        return 0;
    }
}
