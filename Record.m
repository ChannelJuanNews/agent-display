#import <Foundation/Foundation.h>
#import <unistd.h>
#import <time.h>
// Record the next requested frames, exactly as the app handed them to the display.
int main(int argc,char *argv[]) {
  @autoreleasepool {
    if(argc!=3)return 2;
    int n=atoi(argv[2]);
    NSFileManager *fm=NSFileManager.defaultManager;
    NSString *out=[NSString stringWithUTF8String:argv[1]];
    NSString *request=[NSTemporaryDirectory() stringByAppendingPathComponent:@"com.juan.agent-display.request"];
    NSString *ready=[NSTemporaryDirectory() stringByAppendingPathComponent:@"com.juan.agent-display.ack.jpg"];
    if(![fm createDirectoryAtPath:out withIntermediateDirectories:YES attributes:nil error:nil])return 1;
    NSMutableArray *timing=[NSMutableArray array];
    for(int i=0;i<n;i++) @autoreleasepool {
       if(![[NSData data] writeToFile:request atomically:YES])return 1;
       int count=0;
       while([fm fileExistsAtPath:request]){
          if(++count>2500){[fm removeItemAtPath:request error:nil];return 2;}
          usleep(1800);
       }
       [timing addObject:@(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)*1e-9)];
       NSString *file=[out stringByAppendingPathComponent:[NSString stringWithFormat:@"frame%04d.jpg",i]];
       if(![fm moveItemAtPath:ready toPath:file error:nil])return 3;
    }
    double seconds=[timing.lastObject doubleValue]-[timing.firstObject doubleValue];
    printf("Saved %d acknowledgments in %.3f s (%.2f fps)\n",n,seconds,(n-1)/seconds);
    [[NSJSONSerialization dataWithJSONObject:timing options:0 error:nil] writeToFile:[out stringByAppendingPathComponent:@"times.json"] atomically:YES];
  }
}
