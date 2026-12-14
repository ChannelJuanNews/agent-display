#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import "Board.h"
#import "CodexMonitor.h"
#import <sys/file.h>
#import <sys/stat.h>
#import <sys/time.h>
#import <sys/wait.h>
#import <unistd.h>
#import <sqlite3.h>
#import <spawn.h>
#import <util.h>
#import <poll.h>

#define REQUIRE(cond) do {if(!(cond)){fprintf(stderr,"FAIL at %d: %s\n",__LINE__,#cond); exit(1);}}while(0)
static void dbExec(NSString *path, NSString *sql) {
    sqlite3 *db=NULL;
    REQUIRE(sqlite3_open(path.fileSystemRepresentation,&db)==SQLITE_OK);
    REQUIRE(sqlite3_exec(db,sql.UTF8String,NULL,NULL,NULL)==SQLITE_OK);
    REQUIRE(sqlite3_close(db)==SQLITE_OK);
}
static void save(NSString *path,NSDictionary *obj) {
    NSData *data=[NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
    REQUIRE([data writeToFile:path atomically:YES]);
}
static void append(NSString *path,NSDictionary *obj) {
    NSFileHandle *f=[NSFileHandle fileHandleForWritingAtPath:path];
    REQUIRE(f!=nil);
    [f seekToEndOfFile];
    [f writeData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding]];
    [f writeData:[NSJSONSerialization dataWithJSONObject:obj options:0 error:nil]];
    [f closeFile];
}
static NSDictionary *codexUsage(NSNumber *used,NSNumber *limit) {
    return @{@"type":@"event_msg",@"payload":@{@"type":@"token_count",@"info":@{
        @"total_token_usage":@{@"total_tokens":@253839382},@"model_context_window":limit,
        @"last_token_usage":@{@"total_tokens":used,@"cached_input_tokens":@1000}}}};
}
static NSDictionary *claudeUsage(NSString *model,NSNumber *input) {
    return @{@"type":@"assistant",@"message":@{@"role":@"assistant",@"model":model,@"usage":@{
        @"input_tokens":input,@"cache_read_input_tokens":@183433,@"cache_creation_input_tokens":@399,@"output_tokens":@7000}}};
}

static void testContext(NSString *root) {
    NSString *sid=NSUUID.UUID.UUIDString;
    NSString *cx=[root stringByAppendingPathComponent:@".codex/sessions/2026/12/11"];
    NSString *cl=[root stringByAppendingPathComponent:@".claude/projects/-tmp-atlas-ios"];
    NSFileManager *fm=NSFileManager.defaultManager;
    for(NSString *dir in @[cx,cl])REQUIRE([fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]);
    NSString *rollout=[cx stringByAppendingFormat:@"/rollout-123-%@.jsonl",sid];
    NSString *project=[cl stringByAppendingFormat:@"/%@.jsonl",sid];
    NSDictionary *registry=@{@"sessionId":sid,@"cwd":@"/tmp/atlas_ios"};
    REQUIRE(!codexContext(root,sid,rollout) && !claudeContext(root,registry));
    save(rollout,codexUsage(@232909,@258400));
    ContextUsage *a=codexContext(root,sid,rollout);
    REQUIRE([a.summary isEqual:@"232,909 / 258,400 tokens (90%)"]);
    // A tool result can span several read blocks and quote a bogus counter.
    NSString *padding=[@"q" stringByPaddingToLength:197000 withString:@"q" startingAtIndex:0];
    append(rollout,@{@"type":@"response_item",@"payload":codexUsage(@1,@2),@"text":padding});
    append(rollout,@{@"type":@"event_msg",@"payload":@{@"type":@"token_count",@"info":NSNull.null}});
    REQUIRE([codexContext(root,sid,rollout).summary isEqual:a.summary]);
    append(rollout,@{@"type":@"compacted",@"payload":@{}});
    a=codexContext(root,sid,rollout);
    REQUIRE(!a.used && a.window.integerValue==258400);
    append(rollout,codexUsage(@27921,@258400));
    REQUIRE(codexContext(root,sid,rollout).used.integerValue==27921);
    append(rollout,codexUsage(@5,@828400));
    a=codexContext(root,sid,rollout);
    REQUIRE(a.used.integerValue==5 && a.window.integerValue==828400);
    // An unfinished append must not replace the last coherent sample.
    NSFileHandle *f=[NSFileHandle fileHandleForWritingAtPath:rollout];
    [f seekToEndOfFile];
    [f writeData:[@"\n{\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\"," dataUsingEncoding:NSUTF8StringEncoding]];
    [f closeFile];
    REQUIRE(codexContext(root,sid,rollout).used.integerValue==5);
    save(rollout,codexUsage(@0,@258400));
    REQUIRE([codexContext(root,sid,rollout).usedText isEqual:@"0"]);
    REQUIRE(!codexContext(root,sid,project));
    REQUIRE(!codexContext(root,NSUUID.UUID.UUIDString,rollout));
    puts("PASS  Codex tokens • latest request, cache, large rows, compaction, resize, partial writes and replacement");

    save(project,claudeUsage(@"claude-fable-5-2",@2));
    a=claudeContext(root,registry);
    REQUIRE([a.summary isEqual:@"183,834 / 1,000,000 tokens (18%)"]);
    NSMutableDictionary *side=[claudeUsage(@"claude-sonnet-4-6",@100) mutableCopy];
    side[@"isSidechain"]=@YES;append(project,side);
    append(project,claudeUsage(@"<synthetic>",@20));
    append(project,claudeUsage(@"claude-fable-5-2",@(-1)));
    REQUIRE([claudeContext(root,registry).summary isEqual:a.summary]);
    append(project,@{@"type":@"system",@"subtype":@"compact_boundary",@"compactMetadata":@{@"postTokens":@22971}});
    append(project,@{@"type":@"user",@"isCompactSummary":@YES,@"content":padding});
    a=claudeContext(root,registry);
    REQUIRE(a.used.integerValue==22971 && a.window.integerValue==1000000);
    append(project,claudeUsage(@"claude-sonnet-4-6",@6));
    a=claudeContext(root,registry);
    REQUIRE(a.used.integerValue==183838 && a.window.integerValue==200000);
    append(project,claudeUsage(@"claude-sonnet-4-6[1m]",@6));
    REQUIRE(claudeContext(root,registry).window.integerValue==1000000);
    NSDictionary *moved=@{@"sessionId":sid,@"cwd":@"/another/path",@"contextWindowSize":@300000};
    REQUIRE([claudeContext(root,moved).summary isEqual:@"183,838 / 300,000 tokens (61%)"]);
    append(project,claudeUsage(@"other",@1));
    REQUIRE([claudeContext(root,registry).summary isEqual:@"183,833 / — tokens"]);
    append(project,@{@"type":@"system",@"subtype":@"compact_boundary"});
    REQUIRE(!claudeContext(root,registry).used);
    REQUIRE(!claudeContext(root,@{@"sessionId":@"../../outside"}));
    puts("PASS  Claude tokens • cache reads + writes, sidechains, compaction, models, unknowns and moved sessions");

    // Claude Code's own per-model window narrows the default model capacity.
    NSString *config=[root stringByAppendingPathComponent:@".claude.json"];
    save(config,@{@"cachedFeatureFlags":@{@"tengu_glimmering_blanket":@{@"windows":@{
        @"claude-opus-5-5":@400000,@"claude-opus-5":@300000,@"claude-next-1":@500000}}}});
    append(project,claudeUsage(@"claude-opus-5-5",@2));
    REQUIRE([claudeContext(root,registry).summary isEqual:@"183,834 / 400,000 tokens (46%)"]);
    append(project,claudeUsage(@"claude-opus-5-5-20261101",@2));
    REQUIRE(claudeContext(root,registry).window.integerValue==400000);
    append(project,claudeUsage(@"claude-next-1",@2));
    REQUIRE(claudeContext(root,registry).window.integerValue==500000);
    append(project,claudeUsage(@"claude-opus-5-5[1m]",@2));
    REQUIRE(claudeContext(root,registry).window.integerValue==1000000);
    NSMutableDictionary *sized=[claudeUsage(@"claude-opus-5-5",@2) mutableCopy];
    sized[@"contextWindowSize"]=@1000000;append(project,sized);
    REQUIRE(claudeContext(root,registry).window.integerValue==1000000);
    REQUIRE(claudeContext(root,moved).window.integerValue==300000);
    append(project,claudeUsage(@"claude-opus-5-5",@2));
    REQUIRE(claudeContext(root,registry).window.integerValue==400000);
    // A half-written config keeps the last good table.
    [@"{\"cachedFeatureFlags\":" writeToFile:config atomically:YES encoding:NSUTF8StringEncoding error:nil];
    REQUIRE(claudeContext(root,registry).window.integerValue==400000);
    // A table emptied for a few minutes keeps the last full one for an hour.
    NSDictionary *emptied=@{@"cachedFeatureFlags":@{@"tengu_glimmering_blanket":@{}}};
    save(config,emptied);
    REQUIRE(claudeContext(root,registry).window.integerValue==400000);
    struct timeval past[2]={{time(NULL)-1800,0},{time(NULL)-1800,0}};
    REQUIRE(!utimes(config.fileSystemRepresentation,past));
    REQUIRE(claudeContext(root,registry).window.integerValue==400000);
    past[0].tv_sec=past[1].tv_sec=time(NULL)-3700;
    REQUIRE(!utimes(config.fileSystemRepresentation,past));
    REQUIRE(claudeContext(root,registry).window.integerValue==1000000);
    save(config,@{@"cachedFeatureFlags":@{@"tengu_glimmering_blanket":@{@"windows":@{@"claude-opus-5-5":@400000}}}});
    REQUIRE(claudeContext(root,registry).window.integerValue==400000);
    save(config,emptied);
    REQUIRE(claudeContext(root,registry).window.integerValue==400000);
    [NSFileManager.defaultManager removeItemAtPath:config error:nil];
    REQUIRE(claudeContext(root,registry).window.integerValue==1000000);
    append(project,@{@"type":@"system",@"subtype":@"compact_boundary"});
    puts("PASS  Claude windows • Claude Code's per-model window, dated IDs, [1m], explicit sizes, config rewrites and brief empty tables");

    NSDictionary *prompt=@{@"type":@"user",@"promptId":@"first",@"message":@{@"role":@"user",@"content":@"Test"}};
    NSDictionary *tools=@{@"type":@"assistant",@"message":@{@"role":@"assistant",@"content":@[
        @{@"type":@"tool_use",@"id":@"c1"},@{@"type":@"tool_use",@"id":@"c2"},@{@"type":@"text"}]}};
    append(project,prompt);
    append(project,tools);append(project,tools);
    append(project,@{@"type":@"user",@"message":@{@"role":@"user",@"content":@[@{@"type":@"tool_result"}]}});
    append(project,@{@"type":@"assistant",@"isSidechain":@YES,@"message":@{@"content":@[@{@"type":@"tool_use",@"id":@"sub"}]}});
    append(project,claudeUsage(@"claude-fable-5-2",@5));
    append(project,@{@"type":@"system",@"subtype":@"compact_boundary",@"compactMetadata":@{@"postTokens":@1010}});
    append(project,@{@"type":@"user",@"isCompactSummary":@YES,@"message":@{@"role":@"user",@"content":@"Summary"}});
    a=claudeContext(root,registry);
    REQUIRE(a.toolCalls.integerValue==2 && !a.partialTools && a.used.integerValue==1010);
    append(project,prompt);
    a=claudeContext(root,registry);
    REQUIRE([a.toolCalls isEqual:@0] && a.used.integerValue==1010);
    append(project,tools);
    REQUIRE(claudeContext(root,moved).toolCalls.integerValue==2);
    puts("PASS  Claude calls • count unique tools, ignore results, preserve across compaction and reset at new prompt");
}
// Keep the fixture itself small in memory, even for a multi-megabyte JSON string.
static void appendLargeRow(NSString *file,NSString *start,NSUInteger blocks,NSString *end) {
    NSFileHandle *out=[NSFileHandle fileHandleForWritingAtPath:file];
    REQUIRE(out);
    [out seekToEndOfFile];
    [out writeData:[start dataUsingEncoding:NSUTF8StringEncoding]];
    NSData *chunk=[[@"z" stringByPaddingToLength:32768 withString:@"z" startingAtIndex:0]
                   dataUsingEncoding:NSUTF8StringEncoding];
    for(NSUInteger i=0;i<blocks;i++)[out writeData:chunk];
    [out writeData:[end dataUsingEncoding:NSUTF8StringEncoding]];
    [out closeFile];
}
static void testLongClaudeContext(NSString *root) {
    NSString *sid=NSUUID.UUID.UUIDString;
    NSString *file=[root stringByAppendingFormat:@"/.claude/projects/-tmp-atlas-ios/%@.jsonl",sid];
    NSDictionary *registry=@{@"sessionId":sid,@"cwd":@"/tmp/atlas_ios"};
    save(file,claudeUsage(@"claude-fable-5-2",@10));
    appendLargeRow(file,@"\n{\"type\":\"user\",\"message\":{\"content\":[{\"type\":\"tool_result\",\"content\":\"",
                   289,@"\"}]}}");
    append(file,@{@"type":@"assistant",@"message":@{@"content":@[@{@"type":@"tool_use",@"id":@"recent"}]}});
    ContextUsage *c=claudeContext(root,registry);
    REQUIRE(c.used.integerValue==183842 && c.window.integerValue==1000000);
    REQUIRE(c.partialTools && c.toolCalls.integerValue==1);
    append(file,@{@"type":@"system",@"subtype":@"compact_boundary",@"compactMetadata":@{@"postTokens":@15352}});
    c=claudeContext(root,registry);
    REQUIRE(c.used.integerValue==15352 && c.window.integerValue==1000000);
    append(file,@{@"type":@"system",@"subtype":@"compact_boundary"});
    c=claudeContext(root,registry);
    REQUIRE(!c.used && c.window.integerValue==1000000);

    // The latest usage must win even when it follows a huge message body.
    append(file,@{@"type":@"user",@"promptId":@"fresh"});
    appendLargeRow(file,@"\n{\"type\":\"assistant\",\"message\":{\"model\":\"claude-sonnet-4-6\",\"content\":[{\"text\":\"",
                   40,@"\\\"quoted\\\"\",\"type\":\"text\"},{\"type\":\"tool_use\",\"id\":\"t1\"}],"
                   "\"usage\":{\"input_tokens\":2000,\"cache_read_input_tokens\":300,\"cache_creation_input_tokens\":20}}}");
    c=claudeContext(root,registry);
    REQUIRE(c.used.integerValue==2320 && c.window.integerValue==200000);
    REQUIRE(!c.partialTools && c.toolCalls.integerValue==1);
    // Shape and session identity matter even when the type comes at the end.
    appendLargeRow(file,@"\n{\"padding\":\"",33,@"\",\"type\":\"assistant\",\"isSidechain\":true,\"message\":{\"usage\":{\"input_tokens\":7}}}");
    REQUIRE(claudeContext(root,registry).used.integerValue==2320);
    appendLargeRow(file,@"\n{\"padding\":\"",268,@"\",\"type\":\"assistant\",\"contextWindowSize\":350000,"
                   "\"message\":{\"model\":\"claude-opus-5-5\",\"usage\":{\"input_tokens\":6789}}");
    REQUIRE(claudeContext(root,registry).used.integerValue==2320);
    appendLargeRow(file,@"}",0,@"");
    c=claudeContext(root,registry);
    REQUIRE(c.used.integerValue==6789 && c.window.integerValue==350000);
    // A tool's input can itself be a large array rather than a long string.
    append(file,@{@"type":@"user",@"promptId":@"next"});
    NSString *numbers=[@"1," stringByPaddingToLength:1200000 withString:@"1," startingAtIndex:0];
    appendLargeRow(file,@"\n{\"type\":\"assistant\",\"message\":{\"model\":\"claude-opus-5-5\","
        "\"content\":[{\"type\":\"tool_use\",\"input\":{\"data\":[",0,
        [numbers stringByAppendingString:@"0]},\"id\":\"after-data\"}],\"usage\":{\"input_tokens\":25000}}}"]);
    c=claudeContext(root,registry);
    REQUIRE(c.used.integerValue==25000 && c.toolCalls.integerValue==1 && !c.partialTools);
    puts("PASS  Long Claude logs • distant usage, compaction, large replies, tools, sidechains and partial writes");

    // Put an escape at the very end of a 32 KiB block. The apparent JSON
    // inside the string must not close the real record or override its usage.
    NSString *prefix=[@"{\"data\":\"" stringByPaddingToLength:32767 withString:@"x" startingAtIndex:0];
    appendLargeRow(file, [@"\n" stringByAppendingString:prefix],33,
        @"\\\"}] {\\\"type\\\":\\\"compact_boundary\\\"}\",\"type\":\"assistant\","
        "\"message\":{\"model\":\"claude-sonnet-4-6[1m]\",\"usage\":{\"input_tokens\":31001}}}");
    c=claudeContext(root,registry);
    REQUIRE(c.used.integerValue==31001 && c.window.integerValue==1000000);
    appendLargeRow(file,@"\n{\"type\":\"assistant\",\"body\":\"",34,
        @"\",\"sessionId\":\"other-session\",\"message\":{\"usage\":{\"input_tokens\":1}}}");
    REQUIRE(claudeContext(root,registry).used.integerValue==31001);
    appendLargeRow(file,@"\n{\"type\":\"system\",\"data\":\"",34,
        @"\",\"subtype\":\"compact_boundary\",\"compactMetadata\":{\"postTokens\":1024}}");
    c=claudeContext(root,registry);
    REQUIRE(c.used.integerValue==1024 && c.window.integerValue==1000000);

    // Thousands of small blocks can exceed the retained metadata budget.
    // Keep the latest usage and report only a lower bound for visible tools.
    NSString *part=@"{\"type\":\"text\",\"text\":\"body\"},";
    NSString *blocks=[@"" stringByPaddingToLength:part.length*40000 withString:part startingAtIndex:0];
    append(file,@{@"type":@"user",@"promptId":@"many"});
    appendLargeRow(file,@"\n{\"type\":\"assistant\",\"message\":{\"content\":[",0,
        [blocks stringByAppendingString:@"{\"type\":\"tool_use\",\"id\":\"hidden\"}],"
        "\"model\":\"claude-opus-5-5\",\"usage\":{\"input_tokens\":42000}}}"]);
    append(file,@{@"type":@"assistant",@"message":@{@"content":@[@{@"type":@"tool_use",@"id":@"visible"}]}});
    c=claudeContext(root,registry);
    REQUIRE(c.used.integerValue==42000 && c.partialTools && c.toolCalls.integerValue==1);

    // Cross the tail boundary with many ordinary lines, then replace the file.
    save(file,claudeUsage(@"claude-fable-5-2",@50));
    NSString *padding=[@"p" stringByPaddingToLength:32720 withString:@"p" startingAtIndex:0];
    NSData *progress=[[NSString stringWithFormat:@"\n{\"type\":\"progress\",\"data\":\"%@\"}",padding] dataUsingEncoding:NSUTF8StringEncoding];
    NSFileHandle *out=[NSFileHandle fileHandleForWritingAtPath:file];
    [out seekToEndOfFile];
    for(int i=0;i<270;i++)[out writeData:progress];
    [out closeFile];
    REQUIRE(claudeContext(root,registry).used.integerValue==183882);
    append(file,@{@"type":@"progress"});
    REQUIRE(claudeContext(root,registry).used.integerValue==183882);
    // A rewrite can grow the same inode. The prior end still matches here,
    // but the beginning changed, so the distant reading must be recomputed.
    out=[NSFileHandle fileHandleForWritingAtPath:file];
    [out writeData:[NSJSONSerialization dataWithJSONObject:claudeUsage(@"claude-fable-5-2",@51) options:0 error:nil]];
    [out closeFile];
    append(file,@{@"type":@"progress"});
    REQUIRE(claudeContext(root,registry).used.integerValue==183883);
    append(file,claudeUsage(@"claude-sonnet-4-6",@65));
    c=claudeContext(root,registry);
    REQUIRE(c.used.integerValue==183897 && c.window.integerValue==200000);
    save(file,@{@"type":@"user",@"promptId":@"replacement"});
    REQUIRE(!claudeContext(root,registry).used);
    puts("PASS  Claude boundaries • escaped quotes, session filters, large compaction, appends, rewrite and replacement");
}

