#import "Agents.h"
#import <CoreGraphics/CoreGraphics.h>
CGImageRef drawBoard(Roster *r,NSTimeInterval now,NSUInteger frame) CF_RETURNS_RETAINED;
NSData *encodeFrame(CGImageRef img,BOOL portrait);
// 0 normal, 1 warning (yellow), 2 critical (red) for a session's context bar.
int contextLevel(Session *s);
