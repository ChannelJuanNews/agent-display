#import "Context.h"
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>

static NSString *digits(NSNumber *n) {
    if(!n)return @"—";
    NSMutableString *s=[n.stringValue mutableCopy];
    for(NSInteger i=(NSInteger)s.length-3;i>0;i-=3)[s insertString:@"," atIndex:i];
    return s;
}

@interface ContextUsage ()
@property(readwrite,copy) NSString *sourceFile;
@property(readwrite) NSNumber *toolCalls;
@property(readwrite) BOOL partialTools;
// Claude only: the model behind the reading, and whether its log named a size.
@property(copy) NSString *model, *requestedModel;
@property BOOL explicitWindow;
@end

@implementation ContextUsage
- (instancetype)initWithUsed:(NSNumber *)used window:(NSNumber *)window {
    if((self=[super init])){
        _used=used;_window=window;
        _usedText=digits(used);_windowText=digits(window);
        _summary=[NSString stringWithFormat:@"%@ / %@ tokens",_usedText,_windowText];
        if(used && window.integerValue>0)
            _summary=[_summary stringByAppendingFormat:@" (%.0f%%)",100.*used.doubleValue/window.doubleValue];
    }
    return self;
}
@end

static NSDictionary *object(id v) {return [v isKindOfClass:NSDictionary.class]?v:nil;}
static NSString *string(id v) {return [v isKindOfClass:NSString.class]?v:@"";}
static NSNumber *count(id v) {
    if(![v isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)v)==CFBooleanGetTypeID())return nil;
    double x=[v doubleValue];
    return x>=0 && x<=INT_MAX && floor(x)==x ? @((NSInteger)x) : nil;
}
static NSNumber *capacity(id v) {
    NSNumber *n=count(v);
    return n.integerValue>0?n:nil;
}

static NSNumber *explicitWindow(NSDictionary *row, NSDictionary *msg) {
    return capacity(row[@"contextWindowSize"])?:capacity(msg[@"context_window_size"]);
}

static BOOL asksFor1M(NSString *model, NSString *requested) {
    return [model.lowercaseString containsString:@"[1m]"] || [requested.lowercaseString containsString:@"[1m]"];
}

// Claude Code's native 1M families and the older opt-in [1m] variants.
// https://code.claude.com/docs/en/model-config#extended-context
// claudeContext may narrow this with the window Claude Code itself applies.
static NSNumber *claudeWindow(NSDictionary *row, NSDictionary *msg) {
    NSNumber *size=explicitWindow(row,msg);
    if(size)return size;
    NSString *model=string(msg[@"model"]).lowercaseString;
    NSString *requested=string(row[@"requestedModel"]).lowercaseString;
    if([model containsString:@"[1m]"] || [requested containsString:@"[1m]"] ||
       [model containsString:@"claude-fable-"] || [model containsString:@"claude-mythos-"] ||
       [model containsString:@"claude-opus-4-7"] || [model containsString:@"claude-opus-4-8"] ||
       [model containsString:@"claude-opus-5"] || [model containsString:@"claude-sonnet-5"] ||
       [model containsString:@"claude-haiku-5-5"])return @1000000;
    if([model containsString:@"claude-opus-4"] || [model containsString:@"claude-sonnet-4"] ||
       [model containsString:@"claude-haiku-4"] || [model containsString:@"claude-3-"])return @200000;
    return nil;
}

static BOOL startsTurn(NSDictionary *row) {
    if([row[@"isMeta"] isEqual:@YES] || [row[@"isCompactSummary"] isEqual:@YES] ||
        row[@"toolUseResult"] || row[@"sourceToolAssistantUUID"])return NO;
    id content=object(row[@"message"])[@"content"];
    if([content isKindOfClass:NSArray.class])for(id part in content)
        if([object(part)[@"type"] isEqual:@"tool_result"])return NO;
    return row[@"promptId"] || row[@"turnOrigin"] || [content isKindOfClass:NSString.class] ||
        [content isKindOfClass:NSArray.class];
}