// Each check execs a clean copy so a previous in-memory window cannot help.
static void expectWindowAtLaunch(NSString *home,NSString *sid,int expected) {
    NSString *exe=NSBundle.mainBundle.executablePath;
    NSTask *probe=[NSTask new];
    probe.executableURL=[NSURL fileURLWithPath:exe];
    probe.arguments=@[@"--test-window",home,sid,@(expected).stringValue];
    REQUIRE([probe launchAndReturnError:nil]);
    [probe waitUntilExit];
    REQUIRE(probe.terminationReason==NSTaskTerminationReasonExit && probe.terminationStatus==0);
}
static void testWindowRestart(NSString *root) {
    NSFileManager *fm=NSFileManager.defaultManager;
    NSString *home=[root stringByAppendingPathComponent:@"launch"];
    NSString *dir=[home stringByAppendingPathComponent:@".claude/projects/-tmp-atlas-ios"];
    REQUIRE([fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]);
    NSString *sid=NSUUID.UUID.UUIDString;
    NSString *project=[dir stringByAppendingFormat:@"/%@.jsonl",sid];
    NSString *config=[home stringByAppendingPathComponent:@".claude.json"];
    NSString *path=[home stringByAppendingPathComponent:@"Library/Caches/com.juan.agent-display/claude-windows-v1.json"];
    NSDictionary *sizes=@{@"claude-opus-5-5":@400000,@"claude-opus-5":@300000};
    NSMutableDictionary *raw=[sizes mutableCopy];
    [raw addEntriesFromDictionary:@{@"claude-negative":@(-1),@"claude-bool":@YES,@"claude-float":@1.5,
        @"claude-bad/key":@400000,@"claude-string":@"no", @"private-field":@42}];
    NSDictionary *full=@{@"other":@"never copied",@"cachedFeatureFlags":@{@"tengu_glimmering_blanket":@{@"windows":raw}}};
    NSDictionary *empty=@{@"cachedFeatureFlags":@{@"tengu_glimmering_blanket":@{}}};
    NSDictionary *(^cached)(void)=^NSDictionary *{
        NSData *data=[NSData dataWithContentsOfFile:path];
        return data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;
    };
    save(project,claudeUsage(@"claude-opus-5-5-20261101",@2));
    save(config,empty);
    expectWindowAtLaunch(home,sid,1000000);
    REQUIRE(![fm fileExistsAtPath:path]);
    save(config,full);
    expectWindowAtLaunch(home,sid,400000);
    struct stat before,after;
    REQUIRE(!lstat(path.fileSystemRepresentation,&before) && (before.st_mode&0777)==0600);
    REQUIRE(!lstat(path.stringByDeletingLastPathComponent.fileSystemRepresentation,&after) && (after.st_mode&0777)==0700);
    REQUIRE(([cached() isEqual:@{@"windows":sizes,@"emptySince":@0}]));
    expectWindowAtLaunch(home,sid,400000);
    REQUIRE(!stat(path.fileSystemRepresentation,&after) && before.st_ino==after.st_ino);
    // A rewrite while the app is closed must not wipe the last good reading.
    [@"{" writeToFile:config atomically:YES encoding:NSUTF8StringEncoding error:nil];
    expectWindowAtLaunch(home,sid,400000);
    save(config,empty);
    time_t start=time(NULL)-1800;
    struct timeval earlier[2]={{start,0},{start,0}};
    REQUIRE(!utimes(config.fileSystemRepresentation,earlier));
    expectWindowAtLaunch(home,sid,400000);
    REQUIRE([cached()[@"emptySince"] longLongValue]==start);
    save(config,empty);
    expectWindowAtLaunch(home,sid,400000);
    REQUIRE([cached()[@"emptySince"] longLongValue]==start);
    save(project,claudeUsage(@"claude-opus-5-5[1m]",@2));
    expectWindowAtLaunch(home,sid,1000000);
    NSMutableDictionary *explicit=[claudeUsage(@"claude-opus-5-5",@2) mutableCopy];
    explicit[@"contextWindowSize"]=@240000;
    save(project,explicit);
    expectWindowAtLaunch(home,sid,240000);
    save(project,claudeUsage(@"claude-opus-5-5",@2));
    // Age just the stored start, leaving a freshly rewritten empty config.
    save(path,@{@"windows":sizes,@"emptySince":@(time(NULL)-3700)});
    REQUIRE(!chmod(path.fileSystemRepresentation,0600));
    expectWindowAtLaunch(home,sid,1000000);
    REQUIRE(![fm fileExistsAtPath:path]);
    save(config,empty);
    expectWindowAtLaunch(home,sid,1000000);
    [@"broken" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    REQUIRE(!chmod(path.fileSystemRepresentation,0600));
    expectWindowAtLaunch(home,sid,1000000);
    save(config,@{@"cachedFeatureFlags":@{@"tengu_glimmering_blanket":@{@"windows":@{@"claude-opus-5-5":@350000}}}});
    expectWindowAtLaunch(home,sid,350000);
    save(config,empty);
    expectWindowAtLaunch(home,sid,350000);
    REQUIRE([fm removeItemAtPath:config error:nil]);
    expectWindowAtLaunch(home,sid,1000000);
    REQUIRE(![fm fileExistsAtPath:path]);
    // An unavailable cache must still allow the current process to hold limits.
    NSString *cacheDir=path.stringByDeletingLastPathComponent;
    REQUIRE([fm removeItemAtPath:cacheDir error:nil]);
    save(cacheDir,@{@"blocked":@YES});
    NSDictionary *registry=@{@"sessionId":sid,@"cwd":@"/tmp/atlas_ios"};
    save(config,full);refreshClaudeWindowCache(home);
    save(config,empty);refreshClaudeWindowCache(home);
    REQUIRE(claudeContext(home,registry).window.integerValue==400000);
    expectWindowAtLaunch(home,sid,1000000);
    puts("PASS  Claude restart • private cache, original expiry, no redundant writes, overrides, refill, deletion and disk failure");
}

static NSDictionary *usage(long long in,long long cached,long long write,long long out){
    return @{@"input_tokens":@(in),@"cached_input_tokens":@(cached),@"cache_write_input_tokens":@(write),
             @"output_tokens":@(out),@"reasoning_output_tokens":@(out/2),@"total_tokens":@(in+out)};
}
static NSDictionary *bill(NSDictionary *total,NSDictionary *last){
    return @{@"type":@"event_msg",@"payload":@{@"type":@"token_count",@"info":@{
        @"model_context_window":@828400,@"last_token_usage":last,@"total_token_usage":total}}};
}
static NSDictionary *message(NSString *model,NSString *mid,NSNumber *input,NSNumber *output){
    return @{@"type":@"assistant",@"message":@{@"role":@"assistant",@"model":model,@"id":mid,@"usage":@{
        @"input_tokens":input,@"output_tokens":output,@"cache_read_input_tokens":@50000,
        @"cache_creation_input_tokens":@10000,@"cache_creation":@{@"ephemeral_1h_input_tokens":@7000,
        @"ephemeral_5m_input_tokens":@3000}}}};
}
static void testMovedClaudeLog(NSString *root) {
    NSString *home=[root stringByAppendingPathComponent:@"moved"];
    NSString *projects=[home stringByAppendingPathComponent:@".claude/projects"];
    NSString *sid=NSUUID.UUID.UUIDString;
    NSString *filename=[sid stringByAppendingPathExtension:@"jsonl"];
    NSDictionary *registry=@{@"sessionId":sid,@"cwd":@"/tmp/atlas_ios"};
    NSFileManager *fm=NSFileManager.defaultManager;
    NSString *(^logIn)(NSString *)=^NSString *(NSString *name){
        NSString *dir=[projects stringByAppendingPathComponent:name];
        REQUIRE([fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]);
        return [dir stringByAppendingPathComponent:filename];
    };
    NSString *expected=logIn(@"-tmp-atlas-ios"),*first=logIn(@"-short-a"),*second=logIn(@"-short-b");
    Roster *r=[Roster new];
    Session *(^scan)(void)=^Session *{
        Session *s=[Session new];s.key=sid;s.context=claudeContext(home,registry);
        r.claude=@[s];updateTokenCosts(r);return s;
    };
    REQUIRE(!scan().context);
    save(expected,message(@"claude-fable-5-2",@"a",@1000,@1000));
    Session *start=scan();
    REQUIRE([start.context.sourceFile isEqual:expected] && [start.cost.amount isEqual:@"$0.20"]);
    // A rename preserves the inode, size and timestamps used by the reading cache.
    REQUIRE([fm moveItemAtPath:expected toPath:first error:nil]);
    Session *moved=scan();
    REQUIRE([moved.context.sourceFile isEqual:first] && [moved.cost.amount isEqual:@"$0.20"]);
    // With search permission alone, a known log can be opened but its parent
    // project list cannot be enumerated.
    REQUIRE(!chmod(projects.fileSystemRepresentation,0100));
    NSMutableDictionary *next=[message(@"claude-fable-5-2",@"b",@2000,@1000) mutableCopy];
    NSMutableDictionary *msg=[next[@"message"] mutableCopy];
    msg[@"content"]=@[@{@"type":@"tool_use",@"id":@"unique"}];next[@"message"]=msg;
    append(first,next);
    Session *warm=scan();
    REQUIRE(!chmod(projects.fileSystemRepresentation,0700));
    REQUIRE([warm.context.sourceFile isEqual:first] && warm.context.used.integerValue==62000);
    REQUIRE(warm.context.toolCalls.integerValue==1 && warm.cost.requests==2 && [warm.cost.amount isEqual:@"$0.41"]);
    REQUIRE([fm moveItemAtPath:first toPath:second error:nil]);
    Session *again=scan();
    REQUIRE([again.context.sourceFile isEqual:second] && [again.cost.amount isEqual:@"$0.41"]);
    save(expected,message(@"claude-fable-5-2",@"c",@3000,@1000));
    Session *back=scan();
    REQUIRE([back.context.sourceFile isEqual:expected] && back.context.used.integerValue==63000);
    REQUIRE(back.cost.requests==1 && [back.cost.amount isEqual:@"$0.22"]);
    REQUIRE([fm removeItemAtPath:expected error:nil]);
    REQUIRE([scan().context.sourceFile isEqual:second]);
    REQUIRE([fm removeItemAtPath:second error:nil]);
    REQUIRE(!scan().context);
    // A new log in an existing folder must be discovered on the next scan.
    save(first,message(@"claude-fable-5-2",@"d",@4000,@1000));
    REQUIRE([scan().context.sourceFile isEqual:first]);
    save(first,message(@"claude-fable-5-2",@"e",@5000,@1000));
    REQUIRE(scan().context.used.integerValue==65000);

    // A moved project may carry its subagent folder with it. A directory
    // rename should invalidate the old hint and the cached project listing.
    NSString *children=[first.stringByDeletingPathExtension stringByAppendingPathComponent:@"subagents"];
    REQUIRE([fm createDirectoryAtPath:children withIntermediateDirectories:YES attributes:nil error:nil]);
    save([children stringByAppendingPathComponent:@"agent-test.jsonl"],message(@"claude-opus-5-5",@"f",@1000,@1000));
    Session *team=scan();
    REQUIRE(team.cost.requests==2 && fabs(team.cost.childDollars-.105)<1e-9);
    NSString *relocated=[projects stringByAppendingPathComponent:@"-renamed"];
    REQUIRE([fm moveItemAtPath:first.stringByDeletingLastPathComponent toPath:relocated error:nil]);
    Session *newTeam=scan();
    REQUIRE([newTeam.context.sourceFile isEqual:[relocated stringByAppendingPathComponent:filename]]);
    REQUIRE(newTeam.cost.requests==2 && fabs(newTeam.cost.dollars-team.cost.dollars)<1e-9);

    // Changing a remembered folder into an external link must not expose a
    // log outside the projects tree, or mask a different valid copy.
    NSString *outside=[home stringByAppendingPathComponent:@"unrelated"];
    REQUIRE([fm moveItemAtPath:relocated toPath:outside error:nil]);
    REQUIRE([fm createSymbolicLinkAtPath:relocated withDestinationPath:outside error:nil]);
    REQUIRE(!scan().context);
    REQUIRE([fm createSymbolicLinkAtPath:expected withDestinationPath:[outside stringByAppendingPathComponent:filename] error:nil]);
    REQUIRE(!scan().context);
    NSString *late=logIn(@"-new-workspace");
    save(late,message(@"claude-fable-5-2",@"g",@6000,@1000));
    Session *fresh=scan();
    REQUIRE([fresh.context.sourceFile isEqual:late] && fresh.context.used.integerValue==66000);
    REQUIRE(fresh.cost.requests==1 && fresh.cost.childDollars==0);
    puts("PASS  Claude log lookup • renames, replacement, costs, tools, preference, late arrivals and link checks");
}
static void testCosts(NSString *root){
    NSString *sid=NSUUID.UUID.UUIDString;
    Roster *r=[Roster new];
    Session *s=[Session new];s.provider=ProviderCodex;s.key=sid;s.model=@"gpt-6.3-astra";r.codex=@[s];
    NSString *file=[root stringByAppendingFormat:@"/.codex/sessions/rollout-%@.jsonl",sid];
    save(file,@{@"type":@"turn_context",@"payload":@{@"model":s.model}});
    s.context=codexContext(root,sid,file);
    updateTokenCosts(r);REQUIRE(!s.cost);
    NSDictionary *first=bill(usage(272000,200000,2000,1000),usage(272000,200000,2000,1000));
    append(file,first);append(file,first);
    updateTokenCosts(r);
    // $0.56 uncached, $0.08 cached, $0.02 writes, $0.04 output including reasoning.
    REQUIRE(fabs(s.cost.dollars-.70)<1e-9 && s.cost.requests==1 && !s.cost.partial);
    updateTokenCosts(r);REQUIRE([s.cost.amount isEqual:@"$0.70"]);
    append(file,@{@"type":@"compacted"});
    append(file,bill(usage(544000,400000,4000,2000),usage(272000,200000,2000,1000)));
    updateTokenCosts(r);REQUIRE(fabs(s.cost.dollars-1.40)<1e-9);
    append(file,bill(usage(844000,600000,4000,3000),usage(300000,200000,0,1000)));
    updateTokenCosts(r);REQUIRE(fabs(s.cost.dollars-3.22)<1e-9 && s.cost.requests==3);
    append(file,@{@"type":@"turn_context",@"payload":@{@"model":@"gpt-6.2-sol"}});
    append(file,bill(usage(854000,600000,4000,3000),usage(10000,0,0,0)));
    updateTokenCosts(r);REQUIRE(fabs(s.cost.dollars-3.24)<1e-9 && !s.cost.partial);
    append(file,@{@"type":@"turn_context",@"payload":@{@"model":@"unknown"}});
    append(file,bill(usage(855000,600000,4000,3000),usage(1000,0,0,0)));
    updateTokenCosts(r);REQUIRE([s.cost.amount isEqual:@"$3.24+"] && s.cost.requests==4);
    save(file,bill(usage(1,0,0,1),usage(1,0,0,1)));
    updateTokenCosts(r);REQUIRE([s.cost.amount isEqual:@"<$0.01"] && s.cost.requests==1);
    NSFileHandle *out=[NSFileHandle fileHandleForWritingAtPath:file];
    [out seekToEndOfFile];
    NSData *event=[NSJSONSerialization dataWithJSONObject:bill(usage(10001,0,0,1),usage(10000,0,0,0)) options:0 error:nil];
    [out writeData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding]];
    [out writeData:[event subdataWithRange:NSMakeRange(0,event.length/2)]];
    updateTokenCosts(r);REQUIRE(s.cost.requests==1 && !s.cost.partial);
    [out writeData:[event subdataWithRange:NSMakeRange(event.length/2,event.length-event.length/2)]];
    [out closeFile];updateTokenCosts(r);
    REQUIRE([s.cost.amount isEqual:@"$0.08"] && s.cost.requests==2);
    puts("PASS  Codex cost • cache rates, reasoning, duplicate snapshots, compaction, long prompts, model changes and split writes");

    Session *t=[Session new];t.key=NSUUID.UUID.UUIDString;r.claude=@[t];
    NSString *log=[root stringByAppendingFormat:@"/.claude/projects/-tmp-atlas-ios/%@.jsonl",t.key];
    NSString *dir=[log.stringByDeletingPathExtension stringByAppendingPathComponent:@"subagents"];
    REQUIRE([NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]);
    NSString *child=[dir stringByAppendingPathComponent:@"agent-demo.jsonl"];
    NSDictionary *record=message(@"claude-fable-5-2",@"a",@1000,@1000);
    save(log,record);append(log,record);append(log,message(@"<synthetic>",@"ignore",@300,@5));
    t.context=claudeContext(root,@{@"sessionId":t.key,@"cwd":@"/tmp/atlas_ios"});
    updateTokenCosts(r);
    // 0.008 input + 0.01 reads + 0.03 short writes + 0.112 long writes + 0.04 output.
    REQUIRE(fabs(t.cost.dollars-.20)<1e-9 && t.cost.requests==1 && !t.cost.partial);
    save(child,record);
    append(child,message(@"claude-opus-5-5",@"b",@1000,@1000));
    updateTokenCosts(r);
    REQUIRE(fabs(t.cost.dollars-.305)<1e-9 && fabs(t.cost.childDollars-.105)<1e-9 && t.cost.requests==2);
    append(log,message(@"claude-fable-5-2",@"a",@1000,@2000));
    updateTokenCosts(r);REQUIRE(fabs(t.cost.dollars-.345)<1e-9 && t.cost.requests==2);
    append(child,message(@"claude-haiku-5-5",@"c",@40001,@100));
    updateTokenCosts(r);REQUIRE(fabs(t.cost.dollars-(.345+.0316255))<1e-9 && t.cost.requests==3);
    append(log,message(@"claude-unrecognized",@"d",@4000,@10));
    updateTokenCosts(r);REQUIRE(t.cost.partial && t.cost.requests==3);
    REQUIRE(s.cost.requests==2);
    updateTokenCosts([Roster new]);updateTokenCosts(r);
    REQUIRE(t.cost.partial && t.cost.requests==3 && s.cost.requests==2);
    puts("PASS  Claude cost • split cache lifetimes, duplicate messages, subagents, revised totals and reopening");

    // Each request counts toward the local day in its own timestamp.
    NSISO8601DateFormatter *iso=[NSISO8601DateFormatter new];
    iso.formatOptions=NSISO8601DateFormatWithInternetDateTime|NSISO8601DateFormatWithFractionalSeconds;
    NSString *now=[iso stringFromDate:[NSDate dateWithTimeIntervalSinceNow:-1]];
    NSString *earlier=[iso stringFromDate:[NSDate dateWithTimeIntervalSinceNow:-2*86400]];
    NSDictionary *(^at)(NSDictionary *,NSString *)=^NSDictionary *(NSDictionary *row,NSString *when){
        NSMutableDictionary *m=[row mutableCopy];m[@"timestamp"]=when;return m;};
    Session *day=[Session new];day.key=NSUUID.UUID.UUIDString;
    Session *codexDay=[Session new];codexDay.provider=ProviderCodex;codexDay.key=NSUUID.UUID.UUIDString;codexDay.model=@"gpt-6.3-astra";
    Roster *daily=[Roster new];daily.claude=@[day];daily.codex=@[codexDay];
    NSString *dayLog=[root stringByAppendingFormat:@"/.claude/projects/-tmp-atlas-ios/%@.jsonl",day.key];
    save(dayLog,at(message(@"claude-fable-5-2",@"t1",@1000,@1000),now));
    append(dayLog,at(message(@"claude-fable-5-2",@"t2",@1000,@1000),earlier));
    append(dayLog,message(@"claude-fable-5-2",@"t3",@1000,@1000));
    day.context=claudeContext(root,@{@"sessionId":day.key,@"cwd":@"/tmp/atlas_ios"});
    NSString *codexLog=[root stringByAppendingFormat:@"/.codex/sessions/rollout-%@.jsonl",codexDay.key];
    save(codexLog,@{@"type":@"turn_context",@"payload":@{@"model":codexDay.model}});
    append(codexLog,at(bill(usage(272000,200000,2000,1000),usage(272000,200000,2000,1000)),now));
    codexDay.context=codexContext(root,codexDay.key,codexLog);
    updateTokenCosts(daily);
    REQUIRE(fabs(day.cost.dollars-.60)<1e-9 && fabs(day.cost.today-.20)<1e-9);
    REQUIRE(fabs(codexDay.cost.dollars-.70)<1e-9 && fabs(codexDay.cost.today-.70)<1e-9);
    REQUIRE([todayCostText(daily) isEqual:@"$0.90"]);
    daily.codex=@[];
    REQUIRE([todayCostText(daily) isEqual:@"$0.20"]);
    daily.claude=@[];
    REQUIRE(!todayCostText(daily));
    puts("PASS  Today's cost • requests count toward their own local day, untimed requests only toward the total");
}
// Cross-check every warm result against an independent reader starting at zero.
static CostReader *checkCostRestart(Roster *r,NSString *cache) {
    CostReader *reader=[[CostReader alloc] initWithCacheFile:cache];
    [reader update:r];
    NSArray *sessions=[r.codex arrayByAddingObjectsFromArray:r.claude];
    NSMutableArray *warm=[NSMutableArray array];
    for(Session *s in sessions)[warm addObject:s.cost?:NSNull.null];
    [[CostReader new] update:r];
    for(NSUInteger i=0;i<sessions.count;i++){
        SessionCost *c=[sessions[i] cost],*w=warm[i];
        if(!c){REQUIRE([w isEqual:NSNull.null]);continue;}
        REQUIRE(![w isEqual:NSNull.null] && c.requests==w.requests && c.partial==w.partial);
        REQUIRE(fabs(c.dollars-w.dollars)<1e-9 && fabs(c.today-w.today)<1e-9);
        REQUIRE(fabs(c.childDollars-w.childDollars)<1e-9);
    }
    return reader;
}

