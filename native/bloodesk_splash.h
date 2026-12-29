// What Bloodesk draws over other apps: the drop that travels to where it acts,
// the stain it leaves, and the ring around something it is pointing out.
#import <AppKit/AppKit.h>

@interface Splash : NSObject
@property BOOL still; // Reduce Motion
// All places are in the coordinates of mouse events: y down from the top of the
// main screen.
- (void)flyFrom:(CGPoint)a to:(CGPoint)b seconds:(double)s steady:(BOOL)steady;
- (void)ring:(CGRect)r text:(NSString *)text from:(CGPoint)a;
- (void)hideRing;
@property (readonly) BOOL ringing;
// Draws one moment, `t` seconds after the last call above, for checking.
- (void)drawAt:(double)t size:(NSSize)size;
@end
