#import "Agents.h"
#import "CacheIO.h"
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>

static NSString *amountText(double usd,BOOL partial) {
    NSString *amount=usd>0 && usd<.01?@"<$0.01":[NSString stringWithFormat:@"$%.2f",usd];
    return partial?[amount stringByAppendingString:@"+"]:amount;
}

NSString *todayCostText(Roster *roster) {
    double total=0;
    BOOL priced=NO,partial=NO;
    for (NSArray *group in roster.groups) {
        for (Session *s in group) {
            if (s.antigravity && !s.steps && !s.context && !s.cost) continue;
            SessionCost *cost=s.cost;
            if (!cost) {partial=YES;continue;}
            priced=YES;
            total+=cost.today;
            partial|=cost.partial;
        }
    }
    return priced?amountText(total,partial):nil;
}

@implementation SessionCost
- (instancetype)initWithDollars:(double)usd child:(double)child requests:(NSUInteger)n partial:(BOOL)partial {
    return [self initWithDollars:usd child:child requests:n partial:partial today:0];
}
- (instancetype)initWithDollars:(double)usd child:(double)child requests:(NSUInteger)n partial:(BOOL)partial today:(double)today {
    if((self=[super init])){
        _today=today;_dollars=usd;_childDollars=child;_requests=n;_partial=partial;
        _amount=amountText(usd,partial);
        _summary=[NSString stringWithFormat:@"Est. API cost %@ USD · %lu %@%@",_amount,n,
                  n==1?@"request":@"requests",partial?@" · partial":@""];
        if(child>0)_summary=[_summary stringByAppendingFormat:@" · includes $%.2f from subagents",child];
    }
    return self;
}
@end

// Standard, global text-token prices in USD per million, checked 2026-12-14.
// https://developers.openai.com/api/docs/pricing
// https://developers.openai.com/api/docs/models/gpt-6.3-astra
// https://platform.claude.com/docs/en/about-claude/pricing
// https://ai.google.dev/gemini-api/docs/pricing
typedef struct {
    NSString *__unsafe_unretained model;
    double input,read,write,extendedWrite,output;
} Rate;
static const Rate prices[]={
    {@"gpt-6.3-astra",8,.40,10,20,40},
    {@"gpt-6.2-astra",8,.40,10,20,40},
    {@"gpt-6.2-sol",2,.10,2.50,5,10},
    {@"gpt-6.1-sol",2,.10,2.50,5,10},
    {@"gpt-6.1-terra",1,.05,1.25,2.50,5},
    {@"gpt-6-luna",.10,.01,.125,.25,.50},
    {@"gpt-6-astra",10,1,12.50,25,50},
    {@"gpt-6-sol",2,.20,2.50,5,10},
    {@"gpt-5.6-sol",5,.50,6.25,12.50,30},
    {@"gpt-5.6-terra",2,.20,0,0,12},
    {@"gpt-5.6-luna",.20,.02,0,0,1.20},
    {@"claude-fable-5-2",8,.20,10,16,40},
    {@"claude-mythos-5-2",8,.20,10,16,40},
    {@"claude-fable-5-1",10,.25,12.50,20,50},
    {@"claude-mythos-5-1",10,.25,12.50,20,50},
    {@"claude-fable-5",10,1,12.50,20,50},
    {@"claude-mythos-5",10,1,12.50,20,50},
    {@"claude-opus-5-5",4,.20,5,8,20},
    {@"claude-sonnet-5-5",2,.10,2.50,4,10},
    {@"claude-haiku-5-5",.10,.01,.125,.20,.50},
    {@"claude-opus-5",5,.50,6.25,10,25},
    {@"claude-sonnet-5",2,.20,2.50,4,10},
    {@"claude-opus-4-8",5,.50,6.25,10,25},
    {@"claude-opus-4-7",5,.50,6.25,10,25},
    {@"claude-opus-4-6",5,.50,6.25,10,25},
    {@"claude-opus-4-5",5,.50,6.25,10,25},
    {@"claude-sonnet-4-6",3,.30,3.75,6,15},
    {@"claude-sonnet-4-5",3,.30,3.75,6,15},
    {@"claude-haiku-4-5",1,.10,1.25,2,5},
    {@"gemini-4-carbon",4,.20,0,0,20},
    {@"gemini-4-argon",4,.20,0,0,20},
    {@"gemini-4-neon",3,.15,0,0,15},
    {@"gemini-4-hydrogen",1.50,.075,0,0,7.50}
};

