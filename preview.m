#import "Board.h"
int main(){ @autoreleasepool {
    Roster *r=readRoster(NSHomeDirectory());
    observeTransitions(nil,r,NSDate.date.timeIntervalSince1970);
    CGImageRef view=drawBoard(r,NSDate.date.timeIntervalSince1970,1);
    [encodeFrame(view,NO) writeToFile:@"build/board.png" atomically:YES];
    [encodeFrame(view,YES) writeToFile:@"build/board.jpg" atomically:YES];
    CGImageRelease(view);
} return 0;}
