#import "Agents.h"

// Used only on the serial session scanner. One local, read-only client.
@interface CodexMonitor : NSObject
- (instancetype)initWithSocketPath:(NSString *)path;
- (BOOL)refresh:(NSArray<Session *> *)sessions;
- (void)disconnect;
@end
