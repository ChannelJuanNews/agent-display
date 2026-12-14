#import "Context.h"
#import "CacheIO.h"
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
@property(readwrite,copy) NSString *sourceFile, *activity;
@property(readwrite) NSNumber *toolCalls;
@property(readwrite) BOOL partialTools;
// Claude only: the model behind the reading, and whether its log named a size.
@property(copy) NSString *model, *requestedModel;
@property BOOL explicitWindow;
@property off_t sourceLength;
@property struct timespec modified;
@property NSData *distantFingerprint;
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

enum { blockSize=32768, recordLimit=1024*1024, tailLimit=8*1024*1024 };

// A single Claude event can contain megabytes of tool output or image data.
// Keep the envelope, usage and content block IDs. Values inside tool inputs
// are deeper than those fields. Only the normal JSON decoder interprets them.
static NSData *smallClaudeRecord(int fd,off_t start,off_t length,BOOL *omittedArray) {
    NSMutableData *data=[NSMutableData dataWithLength:recordLimit];
    uint8_t *out=data.mutableBytes,block[blockSize];
    size_t used=0,body=0,depth=0,skip=0,arrayDepth=0,arrayStart=0;
    BOOL quoted=NO,escaped=NO,elide=NO;
    for(off_t offset=0;offset<length;){
        size_t n=MIN(length-offset,blockSize);
        if(pread(fd,block,n,start+offset)!=(ssize_t)n)return nil;
        offset+=n;
        for(size_t i=0;i<n;i++){
            if(elide){
                // Find the next possible string terminator, including when a
                // run of backslashes crosses a block boundary.
                const uint8_t *quote=memchr(block+i,'"',n-i);
                size_t end=quote?(size_t)(quote-block):n,run=end;
                while(run>i && block[run-1]=='\\')run--;
                escaped=((end-run)&1) ^ (run==i && escaped);
                if(!quote)break;
                i=end;
            }
            uint8_t c=block[i];
            if(quoted){
                if(!escaped && c=='"'){
                    quoted=NO;elide=NO;
                }else{
                    escaped=!escaped && c=='\\';
                    if(elide || skip)continue;
                    if(used-body>=4096){used=body;elide=YES;continue;}
                }
            }else if(c=='"'){
                body=used+1;quoted=YES;
            }else if(c=='{' || c=='['){
                depth++;
                if(!skip && depth>4){
                    if(used==recordLimit)return nil;
                    out[used++]=c;skip=depth;
                }else if(!skip && c=='[' && !arrayDepth){
                    arrayDepth=depth;arrayStart=used+1;
                }
            }else if(c=='}' || c==']'){
                if(!depth)return nil;
                if(depth==skip)skip=0;
                if(depth==arrayDepth)arrayDepth=0;
                depth--;
            }
            if(skip)continue;
            if(used==recordLimit)return nil;
            out[used++]=c;
            // A huge list of small blocks can fit neither the string shortcut
            // nor the metadata budget. Retain [] and flag uncertain tool counts.
            if(arrayDepth && !quoted && used-arrayStart>recordLimit/4){
                used=arrayStart;skip=arrayDepth;*omittedArray=YES;
            }
        }
    }
    if(quoted || depth)return nil;
    data.length=used;
    return data;
}

