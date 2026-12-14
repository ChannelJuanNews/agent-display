#import <sys/proc.h>
#import "Agents.h"
#import <sqlite3.h>
#import <libproc.h>
#import <sys/file.h>
#import <sys/stat.h>
#import <unistd.h>
#import <errno.h>

// A terminal is identified by its process and birth time. A daemon can own
// several thread locks, and several terminals can share one working directory.
@interface TerminalClient : NSObject
@property pid_t pid;
@property NSTimeInterval started;
@property(copy) NSArray<NSNumber *> *directory;
@end
@implementation TerminalClient @end

@interface TerminalThread : NSObject
@property(copy) NSString *key;
@property(copy) NSArray<NSNumber *> *directory;
@property NSTimeInterval firstSeen, attached, writerCreated;
@property BOOL needsNewTurn;
@property TerminalClient *owner;
@end
@implementation TerminalThread @end

@interface Roster ()
// Retain even a departed owner's identity until its lock or attachment changes.
@property(copy) NSDictionary<NSString *,TerminalThread *> *terminals;
@property NSTimeInterval antigravityRead;
@end

NSString *providerName(Provider provider) {
    return @[@"Claude",@"Codex",@"Antigravity"][provider];
}

@implementation Session
- (BOOL)codex {return self.provider==ProviderCodex;}
- (BOOL)antigravity {return self.provider==ProviderAntigravity;}
- (NSString *)actionText {
    if(self.phase!=Waiting)return @"";
    switch(self.need){
        case AnswerQuestion: return @"Answer question";
        case ReviewApproval: return @"Approve or deny";
        case CheckDialog: return @"Check dialog";
        default: return self.antigravity?@"Check app":self.codex?@"Check thread":@"Check terminal";
    }
}
- (NSString *)identifier {
    if(self.antigravity)return self.steps?[NSString stringWithFormat:@"%@ %@",self.subagent?@"Agent":@"Session",self.tag]:@"Desktop app";
    if(self.codex)return [NSString stringWithFormat:@"Thread %@",self.tag];
    return [self.tag hasPrefix:@"T"]?[NSString stringWithFormat:@"Terminal %@",[self.tag substringFromIndex:1]]:self.tag;
}
- (NSString *)toolText {
    if(!self.toolCalls)return @"—";
    return [self.toolCalls.stringValue stringByAppendingString:self.partialTools?@"+":@""];
}
@end
@implementation Roster
- (NSArray<NSArray<Session *> *> *)groups {return @[self.codex?:@[],self.claude?:@[],self.antigravity?:@[]];}
- (NSUInteger)count { return self.codex.count + self.claude.count + self.antigravity.count; }
- (NSUInteger)countFor:(Phase)p {
    NSUInteger n=0;
    for(NSArray *group in self.groups)for(Session *s in group)if(s.phase==p)n++;
    return n;
}
- (NSArray<Session *> *)waiting {
    NSMutableArray *out=[NSMutableArray array];
    for(NSArray *group in self.groups)for(Session *s in group)if(s.phase==Waiting)[out addObject:s];
    return out;
}
@end

NSString *phaseName(Phase p) {
    return @[@"Open",@"Idle",@"Shell",@"Working",@"Needs you",@"Error",@"Paused"][p];
}
NSString *elapsedTime(NSTimeInterval start, NSTimeInterval now) {
    if (start<=0 || start>now+5) return @"";
    NSInteger t=MAX(0,(NSInteger)(now-start));
    if (t<60) return [NSString stringWithFormat:@"%lds",(long)t];
    if (t<3600) return [NSString stringWithFormat:@"%ldm",(long)(t/60)];
    if (t<86400) return [NSString stringWithFormat:@"%ldh",(long)(t/3600)];
    return [NSString stringWithFormat:@"%ldd",(long)(t/86400)];
}

static NSString *string(id value) {return [value isKindOfClass:NSString.class] ? value : @"";}
static NSTimeInterval stamp(id value) {
    if (![value isKindOfClass:NSNumber.class]) return 0;
    double n=[value doubleValue];
    return n>100000000000.0 ? n/1000.0 : n;
}

// Never put a raw user message, a command, a path or a transcript on the LCD.
static NSString *shortLabel(NSString *candidate, NSString *dir, NSString *fallback) {
    NSString *label=[candidate stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!label.length || label.length>42 || [label rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound ||
        [label rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"/\\@=?#"]].location!=NSNotFound)
        label=dir.lastPathComponent;
    if (!label.length || [label rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound) return fallback;
    NSDictionary *special=@{@"ios":@"iOS", @"macos":@"macOS", @"api":@"API", @"ui":@"UI", @"pcb":@"PCB",
        @"usb":@"USB", @"ai":@"AI", @"cli":@"CLI", @"ux":@"UX", @"pr":@"PR", @"p-and-l":@"P&L"};
    if (special[label.lowercaseString]) return special[label.lowercaseString];
    NSMutableArray *parts=[NSMutableArray array];
    for (NSString *word in [label componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" -_"]]) {
        if (!word.length) continue;
        // Title-case lowercase and shouted words. Keep short or numbered acronyms (LL2, SDK) and mixed case.
        BOOL acronym=[word isEqual:word.uppercaseString] && ![word isEqual:word.lowercaseString] &&
            (word.length<=3 || [word rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet].location!=NSNotFound);
        [parts addObject:special[word.lowercaseString]?:(!acronym && ([word isEqual:word.lowercaseString]||[word isEqual:word.uppercaseString]) ? word.capitalizedString : word)];
    }
    return parts.count ? [parts componentsJoinedByString:@" "] : fallback;
}

static InputNeed inputNeed(NSString *status) {
    NSString *s=[[status.lowercaseString componentsSeparatedByCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@" _-"]] componentsJoinedByString:@""];
    if([@[@"permission",@"permissionprompt",@"permissionrequest",@"approval",@"waitingforapproval",
         @"waitingonapproval",@"sandboxrequest",@"awaitingapproval",@"approvalinteraction",
         @"filepermission"] containsObject:s])return ReviewApproval;
    if([@[@"inputneeded",@"needsinput",@"waitingforinput",@"waitingonuserinput",@"awaitinginput",
         @"waitingforuserinput",@"askuserquestion",@"question",@"elicitation",
         @"awaitinguserinput"] containsObject:s])return AnswerQuestion;
    if([@[@"dialogopen",@"workerrequest"] containsObject:s])return CheckDialog;
    if([@[@"waiting",@"blocked",@"needsattention",@"waitingforuser",@"waitingonuser",
         @"awaitinguser"] containsObject:s])return CheckAgent;
    return NoInput;
}