static NSDictionary *dict(id v){return [v isKindOfClass:NSDictionary.class]?v:nil;}
static NSString *str(id v){return [v isKindOfClass:NSString.class]?v:nil;}
static NSString *opaqueKey(NSString *text){
    NSData *data=[text dataUsingEncoding:NSUTF8StringEncoding];
    return [digest(data.bytes,data.length) base64EncodedStringWithOptions:0];
}
static NSString *baseModel(NSString *model){
    if(!model.length || model.length>110)return nil;
    NSString *s=model.lowercaseString;
    if([s hasSuffix:@"[1m]"])s=[s substringToIndex:s.length-4];
    NSRange version=[s rangeOfString:@"-(20[0-9]{2}-?[0-9]{2}-?[0-9]{2})$" options:NSRegularExpressionSearch];
    if(version.location!=NSNotFound)s=[s substringToIndex:version.location];
    if([s hasPrefix:@"gemini-"]){
        NSRange effort=[s rangeOfString:@"-(minimal|low|medium|high|xhigh|preview|exp)$" options:NSRegularExpressionSearch];
        if(effort.location!=NSNotFound)s=[s substringToIndex:effort.location];
    }
    return s;
}

// Four disjoint categories for Codex. Reasoning is included in output.
typedef struct { long long input,read,write,output; } Usage;
static long long number(id v){
    if(![v isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)v)==CFBooleanGetTypeID())return -1;
    double x=[v doubleValue];return x>=0 && x<1.e15 && trunc(x)==x?(long long)x:-1;
}
static BOOL valid(Usage u){return u.input>=0 && u.read>=0 && u.write>=0 && u.output>=0;}
static BOOL empty(Usage u){return !u.input && !u.read && !u.write && !u.output;}
static Usage delta(Usage a,Usage b){
    return (Usage){a.input-b.input,a.read-b.read,a.write-b.write,a.output-b.output};
}
static Usage codexUsage(NSDictionary *d){
    long long input=number(d[@"input_tokens"]),r=number(d[@"cached_input_tokens"]?:@0),w=number(d[@"cache_write_input_tokens"]?:@0);
    if(input<0 || r<0 || w<0)return (Usage){-1,0,0,0};
    return (Usage){input-r-w,r,w,number(d[@"output_tokens"])};
}
static double price(NSString *model,Usage u,long long extended,Provider provider){
    if(!valid(u) || extended<0 || extended>u.write)return -1;
    long long prompt=u.input+u.read+u.write;
    for(size_t i=0;i<sizeof(prices)/sizeof(*prices);i++){
        Rate p=prices[i];
        if(![p.model isEqual:model])continue;
        if(provider==ProviderCodex && ![p.model hasPrefix:@"gpt-"])continue;
        if(provider==ProviderClaude && ![p.model hasPrefix:@"claude-"])continue;
        if(u.write && !p.write)return -1;
        double input=u.input*p.input+u.read*p.read+(u.write-extended)*p.write+extended*p.extendedWrite;
        double output=u.output*p.output;
        // Apply thresholds to this request, never to a session's cumulative total.
        if([p.model hasPrefix:@"gpt-"] && prompt>272000){input*=2;output*=1.5;}
        if([model isEqual:@"claude-haiku-5-5"] && prompt>100000){input*=5;output*=5;}
        return (input+output)/1000000.;
    }
    return -1;
}

// The local calendar day of a record's ISO 8601 UTC timestamp, or LLONG_MIN.
// Parsed by hand because history backfills can hold many thousands of rows.
static long long localDay(NSDictionary *row){
    NSString *stamp=str(row[@"timestamp"])?:str(row[@"created_at"]);
    struct tm t={0};
    if(stamp.length<19 || sscanf(stamp.UTF8String,"%4d-%2d-%2dT%2d:%2d:%2d",&t.tm_year,&t.tm_mon,&t.tm_mday,&t.tm_hour,&t.tm_min,&t.tm_sec)!=6)
        return LLONG_MIN;
    t.tm_year-=1900;t.tm_mon-=1;
    time_t when=timegm(&t);
    struct tm local;
    if(when==-1 || !localtime_r(&when,&local))return LLONG_MIN;
    return (long long)floor((double)(when+local.tm_gmtoff)/86400);
}
static long long today(void){
    time_t now=time(NULL);
    struct tm local;
    localtime_r(&now,&local);
    return (long long)floor((double)(now+local.tm_gmtoff)/86400);
}