// Walk backwards. A compaction supersedes older usage, even if the agent
// hasn't made another request yet. Only the window can carry across it.
static ContextUsage *readTail(int fd,off_t length,BOOL codex,NSString *sid) {
    const size_t step=32768;
    size_t size=(size_t)MIN(length,8*1024*1024);
    NSMutableData *data=[NSMutableData dataWithLength:size];
    char *bytes=data.mutableBytes;
    size_t end=size,pos=size;
    BOOL compacted=NO;
    NSNumber *after=nil;
    ContextUsage *reading=nil;
    NSMutableSet *calls=codex?nil:[NSMutableSet set];
    BOOL foundPrompt=NO,truncated=NO;
    while(pos && !(reading && foundPrompt)){
        size_t chunk=MIN(pos,step);
        pos-=chunk;
        if(pread(fd,bytes+pos,chunk,length-size+pos)!=(ssize_t)chunk)return nil;
        for(size_t i=pos+chunk;i>pos;){
            i--;
            BOOL first=(i==0 && length==(off_t)size);
            if(bytes[i]!='\n' && !first)continue;
            size_t start=i+(bytes[i]=='\n'),len=end-start;
            end=i;
            if(!len)continue;
            char *line=bytes+start;
            // Filter by record kind before decoding. Never scan inside a
            // message for counts or treat quoted JSON as a usage event.
            size_t prefix=MIN(len,1024);
            if(codex){
                if(!strnstr(line,"\"token_count\"",prefix) && !strnstr(line,"\"compacted\"",prefix)
                   && !strnstr(line,"\"context_compacted\"",prefix))continue;
            }else if(!strnstr(line,"\"assistant\"",prefix) && !strnstr(line,"\"compact_boundary\"",prefix)
                     && (foundPrompt || !strnstr(line,"\"user\"",prefix)))continue;
            if(len>1024*1024){
                if(!codex && !foundPrompt && !strnstr(line,"\"tool_result\"",prefix)){
                    truncated=YES;
                    if(strnstr(line,"\"user\"",prefix))foundPrompt=YES;
                }
                continue;
            }
            @autoreleasepool {
                NSData *record=[NSData dataWithBytesNoCopy:line length:len freeWhenDone:NO];
                NSDictionary *row=object([NSJSONSerialization JSONObjectWithData:record options:0 error:nil]);
                NSString *kind=string(row[@"type"]);
                if(codex){
                    NSDictionary *event=object(row[@"payload"]);
                    if([kind isEqual:@"compacted"] ||
                       ([kind isEqual:@"event_msg"] && [event[@"type"] isEqual:@"context_compacted"])){
                        compacted=YES;
                        continue;
                    }
                    if(![kind isEqual:@"event_msg"] || ![event[@"type"] isEqual:@"token_count"])continue;
                    NSDictionary *info=object(event[@"info"]);
                    // total_token_usage and threads.tokens_used count every call in the thread.
                    NSNumber *used=count(object(info[@"last_token_usage"])[@"total_tokens"]);
                    if(!used)continue;
                    return [[ContextUsage alloc] initWithUsed:compacted?nil:used window:capacity(info[@"model_context_window"])];
                }
                if([row[@"isSidechain"] isEqual:@YES] || (row[@"sessionId"] && ![row[@"sessionId"] isEqual:sid]))continue;
                // Stop counting at the last actual prompt. Tool results and
                // compaction summaries are also encoded as user messages.
                if([kind isEqual:@"user"] && startsTurn(row)){
                    foundPrompt=YES;
                    if(reading)break;
                    continue;
                }
                if([kind isEqual:@"system"] && [row[@"subtype"] isEqual:@"compact_boundary"]){
                    if(!compacted)after=count(object(row[@"compactMetadata"])[@"postTokens"]);
                    compacted=YES;
                    continue;
                }
                if(![kind isEqual:@"assistant"] || [row[@"isApiErrorMessage"] isEqual:@YES])continue;
                NSDictionary *msg=object(row[@"message"]),*usage=object(msg[@"usage"]);
                if([msg[@"model"] isEqual:@"<synthetic>"])continue;
                if(!foundPrompt && [msg[@"content"] isKindOfClass:NSArray.class]){
                    for(id part in msg[@"content"]){
                        NSDictionary *block=object(part);
                        if([block[@"type"] isEqual:@"tool_use"] && string(block[@"id"]).length)
                            [calls addObject:block[@"id"]];
                    }
                }
                if(reading)continue;
                NSNumber *input=count(usage[@"input_tokens"]);
                NSNumber *reads=count(usage[@"cache_read_input_tokens"]?:@0);
                NSNumber *writes=count(usage[@"cache_creation_input_tokens"]?:@0);
                if(!input || !reads || !writes)continue;
                // Same three inputs as Claude Code's status line. Output is separate.
                NSNumber *used=@(input.integerValue+reads.integerValue+writes.integerValue);
                reading=[[ContextUsage alloc] initWithUsed:compacted?after:used window:claudeWindow(row,msg)];
                reading.model=string(msg[@"model"]);
                reading.requestedModel=string(row[@"requestedModel"]);
                reading.explicitWindow=explicitWindow(row,msg)!=nil;
                if(foundPrompt)break;
            }
        }
    }
    if(!reading)reading=[[ContextUsage alloc] initWithUsed:after window:nil];
    if(!codex){
        reading.partialTools=truncated || (!foundPrompt && length>(off_t)size);
        if(!reading.partialTools || calls.count)reading.toolCalls=@(calls.count);
    }
    return reading;
}

