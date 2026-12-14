#import <Foundation/Foundation.h>

// A snapshot of the context in use. A missing count is different from zero.
@interface ContextUsage : NSObject
@property(readonly) NSNumber *used, *window;
@property(readonly) NSNumber *toolCalls;
@property(readonly) BOOL partialTools;
@property(readonly) NSString *usedText, *windowText, *summary;
@property(readonly,copy) NSString *sourceFile, *activity;
- (instancetype)initWithUsed:(NSNumber *)used window:(NSNumber *)window;
@end

ContextUsage *codexContext(NSString *home, NSString *sessionID, NSString *rollout);
ContextUsage *claudeContext(NSString *home, NSDictionary *registry);
ContextUsage *antigravityContext(NSString *home, NSString *conversationID);
// Only the app scanner persists Claude's working limits. Readers stay read-only.
void refreshClaudeWindowCache(NSString *home);