@interface LogCursor : NSObject
@property NSString *fileKey;
@property dev_t device;
@property ino_t inode;
@property off_t offset, size;
@property struct timespec modified;
@property NSData *fingerprint;
@end
@implementation LogCursor
@end

@interface Ledger : NSObject
@property NSMutableArray<LogCursor *> *files;
@property NSMutableDictionary<NSString *,NSArray<NSNumber *> *> *messages;
@property NSMutableDictionary<NSString *,NSNumber *> *days;
@property NSString *model;
@property Usage previous;
@property double usd,children;
@property NSUInteger requests;
@property BOOL partial;
@property BOOL dirty,needsReplay;
@end

@implementation Ledger
- (instancetype)init {
    if((self=[super init])){_files=[NSMutableArray array];_messages=[NSMutableDictionary dictionary];_days=[NSMutableDictionary dictionary];}
    return self;
}
- (void)add:(double)usd on:(NSDictionary *)row {
    long long day=localDay(row);
    if(day!=LLONG_MIN){
        NSString *key=@(day).stringValue;
        self.days[key]=@(self.days[key].doubleValue+usd);
    }
}
- (void)readCodex:(NSDictionary *)row {
    NSDictionary *event=dict(row[@"payload"]);
    if([row[@"type"] isEqual:@"turn_context"]){
        if(str(event[@"model"]).length)self.model=baseModel(event[@"model"]);
        return;
    }
    if(![row[@"type"] isEqual:@"event_msg"] || ![event[@"type"] isEqual:@"token_count"])return;
    NSDictionary *info=dict(event[@"info"]);
    if(!info)return; // rate-limit-only notification
    Usage cumulative=codexUsage(dict(info[@"total_token_usage"]));
    Usage last=codexUsage(dict(info[@"last_token_usage"]));
    if(!valid(cumulative)){self.partial=YES;return;}
    Usage increment=delta(cumulative,self.previous);
    if(empty(increment))return; // duplicate usage snapshot
    self.previous=cumulative;
    if(!valid(increment))increment=cumulative; // counter reset
    if(empty(increment))return;
    if(valid(last) && !empty(delta(increment,last))){
        // History can start mid-thread. Do not bill a combined delta as
        // one very long prompt or apply the wrong model to missing calls.
        self.partial=YES;
        if(!valid(delta(increment,last)) || empty(last))return;
        increment=last;
    }
    double usd=price(self.model,increment,0,ProviderCodex);
    if(usd<0){self.partial=YES;return;}
    self.usd+=usd;self.requests++;
    [self add:usd on:row];
}
- (void)readClaude:(NSDictionary *)row session:(NSString *)sid source:(NSUInteger)source {
    if(![row[@"type"] isEqual:@"assistant"] || [row[@"isApiErrorMessage"] isEqual:@YES])return;
    if(row[@"sessionId"] && ![sid isEqual:row[@"sessionId"]])return;
    NSDictionary *msg=dict(row[@"message"]),*u=dict(msg[@"usage"]);
    if(!u || [msg[@"model"] isEqual:@"<synthetic>"])return;
    NSString *key=str(msg[@"id"])?:str(row[@"requestId"]);
    if(!key.length || key.length>256){self.partial=YES;return;}
    key=opaqueKey(key);
    // Claude splits one API reply into several assistant entries and can
    // replay the same message in a child log. Charge it only once.
    NSArray<NSNumber *> *prior=self.messages[key];
    Usage usage={number(u[@"input_tokens"]),number(u[@"cache_read_input_tokens"]?:@0),
                 number(u[@"cache_creation_input_tokens"]?:@0),number(u[@"output_tokens"])};
    long long hour=number(dict(u[@"cache_creation"])[@"ephemeral_1h_input_tokens"]?:@0);
    if(empty(usage))return;
    double usd=price(baseModel(str(msg[@"model"])),usage,hour,ProviderClaude);
    if(usd<0){self.partial=YES;return;}
    // A worker reply can later appear in the parent log. Rebuild that one
    // session in normal file order to preserve the day and worker attribution.
    if(prior && source<prior.lastObject.unsignedIntegerValue){self.needsReplay=YES;return;}
    if(prior && usd<=prior.firstObject.doubleValue)return;
    self.messages[key]=@[@(usd),@(source)];
    if(!prior)self.requests++;
    double change=usd-prior.firstObject.doubleValue;
    self.usd+=change;
    [self add:change on:row];
    if(source)self.children+=change;
}
- (void)readAntigravity:(NSDictionary *)row {
    if(![row[@"type"] isEqual:@"PLANNER_RESPONSE"])return;
    long long step=number(row[@"step_index"]);
    NSString *rawKey=step>=0?[NSString stringWithFormat:@"ag-step:%lld",step]:str(row[@"created_at"]);
    if(!rawKey.length || rawKey.length>256){self.partial=YES;return;}
    Usage usage={number(row[@"input_tokens"]),number(row[@"cache_read_tokens"]?:@0),0,number(row[@"output_tokens"])};
    if(!valid(usage)){self.partial=YES;return;}
    if(empty(usage))return;
    double usd=price(baseModel(str(row[@"model"])),usage,0,ProviderAntigravity);
    if(usd<0){self.partial=YES;return;}
    NSString *key=opaqueKey(rawKey);
    NSArray<NSNumber *> *prior=self.messages[key];
    if(prior && usd<=prior.firstObject.doubleValue)return;
    self.messages[key]=@[@(usd),@0];
    if(!prior)self.requests++;
    double change=usd-prior.firstObject.doubleValue;
    self.usd+=change;
    [self add:change on:row];
}
@end