static void testCostRestart(NSString *root){
    NSFileManager *fm=NSFileManager.defaultManager;
    NSString *cache=[root stringByAppendingPathComponent:@"private/costs.cache"];
    Session *cx=[Session new],*cl=[Session new];
    cx.provider=ProviderCodex;cx.key=NSUUID.UUID.UUIDString;cx.model=@"gpt-6.3-astra";
    cl.key=NSUUID.UUID.UUIDString;
    Roster *r=[Roster new];r.codex=@[cx];r.claude=@[cl];
    NSString *rollout=[root stringByAppendingFormat:@"/.codex/sessions/rollout-%@.jsonl",cx.key];
    NSString *log=[root stringByAppendingFormat:@"/.claude/projects/-tmp-atlas-ios/%@.jsonl",cl.key];
    NSString *subdir=[log.stringByDeletingPathExtension stringByAppendingPathComponent:@"subagents"];
    REQUIRE([fm createDirectoryAtPath:subdir withIntermediateDirectories:YES attributes:nil error:nil]);
    NSString *child=[subdir stringByAppendingPathComponent:@"worker.jsonl"];
    NSString *now=[[NSISO8601DateFormatter new] stringFromDate:NSDate.date];
    NSDictionary *(^dated)(NSDictionary *)=^NSDictionary *(NSDictionary *row){
        NSMutableDictionary *m=[row mutableCopy];m[@"timestamp"]=now;return m;
    };
    NSString *secret=@"fixture-private-message-identifier";
    NSDictionary *parent=dated(message(@"claude-fable-5-2",secret,@1000,@1000));
    NSDictionary *worker=dated(message(@"claude-opus-5-5",@"child-reply",@1000,@1000));
    save(log,parent);save(child,parent);append(child,worker);
    save(rollout,@{@"type":@"turn_context",@"payload":@{@"model":cx.model,@"note":@"private-prompt-text"}});
    NSDictionary *first=dated(bill(usage(5000,1000,0,1000),usage(5000,1000,0,1000)));
    append(rollout,first);
    cx.context=codexContext(root,cx.key,rollout);
    cl.context=claudeContext(root,@{@"sessionId":cl.key,@"cwd":@"/tmp/atlas_ios"});
    CostReader *cold=checkCostRestart(r,cache);
    REQUIRE(cold.startupRestored==0 && cold.startupBytes>0 && cl.cost.requests==2);
    struct stat before,after;
    REQUIRE(!lstat(cache.fileSystemRepresentation,&before) && (before.st_mode&0777)==0600);
    NSData *saved=[NSData dataWithContentsOfFile:cache];
    for(NSString *value in @[cx.key,cl.key,secret,@"private-prompt-text",root,@"worker.jsonl"]){
        NSData *needle=[value dataUsingEncoding:NSUTF8StringEncoding];
        REQUIRE([saved rangeOfData:needle options:0 range:NSMakeRange(0,saved.length)].location==NSNotFound);
    }
    CostReader *warm=checkCostRestart(r,cache);
    REQUIRE(warm.startupRestored==2 && warm.startupBytes==0);
    REQUIRE(!stat(cache.fileSystemRepresentation,&after) && before.st_ino==after.st_ino);
    // Newly appended records include a duplicate, a model change, a revised
    // Claude response and a replay from a worker.
    append(rollout,first);
    append(rollout,@{@"type":@"turn_context",@"payload":@{@"model":@"gpt-6.2-sol"}});
    append(rollout,dated(bill(usage(6000,1000,0,1200),usage(1000,0,0,200))));
    append(log,dated(message(@"claude-fable-5-2",secret,@1000,@2000)));
    append(child,worker);
    CostReader *tail=checkCostRestart(r,cache);
    REQUIRE(tail.startupRestored==2 && tail.startupBytes>0);
    REQUIRE(cx.cost.requests==2 && cl.cost.requests==2 && fabs(cl.cost.dollars-.345)<1e-9);
    append(rollout,dated(bill(usage(7000,1000,0,1400),usage(1000,0,0,200))));
    REQUIRE(checkCostRestart(r,cache).startupRestored==2 && cx.cost.requests==3);
    // A child response can later be replayed in the parent log.
    append(log,worker);
    checkCostRestart(r,cache);
    REQUIRE(cl.cost.childDollars==0 && cl.cost.requests==2);
    REQUIRE([fm removeItemAtPath:child error:nil]);
    REQUIRE(checkCostRestart(r,cache).startupRestored==1);
    save(log,worker);
    REQUIRE(checkCostRestart(r,cache).startupRestored==1 && cl.cost.requests==1);
    save(child,parent);
    REQUIRE(checkCostRestart(r,cache).startupRestored==2 && cl.cost.requests==2);
    REQUIRE([fm removeItemAtPath:child error:nil]);
    REQUIRE(checkCostRestart(r,cache).startupRestored==1);
    puts("PASS  Cost restart • warm skip, privacy, incremental usage, model changes, worker replay and log replacement");

    NSData *event=[NSJSONSerialization dataWithJSONObject:dated(bill(usage(8000,1000,0,1600),usage(1000,0,0,200))) options:0 error:nil];
    NSFileHandle *out=[NSFileHandle fileHandleForWritingAtPath:rollout];
    [out seekToEndOfFile];[out writeData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding]];
    [out writeData:[event subdataWithRange:NSMakeRange(0,event.length/2)]];
    REQUIRE(checkCostRestart(r,cache).startupRestored==2 && cx.cost.requests==3);
    [out writeData:[event subdataWithRange:NSMakeRange(event.length/2,event.length-event.length/2)]];
    [out closeFile];
    CostReader *finished=checkCostRestart(r,cache);
    REQUIRE(finished.startupRestored==2 && finished.startupBytes==event.length && cx.cost.requests==4);
    append(rollout,@{@"type":@"turn_context",@"payload":@{@"model":@"unpriced-model"}});
    append(rollout,dated(bill(usage(1000,0,0,100),usage(1000,0,0,100))));
    REQUIRE(checkCostRestart(r,cache).startupRestored==2 && cx.cost.partial);
    REQUIRE(checkCostRestart(r,cache).startupBytes==0 && cx.cost.partial);

    // In-place growth can be a rewrite rather than a plain append.
    out=[NSFileHandle fileHandleForWritingAtPath:log];
    [out truncateFileAtOffset:0];
    [out writeData:[NSJSONSerialization dataWithJSONObject:parent options:0 error:nil]];
    [out closeFile];
    append(log,dated(message(@"claude-opus-5-5",@"replacement",@2000,@2000)));
    REQUIRE(checkCostRestart(r,cache).startupRestored==1 && cl.cost.requests==2);
    out=[NSFileHandle fileHandleForWritingAtPath:log];
    [out truncateFileAtOffset:0];[out closeFile];
    REQUIRE(checkCostRestart(r,cache).startupRestored==1 && !cl.cost);
    save(log,worker);
    REQUIRE(checkCostRestart(r,cache).startupRestored==1 && cl.cost.requests==1);
    NSMutableData *damaged=[NSMutableData dataWithContentsOfFile:cache];
    ((uint8_t *)damaged.mutableBytes)[damaged.length/2]^=1;
    REQUIRE([damaged writeToFile:cache atomically:NO] && !chmod(cache.fileSystemRepresentation,0600));
    REQUIRE(checkCostRestart(r,cache).startupRestored==0);
    REQUIRE(checkCostRestart(r,cache).startupRestored==2);
    REQUIRE(!chmod(cache.fileSystemRepresentation,0644));
    REQUIRE(checkCostRestart(r,cache).startupRestored==0);
    REQUIRE(checkCostRestart(r,cache).startupRestored==2);
    // No stale totals after a session closes, even if its log remains.
    CostReader *closing=checkCostRestart(r,cache);
    r.claude=@[];[closing update:r];
    r.claude=@[cl];
    CostReader *reopened=checkCostRestart(r,cache);
    REQUIRE(reopened.startupRestored==1 && reopened.startupBytes>0);
    [reopened update:[Roster new]];
    REQUIRE(![fm fileExistsAtPath:cache]);
    NSString *blocked=[root stringByAppendingPathComponent:@"not-a-directory"];
    save(blocked,@{@"ok":@YES});
    REQUIRE(checkCostRestart(r,[blocked stringByAppendingPathComponent:@"cache"]).startupRestored==0);
    puts("PASS  Cost recovery • split records, partial totals, growth, truncation, corruption, permissions and closure");

    // Without a turn_context, pricing starts from the registry model. Its
    // change is significant even when the log itself has not been touched.
    save(rollout,first);
    NSMutableDictionary *earlier=[worker mutableCopy];
    earlier[@"timestamp"]=@"2020-01-01T12:00:00Z";
    save(log,earlier);
    checkCostRestart(r,cache);
    REQUIRE(checkCostRestart(r,cache).startupRestored==2 && cl.cost.today==0 && cl.cost.dollars>0);
    cx.model=@"gpt-6.2-sol";
    REQUIRE(checkCostRestart(r,cache).startupRestored==1);
    REQUIRE(checkCostRestart(r,cache).startupRestored==2);
    NSTimeZone *original=NSTimeZone.defaultTimeZone;
    [NSTimeZone setDefaultTimeZone:[NSTimeZone timeZoneForSecondsFromGMT:original.secondsFromGMT==0?3600:0]];
    REQUIRE(checkCostRestart(r,cache).startupRestored==0);
    [NSTimeZone setDefaultTimeZone:original];
    REQUIRE(checkCostRestart(r,cache).startupRestored==0);
    puts("PASS  Cost cache rules • earlier days stay separate, model and time zone changes invalidate");
}
static NSArray *examples(BOOL codex,NSUInteger n) {
    NSMutableArray *agents=[NSMutableArray array];
    NSArray *names=@[@"Agent Display",@"Service API",@"Atlas iOS",@"Dashboard Web",@"PCB",@"P&L",@"Atlas Web",@"An unusually long session name that needs trimming"];
    for (NSUInteger i=0;i<n;i++) {
        Session *s=[Session new];
        s.provider=codex?ProviderCodex:ProviderClaude;
        s.phase=(Phase)((i+(codex?3:1))%7);
        s.label=names[i%names.count];
        s.tag=[NSString stringWithFormat:codex?@"C%03lu":@"T%02lu",i];
        s.key=s.tag;s.since=1797129000-i*30000;
        s.need=s.phase==Waiting?(codex?ReviewApproval:AnswerQuestion):NoInput;
        s.toolCalls=@(i*17+2);
        if(i%7!=6)s.cost=[[SessionCost alloc] initWithDollars:i==2?1289.22:i==1?392.28:22.34
                                                   child:0 requests:144 partial:i==4];
        NSArray *samples=@[@232909,@25839,@0,@196362,@400000,@999999,@1000000];
        if(i%8!=7)s.context=[[ContextUsage alloc] initWithUsed:samples[i%7] window:codex&&i%7<4?@258400:@1000000];
        [agents addObject:s];
    }
    return agents;
}
// The original rotation, kept as the reference for the USB payload.
static NSData *referenceFrame(CGImageRef img) {
    size_t w=CGImageGetWidth(img),h=CGImageGetHeight(img);
    CGColorSpaceRef cs=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c=CGBitmapContextCreate(NULL,h,w,8,h*4,cs,kCGImageAlphaNoneSkipLast|kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    CGContextTranslateCTM(c,h,0);CGContextRotateCTM(c,M_PI_2);
    CGContextDrawImage(c,CGRectMake(0,0,w,h),img);
    CGImageRef out=CGBitmapContextCreateImage(c);CGContextRelease(c);
    NSMutableData *data=[NSMutableData data];
    CGImageDestinationRef dest=CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data,CFSTR("public.jpeg"),1,NULL);
    CGImageDestinationAddImage(dest,out,(__bridge CFDictionaryRef)@{(__bridge NSString *)kCGImageDestinationLossyCompressionQuality:@0.91});
    REQUIRE(CGImageDestinationFinalize(dest));
    CFRelease(dest);CGImageRelease(out);
    return data;
}
static double rotateSeconds,referenceSeconds;
static void verifyProviders(int clients,int claude,int antigravity,NSInteger frame) {
    Roster *r=[Roster new];r.claude=examples(NO,claude);r.codex=examples(YES,clients);
    r.antigravity=examples(NO,antigravity);
    if(antigravity){
        for(NSArray *group in r.groups)for(Session *s in group){
            s.phase=Working;s.need=NoInput;
        }
        for(Session *s in r.antigravity){
            s.provider=ProviderAntigravity;s.context=nil;s.cost=nil;s.toolCalls=nil;s.steps=@218;
            s.project=@"Atlas Web";s.subagent=s!=r.antigravity.firstObject;
            s.key=s.tag=[NSString stringWithFormat:@"A%03lu",[r.antigravity indexOfObject:s]];
        }
        if(antigravity>12){
            Session *last=r.antigravity.lastObject;
            last.need=AnswerQuestion;last.phase=Waiting;
            REQUIRE([r.waiting.firstObject.key isEqual:last.key]);
        }
        REQUIRE(clients+claude?[todayCostText(r) hasSuffix:@"+"]:!todayCostText(r));
    }
    observeTransitions(nil,r,1797129032);
    CGImageRef screen=drawBoard(r,1797129032,frame);
    REQUIRE(screen && CGImageGetWidth(screen)==1920 && CGImageGetHeight(screen)==480);
    NSString *file=antigravity?[NSString stringWithFormat:@"build/three-%d-%d-%d-%ld.png",clients,claude,antigravity,(long)frame]:
        [NSString stringWithFormat:@"build/sample-%d-%d-%ld.png",clients,claude,(long)frame];
    REQUIRE([encodeFrame(screen,NO) writeToFile:file atomically:YES]);
    double t0=CFAbsoluteTimeGetCurrent();
    NSData *jpeg=encodeFrame(screen,YES);
    double t1=CFAbsoluteTimeGetCurrent();
    REQUIRE([jpeg isEqual:referenceFrame(screen)]);
    rotateSeconds+=t1-t0;referenceSeconds+=CFAbsoluteTimeGetCurrent()-t1;
    REQUIRE(jpeg.length<512000 && jpeg.length>1000);
    CGImageSourceRef src=CGImageSourceCreateWithData((__bridge CFDataRef)jpeg,NULL);
    REQUIRE(src);
    CGImageRef out=CGImageSourceCreateImageAtIndex(src,0,NULL);
    REQUIRE(out && CGImageGetWidth(out)==480 && CGImageGetHeight(out)==1920);
    REQUIRE(CGImageGetBitsPerComponent(out)==8);
    CGImageRelease(out);CFRelease(src);CGImageRelease(screen);
    r.hideTools=YES;
    screen=drawBoard(r,1797129032,frame);
    REQUIRE(screen && encodeFrame(screen,YES).length<512000);
    if(clients==2 && claude==3 && !antigravity)
        REQUIRE([encodeFrame(screen,NO) writeToFile:@"build/no-tools.png" atomically:YES]);
    CGImageRelease(screen);
}
static void verifyRender(int clients,int claude,NSInteger frame) {
    verifyProviders(clients,claude,0,frame);
}
static NSData *banner(Roster *roster,double now,NSString *example) {
    CGImageRef board=drawBoard(roster,now,0);
    CGImageRef section=CGImageCreateWithImageInRect(board,CGRectMake(0,0,1659,79));
    if(example)REQUIRE([encodeFrame(board,NO) writeToFile:example atomically:YES]);
    NSData *data=encodeFrame(section,NO);
    CGImageRelease(section);CGImageRelease(board);
    return data;
}
static NSData *headerSlice(Roster *r,int x,int y,int w,int h) {
    CGImageRef frame=drawBoard(r,1797129032,0);
    CGImageRef part=CGImageCreateWithImageInRect(frame,CGRectMake(x,y,w,h));
    NSData *png=encodeFrame(part,NO);
    CGImageRelease(part);CGImageRelease(frame);
    return png;
}
static void testTodayHeader(void) {
    Roster *r=[Roster new];r.codex=examples(YES,2);r.claude=examples(NO,1);
    for(Session *s in r.codex){s.phase=Working;s.need=NoInput;}
    Session *c=r.claude.firstObject;
    REQUIRE([todayCostText(r) isEqual:@"$0.00"]);
    NSData *before=headerSlice(r,1662,0,258,79);
    NSData *providers=banner(r,1797129032,nil);
    c.cost=[[SessionCost alloc] initWithDollars:2468.99 child:1 requests:42 partial:NO today:1432.71];
    REQUIRE([todayCostText(r) isEqual:@"$1432.71"]);
    NSData *after=headerSlice(r,1662,0,258,79);
    REQUIRE(![before isEqual:after] && [providers isEqual:banner(r,1797129032,nil)]);
    REQUIRE([c.cost.amount isEqual:@"$2468.99"]);
    c.phase=Waiting;c.need=ReviewApproval;
    NSData *alert=banner(r,1797129032,nil);
    REQUIRE([after isEqual:headerSlice(r,1662,0,258,79)]);
    c.cost=[[SessionCost alloc] initWithDollars:2500 child:0 requests:42 partial:YES today:.004];
    REQUIRE([todayCostText(r) isEqual:@"<$0.01+"]);
    REQUIRE([alert isEqual:banner(r,1797129032,nil)]);
    REQUIRE(![after isEqual:headerSlice(r,1662,0,258,79)]);
    r.codex=@[];c.cost=nil;
    REQUIRE(!todayCostText(r));
    puts("PASS  Daily header • lifetime totals stay separate, sub-cent and partial amounts, stable provider and alert areas");
}
static void testContextLevels(void) {
    // Claude warns before its auto-compaction near 92%; Codex and Antigravity keep 85/95.
    Session *s=[Session new];
    long long cases[][3]={{ProviderClaude,74,0},{ProviderClaude,75,1},{ProviderClaude,84,1},{ProviderClaude,85,2},{ProviderClaude,93,2},
                          {ProviderCodex,84,0},{ProviderCodex,85,1},{ProviderCodex,94,1},{ProviderCodex,95,2},
                          {ProviderAntigravity,84,0},{ProviderAntigravity,85,1},{ProviderAntigravity,94,1},{ProviderAntigravity,95,2}};
    for(size_t i=0;i<sizeof cases/sizeof *cases;i++){
        s.provider=(Provider)cases[i][0];
        s.context=[[ContextUsage alloc] initWithUsed:@(cases[i][1]*4000) window:@400000];
        REQUIRE(contextLevel(s)==(int)cases[i][2]);
    }
    s.context=[[ContextUsage alloc] initWithUsed:nil window:@400000];
    REQUIRE(contextLevel(s)==0);
    puts("PASS  Context colors • Claude yellow at 75% and red at 85%, Codex and Antigravity at 85% and 95%");
}
static void testBanners(void) {
    // A narrow provider header still shows what its sessions are doing.
    Roster *narrow=[Roster new];narrow.codex=examples(YES,2);narrow.claude=examples(NO,1);
    for(Session *s in narrow.codex){s.phase=Working;s.need=NoInput;}
    Session *lone=narrow.claude.firstObject;lone.need=NoInput;
    lone.phase=Working;NSData *busy=banner(narrow,1797129032,@"build/narrow-header.png");
    lone.phase=Idle;NSData *rest=banner(narrow,1797129032,nil);
    REQUIRE(![busy isEqual:rest]);
    Roster *r=[Roster new];r.codex=examples(YES,3);r.claude=examples(NO,3);
    double now=1797129032;
    Session *first=r.codex[1],*second=r.claude[2];
    first.since=now-65;
    r.codex.lastObject.phase=Working;
    second.phase=Waiting;second.need=AnswerQuestion;second.since=now-17;
    REQUIRE(r.waiting.count==2);
    // A constant animation frame models reduced motion. Both requests must still surface.
    NSData *a=banner(r,now,@"build/approval-example.png");
    NSData *b=banner(r,now+4,@"build/question-example.png");
    REQUIRE(![a isEqual:b] && [a isEqual:banner(r,now+8,nil)]);
    r.hideTools=YES;
    REQUIRE([b isEqual:banner(r,now+4,nil)]);
    first.phase=Working;
    REQUIRE(r.waiting.count==1 && r.waiting.firstObject==second);
    REQUIRE(![banner(r,now,nil) isEqual:a]);
    second.phase=Idle;
    REQUIRE(!r.waiting.count);
    puts("PASS  Banner • multiple prompts rotate, hidden tool count, reduced motion, and clearing");
}
static void testSessions(NSString *root) {
    NSFileManager *fm=NSFileManager.defaultManager;
    NSString *cdir=[root stringByAppendingPathComponent:@".claude/sessions"];
    NSString *xdir=[root stringByAppendingPathComponent:@".codex/thread-writer-locks"];
    for (NSString *d in @[cdir,xdir]) REQUIRE([fm createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil]);
    REQUIRE(readRoster(root).count==0);
    // Use a disposable child process with a pipe as its lifetime. No real agent is launched or touched.
    int stream[2];REQUIRE(pipe(stream)==0);
    pid_t child;
    posix_spawn_file_actions_t acts;
    posix_spawn_file_actions_init(&acts);
    posix_spawn_file_actions_adddup2(&acts,stream[0],STDIN_FILENO);
    posix_spawn_file_actions_addclose(&acts,stream[1]);
    posix_spawn_file_actions_addclose(&acts,stream[0]);
    char *args[]={"/bin/cat",NULL};
    REQUIRE(posix_spawn(&child,"/bin/cat",&acts,NULL,args,NULL)==0);
    posix_spawn_file_actions_destroy(&acts);
    close(stream[0]);
    NSString *cp=[cdir stringByAppendingFormat:@"/%d.json",child];
    NSMutableDictionary *m=[@{@"pid":@(child),@"cwd":@"/tmp/atlas-ios",@"name":@"do not show automatic chat content",@"nameSource":@"auto",@"status":@"idle",@"statusUpdatedAt":@1797129032000,@"sessionId":NSUUID.UUID.UUIDString} mutableCopy];
    NSString *project=[root stringByAppendingFormat:@"/.claude/projects/-tmp-atlas-ios/%@.jsonl",m[@"sessionId"]];
    save(project,claudeUsage(@"claude-fable-5-2",@2));
    save(cp,m);
    Roster *r=readRoster(root);
    REQUIRE(r.count==1 && r.claude.firstObject.phase==Idle);
    REQUIRE([r.claude.firstObject.label isEqual:@"Atlas iOS"]);
    // Acronyms in a chosen name or folder keep their capitals.
    NSMutableDictionary *named=[m mutableCopy];
    named[@"name"]=@"QA2 SDK demo";named[@"nameSource"]=@"user";save(cp,named);
    REQUIRE([readRoster(root).claude.firstObject.label isEqual:@"QA2 SDK Demo"]);
    named[@"name"]=@"ORBIT TRAIL";save(cp,named);
    REQUIRE([readRoster(root).claude.firstObject.label isEqual:@"Orbit Trail"]);
    named[@"nameSource"]=@"auto";named[@"cwd"]=@"/tmp/SDK-kit";save(cp,named);
    REQUIRE([readRoster(root).claude.firstObject.label isEqual:@"SDK Kit"]);
    save(cp,m);
    REQUIRE(r.claude.firstObject.since==1797129032);
    REQUIRE(r.claude.firstObject.context.used.integerValue==183834);
    m[@"status"]=@"busy";save(cp,m);
    REQUIRE([readRoster(root) countFor:Working]==1);
    Roster *active=readRoster(root);
    observeTransitions(nil,active,1797129032);
    m[@"status"]=@"idle";save(cp,m);
    Roster *done=readRoster(root);
    observeTransitions(active,done,1797129033);
    REQUIRE(done.claude.firstObject.completedAt==1797129033);
    Roster *soon=readRoster(root);
    observeTransitions(done,soon,1797129037);
    REQUIRE(soon.claude.firstObject.completedAt==1797129033);
    Roster *later=readRoster(root);
    observeTransitions(soon,later,1797129042);
    REQUIRE(!later.claude.firstObject.completedAt);
    puts("PASS  Completion • appears only on a fresh working-to-idle transition, then clears");
    m[@"status"]=@"waiting";m[@"waitingFor"]=@"input needed";save(cp,m);
    Roster *question=readRoster(root);
    REQUIRE(question.waiting.count==1 && question.waiting.firstObject.need==AnswerQuestion);
    REQUIRE([question.waiting.firstObject.actionText isEqual:@"Answer question"]);
    REQUIRE(observeTransitions(later,question,1797129043));
    REQUIRE(!observeTransitions(question,readRoster(root),1797129044));
    m[@"waitingFor"]=@"permission prompt";save(cp,m);
    Roster *approval=readRoster(root);
    REQUIRE(approval.waiting.firstObject.need==ReviewApproval);
    REQUIRE(observeTransitions(question,approval,1797129045));
    m[@"waitingFor"]=@"sandbox request";save(cp,m);
    REQUIRE(readRoster(root).waiting.firstObject.need==ReviewApproval);
    m[@"waitingFor"]=@"dialog open";save(cp,m);
    REQUIRE(readRoster(root).waiting.firstObject.need==CheckDialog);
    m[@"waitingFor"]=@"private unknown text";save(cp,m);
    REQUIRE([readRoster(root).waiting.firstObject.actionText isEqual:@"Check terminal"]);
    m[@"status"]=@"idle";save(cp,m);
    REQUIRE(!readRoster(root).waiting.count);
    m[@"status"]=@"shell";save(cp,m);
    REQUIRE([readRoster(root) countFor:Shell]==1);
    for (NSString *end in @[@"closed",@"EXITED",@"terminated",@"killed",@"dead",@"shutdown"]) {
        m[@"status"]=end;save(cp,m);
        REQUIRE(!readRoster(root).count);
    }
    m[@"status"]=@"idle";
    m[@"procStart"]=@"Mon Jan  1 00:00:00 2024";save(cp,m);
    REQUIRE(!readRoster(root).count);
    m[@"procStart"]=@"unavailable";
    m[@"startedAt"]=@((NSDate.date.timeIntervalSince1970-60)*1000);save(cp,m);
    REQUIRE(!readRoster(root).count);
    m[@"startedAt"]=@(NSDate.date.timeIntervalSince1970*1000);save(cp,m);
    REQUIRE([readRoster(root) countFor:Idle]==1);
    close(stream[1]);REQUIRE(waitpid(child,NULL,0)==child);
    REQUIRE(readRoster(root).count==0);
    puts("PASS  Claude • idle, working, needs input, shell, exit, stale metadata and PID reuse");

    NSString *sid=NSUUID.UUID.UUIDString;
    NSString *lp=[xdir stringByAppendingFormat:@"/%@.lock",sid];
    NSString *state=[root stringByAppendingPathComponent:@".codex/state_5.sqlite"];
    NSString *history=[root stringByAppendingPathComponent:@".codex/thread_history_1.sqlite"];
    dbExec(state,[NSString stringWithFormat:@"CREATE TABLE threads(id,cwd,name,agent_nickname,created_at,updated_at,source,model); INSERT INTO threads VALUES('%@','/tmp/demo','Demo',NULL,1223,1234,'cli','local')",sid]);
    dbExec(history,[NSString stringWithFormat:@"CREATE TABLE thread_turns(thread_id,status,started_at,completed_at,rollout_ordinal,turn_id);INSERT INTO thread_turns VALUES('%@','inProgress',1234,NULL,0,'live');CREATE TABLE thread_items(thread_id,turn_id,item_type,completed_at_ms,rollout_ordinal);INSERT INTO thread_items SELECT thread_id,'live','commandExecution',NULL,1 FROM thread_turns",sid]);
    int fd=open(lp.fileSystemRepresentation,O_CREAT|O_RDWR,0600);REQUIRE(fd>=0);
    REQUIRE(readRoster(root).count==0);
    REQUIRE(flock(fd,LOCK_EX|LOCK_NB)==0);
    r=readRoster(root);
    REQUIRE(r.count==1 && r.codex.firstObject.phase==Working);
    REQUIRE([r.codex.firstObject.label isEqual:@"Demo"]);
    REQUIRE([r.codex.firstObject.activity isEqual:@"Running"]);
    REQUIRE([r.codex.firstObject.toolCalls isEqual:@1]);
    REQUIRE(!r.codex.firstObject.context);
    NSString *log=[root stringByAppendingFormat:@"/.codex/sessions/rollout-%@.jsonl",sid];
    save(log,codexUsage(@28000,@258400));
    dbExec(state,[NSString stringWithFormat:@"ALTER TABLE threads ADD COLUMN rollout_path;UPDATE threads SET rollout_path='%@'",log]);
    REQUIRE(readRoster(root).codex.firstObject.context.used.integerValue==28000);
    append(log,codexUsage(@30390,@258400));
    REQUIRE(readRoster(root).codex.firstObject.context.used.integerValue==30390);
    dbExec(history,@"UPDATE thread_items SET item_type='fileChange'");
    REQUIRE([readRoster(root).codex.firstObject.activity isEqual:@"Editing"]);
    dbExec(history,@"INSERT INTO thread_items SELECT thread_id,'live','reasoning',NULL,2 FROM thread_turns;"
                   "INSERT INTO thread_items SELECT thread_id,'live','webSearch',NULL,3 FROM thread_turns;"
                   "INSERT INTO thread_items SELECT thread_id,'live','agentMessage',NULL,4 FROM thread_turns");
    REQUIRE([readRoster(root).codex.firstObject.toolCalls isEqual:@2]);
    // The count is kept per turn and extended with new rows. Any rewrite recounts.
    dbExec(history,@"INSERT INTO thread_items SELECT thread_id,'live','commandExecution',NULL,6 FROM thread_turns");
    REQUIRE([readRoster(root).codex.firstObject.toolCalls isEqual:@3]);
    dbExec(history,@"INSERT INTO thread_items SELECT thread_id,'live','imageView',NULL,5 FROM thread_turns");
    REQUIRE([readRoster(root).codex.firstObject.toolCalls isEqual:@4]);
    dbExec(history,@"DELETE FROM thread_items WHERE rollout_ordinal>=5");
    REQUIRE([readRoster(root).codex.firstObject.toolCalls isEqual:@2]);
    dbExec(history,@"INSERT INTO thread_items SELECT thread_id,'live','mcpToolCall',NULL,7 FROM thread_turns;"
                   "DELETE FROM thread_items WHERE rollout_ordinal=3");
    REQUIRE([readRoster(root).codex.firstObject.toolCalls isEqual:@2]);
    dbExec(history,@"DELETE FROM thread_items WHERE rollout_ordinal=7;"
                   "INSERT INTO thread_items SELECT thread_id,'live','webSearch',NULL,3 FROM thread_turns");
    REQUIRE([readRoster(root).codex.firstObject.toolCalls isEqual:@2]);
    NSDictionary *needsApproval=@{@"type":@"active",@"activeFlags":@[@"waitingOnApproval"]};
    NSDictionary *needsAnswer=@{@"type":@"active",@"activeFlags":@[@"waitingOnUserInput"]};
    Roster *request=readRoster(root);
    applyCodexStatus(request.codex.firstObject,needsApproval);
    REQUIRE(request.waiting.firstObject.need==ReviewApproval);
    REQUIRE(observeTransitions(r,request,2000));
    REQUIRE(request.waiting.firstObject.since==2000);
    Roster *same=readRoster(root);
    applyCodexStatus(same.codex.firstObject,needsApproval);
    REQUIRE(!observeTransitions(request,same,2010));
    REQUIRE(same.waiting.firstObject.since==2000);
    Roster *another=readRoster(root);
    applyCodexStatus(another.codex.firstObject,needsAnswer);
    REQUIRE(observeTransitions(same,another,2020) && another.waiting.firstObject.since==2020);
    REQUIRE(another.waiting.firstObject.need==AnswerQuestion);
    Roster *resolved=readRoster(root);
    applyCodexStatus(resolved.codex.firstObject,@{@"type":@"active",@"activeFlags":@[]});
    REQUIRE(!observeTransitions(another,resolved,2021) && !resolved.waiting.count);
    REQUIRE(resolved.codex.firstObject.phase==Working && resolved.codex.firstObject.since==1234);
    applyCodexStatus(resolved.codex.firstObject,@{@"type":@"idle",@"activeFlags":@[@"waitingOnApproval"]});
    applyCodexStatus(resolved.codex.firstObject,@{@"type":@"active",@"activeFlags":NSNull.null});
    REQUIRE(!resolved.waiting.count);
    CodexMonitor *absent=[[CodexMonitor alloc] initWithSocketPath:[root stringByAppendingPathComponent:@"missing.sock"]];
    REQUIRE(![absent refresh:resolved.codex] && resolved.codex.firstObject.phase==Working);
    dbExec(history,@"UPDATE thread_turns SET status='waitingForApproval'");
    REQUIRE(readRoster(root).waiting.firstObject.need==ReviewApproval);
    dbExec(history,@"UPDATE thread_turns SET status='waitingForInput'");
    REQUIRE(readRoster(root).waiting.firstObject.need==AnswerQuestion);
    puts("PASS  Requests • active flags, approval, question, stable timer, single chime trigger, clear and offline fallback");
    dbExec(history,@"UPDATE thread_turns SET status='completed',completed_at=1235");
    REQUIRE([readRoster(root) countFor:Idle]==1);
    REQUIRE([readRoster(root).codex.firstObject.toolCalls isEqual:@2]);
    dbExec(history,[NSString stringWithFormat:@"INSERT INTO thread_turns VALUES('%@','inProgress',1240,NULL,1,'next')",sid]);
    REQUIRE([readRoster(root) countFor:Working]==1);
    REQUIRE(!readRoster(root).codex.firstObject.activity.length);
    REQUIRE([readRoster(root).codex.firstObject.toolCalls isEqual:@0]);
    close(fd);
    REQUIRE(readRoster(root).count==0);
    puts("PASS  Codex • stale file excluded, live lock, working, idle, new turn, writer exit");
}

