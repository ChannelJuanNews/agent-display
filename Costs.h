#import <Foundation/Foundation.h>

@class Roster;
@interface SessionCost : NSObject
@property(readonly) double dollars, childDollars;
// The part from requests stamped on the current local day.
@property(readonly) double today;
@property(readonly) NSUInteger requests;
@property(readonly) BOOL partial;
@property(readonly) NSString *amount, *summary;
- (instancetype)initWithDollars:(double)usd child:(double)child requests:(NSUInteger)n partial:(BOOL)partial;
- (instancetype)initWithDollars:(double)usd child:(double)child requests:(NSUInteger)n partial:(BOOL)partial today:(double)today;
@end

// The menu app owns one reader on its scanner queue. A nil path keeps tests
// and offline tools independent of the user's cost cache.
@interface CostReader : NSObject
- (instancetype)initWithCacheFile:(NSString *)path;
- (void)update:(Roster *)roster;
@property(readonly) NSUInteger startupRestored;
@property(readonly) uint64_t startupBytes;
@end

// Calculate estimates on the scanner queue, never on the panel draw loop.
void updateTokenCosts(Roster *roster);

// Format the open sessions' daily estimates for both the menu and the panel.
// Returns nil if no session has a priced reading.
NSString *todayCostText(Roster *roster);