static NSArray<NSString *> *logFiles(Session *s){
    NSString *main=s.context.sourceFile;
    if(!main.length)return @[];
    if(s.codex || s.antigravity)return @[main];
    NSString *dir=[main.stringByDeletingPathExtension stringByAppendingPathComponent:@"subagents"];
    NSMutableArray *paths=[NSMutableArray array];
    NSFileManager *fm=NSFileManager.defaultManager;
    struct stat st;
    if(lstat(dir.fileSystemRepresentation,&st) || !S_ISDIR(st.st_mode) || st.st_uid!=getuid())return @[main];
    NSString *root=[dir.stringByResolvingSymlinksInPath stringByAppendingString:@"/"];
    for(NSString *name in [fm enumeratorAtPath:dir]){
        if(![name.pathExtension isEqual:@"jsonl"])continue;
        NSString *file=[dir stringByAppendingPathComponent:name];
        if([file.stringByResolvingSymlinksInPath hasPrefix:root])[paths addObject:file];
    }
    // The parent always comes first. Keep worker precedence stable on relaunch.
    [paths sortUsingSelector:@selector(compare:)];
    [paths insertObject:main atIndex:0];
    return paths;
}

static BOOL sameTime(struct timespec a,struct timespec b){
    return a.tv_sec==b.tv_sec && a.tv_nsec==b.tv_nsec;
}
static BOOL replaced(LogCursor *c,const struct stat *st){
    return c && (st->st_dev!=c.device || st->st_ino!=c.inode || st->st_size<c.size ||
        (st->st_size==c.size && !sameTime(st->st_mtimespec,c.modified)));
}

