#import <Cocoa/Cocoa.h>
#import <mach/mach_time.h>
#import "Board.h"
#import "Panel.h"
#import "CodexMonitor.h"

static NSString *statusPath(void) {
    return [NSTemporaryDirectory() stringByAppendingPathComponent:@"com.juan.agent-display.status.json"];
}

static NSString *capturePath(NSString *kind){
    return [NSTemporaryDirectory() stringByAppendingPathComponent:[@"com.juan.agent-display." stringByAppendingString:kind]];
}
// Only an explicitly requested frame is saved. The app uses a fixed per-user
// temporary location. Its USB render queue never opens a caller-specified path.
static void fulfillRequest(NSData *jpeg) {
    NSString *request=capturePath(@"request");
    if (![[NSFileManager defaultManager] fileExistsAtPath:request]) return;
    if([jpeg writeToFile:capturePath(@"ack.jpg") atomically:YES])
        [NSFileManager.defaultManager removeItemAtPath:request error:nil];
}
static int copyFrame(NSString *dest){
    NSFileManager *fm=NSFileManager.defaultManager;
    NSString *request=capturePath(@"request"),*ack=capturePath(@"ack.jpg");
    if(![[NSData data] writeToFile:request atomically:YES])return 1;
    for(int i=0;i<100;i++) {
        usleep(50000);
        if(![fm fileExistsAtPath:request]) {
            NSData *data=[NSData dataWithContentsOfFile:ack];
            if (!data.length)return 2;
            if(![data writeToFile:dest atomically:YES])return 3;
            [fm removeItemAtPath:ack error:nil];
            printf("Copied %lu acknowledged JPEG bytes\n",data.length);return 0;
        }
    }
    [fm removeItemAtPath:request error:nil];
    fprintf(stderr,"No fresh LCD acknowledgment. Check if the app is paused or disconnected.\n");
    return 4;
}

@interface AppDelegate : NSObject<NSApplicationDelegate,NSMenuDelegate>
@property NSStatusItem *icon;
@property NSMenuItem *displayInfo, *counts, *toggle, *motion, *rateItem, *toolsItem, *chimeItem, *attention;
@property NSMenuItem *antigravityItem;
@property NSUserDefaults *preferences;
@property NSMenu *sessionMenu, *costMenu;
@property Roster *listed;
@property dispatch_queue_t worker, scanner;
@property CodexMonitor *monitor;
@property CostReader *costReader;
@property dispatch_source_t timer, shutdownSignal;
@property(nonatomic) BOOL pauseUpdates,reduceMotion,lowerFrameRate,sleeping,hideTools,hideAntigravity;
@end

