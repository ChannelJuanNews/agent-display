#import <Foundation/Foundation.h>
#import <CommonCrypto/CommonDigest.h>
#import <errno.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>

static inline NSData *digest(const void *bytes,NSUInteger length){
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes,(CC_LONG)length,hash);
    return [NSData dataWithBytes:hash length:sizeof hash];
}

// Check the beginning and old end of an append-only log. Keep only the hash.
static inline NSData *logFingerprint(int fd,off_t size){
    uint8_t bytes[8192];
    size_t first=MIN(size,4096),last=MIN(size-(off_t)first,4096);
    if(pread(fd,bytes,first,0)!=(ssize_t)first ||
       pread(fd,bytes+first,last,size-last)!=(ssize_t)last)return nil;
    return digest(bytes,first+last);
}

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