static ContextUsage *snapshot(NSString *file,NSString *sid,BOOL codex) {
    int fd=open(file.fileSystemRepresentation,O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK);
    if(fd<0)return nil;
    struct stat st;
    if(fstat(fd,&st) || !S_ISREG(st.st_mode) || st.st_uid!=getuid()){
        close(fd);
        return nil;
    }
    // Unchanged idle sessions need only a stat. Cache numbers, never JSONL data.
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once,^{cache=[NSCache new];cache.countLimit=64;});
    // A rename can preserve every stat field. The cost reader needs the current
    // source path even when the usage numbers themselves have not changed.
    NSArray *key=@[file,sid,@(codex),@(st.st_dev),@(st.st_ino),@(st.st_size),@(st.st_mtimespec.tv_sec),@(st.st_mtimespec.tv_nsec)];
    ContextUsage *result=[cache objectForKey:key];
    if(!result){
        result=readTail(fd,st.st_size,codex,sid);
        result.sourceFile=file;
        if(result)[cache setObject:result forKey:key];
    }
    close(fd);
    return result;
}

ContextUsage *codexContext(NSString *home,NSString *sid,NSString *rollout) {
    NSString *dir=[home stringByAppendingPathComponent:@".codex/sessions"];
    if(![rollout.lastPathComponent hasSuffix:[sid stringByAppendingString:@".jsonl"]])return nil;
    NSString *prefix=[dir.stringByResolvingSymlinksInPath stringByAppendingString:@"/"];
    if(![rollout.stringByResolvingSymlinksInPath hasPrefix:prefix])return nil;
    return snapshot(rollout,sid,YES);
}

// Never copy the config into our cache. Only Claude model IDs and positive
// integer capacities can cross the boundary in either direction.
static NSDictionary *windowSizes(NSDictionary *raw,BOOL forDisk) {
    NSMutableDictionary *sizes=[NSMutableDictionary dictionary];
    for(NSString *key in raw){
        NSNumber *size=capacity(raw[key]);
        if(!size)continue;
        NSString *model=key.lowercaseString;
        if(forDisk && (model.length>96 ||
           [model rangeOfString:@"\\Aclaude-[a-z0-9][a-z0-9.-]*\\z" options:NSRegularExpressionSearch].location==NSNotFound))continue;
        sizes[model]=size;
    }
    return sizes.count?[sizes copy]:nil;
}

static BOOL privateDirectory(NSString *path) {
    struct stat st;
    return !lstat(path.fileSystemRepresentation,&st) && S_ISDIR(st.st_mode) &&
           st.st_uid==getuid() && !(st.st_mode&0077);
}

static NSDictionary *loadWindowCache(NSString *path) {
    if(!privateDirectory(path.stringByDeletingLastPathComponent))return nil;
    struct stat st;
    if(lstat(path.fileSystemRepresentation,&st) || !S_ISREG(st.st_mode) || st.st_uid!=getuid() ||
       (st.st_mode&0077) || st.st_size<=0 || st.st_size>65536)return nil;
    NSData *data=[NSData dataWithContentsOfFile:path];
    NSDictionary *record=data?object([NSJSONSerialization JSONObjectWithData:data options:0 error:nil]):nil;
    NSNumber *since=record[@"emptySince"];
    if(![since isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)since)==CFBooleanGetTypeID() ||
       since.doubleValue<0 || since.doubleValue>NSDate.date.timeIntervalSince1970)return nil;
    NSDictionary *sizes=windowSizes(object(record[@"windows"]),YES);
    if(record.count!=2 || !sizes || ![sizes isEqual:record[@"windows"]])return nil;
    return @{@"windows":sizes,@"emptySince":since};
}