static Phase sessionPhase(NSString *status) {
    NSString *s=status.lowercaseString;
    if ([@[@"busy",@"working",@"running",@"thinking",@"active",@"processing",@"streaming",
           @"canceling",@"cancelling"] containsObject:s]) return Working;
    if (inputNeed(s)) return Waiting;
    if ([s isEqual:@"shell"]) return Shell;
    if ([s isEqual:@"idle"]) return Idle;
    if ([s isEqual:@"paused"]) return Paused;
    if ([@[@"failed",@"error"] containsObject:s]) return Failed;
    return Open;
}

static NSArray *ordered(NSArray *arr) {
    return [arr sortedArrayUsingComparator:^NSComparisonResult(Session *a,Session *b) {
        if (a.opened!=b.opened) return a.opened<b.opened ? NSOrderedAscending : NSOrderedDescending;
        return [a.key compare:b.key];
    }];
}

static BOOL liveProcess(const struct proc_bsdinfo *info) {
    return info->pbi_uid==getuid() && info->pbi_status!=SZOMB && !(info->pbi_flags & PROC_FLAG_INEXIT);
}

static NSTimeInterval processStart(const struct proc_bsdinfo *info) {
    return info->pbi_start_tvsec + info->pbi_start_tvusec * 1.e-6;
}

static NSArray *readClaude(NSString *root, NSMutableArray *issues) {
    NSFileManager *fm=NSFileManager.defaultManager;
    NSString *dir=[root stringByAppendingPathComponent:@".claude/sessions"];
    NSError *err=nil;
    NSArray *names=[fm contentsOfDirectoryAtPath:dir error:&err];
    if (!names && err.code!=NSFileReadNoSuchFileError) [issues addObject:@"Claude unavailable"];
    NSMutableArray *result=[NSMutableArray array];
    for (NSString *file in names) {
        if (![file.pathExtension isEqual:@"json"]) continue;
        pid_t pid=file.stringByDeletingPathExtension.intValue;
        if (pid<=1 || ![file isEqual:[NSString stringWithFormat:@"%d.json",pid]]) continue;
        NSString *path=[dir stringByAppendingPathComponent:file];
        struct stat st;
        if (lstat(path.fileSystemRepresentation,&st) || !S_ISREG(st.st_mode) || st.st_uid!=getuid() || st.st_size>262144) continue;
        NSData *data=[NSData dataWithContentsOfFile:path];
        NSDictionary *m=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;
        if (![m isKindOfClass:NSDictionary.class] || ![m[@"pid"] isKindOfClass:NSNumber.class] || [m[@"pid"] intValue]!=pid) continue;
        NSString *status=string(m[@"status"]).lowercaseString;
        if ([@[@"exited",@"terminated",@"killed",@"closed",@"dead",@"shutdown"] containsObject:status]) continue;
        struct proc_bsdinfo pi={0};
        int n=proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&pi,sizeof pi);
        int lookupError=errno;
        NSString *tag=nil;
        NSTimeInterval started=stamp(m[@"startedAt"]);
        if (n==sizeof pi) {
            if (!liveProcess(&pi) || pi.pbi_pid!=(uint32_t)pid) continue;
            // A PID can be reused after a terminal was closed. Check the OS creation time.
            struct tm parsed={0};
            const char *ps=string(m[@"procStart"]).UTF8String;
            if (strptime(ps,"%a %b %e %T %Y",&parsed)) {
                if (fabs(difftime(timegm(&parsed),pi.pbi_start_tvsec))>4) continue;
            } else {
                // Older registries omit procStart. A new owner of this PID
                // cannot have launched after the old session registered.
                double registered=started ?: st.st_mtimespec.tv_sec+st.st_mtimespec.tv_nsec*1.e-9;
                if (processStart(&pi)>registered+1) continue;
            }
            if (pi.e_tdev!=(unsigned)-1) {
                char tty[64]={0};
                if (devname_r(pi.e_tdev,S_IFCHR,tty,sizeof tty)!=NULL && !strncmp(tty,"ttys",4))
                    tag=[NSString stringWithFormat:@"T%02d",atoi(tty+4)];
            }
        } else if (lookupError==ESRCH || kill(pid,0)!=0) continue;
        NSString *name=string(m[@"name"]);
        if (![@[@"user",@"custom",@"manual"] containsObject:string(m[@"nameSource"])]) name=@"";
        Session *s=[Session new];
        s.label=shortLabel(name,string(m[@"cwd"]),@"Claude");
        s.key=string(m[@"sessionId"]).length ? m[@"sessionId"] : file;
        s.tag=tag?:[NSString stringWithFormat:@"#%d",pid];
        s.phase=sessionPhase(status);
        if(s.phase==Waiting){
            s.need=inputNeed(string(m[@"waitingFor"]))?:inputNeed(string(m[@"status"]));
        }
        s.opened=started;
        s.since=stamp(m[@"statusUpdatedAt"])?:stamp(m[@"updatedAt"])?:started;
        s.context=claudeContext(root,m);
        s.toolCalls=s.context.toolCalls;
        s.partialTools=s.context.partialTools;
        [result addObject:s];
    }
    return ordered(result);
}

static sqlite3 *openDB(NSString *file) {
    sqlite3 *db=NULL;
    if (sqlite3_open_v2(file.fileSystemRepresentation,&db,SQLITE_OPEN_READONLY|SQLITE_OPEN_NOMUTEX,NULL)!=SQLITE_OK) {
        sqlite3_close(db);return NULL;
    }
    sqlite3_busy_timeout(db,120);
    return db;
}
static NSString *col(sqlite3_stmt *st,int i) {
    const unsigned char *p=sqlite3_column_text(st,i);
    return p ? [NSString stringWithUTF8String:(const char *)p]?:@"" : @"";
}
static sqlite3_stmt *statement(sqlite3 *db,const char *sql) {
    sqlite3_stmt *st=NULL;
    return db && sqlite3_prepare_v2(db,sql,-1,&st,NULL)==SQLITE_OK ? st : NULL;
}
static void bindKey(sqlite3_stmt *st,NSString *key) {
    sqlite3_reset(st);
    sqlite3_bind_text(st,1,key.UTF8String,-1,SQLITE_TRANSIENT);
}
static Phase codexPhase(NSString *status) {
    if ([status isEqual:@"inProgress"]) return Working;
    if ([status isEqual:@"completed"]) return Idle;
    if ([status isEqual:@"interrupted"]) return Paused;
    if ([status isEqual:@"failed"]) return Failed;
    if (inputNeed(status)) return Waiting;
    return Open;
}