// A new pseudo-terminal and a private copy of the test executable stand in
// for a CLI. The parent plays the long-lived server and keeps every lock.
typedef struct {pid_t pid;int tty;} TestTerminal;
static TestTerminal launchTerminal(NSString *dir,NSString *exe) {
    const char *cwd=dir.fileSystemRepresentation,*path=exe.fileSystemRepresentation;
    int tty;
    pid_t pid=forkpty(&tty,NULL,NULL,NULL);
    if (!pid) {
        if (chdir(cwd)==0) execl(path,path,"--test-terminal",NULL);
        _exit(127);
    }
    REQUIRE(pid>1);
    REQUIRE(fcntl(tty,F_SETFD,FD_CLOEXEC)==0);
    struct pollfd fd={.fd=tty,.events=POLLIN};
    char ready=0;
    REQUIRE(poll(&fd,1,5000)>0 && read(tty,&ready,1)==1 && ready=='!');
    return (TestTerminal){pid,tty};
}
static void exitTerminal(TestTerminal term,BOOL force) {
    if (force) REQUIRE(kill(term.pid,SIGKILL)==0);
    else REQUIRE(write(term.tty,"\n",1)==1);
    siginfo_t info={0};
    REQUIRE(waitid(P_PID,term.pid,&info,WEXITED|WNOWAIT)==0);
    REQUIRE(info.si_pid==term.pid);
    REQUIRE(force?info.si_code==CLD_KILLED:info.si_code==CLD_EXITED);
}
static void reapTerminal(TestTerminal term) {
    REQUIRE(waitpid(term.pid,NULL,0)==term.pid);
    close(term.tty);
}
static int holdWriter(NSString *root,NSString *sid,NSString *status) {
    NSString *state=[root stringByAppendingPathComponent:@".codex/state_5.sqlite"];
    NSString *history=[root stringByAppendingPathComponent:@".codex/thread_history_1.sqlite"];
    NSString *dir=[root stringByReplacingOccurrencesOfString:@"'" withString:@"''"];
    dbExec(state,[NSString stringWithFormat:@"INSERT INTO threads(id,cwd,created_at,updated_at,source,model,originator,archived) "
        "VALUES('%@','%@',1223,1234,'vscode','local','codex-tui',0)",sid,dir]);
    dbExec(history,[NSString stringWithFormat:@"INSERT INTO thread_turns VALUES('%@','%@',1234,NULL,0,'live')",sid,status]);
    NSString *lp=[root stringByAppendingFormat:@"/.codex/thread-writer-locks/%@.lock",sid];
    int fd=open(lp.fileSystemRepresentation,O_CREAT|O_EXCL|O_RDWR|O_CLOEXEC,0600);
    REQUIRE(fd>=0 && flock(fd,LOCK_EX|LOCK_NB)==0);
    return fd;
}
static NSData *fixedFrame(Roster *r) {
    // Freeze the animation and clock to compare the actual USB payload.
    CGImageRef board=drawBoard(r,1797129032,0);
    REQUIRE(board);
    NSData *jpeg=encodeFrame(board,YES);
    CGImageRelease(board);
    REQUIRE(jpeg.length>1000);
    return jpeg;
}
static void testTerminalExits(NSString *root) {
    NSFileManager *fm=NSFileManager.defaultManager;
    NSString *exe=[root stringByAppendingPathComponent:@"codex"];
    REQUIRE([fm copyItemAtPath:NSBundle.mainBundle.executablePath toPath:exe error:nil]);
    NSString *state=[root stringByAppendingPathComponent:@".codex/state_5.sqlite"];
    dbExec(state,@"ALTER TABLE threads ADD COLUMN originator;ALTER TABLE threads ADD COLUMN archived;");
    NSString *markers=[root stringByAppendingPathComponent:@".codex/tui-thread-reference-capabilities"];
    REQUIRE([fm createDirectoryAtPath:markers withIntermediateDirectories:YES attributes:nil error:nil]);
    NSData *empty=fixedFrame(readRoster(root));
    NSString *a=NSUUID.UUID.UUIDString,*b=NSUUID.UUID.UUIDString;
    NSString *ma=[markers stringByAppendingPathComponent:a],*mb=[markers stringByAppendingPathComponent:b];
    TestTerminal first=launchTerminal(root,exe);
    int lockA=holdWriter(root,a,@"completed");
    REQUIRE([NSData.data writeToFile:ma atomically:YES]);
    Roster *one=readRoster(root);
    REQUIRE(one.count==1 && [one.codex.firstObject.key isEqual:a] && [one countFor:Idle]==1);
    NSData *single=fixedFrame(one);
    REQUIRE(![single isEqual:empty]);
    TestTerminal second=launchTerminal(root,exe);
    int lockB=holdWriter(root,b,@"waitingForApproval");
    REQUIRE([NSData.data writeToFile:mb atomically:YES]);
    Roster *two=readRosterAfter(root,one);
    REQUIRE(two.count==2 && [two.waiting.firstObject.key isEqual:b]);
    REQUIRE(![fixedFrame(two) isEqual:single]);
    REQUIRE(readRoster(root).codex.count==2);
    exitTerminal(second,YES);
    Roster *survivor=readRosterAfter(root,two);
    REQUIRE(!survivor.waiting.count && survivor.count==1 && [survivor.codex.firstObject.key isEqual:a]);
    REQUIRE(!observeTransitions(two,survivor,NSDate.date.timeIntervalSince1970));
    REQUIRE([fixedFrame(survivor) isEqual:single]);
    reapTerminal(second);
    REQUIRE([readRoster(root).codex.firstObject.key isEqual:a]);
    REQUIRE(readRosterAfter(root,survivor).count==1);
    NSString *offline=[state stringByAppendingString:@".offline"];
    REQUIRE([fm moveItemAtPath:state toPath:offline error:nil]);
    Roster *interrupted=readRosterAfter(root,survivor);
    REQUIRE(interrupted.count==1 && [interrupted.codex.firstObject.key isEqual:a]);
    REQUIRE(interrupted.warning.length>0);
    REQUIRE([fm moveItemAtPath:offline toPath:state error:nil]);
    exitTerminal(first,NO);
    Roster *none=readRosterAfter(root,interrupted);
    REQUIRE(!none.count && [fixedFrame(none) isEqual:empty]);
    reapTerminal(first);
    REQUIRE(!readRoster(root).count);
    // A replacement process in the same directory cannot revive an old card.
    TestTerminal replacement=launchTerminal(root,exe);
    REQUIRE(!readRosterAfter(root,none).count && !readRoster(root).count);
    REQUIRE([NSData.data writeToFile:mb atomically:YES]);
    Roster *resumed=readRosterAfter(root,none);
    REQUIRE(resumed.count==1 && [resumed.codex.firstObject.key isEqual:b]);
    dbExec(state,[NSString stringWithFormat:@"UPDATE threads SET archived=1 WHERE id='%@'",b]);
    REQUIRE(!readRosterAfter(root,resumed).count);
    dbExec(state,[NSString stringWithFormat:@"UPDATE threads SET archived=0 WHERE id='%@'",b]);
    dbExec([root stringByAppendingPathComponent:@".codex/thread_history_1.sqlite"],@"UPDATE thread_turns SET status='inProgress'");
    Roster *working=readRosterAfter(root,resumed);
    REQUIRE(working.count==1 && [working countFor:Working]==1);
    exitTerminal(replacement,YES);
    REQUIRE(!readRosterAfter(root,working).count);
    reapTerminal(replacement);
    REQUIRE(!readRoster(root).count);
    // A different kind of client still follows its own held lock.
    dbExec(state,[NSString stringWithFormat:@"UPDATE threads SET originator='desktop' WHERE id='%@'",b]);
    REQUIRE([fm removeItemAtPath:mb error:nil]);
    REQUIRE(readRoster(root).count==1 && [readRoster(root).codex.firstObject.key isEqual:b]);
    close(lockA);close(lockB);
    REQUIRE(!readRoster(root).count);
    puts("PASS  Codex terminals • shared daemon, siblings, exit, SIGKILL, zombies, stale locks, resume, archive and desktop");

    TestTerminal claude=launchTerminal(root,exe);
    NSString *cp=[root stringByAppendingFormat:@"/.claude/sessions/%d.json",claude.pid];
    save(cp,@{@"pid":@(claude.pid),@"cwd":root,@"sessionId":NSUUID.UUID.UUIDString,@"status":@"waiting"});
    Roster *alert=readRoster(root);
    REQUIRE(alert.count==1 && alert.waiting.count==1);
    REQUIRE(![fixedFrame(alert) isEqual:empty]);
    exitTerminal(claude,YES);
    Roster *gone=readRosterAfter(root,alert);
    REQUIRE(!gone.count && !gone.waiting.count);
    REQUIRE([fixedFrame(gone) isEqual:empty]);
    reapTerminal(claude);
    REQUIRE(!readRoster(root).count && [fm fileExistsAtPath:cp]);
    puts("PASS  Claude terminals • SIGKILL clears waiting alert before reaping, even with registry still present");
    puts("PASS  USB frames • single-agent and empty screens match byte-for-byte after exits");
}
static void testResumedCodex(NSString *root) {
    NSString *exe=[root stringByAppendingPathComponent:@"codex"];
    NSString *history=[root stringByAppendingPathComponent:@".codex/thread_history_1.sqlite"];
    NSString *state=[root stringByAppendingPathComponent:@".codex/state_5.sqlite"];
    NSString *markers=[root stringByAppendingPathComponent:@".codex/tui-thread-reference-capabilities"];
    NSString *local=NSUUID.UUID.UUIDString,*remote=NSUUID.UUID.UUIDString;
    NSString *oldMarker=[markers stringByAppendingPathComponent:remote];
    REQUIRE([NSData.data writeToFile:oldMarker atomically:YES]);
    time_t old=time(NULL)-3600;
    struct timeval earlier[2]={{.tv_sec=old},{.tv_sec=old}};
    REQUIRE(!utimes(oldMarker.fileSystemRepresentation,earlier));

    // One terminal and a different, terminal-origin thread in the same folder.
    // The latter was reopened by a client which did not refresh the TUI marker.
    TestTerminal client=launchTerminal(root,exe);
    int localFD=holdWriter(root,local,@"completed");
    REQUIRE([NSData.data writeToFile:[markers stringByAppendingPathComponent:local] atomically:YES]);
    Roster *one=readRoster(root);
    REQUIRE(one.count==1 && [one.codex.firstObject.key isEqual:local]);
    int remoteFD=holdWriter(root,remote,@"inProgress");
    struct stat st;
    REQUIRE(!fstat(remoteFD,&st));
    long long opened=st.st_birthtimespec.tv_sec;
    // The prior turn can still say inProgress. Its start predates this writer.
    dbExec(history,[NSString stringWithFormat:@"UPDATE thread_turns SET started_at=%lld WHERE thread_id='%@'",opened-1,remote]);
    REQUIRE(readRosterAfter(root,one).count==1 && readRoster(root).count==1);
    NSFileManager *fm=NSFileManager.defaultManager;
    NSString *offline=[state stringByAppendingString:@".offline"];
    REQUIRE([fm moveItemAtPath:state toPath:offline error:nil]);
    REQUIRE(readRosterAfter(root,one).count==1);
    REQUIRE([fm moveItemAtPath:offline toPath:state error:nil]);
    dbExec(history,[NSString stringWithFormat:@"INSERT INTO thread_turns VALUES('%@','inProgress',%lld,NULL,1,'new');"
          "INSERT INTO thread_items VALUES('%@','new','commandExecution',NULL,0)",remote,opened,remote]);
    Roster *both=readRosterAfter(root,one);
    REQUIRE(both.count==2 && [both countFor:Working]==1 && [both countFor:Idle]==1);
    REQUIRE([fixedFrame(both) isEqual:fixedFrame(readRoster(root))]);
    Session *resumed=[both.codex.firstObject.key isEqual:remote]?both.codex.firstObject:both.codex.lastObject;
    REQUIRE([resumed.key isEqual:remote] && [resumed.toolCalls isEqual:@1]);
    applyCodexStatus(resumed,@{@"type":@"active",@"activeFlags":@[@"waitingOnApproval"]});
    REQUIRE(observeTransitions(one,both,2000) && [both.waiting.firstObject.key isEqual:remote]);
    exitTerminal(client,YES);
    Roster *alone=readRosterAfter(root,both);
    REQUIRE(alone.count==1 && [alone.codex.firstObject.key isEqual:remote]);
    reapTerminal(client);
    REQUIRE(readRoster(root).count==1);
    dbExec(state,[NSString stringWithFormat:@"UPDATE threads SET archived=1 WHERE id='%@'",remote]);
    REQUIRE(!readRosterAfter(root,alone).count);
    dbExec(state,[NSString stringWithFormat:@"UPDATE threads SET archived=0 WHERE id='%@'",remote]);
    dbExec(history,[NSString stringWithFormat:@"UPDATE thread_turns SET status='completed' WHERE thread_id='%@'",remote]);
    Roster *idle=readRoster(root);
    REQUIRE(idle.count==1 && [idle countFor:Idle]==1);
    REQUIRE(!flock(remoteFD,LOCK_UN) && !readRosterAfter(root,idle).count);
    REQUIRE(!flock(remoteFD,LOCK_EX|LOCK_NB));
    // The same thread returns to a real terminal. When it exits the server
    // still has its lock, and can even touch that file during an active turn.
    TestTerminal back=launchTerminal(root,exe);
    REQUIRE([NSData.data writeToFile:oldMarker atomically:YES]);
    dbExec(history,[NSString stringWithFormat:@"UPDATE thread_turns SET status='inProgress' WHERE thread_id='%@'",remote]);
    Roster *rebound=readRosterAfter(root,idle);
    REQUIRE(rebound.count==1 && [rebound.codex.firstObject.key isEqual:remote]);
    exitTerminal(back,YES);
    REQUIRE(!readRosterAfter(root,rebound).count);
    reapTerminal(back);
    struct timeval later[2]={{.tv_sec=opened+60},{.tv_sec=opened+60}};
    REQUIRE(!futimes(remoteFD,later) && !readRoster(root).count);
    close(remoteFD);
    REQUIRE(!readRosterAfter(root,alone).count);
    close(localFD);
    puts("PASS  Codex resumes • stale turn, same project, cold start, alert, archive, reattachment and exit");
}
static void testAntigravity(NSString *root) {
    // A local test process and fictional summary rows, never the user's app.
    NSFileManager *fm=NSFileManager.defaultManager;
    NSString *app=[root stringByAppendingPathComponent:@"Library/Application Support/Antigravity"];
    NSString *dir=[root stringByAppendingPathComponent:@".gemini/antigravity"];
    NSString *presence=[dir stringByAppendingPathComponent:@"presence"];
    for(NSString *folder in @[app,presence])
        REQUIRE([fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil]);
    NSString *exe=[root stringByAppendingPathComponent:@"Antigravity"];
    REQUIRE([fm copyItemAtPath:NSBundle.mainBundle.executablePath toPath:exe error:nil]);
    NSString *singleton=[app stringByAppendingPathComponent:@"SingletonLock"];
    NSString *file=[dir stringByAppendingPathComponent:@"conversation_summaries.db"];
    NSString *parent=NSUUID.UUID.UUIDString,*worker=NSUUID.UUID.UUIDString;
    NSString *lock=[presence stringByAppendingFormat:@"/%@.lock",parent];
    int fd=open(lock.fileSystemRepresentation,O_RDWR|O_CREAT|O_EXCL|O_CLOEXEC,0600);
    REQUIRE(fd>=0 && !flock(fd,LOCK_EX|LOCK_NB));
    // macOS SQLite can leave empty sidecars after close. Copy the completed
    // checkpoint alone to simulate the desktop app's idle state.
    NSString *seed=[dir stringByAppendingPathComponent:@"fixture.db"];
    dbExec(seed,[NSString stringWithFormat:
        @"PRAGMA journal_mode=WAL;"
        "CREATE TABLE conversation_summaries(conversation_id,parent_conversation_id,workspace_uris,agent_name,"
        "status,step_count,last_modified_time,not_fully_idle,killed,nesting_depth);"
        "INSERT INTO conversation_summaries VALUES"
        "('%@','','[\"file:///tmp/sample-web\"]','','CASCADE_RUN_STATUS_IDLE',42,datetime('now'),1,0,0),"
        "('%@','%@','','pr-tests','CASCADE_RUN_STATUS_RUNNING',7,datetime('now'),1,0,1),"
        "('%@','%@','','killed','CASCADE_RUN_STATUS_RUNNING',9,datetime('now'),1,1,1),"
        "('%@','%@','','done','CASCADE_RUN_STATUS_IDLE',4,datetime('now'),0,0,1),"
        "('%@','','','','CASCADE_RUN_STATUS_IDLE',4,datetime('now'),0,0,0),"
        "('%@','','','','CASCADE_RUN_STATUS_RUNNING',4,'2001-01-01',1,0,0);PRAGMA wal_checkpoint(TRUNCATE)",
        parent,worker,parent,NSUUID.UUID.UUIDString,parent,NSUUID.UUID.UUIDString,parent,
        NSUUID.UUID.UUIDString,NSUUID.UUID.UUIDString]);
    REQUIRE([fm copyItemAtPath:seed toPath:file error:nil]);
    REQUIRE(!readRoster(root).count);
    TestTerminal desktop=launchTerminal(root,exe);
    NSString *target=[NSString stringWithFormat:@"test-machine-%d",desktop.pid];
    REQUIRE([fm createSymbolicLinkAtPath:singleton withDestinationPath:target error:nil]);
    REQUIRE(!readDisplayRoster(root,nil,NO,nil).count);
    Roster *first=readRoster(root);
    REQUIRE(first.antigravity.count==2 && first.count==2 && [first countFor:Working]==1);
    Session *lead=first.antigravity.firstObject,*child=first.antigravity.lastObject;
    REQUIRE(lead.antigravity && [lead.label isEqual:@"Sample Web"] && [lead.steps isEqual:@42]);
    REQUIRE(lead.workers==1 && lead.activeWorkers==1 && child.subagent);
    REQUIRE([child.label isEqual:@"PR Tests"] && [child.project isEqual:lead.label] && !child.toolCalls);
    REQUIRE(!todayCostText(first) && ![fm fileExistsAtPath:[file stringByAppendingString:@"-wal"]]);
    // A live writer's newer state must win over the older on-disk checkpoint.
    sqlite3 *writer=NULL;
    REQUIRE(sqlite3_open(file.fileSystemRepresentation,&writer)==SQLITE_OK);
    REQUIRE(!sqlite3_exec(writer,"UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_WAITING_FOR_APPROVAL',step_count=9 WHERE agent_name='pr-tests'",NULL,NULL,NULL));
    Roster *pending=readRosterAfter(root,first);
    REQUIRE(observeTransitions(first,pending,5000));
    REQUIRE(pending.waiting.count==1 && pending.waiting.firstObject.need==ReviewApproval);
    REQUIRE([pending.waiting.firstObject.steps isEqual:@9]);
    Roster *same=readRosterAfter(root,pending);
    REQUIRE(!observeTransitions(pending,same,5010) && same.waiting.firstObject.since==5000);
    REQUIRE(!sqlite3_exec(writer,"UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_IDLE',not_fully_idle=0",NULL,NULL,NULL));
    REQUIRE(sqlite3_close(writer)==SQLITE_OK);
    Roster *idle=readRosterAfter(root,same);
    REQUIRE(idle.count==1 && !idle.waiting.count && [idle.antigravity.firstObject.key isEqual:parent]);
    close(fd);
    Roster *open=readRosterAfter(root,idle);
    REQUIRE(open.count==1 && open.antigravity.firstObject.phase==Open && !open.antigravity.firstObject.steps);
    exitTerminal(desktop,YES);
    REQUIRE(!readRosterAfter(root,open).count);
    reapTerminal(desktop);
    REQUIRE(!readRoster(root).count);
    REQUIRE([fm removeItemAtPath:singleton error:nil]);
    desktop=launchTerminal(root,exe);
    target=[NSString stringWithFormat:@"mac-%d",desktop.pid];
    REQUIRE([fm createSymbolicLinkAtPath:singleton withDestinationPath:target error:nil]);
    REQUIRE(readRoster(root).antigravity.count==1);
    exitTerminal(desktop,NO);reapTerminal(desktop);
    REQUIRE(!readRoster(root).count);
    puts("PASS  Antigravity • app lifetime, option, presence, workers, steps, WAL updates, alerts, exit and restart");
}
static void appendVarint(NSMutableData *d,uint64_t v) {
    do {
        uint8_t b=(uint8_t)(v&0x7f);
        v>>=7;
        if(v)b|=0x80;
        [d appendBytes:&b length:1];
    } while(v);
}
static void appendPbVarint(NSMutableData *d,uint32_t fn,uint64_t v) {
    appendVarint(d,((uint64_t)fn<<3)|0);
    appendVarint(d,v);
}
static void appendPbBytes(NSMutableData *d,uint32_t fn,NSData *payload) {
    appendVarint(d,((uint64_t)fn<<3)|2);
    appendVarint(d,payload.length);
    [d appendData:payload];
}
static NSData *waitingStepBlob(uint32_t stepType,uint32_t stepStatus,uint32_t interactionTag) {
    NSMutableData *step=[NSMutableData data];
    if(stepType)appendPbVarint(step,1,stepType);
    if(stepStatus)appendPbVarint(step,4,stepStatus);
    if(interactionTag){
        NSMutableData *inter=[NSMutableData data];
        appendPbBytes(inter,interactionTag,[NSData data]);
        appendPbBytes(step,56,inter);
    }
    NSMutableData *wrap=[NSMutableData data];
    appendPbBytes(wrap,1,step);
    appendPbVarint(wrap,2,1);
    return wrap;
}
static NSString *hexBlob(NSData *d) {
    NSMutableString *s=[NSMutableString stringWithCapacity:d.length*2];
    const uint8_t *b=d.bytes;
    for(NSUInteger i=0;i<d.length;i++)[s appendFormat:@"%02x",b[i]];
    return s;
}
static void testAntigravityNuances(NSString *root) {
    NSString *sub=[root stringByAppendingPathComponent:@"ag-nuances"];
    NSFileManager *fm=NSFileManager.defaultManager;
    NSString *app=[sub stringByAppendingPathComponent:@"Library/Application Support/Antigravity"];
    NSString *dir=[sub stringByAppendingPathComponent:@".gemini/antigravity"];
    NSString *presence=[dir stringByAppendingPathComponent:@"presence"];
    NSString *brain=[dir stringByAppendingPathComponent:@"brain"];
    for(NSString *folder in @[app,presence,brain])
        REQUIRE([fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil]);
    NSString *exe=[sub stringByAppendingPathComponent:@"Antigravity"];
    REQUIRE([fm copyItemAtPath:NSBundle.mainBundle.executablePath toPath:exe error:nil]);
    TestTerminal desktop=launchTerminal(sub,exe);
    NSString *singleton=[app stringByAppendingPathComponent:@"SingletonLock"];
    NSString *target=[NSString stringWithFormat:@"host-%d",desktop.pid];
    REQUIRE([fm createSymbolicLinkAtPath:singleton withDestinationPath:target error:nil]);
    NSString *file=[dir stringByAppendingPathComponent:@"conversation_summaries.db"];
    NSString *focused=NSUUID.UUID.UUIDString,*bgTask=NSUUID.UUID.UUIDString,*coord=NSUUID.UUID.UUIDString;
    NSString *worker=NSUUID.UUID.UUIDString,*helper=NSUUID.UUID.UUIDString;
    NSString *errored=NSUUID.UUID.UUIDString,*paused=NSUUID.UUID.UUIDString,*canceling=NSUUID.UUID.UUIDString;
    NSString *archived=NSUUID.UUID.UUIDString,*internal=NSUUID.UUID.UUIDString;
    // Only focused holds a presence lock. bgTask and coord are unfocused tabs.
    int focusFD=open([presence stringByAppendingFormat:@"/%@.lock",focused].fileSystemRepresentation,O_RDWR|O_CREAT|O_EXCL|O_CLOEXEC,0600);
    int errFD=open([presence stringByAppendingFormat:@"/%@.lock",errored].fileSystemRepresentation,O_RDWR|O_CREAT|O_EXCL|O_CLOEXEC,0600);
    int pauseFD=open([presence stringByAppendingFormat:@"/%@.lock",paused].fileSystemRepresentation,O_RDWR|O_CREAT|O_EXCL|O_CLOEXEC,0600);
    int archFD=open([presence stringByAppendingFormat:@"/%@.lock",archived].fileSystemRepresentation,O_RDWR|O_CREAT|O_EXCL|O_CLOEXEC,0600);
    int intFD=open([presence stringByAppendingFormat:@"/%@.lock",internal].fileSystemRepresentation,O_RDWR|O_CREAT|O_EXCL|O_CLOEXEC,0600);
    int fds[]={focusFD,errFD,pauseFD,archFD,intFD};
    for(size_t i=0;i<5;i++) REQUIRE(fds[i]>=0 && !flock(fds[i],LOCK_EX|LOCK_NB));

    // Build real protobuf raw_summary blobs.
    NSMutableData *askPb=[NSMutableData data];
    appendPbBytes(askPb,8,waitingStepBlob(138,9,22)); // ASK_QUESTION
    NSMutableData *bgPb=[NSMutableData data];
    appendPbVarint(bgPb,21,1); // not_fully_idle
    appendPbVarint(bgPb,29,2); // background_task_count = 2
    NSMutableData *coordPb=[NSMutableData data];
    appendPbVarint(coordPb,18,1); // has_active_children
    appendPbVarint(coordPb,21,1); // not_fully_idle
    appendPbVarint(coordPb,30,1); // has_running_subagents
    NSMutableData *errPb=[NSMutableData data];
    appendPbVarint(errPb,28,1); // EXECUTOR_TERMINATION_REASON_ERROR
    NSMutableData *pausePb=[NSMutableData data];
    appendPbVarint(pausePb,25,1); // interrupted = true
    NSMutableData *archPb=[NSMutableData data];
    NSMutableData *ann=[NSMutableData data];
    appendPbVarint(ann,3,1); // archived = true
    appendPbBytes(archPb,15,ann);
    NSMutableData *intPb=[NSMutableData data];
    appendPbVarint(intPb,22,23); // COMMIT_MESSAGE_GENERATION

    sqlite3 *db=NULL;
    REQUIRE(sqlite3_open(file.fileSystemRepresentation,&db)==SQLITE_OK);
    NSString *sql=[NSString stringWithFormat:
        @"PRAGMA journal_mode=WAL;"
        "CREATE TABLE conversation_summaries(conversation_id,parent_conversation_id,workspace_uris,agent_name,"
        "status,step_count,last_modified_time,not_fully_idle,killed,nesting_depth,last_user_input_time,raw_summary);"
        "INSERT INTO conversation_summaries VALUES"
        "('%@','','[\"file:///tmp/agent-display\"]','','CASCADE_RUN_STATUS_RUNNING',12,datetime('now'),1,0,0,datetime('now','-120 seconds'),X'%@'),"
        "('%@','','[\"file:///tmp/lightning-web\"]','','CASCADE_RUN_STATUS_IDLE',419,datetime('now'),1,0,0,datetime('now','-60 seconds'),X'%@'),"
        "('%@','','[\"file:///tmp/swarm-app\"]','','CASCADE_RUN_STATUS_IDLE',80,datetime('now'),1,0,0,datetime('now','-90 seconds'),X'%@'),"
        "('%@','%@','[\"file:///Users/juan/.gemini/antigravity/worktrees/x/swarm-measurer-1\"]','measurer','CASCADE_RUN_STATUS_IDLE',20,datetime('now'),1,0,1,datetime('now'),X''),"
        "('%@','%@','[\"file:///Users/juan/.gemini/antigravity/worktrees/x/swarm-helper-2\"]','sub-helper','CASCADE_RUN_STATUS_RUNNING',5,datetime('now'),1,0,2,datetime('now'),X''),"
        "('%@','','[\"file:///tmp/broken-app\"]','','CASCADE_RUN_STATUS_IDLE',15,datetime('now'),0,0,0,datetime('now'),X'%@'),"
        "('%@','','[\"file:///tmp/stopped-app\"]','','CASCADE_RUN_STATUS_IDLE',9,datetime('now'),0,0,0,datetime('now'),X'%@'),"
        "('%@','','[\"file:///tmp/cancel-app\"]','','CASCADE_RUN_STATUS_CANCELING',7,datetime('now'),1,0,0,datetime('now'),X''),"
        "('%@','','[\"file:///tmp/archived-app\"]','','CASCADE_RUN_STATUS_IDLE',3,datetime('now'),0,0,0,datetime('now'),X'%@'),"
        "('%@','','[\"file:///tmp/commit-gen\"]','','CASCADE_RUN_STATUS_RUNNING',2,datetime('now'),1,0,0,datetime('now'),X'%@');",
        focused,hexBlob(askPb),
        bgTask,hexBlob(bgPb),
        coord,hexBlob(coordPb),
        worker,coord,
        helper,worker,
        errored,hexBlob(errPb),
        paused,hexBlob(pausePb),
        canceling,
        archived,hexBlob(archPb),
        internal,hexBlob(intPb)];
    REQUIRE(sqlite3_exec(db,sql.UTF8String,NULL,NULL,NULL)==SQLITE_OK);

    // Write transcript.jsonl for focused (older turn + today turn with Neon & Hydrogen) and helper.
    NSDateFormatter *iso=[NSDateFormatter new];
    iso.locale=[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    iso.timeZone=[NSTimeZone timeZoneWithAbbreviation:@"UTC"];
    iso.dateFormat=@"yyyy-MM-dd'T'HH:mm:ss'Z'";
    NSString *todayISO=[iso stringFromDate:NSDate.date];
    NSString *oldISO=[iso stringFromDate:[NSDate dateWithTimeIntervalSinceNow:-2*86400]];
    NSString *tpath=[[[brain stringByAppendingPathComponent:focused] stringByAppendingPathComponent:@".system_generated/logs"] stringByAppendingPathComponent:@"transcript.jsonl"];
    REQUIRE([fm createDirectoryAtPath:tpath.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil]);
    NSString *transcript=[NSString stringWithFormat:
        @"{\"created_at\":\"%@\",\"source\":\"USER_EXPLICIT\",\"status\":\"DONE\",\"step_index\":0,\"type\":\"USER_INPUT\"}\n"
        "{\"cache_read_tokens\":0,\"created_at\":\"%@\",\"input_tokens\":100000,\"model\":\"gemini-4-hydrogen-high\",\"output_tokens\":20000,\"source\":\"MODEL\",\"status\":\"DONE\",\"step_index\":1,\"tool_calls\":[{\"name\":\"read_file\"},{\"name\":\"read_file\"}],\"type\":\"PLANNER_RESPONSE\"}\n"
        "{\"created_at\":\"%@\",\"source\":\"USER_EXPLICIT\",\"status\":\"DONE\",\"step_index\":2,\"type\":\"USER_INPUT\"}\n"
        "{\"cache_read_tokens\":100000,\"created_at\":\"%@\",\"input_tokens\":50000,\"model\":\"gemini-4-neon-high\",\"output_tokens\":10000,\"source\":\"MODEL\",\"status\":\"DONE\",\"step_index\":3,\"tool_calls\":[{\"name\":\"read_file\"}],\"type\":\"PLANNER_RESPONSE\"}\n"
        "{\"cache_read_tokens\":150000,\"created_at\":\"%@\",\"input_tokens\":25000,\"model\":\"gemini-4-neon-high\",\"output_tokens\":10000,\"source\":\"MODEL\",\"status\":\"DONE\",\"step_index\":4,\"tool_calls\":[{\"name\":\"edit_file\"},{\"name\":\"run_command\"}],\"type\":\"PLANNER_RESPONSE\"}\n",
        oldISO,oldISO,todayISO,todayISO,todayISO];
    REQUIRE([transcript writeToFile:tpath atomically:YES encoding:NSUTF8StringEncoding error:nil]);
    NSString *hpath=[[[brain stringByAppendingPathComponent:helper] stringByAppendingPathComponent:@".system_generated/logs"] stringByAppendingPathComponent:@"transcript.jsonl"];
    REQUIRE([fm createDirectoryAtPath:hpath.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil]);
    NSString *htrans=[NSString stringWithFormat:
        @"{\"created_at\":\"%@\",\"source\":\"USER_EXPLICIT\",\"status\":\"DONE\",\"step_index\":0,\"type\":\"USER_INPUT\"}\n"
        "{\"cache_read_tokens\":10000,\"created_at\":\"%@\",\"input_tokens\":20000,\"model\":\"gemini-4-carbon-xhigh\",\"output_tokens\":5000,\"source\":\"MODEL\",\"status\":\"DONE\",\"step_index\":1,\"tool_calls\":[{\"name\":\"search_web\"}],\"type\":\"PLANNER_RESPONSE\"}\n",
        todayISO,todayISO];
    REQUIRE([htrans writeToFile:hpath atomically:YES encoding:NSUTF8StringEncoding error:nil]);

    NSString *cacheFile=[sub stringByAppendingPathComponent:@"cache/costs.cache"];
    CostReader *reader=[[CostReader alloc] initWithCacheFile:cacheFile];
    Roster *r=readDisplayRoster(sub,nil,YES,reader);
    // Archived and internal commit-gen must be excluded -> 8 sessions remain.
    REQUIRE(r.antigravity.count==8);
    NSMutableDictionary<NSString *,Session *> *byKey=[NSMutableDictionary dictionary];
    for(Session *s in r.antigravity)byKey[s.key]=s;
    REQUIRE(!byKey[archived] && !byKey[internal]);

    // 1) Waiting step from raw_summary overrides CASCADE_RUN_STATUS_RUNNING.
    Session *sf=byKey[focused];
    REQUIRE(sf.phase==Waiting && sf.need==AnswerQuestion && [sf.actionText isEqual:@"Answer question"]);
    // Context: 150k + 25k = 175k / 1,000,000; tool calls since step 2 USER_INPUT = 1 + 2 = 3.
    REQUIRE(sf.context && [sf.context.used isEqual:@175000] && [sf.context.window isEqual:@1000000]);
    REQUIRE([sf.toolCalls isEqual:@3]);
    // Cost: step1 Hydrogen (0.1*1.5 + 0.02*7.5 = 0.30, old day) +
    //       step3 Neon (0.05*3 + 0.1*0.15 + 0.01*15 = 0.315, today) +
    //       step4 Neon (0.025*3 + 0.15*0.15 + 0.01*15 = 0.2475, today)
    //       total = 0.8625, today = 0.5625
    REQUIRE(sf.cost && sf.cost.requests==3 && !sf.cost.partial);
    REQUIRE(fabs(sf.cost.dollars-0.8625)<1e-6 && fabs(sf.cost.today-0.5625)<1e-6);

    // 2) Unfocused background-task conversation stays visible!
    Session *sb=byKey[bgTask];
    REQUIRE(sb && sb.phase==Idle && sb.backgroundTasks==2 && [sb.activity isEqual:@"2 bg tasks"]);

    // 3) Unfocused idle coordinator + idle depth-1 worker + running depth-2 helper all stay visible,
    //    grouped together, with project inherited from coordinator (not raw worktree name).
    Session *sc=byKey[coord],*sw=byKey[worker],*sh=byKey[helper];
    REQUIRE(sc && sw && sh);
    REQUIRE(sc.phase==Idle && sc.workers==2 && sc.activeWorkers==1);
    REQUIRE(sw.subagent && [sw.project isEqual:@"Swarm App"] && [sw.label isEqual:@"Measurer"]);
    REQUIRE(sh.subagent && sh.phase==Working && [sh.project isEqual:@"Swarm App"] && [sh.activity isEqual:@"Searching"]);
    NSUInteger ic=[r.antigravity indexOfObject:sc],iw=[r.antigravity indexOfObject:sw],ih=[r.antigravity indexOfObject:sh];
    REQUIRE(iw==ic+1 && ih==ic+2);
    // Carbon cost: 0.02*4 + 0.01*0.2 + 0.005*20 = 0.182
    REQUIRE(sh.cost && fabs(sh.cost.dollars-0.182)<1e-6 && fabs(sh.cost.today-0.182)<1e-6);

    // 4) Error, Paused (interrupted), and Canceling states.
    REQUIRE(byKey[errored].phase==Failed);
    REQUIRE(byKey[paused].phase==Paused);
    REQUIRE(byKey[canceling].phase==Working && [byKey[canceling].activity isEqual:@"Canceling"]);

    // 5) Approval interaction (run_command / file_permission) and NOTIFY_USER waiting steps.
    NSMutableData *permPb=[NSMutableData data];
    appendPbBytes(permPb,8,waitingStepBlob(132,9,19)); // file_permission
    NSString *permSQL=[NSString stringWithFormat:@"UPDATE conversation_summaries SET raw_summary=X'%@' WHERE conversation_id='%@'",hexBlob(permPb),focused];
    REQUIRE(sqlite3_exec(db,permSQL.UTF8String,NULL,NULL,NULL)==SQLITE_OK);
    Roster *rPerm=readDisplayRoster(sub,r,YES,reader);
    Session *sf2=nil;for(Session *s in rPerm.antigravity)if([s.key isEqual:focused])sf2=s;
    REQUIRE(sf2.phase==Waiting && sf2.need==ReviewApproval && [sf2.actionText isEqual:@"Approve or deny"]);

    NSMutableData *notifyPb=[NSMutableData data];
    appendPbBytes(notifyPb,8,waitingStepBlob(82,9,0)); // NOTIFY_USER (artifact review)
    NSString *notifSQL=[NSString stringWithFormat:@"UPDATE conversation_summaries SET raw_summary=X'%@' WHERE conversation_id='%@'",hexBlob(notifyPb),focused];
    REQUIRE(sqlite3_exec(db,notifSQL.UTF8String,NULL,NULL,NULL)==SQLITE_OK);
    Roster *rNotif=readDisplayRoster(sub,rPerm,YES,reader);
    sf2=nil;for(Session *s in rNotif.antigravity)if([s.key isEqual:focused])sf2=s;
    REQUIRE(sf2.phase==Waiting && sf2.need==ReviewApproval);

    // Clearing waiting_steps restores Working + live tool activity ("Running" from edit_file/run_command).
    NSString *clearSQL=[NSString stringWithFormat:@"UPDATE conversation_summaries SET raw_summary=X'' WHERE conversation_id='%@'",focused];
    REQUIRE(sqlite3_exec(db,clearSQL.UTF8String,NULL,NULL,NULL)==SQLITE_OK);
    Roster *rWork=readDisplayRoster(sub,rNotif,YES,reader);
    sf2=nil;for(Session *s in rWork.antigravity)if([s.key isEqual:focused])sf2=s;
    REQUIRE(sf2.phase==Working && [sf2.activity isEqual:@"Running"]);

    // Cost cache checkpoint restores Antigravity ledgers on restart without rereading transcripts.
    CostReader *restarted=[[CostReader alloc] initWithCacheFile:cacheFile];
    Roster *rCached=readDisplayRoster(sub,nil,YES,restarted);
    REQUIRE(restarted.startupRestored==2 && restarted.startupBytes==0);
    sf2=nil;for(Session *s in rCached.antigravity)if([s.key isEqual:focused])sf2=s;
    REQUIRE(sf2.cost && fabs(sf2.cost.dollars-0.8625)<1e-6 && fabs(sf2.cost.today-0.5625)<1e-6);

    // Idle Desktop app placeholder must NOT mark another provider's today total as partial.
    Roster *mix=[Roster new];
    Session *c=[Session new];c.provider=ProviderClaude;c.cost=[[SessionCost alloc] initWithDollars:2 child:0 requests:1 partial:NO today:2];
    Session *ph=[Session new];ph.provider=ProviderAntigravity;ph.label=@"Antigravity";ph.tag=@"App";ph.phase=Open;
    mix.claude=@[c];mix.antigravity=@[ph];
    REQUIRE([todayCostText(mix) isEqual:@"$2.00"]);

    // Render full Antigravity cards with tokens, tools, costs, workers and bg tasks.
    CGImageRef board=drawBoard(rWork,NSDate.date.timeIntervalSince1970,15);
    REQUIRE(board && [encodeFrame(board,YES) isEqual:referenceFrame(board)]);
    CGImageRelease(board);

    sqlite3_close(db);
    for(size_t i=0;i<5;i++) close(fds[i]);
    exitTerminal(desktop,NO);reapTerminal(desktop);
    puts("PASS  Antigravity nuances • waiting steps, bg tasks, unfocused swarm, depth-2 workers, error/paused/canceling, tokens, tools and Gemini costs");
}
int main(int argc,const char **argv) {
    if(argc==5 && !strcmp(argv[1],"--test-window")) @autoreleasepool {
        NSString *home=@(argv[2]);
        refreshClaudeWindowCache(home);
        NSDictionary *registry=@{@"sessionId":@(argv[3]),@"cwd":@"/tmp/atlas_ios"};
        NSInteger actual=claudeContext(home,registry).window.integerValue;
        if(actual==atoi(argv[4]))return 0;
        fprintf(stderr,"Fresh process expected %s tokens, got %ld\n",argv[4],(long)actual);
        return 1;
    }
    if (argc==2 && !strcmp(argv[1],"--test-terminal")) {
        char c;
        return write(STDOUT_FILENO,"!",1)==1 && read(STDIN_FILENO,&c,1)==1 ? 0 : 1;
    }
    @autoreleasepool{
        NSString *root=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        testContext(root);
        testLongClaudeContext(root);
        testWindowRestart(root);
        testMovedClaudeLog(root);
        testCosts(root);
        testCostRestart(root);
        testSessions(root);
        testTerminalExits(root);
        testResumedCodex(root);
        testAntigravity(root);
        testAntigravityNuances(root);
        testContextLevels();
        testTodayHeader();
        testBanners();
        REQUIRE([NSFileManager.defaultManager removeItemAtPath:root error:nil]);
        verifyRender(2,8,1);verifyRender(2,3,2);verifyRender(1,1,20);verifyRender(0,0,5);
        verifyRender(3,3,45);verifyRender(3,4,60);
        verifyRender(3,9,0);verifyRender(3,9,129);verifyRender(0,12,3);verifyRender(8,4,61);
        verifyRender(1,17,0);verifyRender(1,17,121);verifyRender(13,15,245);
        verifyProviders(0,0,1,0);verifyProviders(0,1,2,15);verifyProviders(2,0,4,30);
        verifyProviders(2,1,4,15);verifyProviders(3,5,4,105);
        verifyProviders(5,7,14,0);verifyProviders(5,7,14,121);
        puts("PASS  Layouts • one to three providers, 0–26 sessions, multiple pages and off-page alerts");
        printf("PASS  Portrait frames • 20 layouts match the original rotation byte-for-byte (%.1f ms vs %.1f ms per frame)\n",
            rotateSeconds*1000/20,referenceSeconds*1000/20);
    }
    return 0;
}
