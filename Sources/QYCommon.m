#import "QYCommon.h"
#import <stdarg.h>
#import <stdio.h>
#import <string.h>
#import <unistd.h>
#import <fcntl.h>
#import <signal.h>
#import <execinfo.h>
#import <sys/stat.h>
#import <sys/time.h>
#import <time.h>

static NSLock *gQYLogLock = nil;
static NSString *gQYLogDir = nil;
static NSString *gQYLogPath = nil;
static NSString *gQYCrashPath = nil;
static char gQYCrashPathC[1024];
static volatile sig_atomic_t gQYInCrashHandler = 0;

static void QYEnsureLogPaths(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        gQYLogLock = [[NSLock alloc] init];
        NSArray *dirs = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES);
        NSString *base = dirs.firstObject ?: NSTemporaryDirectory();
        gQYLogDir = [base stringByAppendingPathComponent:@"QingyunCamLocal"];
        [[NSFileManager defaultManager] createDirectoryAtPath:gQYLogDir withIntermediateDirectories:YES attributes:nil error:nil];
        gQYLogPath = [gQYLogDir stringByAppendingPathComponent:@"qingyun.log"];
        gQYCrashPath = [gQYLogDir stringByAppendingPathComponent:@"crash.log"];
        const char *p = gQYCrashPath.fileSystemRepresentation;
        if (p) {
            strncpy(gQYCrashPathC, p, sizeof(gQYCrashPathC) - 1);
            gQYCrashPathC[sizeof(gQYCrashPathC) - 1] = '\0';
        }
    });
}

static void QYAppendLineToFile(NSString *path, NSString *line) {
    if (!path || line.length == 0) return;
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
    if (attrs && [attrs fileSize] > 700 * 1024) {
        NSString *old = [path stringByAppendingString:@".old"];
        [fm removeItemAtPath:old error:nil];
        [fm moveItemAtPath:path toPath:old error:nil];
    }
    if (![fm fileExistsAtPath:path]) {
        [data writeToFile:path atomically:NO];
        return;
    }
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!fh) return;
    @try {
        [fh seekToEndOfFile];
        [fh writeData:data];
    } @catch (__unused NSException *e) {
    }
    [fh closeFile];
}

static NSString *QYTimestampString(void) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    struct tm tmBuf;
    localtime_r(&tv.tv_sec, &tmBuf);
    char buf[64];
    snprintf(buf, sizeof(buf), "%02d-%02d %02d:%02d:%02d.%03d",
             tmBuf.tm_mon + 1, tmBuf.tm_mday, tmBuf.tm_hour, tmBuf.tm_min, tmBuf.tm_sec,
             (int)(tv.tv_usec / 1000));
    return [NSString stringWithUTF8String:buf];
}

void QYLog(NSString *fmt, ...) {
    @autoreleasepool {
        va_list args;
        va_start(args, fmt);
        NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:args];
        va_end(args);
        NSLog(@"[QingyunCam] %@", msg);
        QYEnsureLogPaths();
        NSString *line = [NSString stringWithFormat:@"[%@] %@\n", QYTimestampString(), msg];
        [gQYLogLock lock];
        QYAppendLineToFile(gQYLogPath, line);
        [gQYLogLock unlock];
    }
}

static NSString *QYTailOfFile(NSString *path, NSUInteger maxChars) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data || data.length == 0) return @"";
    if (data.length > maxChars * 3) {
        data = [data subdataWithRange:NSMakeRange(data.length - maxChars * 3, maxChars * 3)];
    }
    NSString *s = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!s) s = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
    if (s.length > maxChars) s = [s substringFromIndex:s.length - maxChars];
    return s ?: @"";
}

NSString *QYLogText(void) {
    QYEnsureLogPaths();
    [gQYLogLock lock];
    NSString *log = QYTailOfFile(gQYLogPath, 9000);
    NSString *crash = QYTailOfFile(gQYCrashPath, 9000);
    [gQYLogLock unlock];
    NSMutableString *out = [NSMutableString string];
    if (crash.length) {
        [out appendString:@"===== 上次崩溃日志 =====\n"];
        [out appendString:crash];
        [out appendString:@"\n"];
    }
    if (log.length) {
        [out appendString:@"===== 运行日志（最近）=====\n"];
        [out appendString:log];
    }
    if (out.length == 0) return @"暂无日志";
    return out;
}

static void QYWriteCrashText(NSString *text) {
    QYEnsureLogPaths();
    if (!gQYCrashPath) return;
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) return;
    // Keep crash file bounded by rotating.
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:gQYCrashPath error:nil];
    if (attrs && [attrs fileSize] > 200 * 1024) {
        [[NSFileManager defaultManager] removeItemAtPath:gQYCrashPath error:nil];
    }
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:gQYCrashPath];
    if (!fh) {
        [data writeToFile:gQYCrashPath atomically:NO];
        return;
    }
    @try {
        [fh seekToEndOfFile];
        [fh writeData:data];
    } @catch (__unused NSException *e) {
    }
    [fh closeFile];
}

static void QYExceptionHandler(NSException *exception) {
    @try {
        NSMutableString *s = [NSMutableString string];
        [s appendFormat:@"[%@] UNCAUGHT EXCEPTION: %@\nREASON: %@\n", QYTimestampString(), exception.name, exception.reason];
        [s appendString:@"CALL STACK:\n"];
        for (NSString *line in exception.callStackSymbols) {
            [s appendString:line];
            [s appendString:@"\n"];
        }
        [s appendString:@"\n"];
        QYWriteCrashText(s);
    } @catch (__unused NSException *e) {
    }
}

static void QYSignalHandler(int sig) {
    if (gQYInCrashHandler) {
        _exit(128 + sig);
    }
    gQYInCrashHandler = 1;
    int fd = -1;
    if (gQYCrashPathC[0]) {
        fd = open(gQYCrashPathC, O_WRONLY | O_CREAT | O_APPEND, 0644);
    }
    if (fd >= 0) {
        char head[160];
        int n = snprintf(head, sizeof(head), "[QingyunCam] FATAL SIGNAL %d\nBACKTRACE:\n", sig);
        if (n > 0) write(fd, head, (size_t)n);
        void *frames[64];
        int count = backtrace(frames, 64);
        if (count > 0) backtrace_symbols_fd(frames, count, fd);
        write(fd, "\n", 1);
        close(fd);
    }
    signal(sig, SIG_DFL);
    raise(sig);
    _exit(128 + sig);
}

void QYInstallCrashHandlers(void) {
    QYEnsureLogPaths();
    NSSetUncaughtExceptionHandler(&QYExceptionHandler);
    signal(SIGSEGV, QYSignalHandler);
    signal(SIGBUS, QYSignalHandler);
    signal(SIGABRT, QYSignalHandler);
    signal(SIGILL, QYSignalHandler);
    signal(SIGFPE, QYSignalHandler);
    signal(SIGTRAP, QYSignalHandler);
}