// Walk backwards in fixed blocks. Keep the normal tail budget for tool calls
// and Codex, but continue to an older Claude event if usage is still missing.
static ContextUsage *readTail(int fd,off_t length,BOOL codex,NSString *sid,ContextUsage *prior) {
    char bytes[blockSize];
    off_t tailStart=MAX(0,length-tailLimit),end=length,pos=length;
    BOOL compacted=NO;
    NSNumber *after=nil;
    ContextUsage *reading=nil;
    NSMutableSet *calls=codex?nil:[NSMutableSet set];
    BOOL foundPrompt=NO,truncated=NO;
    while(pos && !(reading && foundPrompt)){
        off_t lower=(codex || reading || prior)?tailStart:0;
        if(pos<=lower)break;
        size_t chunk=MIN(pos-lower,blockSize);
        pos-=chunk;
        if(pread(fd,bytes,chunk,pos)!=(ssize_t)chunk)return nil;
        // Most blocks inside a large tool result have no record boundaries.
        if(pos && !memchr(bytes,'\n',chunk))continue;
        for(size_t i=chunk;i>0;){
            i--;
            if(bytes[i]!='\n' && (pos || i))continue;
            off_t start=pos+i+(bytes[i]=='\n'),len=end-start;
            end=pos+i;
            if(!len)continue;
            if(start<tailStart){
                if(codex || reading)break;
                if(!foundPrompt){truncated=YES;foundPrompt=YES;}
            }
            @autoreleasepool {
                NSData *record=nil;
                BOOL omittedArray=NO;
                if(len>recordLimit){
                    if(codex)continue;
                    record=smallClaudeRecord(fd,start,len,&omittedArray);
                    if(!record){if(!foundPrompt)truncated=YES;continue;}
                }else if(start+len>pos+(off_t)chunk){
                    // Only a record crossing a block boundary needs its own buffer.
                    NSMutableData *joined=[NSMutableData dataWithLength:len];
                    if(pread(fd,joined.mutableBytes,len,start)!=len)return nil;
                    record=joined;
                }
                // Leave the common, single-block case in place until a record
                // matches the filter. A quoted field alone never supplies usage.
                const char *line=record?record.bytes:bytes+(start-pos);
                size_t available=record?record.length:(size_t)len;
                size_t prefix=codex?MIN(available,1024):available;
                if(codex){
                    if(!strnstr(line,"\"token_count\"",prefix) && !strnstr(line,"\"compacted\"",prefix)
                       && !strnstr(line,"\"context_compacted\"",prefix))continue;
                }else if(!strnstr(line,"\"assistant\"",prefix) && !strnstr(line,"\"compact_boundary\"",prefix)
                         && (foundPrompt || !strnstr(line,"\"user\"",prefix)))continue;
                if(!record)record=[NSData dataWithBytesNoCopy:(void *)line length:available freeWhenDone:NO];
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
                if(omittedArray && !foundPrompt)truncated=YES;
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
    if(!reading){
        // A newer compaction supersedes the previous count, including when
        // postTokens is absent. Only the previous window can carry across it.
        reading=[[ContextUsage alloc] initWithUsed:compacted?after:prior.used window:prior.window];
        reading.model=prior.model;
        reading.requestedModel=prior.requestedModel;
        reading.explicitWindow=prior.explicitWindow;
    }
    if(!codex){
        if(tailStart && (pos<tailStart || (prior && pos==tailStart)))
            reading.distantFingerprint=logFingerprint(fd,length);
        reading.partialTools=truncated || (!foundPrompt && tailStart>0);
        if(!reading.partialTools || calls.count)reading.toolCalls=@(calls.count);
    }
    return reading;
}

// Reuse distant metadata only if the entire append fits in the tool scan.
// Joining an unfinished line can complete a record that started much earlier.
static BOOL canResume(int fd,off_t length,ContextUsage *prior) {
    off_t end=prior.sourceLength;
    if(!prior.distantFingerprint || end<=0 || length<=end || length-end>=tailLimit)return NO;
    char boundary[2];
    return pread(fd,boundary,2,end-1)==2 && (boundary[0]=='\n' || boundary[1]=='\n') &&
           [prior.distantFingerprint isEqual:logFingerprint(fd,end)];
}

static NSNumber *antigravityWindow(NSString *model) {
    NSString *m=model.lowercaseString;
    if(!m.length)return nil;
    if([m hasPrefix:@"gemini-4"] || [m hasPrefix:@"gemini-3"] ||
       [m hasPrefix:@"gemini-2.5"] || [m hasPrefix:@"gemini-2.0"])return @1000000;
    if([m containsString:@"claude-"])return claudeWindow(@{},@{@"model":m});
    return nil;
}

static NSString *antigravityVerb(NSString *tool) {
    NSString *t=tool.lowercaseString;
    if(!t.length)return nil;
    if([@[@"run_command",@"manage_task",@"run_workflow",@"send_command_input",@"command_status"] containsObject:t])return @"Running";
    if([@[@"edit_file",@"write_file",@"replace_file_content",@"multi_replace_file_content",@"write_to_file"] containsObject:t])return @"Editing";
    if([@[@"read_file",@"view_file",@"view_file_outline",@"view_code_item",@"view_file_chunk",@"read_url_content",
          @"browser",@"open_browser_url",@"read_browser_page"] containsObject:t])return @"Viewing";
    if([@[@"search_web",@"search_marketplace",@"grep_search",@"find_by_name",@"list_dir",@"code_search"] containsObject:t])return @"Searching";
    if([t isEqual:@"ask_question"])return @"Waiting";
    return @"Using tools";
}

// Walk Antigravity's transcript.jsonl backward for the latest context reading,
// current-turn tool count, and recent tool activity. Never retain text bodies.
static ContextUsage *readAntigravityTail(int fd,off_t length) {
    char bytes[blockSize];
    off_t tailStart=MAX(0,length-tailLimit),end=length,pos=length;
    ContextUsage *reading=nil;
    NSString *activity=nil;
    NSUInteger toolCount=0;
    BOOL foundPrompt=NO,truncated=NO,sawRecord=NO;
    while(pos && !(reading && foundPrompt)){
        off_t lower=reading?tailStart:0;
        if(pos<=lower)break;
        size_t chunk=MIN(pos-lower,blockSize);
        pos-=chunk;
        if(pread(fd,bytes,chunk,pos)!=(ssize_t)chunk)return nil;
        if(pos && !memchr(bytes,'\n',chunk))continue;
        for(size_t i=chunk;i>0;){
            i--;
            if(bytes[i]!='\n' && (pos || i))continue;
            off_t start=pos+i+(bytes[i]=='\n'),len=end-start;
            end=pos+i;
            if(!len)continue;
            if(start<tailStart){
                if(reading)break;
                if(!foundPrompt){truncated=YES;foundPrompt=YES;}
            }
            @autoreleasepool {
                NSData *record=nil;
                BOOL omittedArray=NO;
                if(len>recordLimit){
                    record=smallClaudeRecord(fd,start,len,&omittedArray);
                    if(!record){if(!foundPrompt)truncated=YES;continue;}
                }else if(start+len>pos+(off_t)chunk){
                    NSMutableData *joined=[NSMutableData dataWithLength:len];
                    if(pread(fd,joined.mutableBytes,len,start)!=len)return nil;
                    record=joined;
                }
                const char *line=record?record.bytes:bytes+(start-pos);
                size_t available=record?record.length:(size_t)len;
                BOOL isPlanner=strnstr(line,"\"PLANNER_RESPONSE\"",available)!=NULL;
                BOOL isUser=!foundPrompt && strnstr(line,"\"USER_INPUT\"",available)!=NULL;
                if(!isPlanner && !isUser){sawRecord=YES;continue;}
                if(!record)record=[NSData dataWithBytesNoCopy:(void *)line length:available freeWhenDone:NO];
                NSDictionary *row=object([NSJSONSerialization JSONObjectWithData:record options:0 error:nil]);
                NSString *kind=string(row[@"type"]);
                if([kind isEqual:@"USER_INPUT"]){
                    if(!sawRecord && !activity)activity=@"Thinking";
                    sawRecord=YES;
                    foundPrompt=YES;
                    if(reading)break;
                    continue;
                }
                if(![kind isEqual:@"PLANNER_RESPONSE"]){sawRecord=YES;continue;}
                sawRecord=YES;
                if(omittedArray && !foundPrompt)truncated=YES;
                NSArray *tools=[row[@"tool_calls"] isKindOfClass:NSArray.class]?row[@"tool_calls"]:nil;
                if(!foundPrompt)toolCount+=tools.count;
                if(!activity){
                    if(tools.count){
                        NSDictionary *last=object(tools.lastObject);
                        activity=antigravityVerb(string(last[@"name"]))?:@"Using tools";
                    }else activity=@"Writing";
                }
                if(reading)continue;
                NSNumber *input=count(row[@"input_tokens"]);
                NSNumber *cached=count(row[@"cache_read_tokens"]?:@0);
                if(!input || !cached)continue;
                NSString *model=string(row[@"model"]);
                NSNumber *used=@(input.integerValue+cached.integerValue);
                reading=[[ContextUsage alloc] initWithUsed:used window:antigravityWindow(model)];
                reading.model=model;
                if(foundPrompt)break;
            }
        }
    }
    if(!reading){
        if(!sawRecord)return nil;
        reading=[[ContextUsage alloc] initWithUsed:nil window:nil];
    }
    reading.activity=activity;
    reading.partialTools=truncated || (!foundPrompt && tailStart>0);
    if(!reading.partialTools || toolCount)reading.toolCalls=@(toolCount);
    return reading;
}

static ContextUsage *snapshot(NSString *file,NSString *sid,int mode) {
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
    NSArray *key=@[file,sid,@(mode),@(st.st_dev),@(st.st_ino)];
    ContextUsage *result=[cache objectForKey:key];
    if(!result || result.sourceLength!=st.st_size || result.modified.tv_sec!=st.st_mtimespec.tv_sec ||
       result.modified.tv_nsec!=st.st_mtimespec.tv_nsec){
        if(mode==2){
            result=readAntigravityTail(fd,st.st_size);
        }else{
            BOOL codex=mode==1;
            ContextUsage *prior=!codex && canResume(fd,st.st_size,result)?result:nil;
            result=readTail(fd,st.st_size,codex,sid,prior);
        }
        result.sourceFile=file;
        result.sourceLength=st.st_size;
        result.modified=st.st_mtimespec;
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
    return snapshot(rollout,sid,1);
}

ContextUsage *antigravityContext(NSString *home,NSString *conversationID) {
    if(![[NSUUID alloc] initWithUUIDString:conversationID])return nil;
    NSString *brain=[home stringByAppendingPathComponent:@".gemini/antigravity/brain"];
    NSString *path=[[[brain stringByAppendingPathComponent:conversationID]
                     stringByAppendingPathComponent:@".system_generated/logs"]
                    stringByAppendingPathComponent:@"transcript.jsonl"];
    if(![NSFileManager.defaultManager fileExistsAtPath:path])return nil;
    NSString *prefix=[brain.stringByResolvingSymlinksInPath stringByAppendingString:@"/"];
    if(![path.stringByResolvingSymlinksInPath hasPrefix:prefix])return nil;
    return snapshot(path,conversationID,2);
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

static NSDictionary *loadWindowCache(NSString *path) {
    NSData *data=readPrivateCache(path,65536);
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
    NSData *data=record?[NSJSONSerialization dataWithJSONObject:record options:0 error:nil]:nil;
    return (!record || data) && writePrivateCache(path,data,65536);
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
        return snapshot(path,sid,0);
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
