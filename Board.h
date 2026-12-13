#import "Agents.h"
#import <CoreGraphics/CoreGraphics.h>
CGImageRef drawBoard(Roster *r,NSTimeInterval now,NSUInteger frame) CF_RETURNS_RETAINED;
NSData *encodeFrame(CGImageRef img,BOOL portrait);
