#import <Foundation/Foundation.h>
#import "Context.h"
#import "Costs.h"

typedef NS_ENUM(NSInteger, Phase) {
    Open, Idle, Shell, Working, Waiting, Failed, Paused
};

typedef NS_ENUM(NSInteger, InputNeed) {
    NoInput, CheckAgent, AnswerQuestion, ReviewApproval, CheckDialog
};

typedef NS_ENUM(NSInteger, Provider) { ProviderClaude, ProviderCodex, ProviderAntigravity };
NSString *providerName(Provider provider);

@interface Session : NSObject
@property(copy) NSString *key, *label, *tag, *activity;
@property Provider provider;
@property(readonly) BOOL codex;
@property(readonly) BOOL antigravity;
@property Phase phase;
@property InputNeed need;
@property NSTimeInterval since, opened, completedAt;
@property NSNumber *toolCalls;
@property BOOL partialTools;
@property ContextUsage *context;
@property(copy) NSString *model;
@property SessionCost *cost;
// Antigravity reports steps independently of terminal tool calls and token usage.
@property NSNumber *steps;
@property(copy) NSString *project;
@property BOOL subagent;
@property NSUInteger workers, activeWorkers, backgroundTasks;
- (NSString *)actionText;
- (NSString *)toolText;
- (NSString *)identifier;
@end

@interface Roster : NSObject
@property(copy) NSArray<Session *> *codex, *claude, *antigravity;
@property(readonly) NSArray<NSArray<Session *> *> *groups;
@property(copy) NSString *warning;
@property BOOL hideTools;
- (NSUInteger)count;
- (NSUInteger)countFor:(Phase)p;
- (NSArray<Session *> *)waiting;
@end

Roster *readRoster(NSString *home);
// Carry terminal identities across scans while a shared writer is still alive.
Roster *readRosterAfter(NSString *home, Roster *previous);
Roster *readDisplayRoster(NSString *home,Roster *previous,BOOL includeAntigravity,CostReader *costs);
NSString *phaseName(Phase p);
NSString *elapsedTime(NSTimeInterval start, NSTimeInterval now);
BOOL observeTransitions(Roster *previous,Roster *next,NSTimeInterval now);
void applyCodexStatus(Session *session,NSDictionary *status);