@implementation AppDelegate {
    Roster *roster;
    double scanTime,reportTime,nextAttempt,nextPaint;
    NSUInteger frames, scans, faults;
    BOOL scanning;
}
-(NSMenuItem *)add:(NSString *)title action:(SEL)sel {
    NSMenuItem *item=[[NSMenuItem alloc] initWithTitle:title action:sel keyEquivalent:@""];
    item.target=self;
    [self.icon.menu addItem:item];
    return item;
}
-(void)setupControls:(NSUserDefaults *)preferences {
    self.preferences=preferences;
    self.toolsItem=[self add:@"Show tool calls" action:@selector(toggleTools:)];
    self.toolsItem.state=NSControlStateValueOn;
    self.antigravityItem=[self add:@"Show Antigravity" action:@selector(toggleAntigravity:)];
    self.antigravityItem.toolTip=@"Show local Antigravity sessions and subagents while the desktop app is open.";
    self.hideAntigravity=[preferences boolForKey:@"hideAntigravity"];
    self.antigravityItem.state=self.hideAntigravity?NSControlStateValueOff:NSControlStateValueOn;
    self.chimeItem=[self add:@"Chime when input is needed" action:@selector(toggleChime:)];
    self.chimeItem.state=[preferences boolForKey:@"inputChime"]?NSControlStateValueOn:NSControlStateValueOff;
    self.toggle=[self add:@"Pause updates" action:@selector(togglePause:)];
    self.motion=[self add:@"Reduce motion" action:@selector(toggleMotion:)];
    self.rateItem=[self add:@"Lower frame rate" action:@selector(toggleFrameRate:)];
    self.rateItem.toolTip=@"Use 10 fps for active animations to save CPU. Sessions still refresh about once a second.";
    self.lowerFrameRate=[preferences boolForKey:@"lowerFrameRate"];
    self.rateItem.state=self.lowerFrameRate?NSControlStateValueOn:NSControlStateValueOff;
}
-(NSUInteger)animationFPS { return self.lowerFrameRate?10:15; }
-(void)scheduleFrames {
    dispatch_source_set_timer(self.timer,DISPATCH_TIME_NOW,NSEC_PER_SEC/self.animationFPS,3*NSEC_PER_MSEC);
}
-(void)applicationDidFinishLaunching:(NSNotification *)note {
    self.icon=[NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    self.icon.button.image=[NSImage imageWithSystemSymbolName:@"terminal" accessibilityDescription:@"Agent Display"];
    self.icon.button.toolTip=@"Agent Display";
    self.icon.menu=[NSMenu new];
    self.displayInfo=[self add:@"Connecting to LIAN LI…" action:NULL];
    self.counts=[self add:@"Reading local sessions…" action:NULL];
    self.attention=[self add:@"" action:NULL];
    self.attention.hidden=YES;
    [self.icon.menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *list=[self add:@"Open sessions" action:NULL];
    self.sessionMenu=[[NSMenu alloc] initWithTitle:@"Open sessions"];
    self.sessionMenu.delegate=self;
    list.submenu=self.sessionMenu;
    NSMenuItem *costs=[self add:@"Estimated token costs" action:NULL];
    self.costMenu=[[NSMenu alloc] initWithTitle:@"Estimated token costs"];
    self.costMenu.delegate=self;
    costs.submenu=self.costMenu;
    [self.icon.menu addItem:NSMenuItem.separatorItem];
    [self setupControls:NSUserDefaults.standardUserDefaults];
    [self add:@"Reconnect screen" action:@selector(reconnect:)];
    [self.icon.menu addItem:NSMenuItem.separatorItem];
    [self add:@"Quit Agent Display" action:@selector(quit:)].keyEquivalent=@"q";
    self.worker=dispatch_queue_create("com.juan.agent-display.render",DISPATCH_QUEUE_SERIAL);
    self.scanner=dispatch_queue_create("com.juan.agent-display.scanner",DISPATCH_QUEUE_SERIAL);
    self.costReader=[[CostReader alloc] initWithCacheFile:[NSHomeDirectory()
        stringByAppendingPathComponent:@"Library/Caches/com.juan.agent-display/token-costs-v1.cache"]];
    self.monitor=[[CodexMonitor alloc] initWithSocketPath:[NSHomeDirectory() stringByAppendingPathComponent:@".codex/app-server-control/app-server-control.sock"]];
    self.timer=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,self.worker);
    [self scheduleFrames];
    __weak AppDelegate *weakSelf=self;
    dispatch_source_set_event_handler(self.timer,^{@autoreleasepool{[weakSelf refresh];}});
    dispatch_resume(self.timer);
    signal(SIGTERM,SIG_IGN);
    self.shutdownSignal=dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL,SIGTERM,0,dispatch_get_main_queue());
    dispatch_source_set_event_handler(self.shutdownSignal,^{[NSApp terminate:nil];});
    dispatch_resume(self.shutdownSignal);
    NSNotificationCenter *center=NSWorkspace.sharedWorkspace.notificationCenter;
    [center addObserver:self selector:@selector(sleep:) name:NSWorkspaceWillSleepNotification object:nil];
    [center addObserver:self selector:@selector(wake:) name:NSWorkspaceDidWakeNotification object:nil];
}
-(void)updateCosts:(NSMenu *)menu {
    [menu removeAllItems];
    Roster *snapshot=self.listed;
    [menu addItem:[NSMenuItem sectionHeaderWithTitle:@"Standard API estimates in USD · Plan charges may differ"]];
    if(snapshot.count){
        NSString *amount=todayCostText(snapshot);
        NSString *title=amount?[NSString stringWithFormat:@"Today so far: %@ USD across open sessions",amount]
                              :@"Today so far: No estimate available";
        NSMenuItem *row=[menu addItemWithTitle:title action:NULL keyEquivalent:@""];
        row.attributedTitle=[[NSAttributedString alloc] initWithString:title attributes:@{NSForegroundColorAttributeName:NSColor.labelColor}];
    }
    for(NSArray *group in snapshot.groups){
        if(!group.count)continue;
        Session *first=group.firstObject;
        [menu addItem:NSMenuItem.separatorItem];
        [menu addItem:[NSMenuItem sectionHeaderWithTitle:providerName(first.provider)]];
        if(first.antigravity && group.count==1 && !first.steps && !first.context && !first.cost){
            [menu addItemWithTitle:first.activity?:@"No active session" action:NULL keyEquivalent:@""];
            continue;
        }
        for(Session *s in group){
            NSString *title=[NSString stringWithFormat:@"%@  ·  %@  —  %@",s.label,s.tag,s.cost.summary?:@"No estimate available"];
            NSMenuItem *row=[menu addItemWithTitle:title action:NULL keyEquivalent:@""];
            row.attributedTitle=[[NSAttributedString alloc] initWithString:title attributes:@{NSForegroundColorAttributeName:NSColor.labelColor}];
        }
    }
    if(!snapshot.count)[menu addItemWithTitle:@"No open sessions" action:NULL keyEquivalent:@""];
}
-(void)menuNeedsUpdate:(NSMenu *)menu{
    if(menu==self.costMenu){[self updateCosts:menu];return;}
    if(menu!=self.sessionMenu)return;
    [menu removeAllItems];
    Roster *snap=self.listed;
    NSArray *pending=snap.waiting?:@[];
    NSPredicate *normal=[NSPredicate predicateWithBlock:^BOOL(Session *s,NSDictionary *bindings){(void)bindings;return s.phase!=Waiting;}];
    NSMutableArray *sections=[NSMutableArray arrayWithObject:pending];
    for(NSArray *group in snap.groups)[sections addObject:[group filteredArrayUsingPredicate:normal]];
    for(NSArray *items in sections){
        if(!items.count)continue;
        if(menu.numberOfItems)[menu addItem:NSMenuItem.separatorItem];
        Session *first=items.firstObject;
        [menu addItem:[NSMenuItem sectionHeaderWithTitle:first.phase==Waiting?@"Needs you":providerName(first.provider)]];
        for(Session *s in items){
            BOOL waiting=s.phase==Waiting;
            NSString *name=waiting?[NSString stringWithFormat:@"%@  ·  %@",providerName(s.provider),s.label]:s.label;
            NSString *label=[NSString stringWithFormat:@"%@  ·  %@  —  %@  %@",name,s.tag,waiting?s.actionText:s.activity?:phaseName(s.phase),elapsedTime(s.since,NSDate.date.timeIntervalSince1970)];
            if(s.antigravity){
                if(s.context)label=[label stringByAppendingFormat:@"  ·  %@",s.context.summary];
                if(s.steps)label=[label stringByAppendingFormat:@"  ·  %@ steps",s.steps];
                if(s.subagent && s.project)label=[label stringByAppendingFormat:@"  ·  %@",s.project];
                if(s.workers)label=[label stringByAppendingFormat:@"  ·  %lu/%lu workers active",s.activeWorkers,s.workers];
                if(s.backgroundTasks)label=[label stringByAppendingFormat:@"  ·  %lu bg %@",s.backgroundTasks,s.backgroundTasks==1?@"task":@"tasks"];
            }else label=[label stringByAppendingFormat:@"  ·  %@",s.context.summary?:@"Context unavailable"];
            if(s.toolCalls)label=[label stringByAppendingFormat:@"  ·  %@ calls",s.toolText];
            NSMenuItem *row=[[NSMenuItem alloc] initWithTitle:label action:NULL keyEquivalent:@""];
            row.toolTip=s.cost.summary;
            row.attributedTitle=[[NSAttributedString alloc] initWithString:label attributes:@{NSForegroundColorAttributeName:NSColor.labelColor}];
            [menu addItem:row];
        }
    }
    if(!menu.numberOfItems)[menu addItemWithTitle:@"No open sessions" action:NULL keyEquivalent:@""];
}
-(void)toggleTools:(id)sender {
    BOOL hide=self.toolsItem.state==NSControlStateValueOn;
    self.toolsItem.state=hide?NSControlStateValueOff:NSControlStateValueOn;
    dispatch_async(self.worker,^{self.hideTools=hide;self->scanTime=0;self->nextPaint=0;});
}
-(void)toggleAntigravity:(id)sender {
    BOOL hide=self.antigravityItem.state==NSControlStateValueOn;
    self.antigravityItem.state=hide?NSControlStateValueOff:NSControlStateValueOn;
    [self.preferences setBool:hide forKey:@"hideAntigravity"];
    dispatch_async(self.worker,^{self.hideAntigravity=hide;self->scanTime=0;});
}
-(void)toggleChime:(id)sender {
    BOOL on=self.chimeItem.state==NSControlStateValueOff;
    self.chimeItem.state=on?NSControlStateValueOn:NSControlStateValueOff;
    [self.preferences setBool:on forKey:@"inputChime"];
}
-(void)showRequests:(NSArray<Session *> *)pending fresh:(BOOL)fresh {
    NSUInteger n=pending.count;
    self.icon.length=n?NSVariableStatusItemLength:NSSquareStatusItemLength;
    self.icon.button.image=[NSImage imageWithSystemSymbolName:n?@"bell.badge.fill":@"terminal"
                              accessibilityDescription:n?@"Agent needs input":@"Agent Display"];
    self.icon.button.contentTintColor=n?NSColor.systemYellowColor:nil;
    self.icon.button.imagePosition=n?NSImageLeft:NSImageOnly;
    self.icon.button.title=n?[NSString stringWithFormat:@" %lu",n]:@"";
    self.attention.hidden=!n;
    Session *s=pending.firstObject;
    self.attention.title=n?[NSString stringWithFormat:@"%@  ·  %@  ·  %@  —  %@",providerName(s.provider),s.label,s.tag,s.actionText]:@"";
    if(n && fresh && self.chimeItem.state==NSControlStateValueOn)[[NSSound soundNamed:@"Glass"] play];
}
-(void)togglePause:(id)sender{
    BOOL paused=[self.toggle.title isEqual:@"Pause updates"];
    self.toggle.title=paused?@"Resume updates":@"Pause updates";
    dispatch_async(self.worker,^{self.pauseUpdates=paused;panelClose();self->nextAttempt=0;self->reportTime=0;});
}
-(void)toggleMotion:(id)sender{
    BOOL reduced=self.motion.state==NSControlStateValueOff;
    self.motion.state=reduced?NSControlStateValueOn:NSControlStateValueOff;
    dispatch_async(self.worker,^{self.reduceMotion=reduced;self->nextPaint=0;});
}
-(void)toggleFrameRate:(id)sender {
    BOOL lower=self.rateItem.state==NSControlStateValueOff;
    self.rateItem.state=lower?NSControlStateValueOn:NSControlStateValueOff;
    [self.preferences setBool:lower forKey:@"lowerFrameRate"];
    dispatch_async(self.worker,^{
        self.lowerFrameRate=lower;
        [self scheduleFrames];
        self->reportTime=0;
    });
}
-(void)reconnect:(id)sender{
    dispatch_async(self.worker,^{panelClose();self->nextAttempt=0;self->scanTime=0;});
}
-(void)sleep:(id)sender{dispatch_async(self.worker,^{self.sleeping=YES;panelClose();});}
-(void)wake:(id)sender{dispatch_async(self.worker,^{self.sleeping=NO;self->nextAttempt=0;self->scanTime=0;});}
-(void)quit:(id)sender{[NSApp terminate:nil];}
-(void)applicationWillTerminate:(NSNotification *)note {
    dispatch_source_cancel(self.timer);
    dispatch_sync(self.worker,^{panelClose();});
    [NSFileManager.defaultManager removeItemAtPath:statusPath() error:nil];
}
-(void)report:(double)wall connected:(BOOL)ok {
    NSString *status=self.pauseUpdates?@"Updates paused":ok?@"LIAN LI 8.8″  ·  Live":[NSString stringWithUTF8String:panelError()];
    NSString *extra=roster.antigravity.count?[NSString stringWithFormat:@"   ·   %lu Antigravity",roster.antigravity.count]:@"";
    NSString *counts=[NSString stringWithFormat:@"%lu Codex   ·   %lu Claude%@   ·   %lu working",roster.codex.count,roster.claude.count,extra,[roster countFor:Working]];
    NSUInteger pending=[roster countFor:Waiting];
    NSString *summary=pending?[counts stringByAppendingFormat:@"   ·   %lu awaiting input",pending]:counts;
    NSString *warning=roster.warning;
    dispatch_async(dispatch_get_main_queue(),^{
        self.displayInfo.title=status;
        self.counts.title=summary;
        NSString *note=pending?self.attention.title:warning;
        self.icon.button.toolTip=[NSString stringWithFormat:@"Agent Display — %@\n%@%@",status,summary,note.length?[@"\n" stringByAppendingString:note]:@""];
    });
    NSString *version=[NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    NSDictionary *data=@{@"pid":@(getpid()),@"version":version?:@"dev",@"time":@(wall),@"state":status,@"acknowledged":@(frames),
        @"scans":@(scans),@"toolCounts":@(!self.hideTools),@"reducedMotion":@(self.reduceMotion),@"faults":@(faults),@"codex":@(roster.codex.count),@"claude":@(roster.claude.count),
        @"antigravity":@(roster.antigravity.count),@"showAntigravity":@(!self.hideAntigravity),
        @"costStartupRestored":@(self.costReader.startupRestored),@"costStartupBytes":@(self.costReader.startupBytes),
        @"animationFPS":@(self.animationFPS),@"working":@([roster countFor:Working]),@"waiting":@([roster countFor:Waiting]),@"warning":roster.warning?:@""};
    [[NSJSONSerialization dataWithJSONObject:data options:0 error:nil] writeToFile:statusPath() atomically:YES];
}
-(void)scan {
    scanning=YES;
    Roster *previous=roster;
    BOOL hideAntigravity=self.hideAntigravity;
    dispatch_async(self.scanner,^{@autoreleasepool{
        refreshClaudeWindowCache(NSHomeDirectory());
        Roster *next=readDisplayRoster(NSHomeDirectory(),previous,!hideAntigravity,self.costReader);
        if(![self.monitor refresh:next.codex] && !next.warning.length)next.warning=@"Codex alerts offline";
        dispatch_async(self.worker,^{
            self->scanning=NO;
            if(self.sleeping || self.pauseUpdates || hideAntigravity!=self.hideAntigravity)return;
            Roster *last=self->roster;
            BOOL fresh=observeTransitions(last,next,NSDate.date.timeIntervalSince1970);
            NSArray *pending=next.waiting;
            BOOL changed=fresh || !last || pending.count!=[last countFor:Waiting] ||
                         last.codex.count!=next.codex.count || last.claude.count!=next.claude.count ||
                         last.antigravity.count!=next.antigravity.count;
            next.hideTools=self.hideTools;
            self->roster=next;
            self->scans++;
            self->nextPaint=0;
            if(changed)self->reportTime=0;
            dispatch_async(dispatch_get_main_queue(),^{
                self.listed=next;
                if(changed)[self showRequests:pending fresh:fresh];
            });
        });
    }});
}
-(void)refresh {
    double t=clock_gettime_nsec_np(CLOCK_UPTIME_RAW)*1e-9;
    if(self.sleeping)return;
    double wall=NSDate.date.timeIntervalSince1970;
    if(self.pauseUpdates){
        if(!reportTime)[self report:wall connected:NO];
        reportTime=t;nextPaint=t+0.6;return;
    }
    if(!scanning && (!roster||t-scanTime>=0.95)){
        scanTime=t;
        [self scan];
    }
    if(!roster || t<nextAttempt || t<nextPaint)return;
    // Board animation and eight-second pages use 15 ticks per second at either render rate.
    NSUInteger tick=(NSUInteger)(t*15.0);
    if(self.reduceMotion)tick-=tick%120;
    CGImageRef view=drawBoard(roster,wall,tick);
    NSData *jpeg=encodeFrame(view,YES);
    CGImageRelease(view);
    BOOL ok=panelPresent(jpeg.bytes,jpeg.length);
    if(ok) {frames++;fulfillRequest(jpeg);} else { faults++;nextAttempt=t+3; }
    if(self.reduceMotion)nextPaint=t+0.95;
    else if(!roster.count)nextPaint=t+0.95;
    else if(![roster countFor:Working] && ![roster countFor:Waiting])nextPaint=t+0.11;
    if(t-reportTime>=2 || !ok || frames==1) {
        [self report:wall connected:ok];
        reportTime=t;
    }
}
@end

int main(int argc,const char **argv) {
    @autoreleasepool {
        if(argc==3 && !strcmp(argv[1],"--capture"))return copyFrame([NSString stringWithUTF8String:argv[2]]);
        if(argc==2 && !strcmp(argv[1],"--status")){
            NSData *data=[NSData dataWithContentsOfFile:statusPath()];
            if(!data){puts("No running display status.");return 1;}
            fwrite(data.bytes,1,data.length,stdout);puts("");return 0;
        }
        NSApplication *app=[NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        __attribute__((objc_precise_lifetime)) AppDelegate *delegate=[AppDelegate new];
        app.delegate=delegate;
        [app run];
    }
    return 0;
}
