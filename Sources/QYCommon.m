#import "QYCommon.h"
#import <stdarg.h>

void QYLog(NSString *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);
    NSLog(@"[QingyunCam] %@", msg);
}
