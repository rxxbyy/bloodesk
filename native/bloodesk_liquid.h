// The blood Bloodesk is drawn with. See bloodesk_liquid.m.
#import <AppKit/AppKit.h>

// A round piece of liquid, in points, y down.
typedef struct { float x, y, r; } Blob;

typedef struct {
    float scale;  // pixels per point
    float phase;  // seconds, moves the grains
    float surface; // how far down the liquid starts, in points; 0 fills the shape
    float wave;   // height of the ripples there, in points
    float pitch;  // distance between grains, in points
    float rim[3]; // colour the rim leans towards
    float tint;   // how much, 0...1
    float edge;   // width of the glowing edge, in points
} LiquidLook;

// Draws blobs that melt into each other within `melt` points. The caller owns
// the image, which covers `size` points.
CGImageRef liquid_image(const Blob *blobs, int count, float melt, CGSize size, float cell, LiquidLook look) CF_RETURNS_RETAINED;

// The blobs of a hanging drop: `w` by `h`, its round end at the bottom, centred
// on `x` with its lowest point at `y`. `bend` moves the tip sideways.
int liquid_drop(Blob *out, float x, float y, float w, float h, float bend);