// Publish a complete, owner-only file. A read-only cache directory must not
// interfere with the in-memory limits or the rest of the dashboard.
static BOOL saveWindowCache(NSString *path,NSDictionary *record) {
    NSString *dir=path.stringByDeletingLastPathComponent;
    if(record)[NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES
        attributes:@{NSFilePosixPermissions:@0700} error:nil];
    if(!privateDirectory(dir))return NO;
    if(!record)return !unlink(path.fileSystemRepresentation) || errno==ENOENT;
    NSData *data=[NSJSONSerialization dataWithJSONObject:record options:0 error:nil];
    if(!data.length || data.length>65536)return NO;
    char tmp[PATH_MAX];
    if(strlcpy(tmp,[path stringByAppendingString:@".XXXXXX"].fileSystemRepresentation,sizeof tmp)>=sizeof tmp)return NO;
    int fd=mkstemp(tmp);
    if(fd<0)return NO;
    BOOL complete=write(fd,data.bytes,data.length)==(ssize_t)data.length;
    if(close(fd) || !complete || rename(tmp,path.fileSystemRepresentation)){
        unlink(tmp);return NO;
    }
    return YES;
}

// The live table takes precedence. A restart or another rewrite of an empty
// table must never restart the one-hour allowance.
static NSDictionary *workingWindows(NSString *home,BOOL persist) {
    static NSString *source,*cache;
    static NSDictionary *windows,*saved;
    static NSArray *stamp;
    static double emptySince,retryAt;
    static BOOL dirty;
    @synchronized(NSProcessInfo.processInfo){
        NSString *file=[home stringByAppendingPathComponent:@".claude.json"];
        if(![source isEqual:file]){
            source=file;
            cache=[home stringByAppendingPathComponent:@"Library/Caches/com.juan.agent-display/claude-windows-v1.json"];
            saved=loadWindowCache(cache);
            windows=saved[@"windows"];
            emptySince=[saved[@"emptySince"] doubleValue];
            stamp=nil;retryAt=0;
        }
        struct stat st={0};
        BOOL exists=!stat(file.fileSystemRepresentation,&st) && S_ISREG(st.st_mode) &&
                    st.st_uid==getuid() && st.st_size<=32*1024*1024;
        NSArray *key=exists?@[@(st.st_ino),@(st.st_size),@(st.st_mtimespec.tv_sec),@(st.st_mtimespec.tv_nsec)]:@[];
        double now=NSDate.date.timeIntervalSince1970;
        if(![key isEqual:stamp]){
            NSData *data=exists?[NSData dataWithContentsOfFile:file]:nil;
            NSDictionary *config=data?object([NSJSONSerialization JSONObjectWithData:data options:0 error:nil]):nil;
            NSDictionary *flags=object(config[@"cachedFeatureFlags"]);
            // Custom model aliases still work in memory. Persist only Claude IDs.
            NSDictionary *fresh=windowSizes(object(object(flags[@"tengu_glimmering_blanket"])[@"windows"]),NO);
            if(fresh || !exists){windows=fresh;emptySince=0;}
            else if(windows){
                double changed=MIN(now,st.st_mtimespec.tv_sec+st.st_mtimespec.tv_nsec*1e-9);
                if(changed<=0){windows=nil;emptySince=0;}
                else emptySince=emptySince?MIN(emptySince,changed):changed;
            }
            stamp=exists && !data?nil:key;dirty=YES;
        }
        if(emptySince && (now-emptySince>=3600 || now<emptySince)){
            windows=nil;emptySince=0;dirty=YES;
        }
        if(persist && dirty && now>=retryAt){
            NSDictionary *sizes=windowSizes(windows,YES);
            NSDictionary *record=sizes?@{@"windows":sizes,@"emptySince":@(emptySince)}:nil;
            if(record==saved || [record isEqual:saved] || saveWindowCache(cache,record)){
                saved=record;dirty=NO;retryAt=0;
            }else retryAt=now+60;
        }
        return windows;
    }
}

void refreshClaudeWindowCache(NSString *home) {
    workingWindows(home,YES);
}

