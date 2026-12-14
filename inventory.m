#import "Agents.h"
int main(void) { @autoreleasepool {
    Roster *r=readRoster(NSHomeDirectory());
    NSLog(@"%lu Codex, %lu Claude, %lu Antigravity. %@ Today %@",r.codex.count,r.claude.count,r.antigravity.count,r.warning,todayCostText(r)?:@"—");
    for(NSArray *group in r.groups)for(Session *s in group) {
        if(s.antigravity){
            NSLog(@"%@  %@  %@  %@  %@  %@ steps  %@ calls  %@  %lu/%lu workers  %lu bg  %@",
                  s.label,s.tag,phaseName(s.phase),s.activity?:@"",s.context.summary?:@"Context unavailable",
                  s.steps?:@"—",s.toolText,s.actionText,s.activeWorkers,s.workers,s.backgroundTasks,s.cost.summary?:@"No estimate");
            continue;
        }
        NSLog(@"%@  %@  %@  %@  %@  %@ calls  %@  %@  (%.7f)",s.label,s.tag,phaseName(s.phase),elapsedTime(s.since,NSDate.date.timeIntervalSince1970),s.context.summary?:@"Context unavailable",s.toolText,s.actionText,s.cost.summary?:@"No estimate",s.cost.dollars);
    }
} return 0; }
