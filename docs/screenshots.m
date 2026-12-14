// Use the actual LCD renderer with fixed, fictional data. Never call readRoster.
#import "Board.h"

static const NSTimeInterval start=1797094200;

static Session *example(BOOL codex,NSString *label,NSString *tag,Phase phase,
                        int elapsed,int tokens,int calls,double cost) {
    Session *s=[Session new];
    s.provider=codex?ProviderCodex:ProviderClaude;
    s.label=label;
    s.key=s.tag=tag;
    s.phase=phase;
    s.since=start-elapsed;
    s.toolCalls=@(calls);
    s.cost=[[SessionCost alloc] initWithDollars:cost child:0 requests:calls partial:NO today:cost];
    s.context=[[ContextUsage alloc] initWithUsed:@(tokens) window:codex?@258400:@200000];
    return s;
}

static void screenshot(Roster *r,int tick,NSString *path) {
    CGImageRef frame=drawBoard(r,start+tick/15.,tick+34);
    if (!frame) exit(1);
    BOOL ok=[encodeFrame(frame,NO) writeToFile:path atomically:YES];
    CGImageRelease(frame);
    if (!ok) { NSLog(@"Failed to write %@",path); exit(1); }
}

int main(int argc,const char **argv) {
    @autoreleasepool {
        [NSTimeZone setDefaultTimeZone:[NSTimeZone timeZoneForSecondsFromGMT:0]];
        Roster *r=[Roster new];
        r.codex=@[example(YES,@"Atlas API",@"A12C",Working,254,129320,18,2.36),
                  example(YES,@"Docs Site",@"BE83",Idle,720,36760,5,.42)];
        r.codex[0].activity=@"Editing";
        r.claude=@[example(NO,@"iOS Client",@"T01",Working,122,117400,8,1.28),
                   example(NO,@"Build Tools",@"T04",Shell,186,82752,24,3.14)];
        screenshot(r,0,@"docs/images/overview.png");
        Session *ios=r.claude[0];
        ios.phase=Waiting;
        ios.need=ReviewApproval;
        ios.since=start-32;
        screenshot(r,0,@"docs/images/approval.png");

        if (argc==2 && !strcmp(argv[1],"--motion")) {
            for (int tick=0;tick<105;tick++) @autoreleasepool {
                ios.phase=tick<30 || tick>=75 ? Working : Waiting;
                ios.since=tick<30 ? start-122 : tick<75 ? start+2 : start+5;
                ios.need=ios.phase==Waiting ? ReviewApproval : NoInput;
                if (tick==75) ios.toolCalls=@9;
                screenshot(r,tick,[NSString stringWithFormat:@"build/doc-frames/%03d.png",tick]);
            }
        }

        ios.phase=Working;
        ios.since=start-122;
        ios.need=NoInput;
        ios.toolCalls=@8;
        Session *lead=[Session new],*worker=[Session new];
        lead.provider=worker.provider=ProviderAntigravity;
        lead.label=worker.project=@"Atlas Web";
        lead.key=lead.tag=@"68AC";lead.steps=@124;lead.workers=lead.activeWorkers=1;
        lead.phase=Idle;lead.since=start-94;
        worker.label=@"Accessibility";worker.subagent=YES;
        worker.key=worker.tag=@"45EF";worker.steps=@38;
        worker.phase=Working;worker.since=start-89;
        r.antigravity=@[lead,worker];
        screenshot(r,0,@"docs/images/antigravity.png");
        r.antigravity=@[];
        r.codex=[r.codex arrayByAddingObjectsFromArray:@[
            example(YES,@"Search",@"CD52",Working,840,225130,32,4.05),
            example(YES,@"Gateway",@"A310",Idle,187,91343,9,.64),
            example(YES,@"Payments",@"3C81",Working,65,56732,4,.92),
            example(YES,@"Reports",@"C104",Paused,756,199864,25,3.26)]];
        r.claude=[r.claude arrayByAddingObjectsFromArray:@[
            example(NO,@"Android",@"T02",Idle,380,78643,16,1.83),
            example(NO,@"CLI",@"T06",Working,167,31480,7,.38),
            example(NO,@"Tests",@"T09",Working,317,92730,12,1.22),
            example(NO,@"Design Kit",@"T03",Idle,493,56342,15,.73)]];
        screenshot(r,0,@"docs/images/twelve-sessions.png");
    }
    return 0;
}