static NSNumber *configuredWindow(NSString *home,NSString *model) {
    if(!model.length)return nil;
    NSDictionary *table=workingWindows(home,NO);
    NSString *name=model.lowercaseString;
    NSNumber *size=capacity(table[name]);
    if(size)return size;
    // Dated IDs such as claude-opus-5-5-20261101 take their family's entry.
    NSUInteger best=0;
    for(NSString *family in table){
        if(![family isKindOfClass:NSString.class] || family.length<=best)continue;
        if([name hasPrefix:[family.lowercaseString stringByAppendingString:@"-"]] && capacity(table[family])){
            best=family.length;size=capacity(table[family]);
        }
    }
    return size;
}

// A missing log can appear inside an existing folder without changing the
// projects directory. Cache its listing, never a negative session lookup.
static NSArray<NSString *> *projectFolders(NSString *projects) {
    static NSCache *listings;
    static dispatch_once_t once;
    dispatch_once(&once,^{listings=[NSCache new];listings.countLimit=2;});
    struct stat st;
    if(stat(projects.fileSystemRepresentation,&st) || !S_ISDIR(st.st_mode))return nil;
    NSArray *key=@[projects,@(st.st_dev),@(st.st_ino),@(st.st_mtimespec.tv_sec),@(st.st_mtimespec.tv_nsec),
                   @(st.st_ctimespec.tv_sec),@(st.st_ctimespec.tv_nsec)];
    NSArray *names=[listings objectForKey:key];
    if(!names){
        names=[NSFileManager.defaultManager contentsOfDirectoryAtPath:projects error:nil];
        if(names)[listings setObject:names forKey:key];
    }
    return names;
}

static ContextUsage *claudeLog(NSString *projects,NSString *sid,NSString *slug) {
    static NSCache *locations;
    static dispatch_once_t once;
    dispatch_once(&once,^{locations=[NSCache new];locations.countLimit=64;});
    NSArray *key=@[projects,sid];
    NSString *known=[locations objectForKey:key];
    NSString *filename=[sid stringByAppendingPathExtension:@"jsonl"];
    NSString *prefix=[projects.stringByResolvingSymlinksInPath stringByAppendingString:@"/"];
    ContextUsage *(^readFolder)(NSString *)=^ContextUsage *(NSString *name){
        NSString *path=[[projects stringByAppendingPathComponent:name] stringByAppendingPathComponent:filename];
        if(![NSFileManager.defaultManager fileExistsAtPath:path] ||
           ![path.stringByResolvingSymlinksInPath hasPrefix:prefix])return nil;
        return snapshot(path,sid,NO);
    };
    // The registry always wins. Treat a remembered folder as a hint and use
    // the same containment, ownership and freshness checks on every path.
    ContextUsage *reading=readFolder(slug);
    if(reading)return reading;
    if(known){
        if(![known isEqual:slug])reading=readFolder(known);
        if(reading)return reading;
        [locations removeObjectForKey:key];
    }
    for(NSString *name in projectFolders(projects)){
        if([name isEqual:slug] || [name isEqual:known])continue;
        reading=readFolder(name);
        if(reading){
            [locations setObject:name forKey:key];
            return reading;
        }
    }
    return nil;
}

ContextUsage *claudeContext(NSString *home,NSDictionary *registry) {
    NSString *sid=string(registry[@"sessionId"]);
    if(![[NSUUID alloc] initWithUUIDString:sid])return nil;
    NSString *projects=[home stringByAppendingPathComponent:@".claude/projects"];
    NSMutableString *slug=[string(registry[@"cwd"]) mutableCopy];
    [slug replaceOccurrencesOfString:@"[^A-Za-z0-9]" withString:@"-" options:NSRegularExpressionSearch range:NSMakeRange(0,slug.length)];
    ContextUsage *reading=claudeLog(projects,sid,slug);
    NSNumber *override=capacity(registry[@"contextWindowSize"])?:capacity(registry[@"context_window_size"]);
    if(!override && reading.model.length && !reading.explicitWindow && !asksFor1M(reading.model,reading.requestedModel))
        override=configuredWindow(home,reading.model);
    if(override && ![override isEqual:reading.window]){
        ContextUsage *adjusted=[[ContextUsage alloc] initWithUsed:reading.used window:override];
        adjusted.sourceFile=reading.sourceFile;
        adjusted.toolCalls=reading.toolCalls;adjusted.partialTools=reading.partialTools;
        return adjusted;
    }
    return reading;
}
