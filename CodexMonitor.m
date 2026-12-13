#import "CodexMonitor.h"
#import <CommonCrypto/CommonDigest.h>
#import <fcntl.h>
#import <poll.h>
#import <sys/socket.h>
#import <sys/un.h>
#import <unistd.h>

// Codex exposes JSON-RPC over WebSocket on an AF_UNIX control socket.
// No TCP listener, thread subscription, turn history, or approval responses.
// https://learn.chatgpt.com/docs/app-server
static double clockSeconds(void){return clock_gettime_nsec_np(CLOCK_UPTIME_RAW)*1.e-9;}

static BOOL ready(int fd,short events,double until){
    struct pollfd p={.fd=fd,.events=events};
    int ms=(int)ceil((until-clockSeconds())*1000.);
    return ms>0 && poll(&p,1,ms)==1 && (p.revents&events);
}
static BOOL transfer(int fd,void *buffer,size_t size,BOOL writing,double until){
    uint8_t *p=buffer;
    while(size){
        if(!ready(fd,writing?POLLOUT:POLLIN,until))return NO;
        ssize_t n=writing?send(fd,p,size,0):recv(fd,p,size,0);
        if(n<0 && (errno==EINTR || errno==EAGAIN))continue;
        if(n<=0)return NO;
        p+=n;size-=n;
    }
    return YES;
}
static NSString *base64(const void *bytes,size_t size){
    return [[NSData dataWithBytes:bytes length:size] base64EncodedStringWithOptions:0];
}
static BOOL upgrade(int fd,double until){
    uint8_t nonce[16],digest[CC_SHA1_DIGEST_LENGTH];
    arc4random_buf(nonce,sizeof nonce);
    NSString *key=base64(nonce,sizeof nonce);
    NSString *request=[NSString stringWithFormat:@"GET / HTTP/1.1\r\nHost: localhost\r\n"
        "Connection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\n"
        "Sec-WebSocket-Key: %@\r\n\r\n",key];
    if(!transfer(fd,(void *)request.UTF8String,request.length,YES,until))return NO;
    NSString *challenge=[key stringByAppendingString:@"258EAFA5-E914-47DA-95CA-C5AB0DC85B11"];
    CC_SHA1(challenge.UTF8String,(CC_LONG)challenge.length,digest); // RFC 6455 handshake
    NSString *accept=base64(digest,sizeof digest);
    char header[4096];
    for(size_t n=1;n<=sizeof header;n++){
        if(!transfer(fd,header+n-1,1,NO,until))return NO;
        if(n<4 || memcmp(header+n-4,"\r\n\r\n",4))continue;
        NSString *s=[[NSString alloc] initWithBytes:header length:n encoding:NSASCIIStringEncoding];
        if(![s hasPrefix:@"HTTP/1.1 101 "])return NO;
        for(NSString *line in [s componentsSeparatedByString:@"\r\n"]){
            if(![line.lowercaseString hasPrefix:@"sec-websocket-accept:"])continue;
            NSString *value=[line substringFromIndex:[line rangeOfString:@":"].location+1];
            return [[value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] isEqual:accept];
        }
        return NO;
    }
    return NO;
}

