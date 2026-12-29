// Liquid blood, drawn on the processor into a small image.
//
// The light model, the height field and the marks that thin out in the dark parts
// follow the fluid on blood-lang.org, from github.com/anomalyco/blood (site/app/
// ex_finale_ink.blood and ex_finale_art.blood), MIT License, Copyright (c) 2026
// Anomaly; the notice is in THIRD-PARTY-NOTICES.md. Shapes and motion are ours.
#import "bloodesk_liquid.h"

typedef struct { float r, g, b, a; } Lit;

static inline float clampf(float x, float a, float b) { return x < a ? a : x > b ? b : x; }
static inline float mixf(float a, float b, float t) { return a + (b - a) * t; }
static inline float step3(float a, float b, float x) { x = clampf((x - a) / (b - a), 0, 1); return x * x * (3 - 2 * x); }
static inline float shine(float x, float y, float z, float cx, float cy, float cz, float sx, float sy, float sz) {
    float a = (x - cx) / sx, b = (y - cy) / sy, c = (z - cz) / sz;
    return expf(-(a * a + b * b + c * c));
}

// Colour of the surface facing (x, y, z), and in `a` how much ink it takes.
static Lit light(float x, float y, float z, const LiquidLook *look) {
    float len = sqrtf(x * x + y * y + z * z);
    if (len < 1e-5f) { x = y = 0; z = 1; } else { x /= len; y /= len; z /= len; }
    float rx = 2 * x * z, ry = 2 * y * z, rz = 2 * z * z - 1;
    float sun = MAX(0, -.56f * x - .77f * y + .30f * z), rim = (1 - z) * (1 - z), low = MAX(0, .36f * x + .91f * y);
    float ruby = .43f + .48f * sun * sun + .45f * low * low * low + .31f * rim;
    float spec = 1.28f * shine(rx, ry, rz, -.41f, -.78f, .47f, .38f, .109f, .6f) + .42f * shine(rx, ry, rz, -.46f, -.76f, .54f, .68f, .29f, .82f)
               + .91f * shine(rx, ry, rz, -.88f, -.18f, -.17f, .095f, .31f, .70f) + .64f * shine(rx, ry, rz, .62f, .63f, -.44f, .31f, .11f, .65f)
               + rim * sun * 1.4f;
    float k = .65f + .35f * ruby, p = step3(.07f, 1, spec), t = look->tint * step3(.15f, .75f, rim);
    Lit c = { mixf(.97f * k, look->rim[0], t), mixf(.037f * k, look->rim[1], t), mixf(.114f * k, look->rim[2], t), .1f + .87f * ruby + .42f * spec + .5f * t };
    c.r = mixf(c.r, .97f, p); c.g = mixf(c.g, .951f, p); c.b = mixf(c.b, .912f, p);
    return c;
}

static inline float noise1(uint32_t i) {
    i ^= i >> 16; i *= 0x7feb352dU; i ^= i >> 15; i *= 0x846ca68bU; i ^= i >> 16;
    return (i & 0xffffff) / 16777216.0f;
}

int liquid_drop(Blob *out, float x, float y, float w, float h, float bend) {
    const int n = 26;
    float R = w / 2;
    for (int i = 0; i < n; i++) {
        float t = (float)i / (n - 1), rise = t * (h - R);
        out[i] = (Blob){ x + bend * t * t, y - R - rise, i == 0 ? R : MAX(.4f, R * powf(1 - t, .95f) * (1 - .22f * sinf((float)M_PI * powf(t, .8f)))) };
    }
    return n;
}

typedef struct { int w, h; float cell; float *mass, *high; } Sheet;

static inline float sample(const float *f, const Sheet *s, float x, float y) {
    x = clampf(x / s->cell - .5f, 0, s->w - 1.001f); y = clampf(y / s->cell - .5f, 0, s->h - 1.001f);
    int i = (int)x, j = (int)y;
    float u = x - i, v = y - j;
    const float *p = f + j * s->w + i;
    return mixf(mixf(p[0], p[1], u), mixf(p[s->w], p[s->w + 1], u), v);
}

// How thick the liquid is and which way it faces.
static inline Lit lit_at(const Sheet *s, float x, float y, const LiquidLook *look) {
    float c = s->cell, h = sample(s->high, s, x, y);
    return light(sample(s->high, s, x - c, y) - sample(s->high, s, x + c, y), sample(s->high, s, x, y - c) - sample(s->high, s, x, y + c), 4 * sqrtf(MAX(0, h)), look);
}

