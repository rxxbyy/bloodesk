// Draws native/Bloodesk.icns with the liquid the widget is made of. Run it with
// scripts/icon.sh after changing the drop.
#import "../native/bloodesk_liquid.h"

static NSColor *rgb(int hex, CGFloat a) {
    return [NSColor colorWithSRGBRed:((hex >> 16) & 255) / 255.0 green:((hex >> 8) & 255) / 255.0 blue:(hex & 255) / 255.0 alpha:a];
}

// One size, on Apple's grid: an 824 point tile in a 1024 point canvas.
static NSBitmapImageRep *icon(int px) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:px pixelsHigh:px bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    rep = [rep bitmapImageRepByRetaggingWithColorSpace:NSColorSpace.sRGBColorSpace];
    rep.size = NSMakeSize(1024, 1024);
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    NSGraphicsContext.currentContext.imageInterpolation = NSImageInterpolationHigh;
    CGContextRef cg = NSGraphicsContext.currentContext.CGContext;

    NSBezierPath *tile = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(100, 100, 824, 824) xRadius:186 yRadius:186];
    CGContextSaveGState(cg);
    CGContextSetShadowWithColor(cg, CGSizeMake(0, -10 * px / 1024.0), 24 * px / 1024.0, rgb(0, 0.3).CGColor);
    [rgb(0xF3F1EE, 1) setFill];
    [tile fill];
    CGContextRestoreGState(cg);
    [[[NSGradient alloc] initWithStartingColor:rgb(0xFFFFFF, 1) endingColor:rgb(0xE4DED6, 1)] drawInBezierPath:tile angle:-90];

    // The widget's drop, 50 by 68 points, enlarged. Small sizes get a bigger drop.
    CGFloat zoom = px <= 32 ? 10.2 : 8.9;
    NSSize room = NSMakeSize(70, 88);
    Blob b[40];
    int n = liquid_drop(b, 35, 78, 50, 68, 0);
    LiquidLook look = { .scale = (float)MAX(2, zoom * px / 1024 * 2), .phase = 2.0f, .pitch = 0.8f, .edge = 5 };
    CGImageRef img = liquid_image(b, n, 6, room, 0.5f, look);
    NSRect at = NSMakeRect(512 - room.width * zoom / 2, 512 - room.height * zoom / 2, room.width * zoom, room.height * zoom);
    CGContextSetShadowWithColor(cg, CGSizeMake(0, -14 * px / 1024.0), 34 * px / 1024.0, rgb(0x14020A, 0.4).CGColor);
    CGContextDrawImage(cg, at, img);
    CGImageRelease(img);
    [NSGraphicsContext restoreGraphicsState];
    return rep;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 2) return 2;
        for (int size = 16; size <= 512; size *= 2)
            for (int k = 1; k <= 2; k++) {
                NSString *f = [NSString stringWithFormat:@"%s/icon_%dx%d%s.png", argv[1], size, size, k == 2 ? "@2x" : ""];
                if (![[icon(size * k) representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:f atomically:YES]) return 1;
            }
    }
    return 0;
}