// A turn can be inProgress in the history DB throughout an approval dialog.
// Only an explicit flag in the runtime status should interrupt a working card.
void applyCodexStatus(Session *s,NSDictionary *status) {
    if(!s.codex || ![status isKindOfClass:NSDictionary.class] || ![status[@"type"] isEqual:@"active"])return;
    NSArray *flags=status[@"activeFlags"];
    if(![flags isKindOfClass:NSArray.class])return;
    InputNeed need=[flags containsObject:@"waitingOnApproval"]?ReviewApproval:
        [flags containsObject:@"waitingOnUserInput"]?AnswerQuestion:NoInput;
    if(need){
        s.need=need;s.phase=Waiting;s.activity=nil;
    }
}

static double seconds(struct timespec t) {
    return t.tv_sec + t.tv_nsec * 1.e-9;
}

// Only inspect the current user's Codex terminals. An app server has no
// controlling terminal. Never examine process arguments or the environment.
static BOOL codexTerminal(pid_t pid,struct proc_bsdinfo *pi) {
    if (proc_pidinfo(pid,PROC_PIDTBSDINFO,0,pi,sizeof *pi)!=sizeof *pi ||
        !liveProcess(pi) || pi->e_tdev==(uint32_t)-1) return NO;
    return !strcmp(pi->pbi_comm,"codex") || !strcmp(pi->pbi_name,"codex-aarch64-apple-darwin") ||
           !strcmp(pi->pbi_name,"codex-x86_64-apple-darwin");
}

static NSArray<TerminalClient *> *codexClients(NSSet<NSNumber *> *claimed) {
    int bytes=proc_listpids(PROC_UID_ONLY,getuid(),NULL,0);
    if (bytes<=0 || bytes>INT_MAX-4096) return nil;
    int capacity=bytes+4096;
    NSMutableData *buffer=[NSMutableData dataWithLength:capacity];
    pid_t *pids=buffer.mutableBytes;
    bytes=proc_listpids(PROC_UID_ONLY,getuid(),pids,capacity);
    if (bytes<=0 || bytes>=capacity) return nil; // Don't interpret a failed scan as mass exit.
    NSMutableArray *clients=[NSMutableArray array];
    for (size_t i=0;i<bytes/sizeof(pid_t);i++) {
        struct proc_bsdinfo pi={0};
        if (!codexTerminal(pids[i],&pi) || [claimed containsObject:@(pids[i])]) continue;
        TerminalClient *client=[TerminalClient new];
        client.pid=pids[i];
        client.started=processStart(&pi);
        struct proc_vnodepathinfo paths={0};
        if (proc_pidinfo(client.pid,PROC_PIDVNODEPATHINFO,0,&paths,sizeof paths)==sizeof paths) {
            struct vinfo_stat cwd=paths.pvi_cdir.vip_vi.vi_stat;
            client.directory=@[@(cwd.vst_dev),@(cwd.vst_ino)];
        }
        [clients addObject:client];
    }
    // Assign newer processes first. An older process could also have been
    // running when the newer thread opened, but the reverse is impossible.
    return [clients sortedArrayUsingComparator:^NSComparisonResult(TerminalClient *a,TerminalClient *b) {
        return [@(b.started) compare:@(a.started)];
    }];
}

// Allow the same startup skew for matching terminals and their marker files.
static const NSTimeInterval terminalLaunchWindow=3;

static NSSet<NSString *> *disconnectedTerminals(NSDictionary<NSString *,TerminalThread *> *threads,
                                              Roster *previous,NSMutableArray *issues) {
    if (!threads.count) return [NSSet set];
    NSMutableSet<NSNumber *> *claimed=[NSMutableSet set];
    NSMutableArray<TerminalThread *> *unbound=[NSMutableArray array];
    NSMutableSet *gone=[NSMutableSet set];
    for (TerminalThread *t in threads.allValues) {
        TerminalThread *old=previous.terminals[t.key];
        if (!old.owner || old.writerCreated!=t.writerCreated || old.attached!=t.attached) {
            [unbound addObject:t];
            continue;
        }
        // If the PID disappeared, don't hand this lock to a sibling in the
        // same folder. A later reattachment has its own marker timestamp.
        if (t!=old) t.owner=old.owner;
        struct proc_bsdinfo pi={0};
        if (codexTerminal(t.owner.pid,&pi) && processStart(&pi)==t.owner.started)
            [claimed addObject:@(t.owner.pid)];
        else [gone addObject:t.key];
    }
    if (!unbound.count) return gone;
    NSMutableArray<TerminalClient *> *clients=[codexClients(claimed) mutableCopy];
    if (!clients) {
        [issues addObject:@"Codex terminals unavailable"];
        return gone;
    }
    // A marker is evidence of a TUI attachment, never proof of liveness.
    // Match each terminal at most once, even on a cold start with stale locks.
    // Prefer project matches, then an unambiguous fresh launch from another
    // directory (for example, 'codex resume' from the user's home folder).
    for (int pass=0;pass<2;pass++) {
        for (TerminalClient *c in clients.copy) {
            TerminalThread *best=nil;
            double nearest=DBL_MAX;
            for (TerminalThread *t in unbound) {
                if (c.started>t.attached) continue;
                if (!pass && ![t.directory isEqual:c.directory]) continue;
                double delta=(c.started<=t.firstSeen?t.firstSeen:t.attached)-c.started;
                if (pass && delta>terminalLaunchWindow) continue;
                if (pass && best) { best=nil; break; }
                if (delta<nearest) { best=t; nearest=delta; }
            }
            if (!best) continue;
            best.owner=c;
            [unbound removeObject:best];
            [clients removeObject:c];
        }
    }
    for (TerminalThread *t in unbound) [gone addObject:t.key];
    return gone;
}

