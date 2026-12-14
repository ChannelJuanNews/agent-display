#import "Agents.h"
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
    for (NSArray *group in @[roster.codex?:@[],roster.claude?:@[]]) {
        for (Session *s in group) {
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

// Standard, global text-token prices in USD per million, checked 2026-12-13.
// https://developers.openai.com/api/docs/pricing
// https://developers.openai.com/api/docs/models/gpt-6.3-astra
// https://platform.claude.com/docs/en/about-claude/pricing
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
    {@"claude-haiku-4-5",1,.10,1.25,2,5}
};

static NSDictionary *dict(id v){return [v isKindOfClass:NSDictionary.class]?v:nil;}
static NSString *str(id v){return [v isKindOfClass:NSString.class]?v:nil;}
static NSString *baseModel(NSString *model){
    if(!model.length || model.length>110)return nil;
    NSString *s=model.lowercaseString;
    if([s hasSuffix:@"[1m]"])s=[s substringToIndex:s.length-4];
    NSRange version=[s rangeOfString:@"-(20[0-9]{2}-?[0-9]{2}-?[0-9]{2})$" options:NSRegularExpressionSearch];
    return version.location==NSNotFound?s:[s substringToIndex:version.location];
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
static double price(NSString *model,Usage u,long long extended,BOOL codex){
    if(!valid(u) || extended<0 || extended>u.write)return -1;
    long long prompt=u.input+u.read+u.write;
    for(size_t i=0;i<sizeof(prices)/sizeof(*prices);i++){
        Rate p=prices[i];
        if(![p.model isEqual:model] || codex!=[p.model hasPrefix:@"gpt-"])continue;
        if(u.write && !p.write)return -1;
        double input=u.input*p.input+u.read*p.read+(u.write-extended)*p.write+extended*p.extendedWrite;
        double output=u.output*p.output;
        // Apply thresholds to this request, never to a session's cumulative total.
        if(codex && prompt>272000){input*=2;output*=1.5;}
        if([model isEqual:@"claude-haiku-5-5"] && prompt>100000){input*=5;output*=5;}
        return (input+output)/1000000.;
    }
    return -1;
}

// The local calendar day of a record's ISO 8601 UTC timestamp, or LLONG_MIN.
// Parsed by hand because history backfills can hold many thousands of rows.
static long long localDay(NSDictionary *row){
    NSString *stamp=str(row[@"timestamp"]);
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

// Only numeric usage, request IDs and file cursors survive a scan.
@interface LogCursor : NSObject
@property dev_t device;
@property ino_t inode;
@property off_t offset, size;
@property struct timespec modified;
@end
@implementation LogCursor
@end

@interface Ledger : NSObject
@property NSMutableDictionary<NSString *,LogCursor *> *files;
@property NSMutableDictionary<NSString *,NSNumber *> *messages;
@property NSMutableDictionary<NSNumber *,NSNumber *> *days;
@property NSString *model;
@property Usage previous;
@property double usd,children;
@property NSUInteger requests;
@property BOOL partial;
@end

@implementation Ledger
- (instancetype)init {
    if((self=[super init])){_files=[NSMutableDictionary dictionary];_messages=[NSMutableDictionary dictionary];_days=[NSMutableDictionary dictionary];}
    return self;
}
- (void)add:(double)usd on:(NSDictionary *)row {
    long long day=localDay(row);
    if(day!=LLONG_MIN)self.days[@(day)]=@(self.days[@(day)].doubleValue+usd);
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
    double usd=price(self.model,increment,0,YES);
    if(usd<0){self.partial=YES;return;}
    self.usd+=usd;self.requests++;
    [self add:usd on:row];
}
- (void)readClaude:(NSDictionary *)row session:(NSString *)sid child:(BOOL)child {
    if(![row[@"type"] isEqual:@"assistant"] || [row[@"isApiErrorMessage"] isEqual:@YES])return;
    if(row[@"sessionId"] && ![sid isEqual:row[@"sessionId"]])return;
    NSDictionary *msg=dict(row[@"message"]),*u=dict(msg[@"usage"]);
    if(!u || [msg[@"model"] isEqual:@"<synthetic>"])return;
    NSString *key=str(msg[@"id"])?:str(row[@"requestId"]);
    if(!key.length || key.length>256){self.partial=YES;return;}
    // Claude splits one API reply into several assistant entries and can
    // replay the same message in a child log. Charge it only once.
    NSNumber *prior=self.messages[key];
    Usage usage={number(u[@"input_tokens"]),number(u[@"cache_read_input_tokens"]?:@0),
                 number(u[@"cache_creation_input_tokens"]?:@0),number(u[@"output_tokens"])};
    long long hour=number(dict(u[@"cache_creation"])[@"ephemeral_1h_input_tokens"]?:@0);
    if(empty(usage))return;
    double usd=price(baseModel(str(msg[@"model"])),usage,hour,NO);
    if(usd<0){self.partial=YES;return;}
    if(prior && usd<=prior.doubleValue)return;
    self.messages[key]=@(usd);
    if(!prior)self.requests++;
    double change=usd-prior.doubleValue;
    self.usd+=change;
    [self add:change on:row];
    if(child)self.children+=change;
}
@end

static NSArray<NSString *> *logFiles(Session *s){
    NSString *main=s.context.sourceFile;
    if(!main.length)return @[];
    if(s.codex)return @[main];
    NSString *dir=[main.stringByDeletingPathExtension stringByAppendingPathComponent:@"subagents"];
    NSMutableArray *paths=[NSMutableArray arrayWithObject:main];
    NSFileManager *fm=NSFileManager.defaultManager;
    struct stat st;
    if(lstat(dir.fileSystemRepresentation,&st) || !S_ISDIR(st.st_mode) || st.st_uid!=getuid())return paths;
    NSString *root=[dir.stringByResolvingSymlinksInPath stringByAppendingString:@"/"];
    for(NSString *name in [fm enumeratorAtPath:dir]){
        if(![name.pathExtension isEqual:@"jsonl"])continue;
        NSString *file=[dir stringByAppendingPathComponent:name];
        if([file.stringByResolvingSymlinksInPath hasPrefix:root])[paths addObject:file];
    }
    return paths;
}

static BOOL sameTime(struct timespec a,struct timespec b){
    return a.tv_sec==b.tv_sec && a.tv_nsec==b.tv_nsec;
}
static BOOL replaced(LogCursor *c,const struct stat *st){
    return c && (st->st_dev!=c.device || st->st_ino!=c.inode || st->st_size<c.size ||
        (st->st_size==c.size && !sameTime(st->st_mtimespec,c.modified)));
}
static BOOL readLog(Ledger *book,Session *s,NSString *path,BOOL child){
    LogCursor *cursor=book.files[path];
    struct stat st;
    int fd=open(path.fileSystemRepresentation,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC);
    if(fd<0)return NO;
    if(fstat(fd,&st) || !S_ISREG(st.st_mode) || st.st_uid!=getuid() || replaced(cursor,&st)){
        close(fd);return NO;
    }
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
        size_t prefix=MIN((size_t)n,1024);
        BOOL candidate=s.codex?(strnstr(line,"\"token_count\"",prefix) || strnstr(line,"\"turn_context\"",prefix)):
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
                else [book readClaude:obj session:s.key child:child];
            }
        }else if(!complete)break;
        pos+=n;
    }
    BOOL good=!ferror(stream);
    free(line);fclose(stream);
    if(!good)return NO;
    cursor.device=st.st_dev;cursor.inode=st.st_ino;cursor.size=st.st_size;
    cursor.modified=st.st_mtimespec;cursor.offset=pos;
    book.files[path]=cursor;
    return YES;
}

