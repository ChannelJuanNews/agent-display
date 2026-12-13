#import "Agents.h"
int main(void) { @autoreleasepool {
    Roster *r=readRoster(NSHomeDirectory());
    NSLog(@"%lu Codex, %lu Claude. %@",r.codex.count,r.claude.count,r.warning);
    for(Session *s in [r.codex arrayByAddingObjectsFromArray:r.claude]) {
        NSLog(@"%@  %@  %@  %@  %@  %@ calls  %@  %@  (%.7f)",s.label,s.tag,phaseName(s.phase),elapsedTime(s.since,NSDate.date.timeIntervalSince1970),s.context.summary?:@"Context unavailable",s.toolText,s.actionText,s.cost.summary?:@"No estimate",s.cost.dollars);
    }
} return 0; }