// Tool calls in a Codex turn. last is @[turn, rows, max ordinal, count] from
// the previous scan. Rows appended past the max extend the count; anything
// else (a rewind, a row inserted out of order, a new turn) recounts.
static NSNumber *toolCount(sqlite3_stmt *shape,sqlite3_stmt *calls,NSString *sid,NSString *turnID,NSArray *last,NSMutableDictionary *seen) {
    if(!shape || !calls || !turnID.length)return nil;
    sqlite3_reset(shape);
    sqlite3_bind_text(shape,1,sid.UTF8String,-1,SQLITE_TRANSIENT);
    sqlite3_bind_text(shape,2,turnID.UTF8String,-1,SQLITE_TRANSIENT);
    if(sqlite3_step(shape)!=SQLITE_ROW)return nil;
    sqlite3_int64 rows=sqlite3_column_int64(shape,0),top=sqlite3_column_int64(shape,1);
    BOOL extend=last.count==4 && [last[0] isEqual:turnID] && rows>=[last[1] longLongValue] && top>=[last[2] longLongValue];
    for(int pass=0;pass<2;pass++){
        sqlite3_int64 after=extend?[last[2] longLongValue]:LLONG_MIN,base=extend?[last[3] longLongValue]:0;
        sqlite3_reset(calls);
        sqlite3_bind_text(calls,1,sid.UTF8String,-1,SQLITE_TRANSIENT);
        sqlite3_bind_text(calls,2,turnID.UTF8String,-1,SQLITE_TRANSIENT);
        sqlite3_bind_int64(calls,3,after);
        if(sqlite3_step(calls)!=SQLITE_ROW)return nil;
        sqlite3_int64 fresh=sqlite3_column_int64(calls,0),tools=(sqlite3_int64)sqlite3_column_double(calls,1);
        // The new rows must account for all the growth, or something older changed.
        if(extend && [last[1] longLongValue]+fresh!=rows){extend=NO;continue;}
        NSNumber *count=@(base+tools);
        seen[sid]=@[turnID,@(extend?[last[1] longLongValue]+fresh:fresh),@(top),count];
        return count;
    }
    return nil;
}