// Outgoing messages are small masked text frames or WebSocket pongs.
static BOOL sendFrame(int fd,uint8_t opcode,NSData *data,double until){
    size_t n=data.length;
    if(!data || n>4096)return NO;
    uint8_t b[4104]={0x80|opcode,0x80|(n<126?n:126)};
    size_t i=2;
    if(n>=126){b[i++]=n>>8;b[i++]=n&255;}
    uint8_t *mask=b+i;arc4random_buf(mask,4);i+=4;
    const uint8_t *src=data.bytes;
    for(size_t j=0;j<n;j++)b[i++]=src[j]^mask[j%4];
    return transfer(fd,b,i,YES,until);
}
static NSDictionary *receiveJSON(int fd,double until){
    NSMutableData *message=nil;
    for(;;){
        uint8_t h[2],ext[8];
        if(!transfer(fd,h,2,NO,until) || (h[0]&0x70) || (h[1]&0x80))return nil;
        BOOL last=h[0]&128;
        unsigned op=h[0]&15;
        uint64_t length=h[1];
        if(length>=126){
            int n=length==126?2:8;
            if(!transfer(fd,ext,n,NO,until))return nil;
            length=0;
            for(int j=0;j<n;j++)length=(length<<8)|ext[j];
        }
        if(length>2*1024*1024-message.length || (op>=8 && (!last || length>125)))return nil;
        NSMutableData *chunk=[NSMutableData dataWithLength:(NSUInteger)length];
        if(!transfer(fd,chunk.mutableBytes,chunk.length,NO,until))return nil;
        if(op==9){if(!sendFrame(fd,10,chunk,until))return nil;continue;}
        if(op==10)continue;
        if(op==1 && !message)message=chunk;
        else if(op==0 && message)[message appendData:chunk];
        else return nil;
        if(last){
            id obj=[NSJSONSerialization JSONObjectWithData:message options:0 error:nil];
            return [obj isKindOfClass:NSDictionary.class]?obj:nil;
        }
    }
}
static BOOL sendJSON(int fd,NSDictionary *object,double until){
    return sendFrame(fd,1,[NSJSONSerialization dataWithJSONObject:object options:0 error:nil],until);
}
static NSDictionary *response(int fd,NSNumber *requestID,double until){
    for(int i=0;i<64;i++){
        NSDictionary *msg=receiveJSON(fd,until);
        if(!msg)return nil;
        // Only consume replies to our own metadata reads. Never answer a prompt.
        if(!msg[@"method"] && [requestID isEqual:msg[@"id"]])return msg;
    }
    return nil;
}

@implementation CodexMonitor {
    int fd;
    NSString *socketPath;
    NSUInteger sequence;
    double retryAt;
}
- (instancetype)initWithSocketPath:(NSString *)path {
    if((self=[super init])){fd=-1;socketPath=[path copy];}
    return self;
}
- (void)disconnect {
    if(fd>=0){close(fd);fd=-1;}
}
- (void)dealloc {[self disconnect];}
- (BOOL)connectUntil:(double)until {
    if(fd>=0)return YES;
    struct sockaddr_un addr={0};
    addr.sun_family=AF_UNIX;addr.sun_len=sizeof addr;
    if(strlcpy(addr.sun_path,socketPath.fileSystemRepresentation,sizeof addr.sun_path)>=sizeof addr.sun_path)return NO;
    fd=socket(AF_UNIX,SOCK_STREAM,0);
    int on=1;
    if(fd<0 || fcntl(fd,F_SETFD,FD_CLOEXEC)<0 || fcntl(fd,F_SETFL,O_NONBLOCK)<0 ||
       setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&on,sizeof on)<0)return NO;
    if(connect(fd,(struct sockaddr *)&addr,sizeof addr)<0 &&
       (errno!=EINPROGRESS || !ready(fd,POLLOUT,until)))return NO;
    uid_t uid;gid_t gid;
    if(getpeereid(fd,&uid,&gid) || uid!=getuid() || !upgrade(fd,until))return NO;
    NSDictionary *hello=@{@"clientInfo":@{@"name":@"agent_display",@"version":@"1.1"},@"capabilities":NSNull.null};
    sequence=1;
    if(!sendJSON(fd,@{@"id":@1,@"method":@"initialize",@"params":hello},until) ||
       !response(fd,@1,until)[@"result"])return NO;
    return sendJSON(fd,@{@"method":@"initialized"},until);
}
- (BOOL)refresh:(NSArray<Session *> *)sessions {
    double now=clockSeconds(),until=now+.65;
    BOOL looking=NO,available=YES;
    for(Session *s in sessions){
        if(!s.codex || (s.phase!=Working && s.phase!=Waiting && s.phase!=Open))continue;
        looking=YES;
        if(now<retryAt)return NO;
        if(![self connectUntil:until]){available=NO;break;}
        NSNumber *seq=@(++sequence);
        NSDictionary *read=@{@"method":@"thread/read",@"id":seq,@"params":@{@"threadId":s.key,@"includeTurns":@NO}};
        NSDictionary *reply=sendJSON(fd,read,until)?response(fd,seq,until):nil;
        if(!reply){available=NO;break;}
        NSDictionary *result=reply[@"result"];
        if(![result isKindOfClass:NSDictionary.class]){available=NO;continue;}
        NSDictionary *thread=result[@"thread"];
        if(![thread isKindOfClass:NSDictionary.class] || ![s.key isEqual:thread[@"id"]]){available=NO;continue;}
        applyCodexStatus(s,thread[@"status"]);
    }
    if(!available)retryAt=now+4;
    if(!looking || !available)[self disconnect];
    return available;
}
@end