CGImageRef liquid_image(const Blob *blobs, int count, float melt, CGSize size, float cell, LiquidLook look) {
    int gw = MAX(4, (int)ceil(size.width / cell)), gh = MAX(4, (int)ceil(size.height / cell)), n = gw * gh;
    float *far = malloc((size_t)n * sizeof(float)), *mass = calloc((size_t)n, sizeof(float));
    float *a = calloc((size_t)n, sizeof(float)), *b = calloc((size_t)n, sizeof(float));
    // Work is done only in cells that hold liquid, so a long thin trail costs
    // what the trail covers and not the rectangle around it.
    int *wet = malloc((size_t)n * sizeof(int)), wets = 0, *near = malloc((size_t)n * sizeof(int)), nears = 0;
    uint8_t *seen = calloc((size_t)n, 1);
    const float nothing = 1e3f;
    memset_pattern4(far, &nothing, (size_t)n * sizeof(float));
    // Distance to the nearest blob, rounded where two meet.
    for (int k = 0; k < count; k++) {
        Blob p = blobs[k];
        float reach = p.r + melt + cell;
        int l = MAX(0, (int)((p.x - reach) / cell)), r = MIN(gw - 1, (int)((p.x + reach) / cell)), t = MAX(0, (int)((p.y - reach) / cell)), d = MIN(gh - 1, (int)((p.y + reach) / cell));
        for (int j = t; j <= d; j++) for (int i = l; i <= r; i++) {
            float dx = (i + .5f) * cell - p.x, dy = (j + .5f) * cell - p.y, e = sqrtf(dx * dx + dy * dy) - p.r, *f = &far[j * gw + i];
            float m = MAX(0, melt - fabsf(*f - e)) / melt;
            *f = MIN(*f, e) - m * m * melt * .25f;
        }
    }
    for (int j = 1; j < gh - 1; j++) for (int i = 1; i < gw - 1; i++) {
        int at = j * gw + i;
        if (far[at] >= .12f * look.edge) continue;
        mass[at] = clampf(.12f - far[at] / look.edge, 0, 1);
        wet[wets++] = at;
        for (int v = -1; v <= 1; v++) for (int u = -1; u <= 1; u++) {
            int c = at + v * gw + u;
            if (!seen[c]) { seen[c] = 1; near[nears++] = c; }
        }
    }
    // The height of a sheet of liquid pinned at its edge.
    static const int strides[] = { 8, 8, 6, 5, 4, 3, 3, 2, 2, 1, 1, 1 };
    for (size_t s = 0; s < sizeof strides / sizeof *strides; s++) {
        int d = strides[s];
        for (int half = 0; half < 2; half++) {
            const float *from = half ? b : a;
            float *to = half ? a : b;
            for (int k = 0; k < wets; k++) {
                int at = wet[k], i = at % gw;
                float sum = (at >= d * gw ? from[at - d * gw] : 0) + (at + d * gw < n ? from[at + d * gw] : 0) + (i >= d ? from[at - d] : 0) + (i + d < gw ? from[at + d] : 0);
                to[at] = (sum * .25f + d * d) * MIN(1, mass[at] * 1.6f);
            }
        }
    }
    Sheet sheet = { gw, gh, cell, mass, a };
    int pw = MAX(1, (int)(size.width * look.scale)), ph = MAX(1, (int)(size.height * look.scale));
    float *px = calloc((size_t)(pw * ph) * 4, sizeof(float));
#define FULL(x, y) (look.surface <= 0 ? 1 : step3(-1, 1, (y) - look.surface - look.wave * (sinf((x) * .16f + look.phase * 4.2f) + .5f * sinf((x) * .31f - look.phase * 3.1f))))
#define EACH_PIXEL(k) \
    for (int ci = near[k] % gw, cj = near[k] / gw, j = (int)ceilf(cj * cell * look.scale - .5f), jn = MIN(ph, (int)ceilf((cj + 1) * cell * look.scale - .5f)); j < jn; j++) \
        for (int i = (int)ceilf(ci * cell * look.scale - .5f), in = MIN(pw, (int)ceilf((ci + 1) * cell * look.scale - .5f)); i < in; i++)
    for (int k = 0; k < nears; k++) EACH_PIXEL(k) {
        float x = (i + .5f) / look.scale, y = (j + .5f) / look.scale, m = sample(mass, &sheet, x, y), w = step3(.03f, .26f, m);
        if (w <= 0) continue;
        Lit c = lit_at(&sheet, x, y, &look);
        float gloss = step3(.735f, 1.16f, c.a), fill = mixf(MIN(1, c.a * c.a), .012f + .988f * gloss * gloss, step3(.19f, .88f, m));
        float full = FULL(x, y);
        fill *= mixf(.30f, 1, full);
        float *p = px + (j * pw + i) * 4;
        p[0] = w * (.050f * (1 + full) + c.r * fill); p[1] = w * (.022f + c.g * fill); p[2] = w * (.030f + c.b * fill); p[3] = w;
    }
    // Marks: big and close where light falls, small and sparse in the dark.
    int nx = (int)(size.width / look.pitch) + 1, ny = (int)(size.height / look.pitch) + 1;
    for (int j = 0; j < ny; j++) for (int i = 0; i < nx; i++) {
        int home = MIN(gh - 1, (int)((j + .5f) * look.pitch / cell)) * gw + MIN(gw - 1, (int)((i + .5f) * look.pitch / cell));
        if (!seen[home]) continue;
        uint32_t id = (uint32_t)(j * 7919 + i);
        float q = noise1(id * 3 + 1), x = (i + .5f + .7f * (noise1(id * 3 + 2) - .5f) + .5f * (j & 1)) * look.pitch, y = (j + .5f + .7f * (noise1(id * 3 + 3) - .5f)) * look.pitch;
        // Grains drift with slow eddies, so the liquid seems to turn over.
        float gx = x + 1.2f * sinf(y * .11f + look.phase * 1.3f), gy = y + 1.2f * sinf(x * .13f - look.phase * 1.1f);
        float m = sample(mass, &sheet, gx, gy), w = step3(.035f, .32f, m);
        if (w <= 0) continue;
        float full = FULL(gx, gy);
        if (full <= 0) continue;
        Lit c = lit_at(&sheet, gx, gy, &look);
        float side = look.pitch * look.scale * clampf(c.a + .46f * (q - .5f), .13f, 1.15f) * full, cx = gx * look.scale, cy = gy * look.scale, glint = .15f * step3(.96f, 1, q);
        for (int v = (int)floorf(cy - side / 2 - .5f); v <= (int)ceilf(cy + side / 2 + .5f); v++) for (int u = (int)floorf(cx - side / 2 - .5f); u <= (int)ceilf(cx + side / 2 + .5f); u++) {
            if (u < 0 || v < 0 || u >= pw || v >= ph) continue;
            float ax = clampf(.5f * side - fabsf(u + .5f - cx) + .5f, 0, MIN(1, side)), ay = clampf(.5f * side - fabsf(v + .5f - cy) + .5f, 0, MIN(1, side)), k = ax * ay * w;
            float *p = px + (v * pw + u) * 4;
            if (k <= 0 || p[3] <= 0) continue;
            p[0] = mixf(p[0], mixf(c.r, .97f, glint) * p[3], k); p[1] = mixf(p[1], mixf(c.g, .951f, glint) * p[3], k); p[2] = mixf(p[2], mixf(c.b, .912f, glint) * p[3], k);
        }
    }
    size_t bytes = (size_t)(pw * ph) * 4;
    uint8_t *out = calloc(bytes, 1);
    for (int k = 0; k < nears; k++) EACH_PIXEL(k) {
        const float *p = px + (j * pw + i) * 4;
        uint8_t *o = out + (j * pw + i) * 4;
        for (int c = 0; c < 3; c++) o[c] = (uint8_t)(255 * clampf(p[c], 0, p[3]) + .5f);
        o[3] = (uint8_t)(255 * p[3] + .5f);
    }
    free(far); free(mass); free(a); free(b); free(px); free(wet); free(near); free(seen);
    CFDataRef data = CFDataCreateWithBytesNoCopy(NULL, out, (CFIndex)bytes, kCFAllocatorMalloc);
    CGDataProviderRef from = CGDataProviderCreateWithCFData(data);
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGImageRef img = CGImageCreate((size_t)pw, (size_t)ph, 8, 32, (size_t)pw * 4, srgb, (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrderDefault, from, NULL, true, kCGRenderingIntentDefault);
    CGColorSpaceRelease(srgb);
    CGDataProviderRelease(from);
    CFRelease(data);
    return img;
}