static SessionCost *estimate(Session *s,NSMutableDictionary<NSString *,Ledger *> *books){
    NSArray *paths=logFiles(s);
    NSString *key=paths.firstObject;
    if(!key)return nil;
    Ledger *book=books[key];
    // Rebuild on a rotation or rewrite instead of adding a replaced log twice.
    for(NSString *path in book.files){
        struct stat st;
        if(![paths containsObject:path] || lstat(path.fileSystemRepresentation,&st) || replaced(book.files[path],&st)){
            book=nil;break;
        }
    }
    if(!book){
        book=[Ledger new];
        book.model=baseModel(s.model);
        books[key]=book;
    }
    for(NSString *path in paths){
        if(!readLog(book,s,path,![key isEqual:path])){
            [books removeObjectForKey:key];
            return nil;
        }
    }
    if(!book.requests)return nil;
    return [[SessionCost alloc] initWithDollars:book.usd child:book.children
                                     requests:book.requests partial:book.partial today:book.days[@(today())].doubleValue];
}

void updateTokenCosts(Roster *r){
    static NSMutableDictionary *books;
    @synchronized(Ledger.class){
        if(!books)books=[NSMutableDictionary dictionary];
        NSMutableSet *closed=[NSMutableSet setWithArray:books.allKeys];
        for(NSArray *sessions in @[r.codex?:@[],r.claude?:@[]]){
            for(Session *s in sessions){
                if(!s.context.sourceFile.length)continue;
                [closed removeObject:s.context.sourceFile];
                s.cost=estimate(s,books);
            }
        }
        [books removeObjectsForKeys:closed.allObjects];
    }
}