static NSArray *readCodex(NSString *root,NSMutableArray *issues,Roster *previous,Roster *next) {
    NSString *dir=[root stringByAppendingPathComponent:@".codex"];
    NSString *locks=[dir stringByAppendingPathComponent:@"thread-writer-locks"];
    NSError *err=nil;
    NSArray *files=[NSFileManager.defaultManager contentsOfDirectoryAtPath:locks error:&err];
    if (!files && err.code!=NSFileReadNoSuchFileError) [issues addObject:@"Codex unavailable"];
    NSMutableDictionary<NSString *,TerminalThread *> *live=[NSMutableDictionary dictionary];
    for (NSString *file in files) {
        NSString *sid=file.stringByDeletingPathExtension;
        if (![file.pathExtension isEqual:@"lock"] || ![[NSUUID alloc] initWithUUIDString:sid]) continue;
        int fd=open([locks stringByAppendingPathComponent:file].fileSystemRepresentation,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC);
        if (fd<0) continue;
        // A stale file is harmless. Only include threads with an actual writer.
        struct stat st;
        if (!fstat(fd,&st) && S_ISREG(st.st_mode) && st.st_uid==getuid() &&
            flock(fd,LOCK_SH|LOCK_NB)<0 && errno==EWOULDBLOCK) {
            TerminalThread *t=[TerminalThread new];
            t.key=sid;
            t.writerCreated=seconds(st.st_birthtimespec);
            t.attached=seconds(st.st_mtimespec);
            live[sid]=t;
        }
        close(fd);
    }
    if (!live.count) return @[];
    sqlite3 *state=openDB([dir stringByAppendingPathComponent:@"state_5.sqlite"]);
    sqlite3 *history=openDB([dir stringByAppendingPathComponent:@"thread_history_1.sqlite"]);
    // Older versions don't expose an originator. Keep the writer-only rule
    // for other clients and for schemas without any evidence of TUI ownership.
    sqlite3_stmt *origin=statement(state,"SELECT cwd,originator FROM threads WHERE id=?1");
    if (!origin) origin=statement(state,"SELECT cwd,NULL FROM threads WHERE id=?1");
    sqlite3_stmt *archived=statement(state,"SELECT archived FROM threads WHERE id=?1");
    NSString *markers=[dir stringByAppendingPathComponent:@"tui-thread-reference-capabilities"];
    NSMutableDictionary *terminals=[NSMutableDictionary dictionary];
    for (NSString *sid in live.allKeys) {
        if (archived) {
            bindKey(archived,sid);
            if (sqlite3_step(archived)==SQLITE_ROW && sqlite3_column_int(archived,0)) {
                [live removeObjectForKey:sid];
                continue;
            }
        }
        struct stat mark;
        BOOL marked=!lstat([markers stringByAppendingPathComponent:sid].fileSystemRepresentation,&mark) &&
                    S_ISREG(mark.st_mode) && mark.st_uid==getuid();
        TerminalThread *t=live[sid];
        // A thread keeps its original codex-tui label when resumed from another
        // client. An old marker must not claim a sibling's terminal. Require a
        // turn under the new writer before showing the card without a terminal.
        if (marked && seconds(mark.st_mtimespec)+terminalLaunchWindow<t.writerCreated) {
            t.needsNewTurn=YES;
            continue;
        }
        if (origin) bindKey(origin,sid);
        if (!origin || sqlite3_step(origin)!=SQLITE_ROW) {
            // A temporarily unavailable database must not bring a closed
            // terminal back as a generic card while its writer is lingering.
            TerminalThread *old=previous.terminals[sid];
            if (old.owner) terminals[sid]=old;
            continue;
        }
        if (!marked && ![col(origin,1) isEqual:@"codex-tui"]) continue;
        // Use directory identity, so aliases like /var and /private/var agree.
        struct stat cwd;
        NSString *path=col(origin,0);
        if (path.isAbsolutePath && stat(path.fileSystemRepresentation,&cwd)==0 && S_ISDIR(cwd.st_mode))
            t.directory=@[@((uint32_t)cwd.st_dev),@(cwd.st_ino)];
        if (marked) t.attached=MAX(t.attached,seconds(mark.st_mtimespec));
        t.firstSeen=marked?seconds(mark.st_birthtimespec):t.attached;
        terminals[sid]=t;
    }
    sqlite3_finalize(origin);
    sqlite3_finalize(archived);
    NSSet *gone=disconnectedTerminals(terminals,previous,issues);
    next.terminals=terminals;
    sqlite3_stmt *meta=statement(state,"SELECT cwd,name,agent_nickname,created_at,updated_at,source,model FROM threads WHERE id=?1");
    // Older schemas may lack this column. Keep status and labels independent.
    sqlite3_stmt *path=statement(state,"SELECT rollout_path FROM threads WHERE id=?1");
    sqlite3_stmt *turn=statement(history,"SELECT status,started_at,completed_at,turn_id FROM thread_turns WHERE thread_id=?1 ORDER BY rollout_ordinal DESC LIMIT 1");
    // item_type sits after the large item_json column and has no index, so
    // reading it walks each row's overflow pages. Count each row once: the
    // shape query uses only the index, and calls reads rows past an ordinal.
    sqlite3_stmt *shape=statement(history,
        "SELECT count(*),max(rollout_ordinal) FROM thread_items WHERE thread_id=?1 AND turn_id=?2");
    sqlite3_stmt *calls=statement(history,
        "SELECT count(*),total(item_type IN ('commandExecution','fileChange','mcpToolCall','dynamicToolCall',"
        "'collabAgentToolCall','webSearch','imageView','imageGeneration','sleep')) "
        "FROM thread_items WHERE thread_id=?1 AND turn_id=?2 AND rollout_ordinal>?3");
    static NSMutableDictionary *tally;
    if(!tally)tally=[NSMutableDictionary dictionary];
    NSMutableDictionary *seen=[NSMutableDictionary dictionary];
    // The activity query never selects a message body or command string.
    sqlite3_stmt *activity=statement(history,
        "SELECT item_type,completed_at_ms FROM thread_items WHERE thread_id=?1 AND turn_id="
        "(SELECT turn_id FROM thread_turns WHERE thread_id=?1 ORDER BY rollout_ordinal DESC LIMIT 1) "
        "ORDER BY rollout_ordinal DESC LIMIT 1");
    NSDictionary *verbs=@{@"reasoning":@"Thinking", @"agentMessage":@"Writing", @"commandExecution":@"Running",
        @"fileChange":@"Editing", @"mcpToolCall":@"Using tools", @"webSearch":@"Searching",
        @"imageView":@"Viewing", @"contextCompaction":@"Organizing", @"sleep":@"Waiting"};
    if (!meta || !turn) [issues addObject:@"Codex metadata offline"];
    NSMutableArray *result=[NSMutableArray array];
    for (NSString *sid in live) {
        if ([gone containsObject:sid]) continue;
        if (turn) bindKey(turn,sid);
        BOOL hasTurn=turn && sqlite3_step(turn)==SQLITE_ROW;
        // Turn start has whole-second precision. Updating a retained lock's
        // mtime after a terminal exits cannot establish a new writer.
        TerminalThread *t=live[sid];
        if (t.needsNewTurn && (!hasTurn || sqlite3_column_double(turn,1)<floor(t.writerCreated))) continue;
        Session *s=[Session new];s.provider=ProviderCodex;s.key=sid;
        s.tag=[sid substringWithRange:NSMakeRange(4,4)].uppercaseString;
        s.label=@"Codex";
        if (meta) {
            bindKey(meta,sid);
            if (sqlite3_step(meta)==SQLITE_ROW) {
                if ([col(meta,5) containsString:@"\"guardian\""] || [col(meta,6) isEqual:@"codex-auto-review"]) continue;
                s.model=col(meta,6);
                NSString *name=col(meta,2).length?col(meta,2):col(meta,1);
                if ([name.lowercaseString isEqual:@"check universal screen"]) name=@"Universal Screen";
                s.label=shortLabel(name,col(meta,0),@"Codex");
                s.opened=sqlite3_column_double(meta,3);
                s.since=sqlite3_column_double(meta,4);
            }
        }
        if (hasTurn) {
            s.phase=codexPhase(col(turn,0));
            if(s.phase==Waiting)s.need=inputNeed(col(turn,0));
            s.since=sqlite3_column_double(turn,2)?:sqlite3_column_double(turn,1)?:s.since;
            NSNumber *count=toolCount(shape,calls,sid,col(turn,3),tally[sid]?:@[],seen);
            if(count)s.toolCalls=count;
        }
        if(s.phase==Working && activity){
            bindKey(activity,sid);
            if(sqlite3_step(activity)==SQLITE_ROW){
                double ended=sqlite3_column_double(activity,1)*0.001;
                if(ended<=0 || NSDate.date.timeIntervalSince1970-ended<2.5)s.activity=verbs[col(activity,0)];
            }
        }
        if(path){
            bindKey(path,sid);
            if(sqlite3_step(path)==SQLITE_ROW)s.context=codexContext(root,sid,col(path,0));
        }
        [result addObject:s];
    }
    [tally setDictionary:seen];
    sqlite3_finalize(path);
    sqlite3_finalize(shape);
    sqlite3_finalize(calls);
    sqlite3_finalize(activity);
    sqlite3_finalize(meta);sqlite3_finalize(turn);
    sqlite3_close(state);sqlite3_close(history);
    return ordered(result);
}

// Antigravity Desktop writes its main PID into an Electron singleton symlink.
// Check the process itself. Helpers can outlive the main application.
static double antigravityLaunch(NSString *home) {
    NSString *path=[home stringByAppendingPathComponent:@"Library/Application Support/Antigravity/SingletonLock"];
    NSString *target=[NSFileManager.defaultManager destinationOfSymbolicLinkAtPath:path error:nil];
    NSString *suffix=[target componentsSeparatedByString:@"-"].lastObject;
    pid_t pid=suffix.intValue;
    if(pid<=1 || ![suffix isEqual:@(pid).stringValue])return 0;
    struct proc_bsdinfo pi={0};
    if(proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&pi,sizeof pi)!=sizeof pi || !liveProcess(&pi) ||
       strcmp(pi.pbi_comm,"Antigravity"))return 0;
    return processStart(&pi);
}

