#import <Foundation/Foundation.h>
#import <errno.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>

// Both scanners use owner-only, replaceable files under the app's cache folder.
static inline BOOL privateCacheDirectory(NSString *path) {
    struct stat st;
    return !lstat(path.fileSystemRepresentation,&st) && S_ISDIR(st.st_mode) &&
           st.st_uid==getuid() && !(st.st_mode&0077);
}

static inline NSData *readPrivateCache(NSString *path,NSUInteger limit) {
    if(!privateCacheDirectory(path.stringByDeletingLastPathComponent))return nil;
    int fd=open(path.fileSystemRepresentation,O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK);
    if(fd<0)return nil;
    struct stat st;
    NSMutableData *data=nil;
    if(!fstat(fd,&st) && S_ISREG(st.st_mode) && st.st_uid==getuid() &&
       !(st.st_mode&0077) && st.st_size>0 && (uint64_t)st.st_size<=limit){
        data=[NSMutableData dataWithLength:(NSUInteger)st.st_size];
        if(read(fd,data.mutableBytes,data.length)!=st.st_size)data=nil;
    }
    close(fd);
    return data;
}

static inline BOOL writePrivateCache(NSString *path,NSData *data,NSUInteger limit) {
    NSString *dir=path.stringByDeletingLastPathComponent;
    if(data)[NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES
        attributes:@{NSFilePosixPermissions:@0700} error:nil];
    if(!privateCacheDirectory(dir))return NO;
    if(!data)return !unlink(path.fileSystemRepresentation) || errno==ENOENT;
    if(!data.length || data.length>limit)return NO;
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