// One bounded, checksummed plist for the currently open sessions. Its keys are
// digests, never paths or raw session/message IDs. Resolve files only from the
// current roster, so a corrupt cache cannot supply a path to open.
static const NSUInteger maxCacheBytes=16*1024*1024;
static const NSUInteger rateCount=sizeof(prices)/sizeof(*prices);
static NSString *cacheRules(NSString *zone) {
    // Bump the format when changing the accounting rules. Table edits and
    // timezone changes invalidate the cached dollar amounts automatically.
    NSMutableString *rules=[NSMutableString stringWithFormat:@"2/%@",zone];
    for(NSUInteger i=0;i<rateCount;i++){
        Rate p=prices[i];
        [rules appendFormat:@"|%@/%.17g/%.17g/%.17g/%.17g/%.17g",p.model,p.input,p.read,p.write,p.extendedWrite,p.output];
    }
    return opaqueKey(rules);
}
static NSDictionary *readCheckpoints(NSString *file,NSString *rules) {
    NSData *data=readPrivateCache(file,maxCacheBytes);
    if(data.length<=CC_SHA256_DIGEST_LENGTH)return nil;
    NSUInteger n=data.length-CC_SHA256_DIGEST_LENGTH;
    if(memcmp(digest(data.bytes,n).bytes,(const uint8_t *)data.bytes+n,CC_SHA256_DIGEST_LENGTH))return nil;
    NSData *payload=[data subdataWithRange:NSMakeRange(0,n)];
    NSDictionary *root=dict([NSPropertyListSerialization propertyListWithData:payload options:NSPropertyListImmutable format:NULL error:nil]);
    return [rules isEqual:root[@"rules"]]?dict(root[@"sessions"]):nil;
}
static NSDictionary *checkpoint(Ledger *book) {
    NSMutableArray *files=[NSMutableArray array];
    for(LogCursor *c in book.files){
        if(!c.fingerprint)return nil;
        [files addObject:@[@(c.device),@(c.inode),@(c.offset),@(c.size),
                           @(c.modified.tv_sec),@(c.modified.tv_nsec),c.fingerprint,c.fileKey]];
    }
    NSUInteger model=0;
    for(NSUInteger i=0;i<rateCount;i++)if([prices[i].model isEqual:book.model])model=i+1;
    Usage u=book.previous;
    return @{@"files":files,@"messages":book.messages,@"days":book.days,@"model":@(model),
             @"previous":@[@(u.input),@(u.read),@(u.write),@(u.output)],@"usd":@(book.usd),
             @"children":@(book.children),@"requests":@(book.requests),@"partial":@(book.partial)};
}
static BOOL saveCheckpoints(NSString *file,NSString *rules,NSDictionary<NSString *,Ledger *> *books){
    NSMutableDictionary *entries=[NSMutableDictionary dictionary];
    for(NSString *key in books){
        NSDictionary *entry=checkpoint(books[key]);
        if(entry)entries[key]=entry;
    }
    if(!entries.count)return writePrivateCache(file,nil,maxCacheBytes);
    NSData *data=[NSPropertyListSerialization dataWithPropertyList:@{@"rules":rules,@"sessions":entries}
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    if(!data)return NO;
    if(data.length>maxCacheBytes-CC_SHA256_DIGEST_LENGTH)return writePrivateCache(file,nil,maxCacheBytes);
    NSMutableData *result=[data mutableCopy];
    [result appendData:digest(data.bytes,data.length)];
    return writePrivateCache(file,result,maxCacheBytes);
}
static BOOL dollars(id n) {
    return [n isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)n)!=CFBooleanGetTypeID() &&
           isfinite([n doubleValue]) && [n doubleValue]>=0;
}
static Ledger *restore(NSDictionary *entry,NSArray<NSString *> *paths,BOOL codex) {
    NSDictionary *messages=dict(entry[@"messages"]),*days=dict(entry[@"days"]);
    NSArray *files=entry[@"files"],*u=entry[@"previous"];
    long long model=number(entry[@"model"]),requests=number(entry[@"requests"]);
    if(![files isKindOfClass:NSArray.class] || !files.count || files.count>paths.count ||
       !days || !messages || model<0 || (NSUInteger)model>rateCount ||
       requests<0 || (codex?messages.count!=0:messages.count!=(NSUInteger)requests) ||
       ![u isKindOfClass:NSArray.class] || u.count!=4 || !dollars(entry[@"usd"]) || !dollars(entry[@"children"]) ||
       ![entry[@"partial"] isKindOfClass:NSNumber.class])return nil;
    Ledger *book=[Ledger new];
    book.previous=(Usage){number(u[0]),number(u[1]),number(u[2]),number(u[3])};
    if(!valid(book.previous))return nil;
    for(NSString *key in days)if(![key isEqual:@(key.longLongValue).stringValue] || !dollars(days[key]))return nil;
    for(NSString *key in messages){
        NSArray *pair=messages[key];
        if(key.length!=44 || ![pair isKindOfClass:NSArray.class] || pair.count!=2 ||
           !dollars(pair[0]) || (NSUInteger)number(pair[1])>=files.count)return nil;
    }
    for(NSArray *v in files) {
        if(![v isKindOfClass:NSArray.class] || v.count!=8 || !str(v[7]) || ![v[6] isKindOfClass:NSData.class] ||
           [v[6] length]!=CC_SHA256_DIGEST_LENGTH)return nil;
        for(int i=0;i<6;i++)if(number(v[i])<0)return nil;
        LogCursor *cursor=[LogCursor new];
        cursor.device=[v[0] intValue];cursor.inode=[v[1] unsignedLongLongValue];
        cursor.offset=number(v[2]);cursor.size=number(v[3]);
        if(cursor.offset>cursor.size || number(v[5])>=1000000000)return nil;
        cursor.modified=(struct timespec){number(v[4]),number(v[5])};
        cursor.fingerprint=v[6];cursor.fileKey=v[7];
        [book.files addObject:cursor];
    }
    book.model=model?prices[model-1].model:nil;
    book.days=[days mutableCopy];book.messages=[messages mutableCopy];
    book.usd=[entry[@"usd"] doubleValue];book.children=[entry[@"children"] doubleValue];
    book.requests=(NSUInteger)requests;book.partial=[entry[@"partial"] boolValue];
    return book;
}

