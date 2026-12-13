#import <Foundation/Foundation.h>
#import "Context.h"
#import "Costs.h"

typedef NS_ENUM(NSInteger, Phase) {
    Open, Idle, Shell, Working, Waiting, Failed, Paused
};

typedef NS_ENUM(NSInteger, InputNeed) {
    NoInput, CheckAgent, AnswerQuestion, ReviewApproval, CheckDialog
};

@interface Session : NSObject
@property(copy) NSString *key, *label, *tag, *activity;
@property BOOL codex;
@property Phase phase;
@property InputNeed need;
@property NSTimeInterval since, opened, completedAt;
@property NSNumber *toolCalls;
@property BOOL partialTools;
@property ContextUsage *context;
@property(copy) NSString *model;
@property SessionCost *cost;
- (NSString *)actionText;
- (NSString *)toolText;
- (NSString *)identifier;
@end

@interface Roster : NSObject
@property(copy) NSArray<Session *> *codex, *claude;
@property(copy) NSString *warning;
@property BOOL hideTools;
- (NSUInteger)count;
- (NSUInteger)countFor:(Phase)p;
- (NSArray<Session *> *)waiting;
@end

Roster *readRoster(NSString *home);
// Carry terminal identities across scans while a shared writer is still alive.
Roster *readRosterAfter(NSString *home, Roster *previous);
NSString *phaseName(Phase p);
NSString *elapsedTime(NSTimeInterval start, NSTimeInterval now);
BOOL observeTransitions(Roster *previous,Roster *next,NSTimeInterval now);
void applyCodexStatus(Session *session,NSDictionary *status);
