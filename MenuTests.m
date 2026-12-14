#define main agentDisplayEntry
#import "Main.m"
#undef main
#define EXPECT(x) do{ if(!(x)) {fprintf(stderr,"Failed at %d\n",__LINE__);return 1;} }while(0)
int main(void){
    @autoreleasepool {
        AppDelegate *a=[AppDelegate new];
        a.worker=dispatch_queue_create("local.test",DISPATCH_QUEUE_SERIAL);
        a.sessionMenu=[[NSMenu alloc] initWithTitle:@"Open sessions"];
        a.costMenu=[[NSMenu alloc] initWithTitle:@"Estimated token costs"];
        a.listed=readRoster(NSHomeDirectory());
        [a menuNeedsUpdate:a.sessionMenu];
        EXPECT((NSUInteger)a.sessionMenu.numberOfItems>=a.listed.count);
        NSUInteger count=0;
        for(NSMenuItem *row in a.sessionMenu.itemArray) if([row.title containsString:@" — "])count++;
        EXPECT(count==a.listed.count);
        Session *demo=[Session new];
        demo.codex=YES;demo.label=@"Demo";demo.tag=@"AB12";
        demo.context=[[ContextUsage alloc] initWithUsed:@232909 window:@258400];
        demo.cost=[[SessionCost alloc] initWithDollars:42.50 child:0 requests:15 partial:NO];
        a.listed=[Roster new];a.listed.codex=@[demo];
        [a menuNeedsUpdate:a.sessionMenu];
        EXPECT([a.sessionMenu.itemArray.lastObject.title containsString:@"232,909 / 258,400 tokens (90%)"]);
        EXPECT([a.sessionMenu.itemArray.lastObject.toolTip containsString:@"$42.50"]);
        [a menuNeedsUpdate:a.costMenu];
        EXPECT([a.costMenu.itemArray.lastObject.title containsString:@"$42.50 USD · 15 requests"]);
        Session *secondary=[Session new];secondary.label=@"Demo";secondary.tag=@"T17";
        a.listed.claude=@[secondary];
        [a menuNeedsUpdate:a.costMenu];
        EXPECT([a.costMenu.itemArray.lastObject.title containsString:@"No estimate available"]);
        secondary.cost=[[SessionCost alloc] initWithDollars:11.10 child:2.32 requests:10 partial:YES];
        [a menuNeedsUpdate:a.costMenu];
        EXPECT([a.costMenu.itemArray.lastObject.title containsString:@"$11.10+"]);
        EXPECT([a.costMenu.itemArray.lastObject.title containsString:@"includes $2.32 from subagents"]);
        // The cost menu opens with today's total across open sessions.
        demo.cost=[[SessionCost alloc] initWithDollars:42.50 child:0 requests:15 partial:NO today:12];
        secondary.cost=[[SessionCost alloc] initWithDollars:11.10 child:2.32 requests:10 partial:YES today:3.10];
        [a menuNeedsUpdate:a.costMenu];
        EXPECT([a.costMenu.itemArray[1].title isEqual:@"Today so far: $15.10+ USD across open sessions"]);
        demo.cost=[[SessionCost alloc] initWithDollars:42.50 child:0 requests:15 partial:NO];
        secondary.cost=nil;
        [a menuNeedsUpdate:a.costMenu];
        EXPECT([a.costMenu.itemArray[1].title isEqual:@"Today so far: $0.00 USD across open sessions"]);
        a.listed.claude=@[];
        demo.context=nil;
        [a menuNeedsUpdate:a.sessionMenu];
        EXPECT([a.sessionMenu.itemArray.lastObject.title containsString:@"Context unavailable"]);
        demo.phase=Waiting;demo.need=AnswerQuestion;
        a.attention=[[NSMenuItem alloc] initWithTitle:@"" action:NULL keyEquivalent:@""];
        [a showRequests:a.listed.waiting fresh:NO];
        [a menuNeedsUpdate:a.sessionMenu];
        EXPECT(!a.attention.hidden && [a.attention.title containsString:@"Answer question"]);
        EXPECT([a.sessionMenu.itemArray.firstObject.title isEqual:@"Needs you"]);
        EXPECT([a.sessionMenu.itemArray.lastObject.title containsString:@"AB12"]);
        EXPECT(a.sessionMenu.itemArray.count==2);
        a.listed=[Roster new];
        a.listed.codex=@[];a.listed.claude=@[];
        [a showRequests:a.listed.waiting fresh:NO];
        [a menuNeedsUpdate:a.sessionMenu];
        [a menuNeedsUpdate:a.costMenu];
        EXPECT(a.attention.hidden && !a.attention.title.length);
        EXPECT(a.sessionMenu.numberOfItems==1 && [a.sessionMenu.itemArray.lastObject.title isEqual:@"No open sessions"]);
        EXPECT(a.costMenu.numberOfItems==2 && [a.costMenu.itemArray.lastObject.title isEqual:@"No open sessions"]);
        // Exercise the real menu actions with an isolated preference domain.
        NSString *suite=[@"com.juan.agent-display.tests." stringByAppendingString:NSUUID.UUID.UUIDString];
        NSUserDefaults *prefs=[[NSUserDefaults alloc] initWithSuiteName:suite];
        [a setupControls:prefs];
        [a toggleChime:nil];
        EXPECT(a.chimeItem.state==NSControlStateValueOn && [prefs boolForKey:@"inputChime"]);
        a.timer=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,a.worker);
        dispatch_source_set_event_handler(a.timer,^{});
        [a scheduleFrames];
        dispatch_resume(a.timer);
        EXPECT([a.rateItem.title isEqual:@"Lower frame rate"] && a.rateItem.action==@selector(toggleFrameRate:));
        EXPECT(a.rateItem.state==NSControlStateValueOff && a.animationFPS==15);
        [a toggleFrameRate:nil];dispatch_sync(a.worker,^{});
        EXPECT(a.rateItem.state==NSControlStateValueOn && a.animationFPS==10);
        AppDelegate *reopened=[AppDelegate new];
        [reopened setupControls:[[NSUserDefaults alloc] initWithSuiteName:suite]];
        EXPECT(reopened.rateItem.state==NSControlStateValueOn && reopened.animationFPS==10);
        EXPECT(reopened.chimeItem.state==NSControlStateValueOn);
        [a toggleTools:nil];dispatch_sync(a.worker,^{});
        EXPECT(a.hideTools && a.toolsItem.state==NSControlStateValueOff);
        [a toggleTools:nil];dispatch_sync(a.worker,^{});
        EXPECT(!a.hideTools && a.toolsItem.state==NSControlStateValueOn);
        [a toggleMotion:nil];dispatch_sync(a.worker,^{});
        EXPECT(a.reduceMotion && a.motion.state==NSControlStateValueOn && a.animationFPS==10);
        [a toggleMotion:nil];dispatch_sync(a.worker,^{});
        EXPECT(!a.reduceMotion && a.motion.state==NSControlStateValueOff && a.animationFPS==10);
        [a togglePause:nil];dispatch_sync(a.worker,^{});
        EXPECT(a.pauseUpdates);
        [a toggleFrameRate:nil];dispatch_sync(a.worker,^{});
        EXPECT(a.pauseUpdates && !a.reduceMotion && a.animationFPS==15);
        EXPECT(a.rateItem.state==NSControlStateValueOff && ![prefs boolForKey:@"lowerFrameRate"]);
        EXPECT([prefs boolForKey:@"inputChime"]);
        [a togglePause:nil];dispatch_sync(a.worker,^{});
        EXPECT(!a.pauseUpdates);
        dispatch_source_cancel(a.timer);
        [prefs removePersistentDomainForName:suite];
        puts("PASS • Lower frame rate defaults to 15 fps, remembers 10 fps and respects reduce motion and pause");
        printf("PASS • Native roster menu with %ld entries, cost estimates, token counts, tool count toggle, reduce motion, pause and resume\n",(long)count);
    }
    return 0;
}