static BOOL readLog(Ledger *book,Session *s,NSString *path,NSUInteger source,BOOL restoring,uint64_t *bytes){
    LogCursor *cursor=source<book.files.count?book.files[source]:nil;
    NSString *fileKey=opaqueKey(path);
    if(cursor && ![cursor.fileKey isEqual:fileKey])return NO;
    struct stat st;
    int fd=open(path.fileSystemRepresentation,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC);
    if(fd<0)return NO;
    if(fstat(fd,&st) || !S_ISREG(st.st_mode) || st.st_uid!=getuid() || replaced(cursor,&st)){
        close(fd);return NO;
    }
    if(cursor && (restoring || cursor.size!=st.st_size) && cursor.fingerprint &&
       ![cursor.fingerprint isEqual:logFingerprint(fd,cursor.size)]){close(fd);return NO;}
    if(cursor && cursor.size==st.st_size){close(fd);return YES;}
    FILE *stream=fdopen(fd,"r");
    if(!stream){close(fd);return NO;}
    if(!cursor)cursor=[LogCursor new];
    if(fseeko(stream,cursor.offset,SEEK_SET)){fclose(stream);return NO;}
    char *line=NULL;
    size_t capacity=0;
    off_t pos=cursor.offset;
    // Parse only candidate records. A partial final line is retried on
    // the next append. Hold no SQLite transaction while streaming history.
    while(pos<st.st_size){
        ssize_t n=getline(&line,&capacity,stream);
        if(n<=0 || pos+n>st.st_size)break;
        *bytes+=n;
        size_t prefix=MIN((size_t)n,1024);
        BOOL candidate=s.codex?(strnstr(line,"\"token_count\"",prefix) || strnstr(line,"\"turn_context\"",prefix)):
                       s.antigravity?(strnstr(line,"\"input_tokens\"",prefix)!=NULL || strnstr(line,"\"PLANNER_RESPONSE\"",(size_t)n)!=NULL):
                                     strnstr(line,"\"assistant\"",prefix)!=NULL;
        BOOL complete=line[n-1]=='\n';
        if(candidate && n>8*1024*1024){book.partial=YES;}
        else if(candidate){
            @autoreleasepool {
                NSData *data=[NSData dataWithBytesNoCopy:line length:(NSUInteger)n freeWhenDone:NO];
                NSDictionary *obj=dict([NSJSONSerialization JSONObjectWithData:data options:0 error:nil]);
                if(!obj && !complete)break;
                if(!obj)book.partial=YES;
                else if(s.codex)[book readCodex:obj];
                else if(s.antigravity)[book readAntigravity:obj];
                else [book readClaude:obj session:s.key source:source];
                if(book.needsReplay)break;
            }
        }else if(!complete)break;
        pos+=n;
    }
    BOOL good=!ferror(stream) && !book.needsReplay;
    cursor.fingerprint=logFingerprint(fd,st.st_size);
    free(line);fclose(stream);
    if(!good)return NO;
    cursor.device=st.st_dev;cursor.inode=st.st_ino;cursor.size=st.st_size;
    cursor.modified=st.st_mtimespec;cursor.offset=pos;
    cursor.fileKey=fileKey;
    if(source==book.files.count)[book.files addObject:cursor];
    book.dirty=YES;
    return YES;
}