static NSSet<NSString *> *presentConversations(NSString *dir) {
    NSMutableSet *held=[NSMutableSet set];
    for(NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]){
        NSString *key=name.stringByDeletingPathExtension;
        if(![name.pathExtension isEqual:@"lock"] || ![[NSUUID alloc] initWithUUIDString:key])continue;
        int fd=open([dir stringByAppendingPathComponent:name].fileSystemRepresentation,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC);
        if(fd<0)continue;
        struct stat st;
        if(!fstat(fd,&st) && S_ISREG(st.st_mode) && st.st_uid==getuid() &&
           flock(fd,LOCK_SH|LOCK_NB)<0 && errno==EWOULDBLOCK)[held addObject:key];
        close(fd);
    }
    return held;
}

static NSString *workspaceLabel(NSString *uris) {
    if(!uris.length || uris.length>16384)return nil;
    id paths=[NSJSONSerialization JSONObjectWithData:[uris dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    if(![paths isKindOfClass:NSArray.class])return nil;
    for(id value in paths) {
        NSURL *url=[NSURL URLWithString:string(value)];
        if(url.isFileURL && url.lastPathComponent.length && ![url.lastPathComponent isEqual:@"/"]) {
            if([url.path containsString:@"/.gemini/antigravity/worktrees/"])continue;
            return shortLabel(nil,url.path,@"Workspace");
        }
    }
    return nil;
}

typedef struct {
    InputNeed waitingNeed;
    BOOL archived, hasActiveChildren, notFullyIdle, killed, interrupted, cloud, hasRunningSubagents;
    uint32_t trajectoryType, terminationReason, backgroundTasks;
} AntigravitySummary;

static BOOL pbVarint(const uint8_t *buf,size_t len,size_t *pos,uint64_t *out) {
    uint64_t v=0;
    for(unsigned shift=0;shift<64;shift+=7){
        if(*pos>=len)return NO;
        uint8_t b=buf[(*pos)++];
        v|=(uint64_t)(b&0x7f)<<shift;
        if(!(b&0x80)){*out=v;return YES;}
    }
    return NO;
}

static BOOL pbSkip(const uint8_t *buf,size_t len,size_t *pos,uint64_t wt) {
    uint64_t v=0;
    switch(wt){
        case 0: return pbVarint(buf,len,pos,&v);
        case 1: if(len-*pos<8)return NO; *pos+=8; return YES;
        case 2: if(!pbVarint(buf,len,pos,&v) || v>len-*pos)return NO; *pos+=(size_t)v; return YES;
        case 5: if(len-*pos<4)return NO; *pos+=4; return YES;
        default: return NO;
    }
}

static InputNeed higherNeed(InputNeed a,InputNeed b) {
    static const int rank[]={0,1,4,3,2};
    return rank[b]>rank[a]?b:a;
}

static InputNeed parseRequestedInteraction(const uint8_t *buf,size_t len) {
    size_t pos=0;
    InputNeed need=NoInput;
    while(pos<len){
        uint64_t tag=0;
        if(!pbVarint(buf,len,&pos,&tag))break;
        uint64_t fn=tag>>3,wt=tag&7;
        if(!pbSkip(buf,len,&pos,wt))break;
        if(fn==20 || fn==22)need=higherNeed(need,AnswerQuestion);
        else if((fn>=2 && fn<=5) || (fn>=7 && fn<=9) || (fn>=13 && fn<=19) || fn==21 || fn==23)
            need=higherNeed(need,ReviewApproval);
    }
    return need;
}

static InputNeed parseWaitingStep(const uint8_t *buf,size_t len) {
    // CortexTrajectoryStepWithIndex { 1: Step step, 2: uint32 step_index }
    size_t pos=0;
    const uint8_t *stepBuf=NULL;
    size_t stepLen=0;
    while(pos<len){
        uint64_t tag=0;
        if(!pbVarint(buf,len,&pos,&tag))break;
        uint64_t fn=tag>>3,wt=tag&7;
        if(fn==1 && wt==2){
            uint64_t sl=0;
            if(!pbVarint(buf,len,&pos,&sl) || sl>len-pos)break;
            stepBuf=buf+pos;stepLen=(size_t)sl;pos+=(size_t)sl;
        }else if(!pbSkip(buf,len,&pos,wt))break;
    }
    if(!stepBuf)return CheckDialog;
    uint64_t stepType=0,stepStatus=0;
    InputNeed interaction=NoInput;
    pos=0;
    while(pos<stepLen){
        uint64_t tag=0;
        if(!pbVarint(stepBuf,stepLen,&pos,&tag))break;
        uint64_t fn=tag>>3,wt=tag&7;
        if(fn==1 && wt==0){if(!pbVarint(stepBuf,stepLen,&pos,&stepType))break;}
        else if(fn==4 && wt==0){if(!pbVarint(stepBuf,stepLen,&pos,&stepStatus))break;}
        else if(fn==56 && wt==2){
            uint64_t il=0;
            if(!pbVarint(stepBuf,stepLen,&pos,&il) || il>stepLen-pos)break;
            interaction=higherNeed(interaction,parseRequestedInteraction(stepBuf+pos,(size_t)il));
            pos+=(size_t)il;
        }else if(!pbSkip(stepBuf,stepLen,&pos,wt))break;
    }
    // Ignore non-waiting entries if status is explicitly set to something other than WAITING (9).
    if(stepStatus && stepStatus!=9)return NoInput;
    if(interaction)return interaction;
    if(stepType==138)return AnswerQuestion;
    if(stepType==21 || stepType==38 || stepType==82 || stepType==56 || stepType==57 ||
       (stepType>=61 && stepType<=68) || (stepType>=74 && stepType<=80) || stepType==85 ||
       stepType==88 || stepType==96 || stepType==97 || stepType==100 || stepType==113 ||
       (stepType>=120 && stepType<=125))return ReviewApproval;
    return CheckDialog;
}

static BOOL parseAnnotationsArchived(const uint8_t *buf,size_t len) {
    size_t pos=0;
    while(pos<len){
        uint64_t tag=0;
        if(!pbVarint(buf,len,&pos,&tag))break;
        uint64_t fn=tag>>3,wt=tag&7;
        if(fn==3 && wt==0){
            uint64_t v=0;
            if(!pbVarint(buf,len,&pos,&v))break;
            if(v)return YES;
        }else if(!pbSkip(buf,len,&pos,wt))break;
    }
    return NO;
}

// Decode only numeric/enum state from CascadeTrajectorySummary. Never read
// titles, previews, messages, commands, or prompt bodies.
static AntigravitySummary parseAntigravitySummary(const void *bytes,int length) {
    AntigravitySummary out={0};
    if(!bytes || length<=0 || length>4*1024*1024)return out;
    const uint8_t *buf=bytes;
    size_t len=(size_t)length,pos=0;
    while(pos<len){
        uint64_t tag=0;
        if(!pbVarint(buf,len,&pos,&tag))break;
        uint64_t fn=tag>>3,wt=tag&7;
        if(wt==0){
            uint64_t v=0;
            if(!pbVarint(buf,len,&pos,&v))break;
            if(fn==18)out.hasActiveChildren=v!=0;
            else if(fn==21)out.notFullyIdle=v!=0;
            else if(fn==22)out.trajectoryType=(uint32_t)v;
            else if(fn==23)out.killed=v!=0;
            else if(fn==25)out.interrupted=v!=0;
            else if(fn==27)out.cloud=v!=0;
            else if(fn==28)out.terminationReason=(uint32_t)v;
            else if(fn==29)out.backgroundTasks=(uint32_t)MIN(v,999ULL);
            else if(fn==30)out.hasRunningSubagents=v!=0;
        }else if(wt==2){
            uint64_t sl=0;
            if(!pbVarint(buf,len,&pos,&sl) || sl>len-pos)break;
            if(fn==8)out.waitingNeed=higherNeed(out.waitingNeed,parseWaitingStep(buf+pos,(size_t)sl));
            else if(fn==15)out.archived|=parseAnnotationsArchived(buf+pos,(size_t)sl);
            pos+=(size_t)sl;
        }else if(!pbSkip(buf,len,&pos,wt))break;
    }
    return out;
}

static BOOL internalAntigravityTrajectory(uint32_t type) {
    // Skip internal helper trajectories (supercomplete, checkpoints, applier,
    // judges, brain/knowledge updates, commit-message generation).
    return type==3 || type==6 || type==11 || type==12 || type==13 ||
           type==14 || type==16 || type==21 || type==23;
}

// Antigravity closes the WAL and its shared memory when idle. Do not recreate
// them for a read. Accept a checkpoint-only read only if it stayed unchanged.
static sqlite3 *openAntigravityIndex(NSString *file,BOOL *checkpoint,struct stat *before) {
    struct stat sidecar;
    if(lstat(file.fileSystemRepresentation,before) || !S_ISREG(before->st_mode) || before->st_uid!=getuid())return NULL;
    if(!lstat([file stringByAppendingString:@"-wal"].fileSystemRepresentation,&sidecar)){
        if(!S_ISREG(sidecar.st_mode) || sidecar.st_uid!=getuid() ||
           lstat([file stringByAppendingString:@"-shm"].fileSystemRepresentation,&sidecar) ||
           !S_ISREG(sidecar.st_mode) || sidecar.st_uid!=getuid())return NULL;
        return openDB(file);
    }
    if(errno!=ENOENT)return NULL;
    *checkpoint=YES;
    NSString *uri=[[NSURL fileURLWithPath:file].absoluteString stringByAppendingString:@"?immutable=1"];
    sqlite3 *db=NULL;
    if(sqlite3_open_v2(uri.UTF8String,&db,SQLITE_OPEN_READONLY|SQLITE_OPEN_URI|SQLITE_OPEN_NOMUTEX,NULL)!=SQLITE_OK){
        sqlite3_close(db);return NULL;
    }
    return db;
}

static BOOL unchangedCheckpoint(NSString *file,struct stat before) {
    struct stat after;
    return lstat([file stringByAppendingString:@"-wal"].fileSystemRepresentation,&after)<0 && errno==ENOENT &&
           !lstat(file.fileSystemRepresentation,&after) && before.st_dev==after.st_dev && before.st_ino==after.st_ino &&
           before.st_size==after.st_size && before.st_mtimespec.tv_sec==after.st_mtimespec.tv_sec &&
           before.st_mtimespec.tv_nsec==after.st_mtimespec.tv_nsec;
}

static NSArray *readAntigravity(NSString *home,Roster *previous,Roster *next) {
    double launched=antigravityLaunch(home);
    if(!launched)return @[];
    NSString *dir=[home stringByAppendingPathComponent:@".gemini/antigravity"];
    NSSet *held=presentConversations([dir stringByAppendingPathComponent:@"presence"]);
    NSString *file=[dir stringByAppendingPathComponent:@"conversation_summaries.db"];
    struct stat st={0};
    BOOL checkpoint=NO;
    sqlite3 *db=openAntigravityIndex(file,&checkpoint,&st);
    // Only display metadata and numeric/enum state from raw_summary. Never read
    // titles, previews, messages, commands, or prompt text.
    BOOL rich=YES;
    sqlite3_stmt *rows=statement(db,
        "SELECT conversation_id,parent_conversation_id,workspace_uris,agent_name,status,step_count,"
        "strftime('%s',last_modified_time),not_fully_idle,strftime('%s',last_user_input_time),raw_summary "
        "FROM conversation_summaries "
        "WHERE killed=0 AND (nesting_depth=0 OR not_fully_idle OR status!='CASCADE_RUN_STATUS_IDLE') "
        "ORDER BY nesting_depth,conversation_id");
    if(!rows){
        rich=NO;
        rows=statement(db,
            "SELECT conversation_id,parent_conversation_id,workspace_uris,agent_name,status,step_count,"
            "strftime('%s',last_modified_time),not_fully_idle FROM conversation_summaries "
            "WHERE killed=0 AND (nesting_depth=0 OR not_fully_idle OR status!='CASCADE_RUN_STATUS_IDLE') "
            "ORDER BY nesting_depth,conversation_id");
    }
    NSMutableArray<Session *> *roots=[NSMutableArray array];
    NSMutableDictionary<NSString *,NSMutableArray<Session *> *> *childrenByRoot=[NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *,Session *> *byID=[NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *,Session *> *rootByID=[NSMutableDictionary dictionary];
    int rc=SQLITE_ERROR;
    while(rows && (rc=sqlite3_step(rows))==SQLITE_ROW) {
        NSString *key=col(rows,0),*parentID=col(rows,1);
        if(![[NSUUID alloc] initWithUUIDString:key])continue;
        Session *parent=byID[parentID];
        AntigravitySummary summary={0};
        if(rich){
            const void *blob=sqlite3_column_blob(rows,9);
            int blobLen=sqlite3_column_bytes(rows,9);
            summary=parseAntigravitySummary(blob,blobLen);
        }
        if(summary.killed || summary.archived || internalAntigravityTrajectory(summary.trajectoryType))continue;
        NSString *status=col(rows,4);
        NSString *prefix=@"CASCADE_RUN_STATUS_";
        if([status hasPrefix:prefix])status=[status substringFromIndex:prefix.length];
        BOOL canceling=[status.lowercaseString isEqual:@"canceling"] || [status.lowercaseString isEqual:@"cancelling"];
        Phase phase=sessionPhase(status);
        InputNeed need=phase==Waiting?inputNeed(status):NoInput;
        if(summary.waitingNeed){
            phase=Waiting;
            need=higherNeed(need,summary.waitingNeed);
        }else if(phase==Idle){
            if(summary.terminationReason==1 || summary.terminationReason==11)phase=Failed;
            else if(summary.interrupted || summary.terminationReason==2)phase=Paused;
        }
        double updated=sqlite3_column_double(rows,6);
        double lastInput=rich?sqlite3_column_double(rows,8):0;
        BOOL notFullyIdle=sqlite3_column_int(rows,7) || summary.notFullyIdle ||
                          summary.hasActiveChildren || summary.hasRunningSubagents || summary.backgroundTasks>0;
        BOOL busy=phase==Working || phase==Waiting;
        if(parentID.length) {
            if(!parent || (!busy && !notFullyIdle))continue;
        } else {
            BOOL focused=[held containsObject:key];
            if(!focused && !((busy || notFullyIdle) && updated>=floor(launched)))continue;
            if(summary.cloud && !focused)continue;
        }
        Session *s=[Session new];s.provider=ProviderAntigravity;s.key=key;
        s.tag=[key substringToIndex:4].uppercaseString;
        s.subagent=parent!=nil;
        s.project=parent.project?:workspaceLabel(col(rows,2));
        s.label=parent?shortLabel(col(rows,3),nil,@"Subagent"):s.project?:@"Antigravity";
        s.phase=phase;
        if(phase==Waiting)s.need=need;
        s.steps=@(sqlite3_column_int64(rows,5));
        s.backgroundTasks=summary.backgroundTasks;
        s.opened=launched;
        s.since=(phase==Working && lastInput>=floor(launched) && lastInput<=updated+5)?lastInput:MAX(launched,updated);
        s.context=antigravityContext(home,key);
        if(s.context){
            s.toolCalls=s.context.toolCalls;
            s.partialTools=s.context.partialTools;
        }
        if(phase==Working)s.activity=canceling?@"Canceling":s.context.activity;
        else if(phase==Idle && s.backgroundTasks)
            s.activity=s.backgroundTasks==1?@"1 bg task":[NSString stringWithFormat:@"%lu bg tasks",(unsigned long)s.backgroundTasks];
        if(parent){
            Session *root=rootByID[parentID]?:parent;
            rootByID[key]=root;
            root.workers++;
            if(busy)root.activeWorkers++;
            [childrenByRoot[root.key] addObject:s];
        }else{
            rootByID[key]=s;
            childrenByRoot[key]=[NSMutableArray array];
            [roots addObject:s];
        }
        byID[key]=s;
    }
    sqlite3_finalize(rows);sqlite3_close(db);
    NSMutableArray *visible=[NSMutableArray array];
    for(Session *root in roots){
        [visible addObject:root];
        [visible addObjectsFromArray:childrenByRoot[root.key]];
    }
    double now=NSDate.date.timeIntervalSince1970;
    if(rc==SQLITE_DONE && (!checkpoint || unchangedCheckpoint(file,st))){
        next.antigravityRead=now;
        if(visible.count)return visible;
    } else if(previous.antigravity.firstObject.opened==launched && now-previous.antigravityRead<4) {
        // Keep a good snapshot briefly if the index is busy during a write.
        next.antigravityRead=previous.antigravityRead;
        return previous.antigravity;
    }
    Session *app=[Session new];app.provider=ProviderAntigravity;
    app.label=@"Antigravity";app.tag=@"App";app.key=@"antigravity-app";
    app.phase=Open;app.opened=app.since=launched;
    app.activity=rc==SQLITE_DONE?@"No active session":@"Status unavailable";
    return @[app];
}

Roster *readDisplayRoster(NSString *home,Roster *previous,BOOL includeAntigravity,CostReader *costs) {
    Roster *r=[Roster new];
    NSMutableArray *issues=[NSMutableArray array];
    r.codex=readCodex(home,issues,previous,r);
    r.claude=readClaude(home,issues);
    r.antigravity=includeAntigravity?readAntigravity(home,previous,r):@[];
    r.warning=[issues componentsJoinedByString:@" · "];
    if(costs)[costs update:r];else updateTokenCosts(r);
    return r;
}

Roster *readRosterAfter(NSString *home,Roster *previous) {
    return readDisplayRoster(home,previous,YES,nil);
}

Roster *readRoster(NSString *home) {
    return readRosterAfter(home,nil);
}

BOOL observeTransitions(Roster *previous,Roster *next,NSTimeInterval now) {
    BOOL freshRequest=NO;
    if(!next)return NO;
    NSArray *prior=previous.groups,*groups=next.groups;
    for (NSUInteger i=0;i<groups.count;i++){
        NSArray *old=prior[i],*fresh=groups[i];
        NSMutableDictionary *keys=[NSMutableDictionary dictionary];
        for(Session *s in old)keys[s.key]=s;
        for(Session *s in fresh){
            Session *from=keys[s.key];
            if(from==s)continue;
            if(s.antigravity && from && from.opened==s.opened)
                s.since=from.phase==s.phase?from.since:now;
            if(s.phase==Waiting){
                BOOL continuing=from.phase==Waiting && from.need==s.need;
                if(!continuing)freshRequest=YES;
                if(s.codex || s.antigravity)s.since=continuing?from.since:now;
            }
            if(s.phase!=Idle)continue;
            if (from.phase==Working && s.since>0 && fabs(now-s.since)<20) s.completedAt=now;
            else if (from.completedAt>0 && now-from.completedAt<8)s.completedAt=from.completedAt;
        }
    }
    return freshRequest;
}