// An invalid cursor invalidates the whole session, including child deduplication.
// Retry immediately from byte zero so a replacement never flashes a stale total.
static BOOL readFiles(Ledger *book,Session *s,NSArray<NSString *> *paths,BOOL restoring,uint64_t *bytes){
    if(book.files.count>paths.count)return NO;
    for(NSUInteger i=0;i<paths.count;i++){
        if(!readLog(book,s,paths[i],i,restoring,bytes))return NO;
    }
    return YES;
}

@implementation CostReader {
    NSString *cacheFile,*rules,*zone;
    NSMutableDictionary<NSString *,Ledger *> *books;
    BOOL dirty;
    double nextSave;
}
- (instancetype)initWithCacheFile:(NSString *)path {
    if((self=[super init]))cacheFile=[path copy];
    return self;
}
- (void)update:(Roster *)roster {
    BOOL first=!books;
    NSDictionary *saved=nil;
    NSString *currentZone=NSTimeZone.defaultTimeZone.name;
    if(first || ![currentZone isEqual:zone]){
        zone=currentZone;
        books=[NSMutableDictionary dictionary];
        if(cacheFile){
            rules=cacheRules(zone);
            if(first)saved=readCheckpoints(cacheFile,rules);
            else {dirty=YES;nextSave=0;}
        }
    }
    uint64_t bytes=0;
    NSMutableSet *closed=[NSMutableSet setWithArray:books.allKeys];
    for(NSArray *group in roster.groups){
        for(Session *s in group){
            s.cost=nil;
            NSArray<NSString *> *paths=logFiles(s);
            NSString *main=paths.firstObject;
            if(!main)continue;
            // The registry model determines pricing until the first turn_context.
            NSString *key=opaqueKey([NSString stringWithFormat:@"%ld/%@/%@/%@",(long)s.provider,s.key,s.model?:@"",main]);
            [closed removeObject:key];
            Ledger *book=books[key];
            BOOL restoring=NO;
            if(!book && saved[key]){
                book=restore(dict(saved[key]),paths,s.codex);
                restoring=book!=nil;
            }
            if(!book || !readFiles(book,s,paths,restoring,&bytes)){
                book=[Ledger new];
                book.model=baseModel(s.model);
                if(!readFiles(book,s,paths,NO,&bytes)){
                    [books removeObjectForKey:key];
                    dirty=YES;
                    continue;
                }
            }else if(restoring)_startupRestored++;
            books[key]=book;
            dirty|=book.dirty;book.dirty=NO;
            if(book.requests)s.cost=[[SessionCost alloc] initWithDollars:book.usd child:book.children
                requests:book.requests partial:book.partial today:book.days[@(today()).stringValue].doubleValue];
        }
    }
    [books removeObjectsForKeys:closed.allObjects];
    if(first)_startupBytes=bytes;
    if(!cacheFile)return;
    BOOL removed=closed.count || (first && saved.count>_startupRestored);
    dirty|=removed;
    // Save on the first cold read and on close. Batch ordinary growth so the
    // per-second scanner does not rewrite a large Claude ledger every second.
    double now=clock_gettime_nsec_np(CLOCK_UPTIME_RAW)*1e-9;
    if(dirty && (removed || now>=nextSave)){
        if(saveCheckpoints(cacheFile,rules,books))dirty=NO;
        nextSave=now+30;
    }
}
@end

void updateTokenCosts(Roster *r){
    static CostReader *reader;
    @synchronized(CostReader.class){
        if(!reader)reader=[CostReader new];
        [reader update:r];
    }
}
