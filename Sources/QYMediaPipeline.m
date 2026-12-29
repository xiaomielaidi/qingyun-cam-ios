#import "QYMediaPipeline.h"
#import "QYConfig.h"
#import <CoreImage/CoreImage.h>
#import <QuartzCore/QuartzCore.h>
#import <VideoToolbox/VideoToolbox.h>
#import <Accelerate/Accelerate.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <netinet/tcp.h>
#import <arpa/inet.h>
#import <unistd.h>
#import <errno.h>
#import <libkern/OSAtomic.h>
#include <string.h>
#include <math.h>
#include <sys/time.h>
#include <stdlib.h>
#import <mach/mach.h>
#import <os/proc.h>

static double QYAvailableMemoryMB(void) {
    if (@available(iOS 13.0, *)) {
        size_t avail = os_proc_available_memory();
        if (avail > 0) return (double)avail / (1024.0 * 1024.0);
    }
    return -1.0;
}

static double QYResidentMemoryMB(void) {
    mach_task_basic_info_data_t info;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count) == KERN_SUCCESS) {
        return (double)info.resident_size / (1024.0 * 1024.0);
    }
    return -1.0;
}

static double QYFootprintMB(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) == KERN_SUCCESS) {
        return (double)info.phys_footprint / (1024.0 * 1024.0);
    }
    return -1.0;
}

static BOOL QYCPUBlendPathEnabled(QYConfig *cfg) {
    if (cfg.mirror) return NO;
    if (((cfg.rotation % 360) + 360) % 360 != 0) return NO;
    if ([cfg.transport isEqualToString:@"local"] && cfg.localDisplayMode == 0) return NO;
    return YES;
}

static BOOL QYScaleBGRA(CVPixelBufferRef src, CVPixelBufferRef dst) {
    if (!src || !dst) return NO;
    if (CVPixelBufferGetPixelFormatType(src) != kCVPixelFormatType_32BGRA) return NO;
    if (CVPixelBufferGetPixelFormatType(dst) != kCVPixelFormatType_32BGRA) return NO;
    CVPixelBufferLockBaseAddress(src, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferLockBaseAddress(dst, 0);
    vImage_Buffer inBuf;
    inBuf.data = CVPixelBufferGetBaseAddress(src);
    inBuf.height = CVPixelBufferGetHeight(src);
    inBuf.width = CVPixelBufferGetWidth(src);
    inBuf.rowBytes = CVPixelBufferGetBytesPerRow(src);
    vImage_Buffer outBuf;
    outBuf.data = CVPixelBufferGetBaseAddress(dst);
    outBuf.height = CVPixelBufferGetHeight(dst);
    outBuf.width = CVPixelBufferGetWidth(dst);
    outBuf.rowBytes = CVPixelBufferGetBytesPerRow(dst);
    vImage_Error err = vImageScale_ARGB8888(&inBuf, &outBuf, NULL, kvImageNoFlags);
    CVPixelBufferUnlockBaseAddress(src, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferUnlockBaseAddress(dst, 0);
    return (err == kvImageNoError);
}

static inline uint8_t QYClampByte(double v) {
    if (v < 0.0) return 0;
    if (v > 255.0) return 255;
    return (uint8_t)lrint(v);
}

static void QYRGBToYUVFullRange(uint8_t r, uint8_t g, uint8_t b,
                                uint8_t *py, uint8_t *pu, uint8_t *pv) {
    double R = (double)r / 255.0;
    double G = (double)g / 255.0;
    double B = (double)b / 255.0;
    double Y = 0.2126 * R + 0.7152 * G + 0.0722 * B;
    double U = (B - Y) / 1.8556 + 0.5;
    double V = (R - Y) / 1.5748 + 0.5;
    *py = QYClampByte(Y * 255.0);
    *pu = QYClampByte(U * 255.0);
    *pv = QYClampByte(V * 255.0);
}

static BOOL QYBlendBGRAInto420f(CVPixelBufferRef obsBGRA, CVPixelBufferRef camYUV,
                                CVPixelBufferRef dstYUV, double opacity) {
    if (!obsBGRA || !camYUV || !dstYUV) return NO;
    if (CVPixelBufferGetPixelFormatType(obsBGRA) != kCVPixelFormatType_32BGRA) return NO;
    size_t w = CVPixelBufferGetWidth(dstYUV);
    size_t h = CVPixelBufferGetHeight(dstYUV);
    if (w == 0 || h == 0) return NO;
    if (CVPixelBufferGetPlaneCount(camYUV) < 3 || CVPixelBufferGetPlaneCount(dstYUV) < 3) return NO;

    CVPixelBufferLockBaseAddress(obsBGRA, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferLockBaseAddress(camYUV, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferLockBaseAddress(dstYUV, 0);

    const uint8_t *ob = (const uint8_t *)CVPixelBufferGetBaseAddress(obsBGRA);
    size_t obRow = CVPixelBufferGetBytesPerRow(obsBGRA);

    const uint8_t *camY = (const uint8_t *)CVPixelBufferGetBaseAddressOfPlane(camYUV, 0);
    size_t camYRow = CVPixelBufferGetBytesPerRowOfPlane(camYUV, 0);
    const uint8_t *camCb = (const uint8_t *)CVPixelBufferGetBaseAddressOfPlane(camYUV, 1);
    size_t camCbRow = CVPixelBufferGetBytesPerRowOfPlane(camYUV, 1);
    const uint8_t *camCr = (const uint8_t *)CVPixelBufferGetBaseAddressOfPlane(camYUV, 2);
    size_t camCrRow = CVPixelBufferGetBytesPerRowOfPlane(camYUV, 2);

    uint8_t *dstY = (uint8_t *)CVPixelBufferGetBaseAddressOfPlane(dstYUV, 0);
    size_t dstYRow = CVPixelBufferGetBytesPerRowOfPlane(dstYUV, 0);
    uint8_t *dstCb = (uint8_t *)CVPixelBufferGetBaseAddressOfPlane(dstYUV, 1);
    size_t dstCbRow = CVPixelBufferGetBytesPerRowOfPlane(dstYUV, 1);
    uint8_t *dstCr = (uint8_t *)CVPixelBufferGetBaseAddressOfPlane(dstYUV, 2);
    size_t dstCrRow = CVPixelBufferGetBytesPerRowOfPlane(dstYUV, 2);

    if (!ob || !camY || !camCb || !camCr || !dstY || !dstCb || !dstCr) {
        CVPixelBufferUnlockBaseAddress(obsBGRA, kCVPixelBufferLock_ReadOnly);
        CVPixelBufferUnlockBaseAddress(camYUV, kCVPixelBufferLock_ReadOnly);
        CVPixelBufferUnlockBaseAddress(dstYUV, 0);
        return NO;
    }
    double op = MAX(0.0, MIN(1.0, opacity));
    double inv = 1.0 - op;

    for (size_t y = 0; y < h; y++) {
        const uint8_t *obRowPtr = ob + y * obRow;
        uint8_t *dstYRowPtr = dstY + y * dstYRow;
        for (size_t x = 0; x < w; x++) {
            uint8_t b = obRowPtr[x * 4 + 0];
            uint8_t g = obRowPtr[x * 4 + 1];
            uint8_t r = obRowPtr[x * 4 + 2];
            uint8_t oy, ou, ov;
            QYRGBToYUVFullRange(r, g, b, &oy, &ou, &ov);
            uint8_t cy = camY[y * camYRow + x];
            dstYRowPtr[x] = QYClampByte((double)oy * op + (double)cy * inv);
            if ((x & 1) == 0 && (y & 1) == 0) {
                size_t cx = x >> 1, cy2 = y >> 1;
                uint8_t cu = camCb[cy2 * camCbRow + cx];
                uint8_t cv = camCr[cy2 * camCrRow + cx];
                dstCb[cy2 * dstCbRow + cx] = QYClampByte((double)ou * op + (double)cu * inv);
                dstCr[cy2 * dstCrRow + cx] = QYClampByte((double)ov * op + (double)cv * inv);
            }
        }
    }
    CVPixelBufferUnlockBaseAddress(obsBGRA, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferUnlockBaseAddress(camYUV, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferUnlockBaseAddress(dstYUV, 0);
    return YES;
}

static BOOL QYCopy420fPlanes(CVPixelBufferRef src, CVPixelBufferRef dst) {
    if (!src || !dst) return NO;
    if (CVPixelBufferGetPlaneCount(src) < 3 || CVPixelBufferGetPlaneCount(dst) < 3) return NO;
    if (CVPixelBufferGetWidth(src) != CVPixelBufferGetWidth(dst) ||
        CVPixelBufferGetHeight(src) != CVPixelBufferGetHeight(dst)) return NO;
    CVPixelBufferLockBaseAddress(src, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferLockBaseAddress(dst, 0);
    for (size_t p = 0; p < 3; p++) {
        size_t sRow = CVPixelBufferGetBytesPerRowOfPlane(src, p);
        size_t dRow = CVPixelBufferGetBytesPerRowOfPlane(dst, p);
        size_t h = CVPixelBufferGetHeightOfPlane(src, p);
        const uint8_t *s = (const uint8_t *)CVPixelBufferGetBaseAddressOfPlane(src, p);
        uint8_t *d = (uint8_t *)CVPixelBufferGetBaseAddressOfPlane(dst, p);
        if (!s || !d) { continue; }
        size_t row = MIN(sRow, dRow);
        for (size_t y = 0; y < h; y++) {
            memcpy(d + y * dRow, s + y * sRow, row);
        }
    }
    CVPixelBufferUnlockBaseAddress(src, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferUnlockBaseAddress(dst, 0);
    return YES;
}

#pragma mark - Helpers

static CFStringRef QYCopyPixelBufferPoolKey(uint32_t format, size_t width, size_t height) {
    return (__bridge CFStringRef)[NSString stringWithFormat:@"%u_%zu_%zu", format, width, height];
}

#pragma mark - QYMediaPipeline

@interface QYMediaPipeline () {
    NSLock *_lock;
    CVPixelBufferRef _latestVideo;
    CFAbsoluteTime _lastVideoTime;
    NSUInteger _videoFrameCounter;

    NSMutableData *_audioBuffer;
    double _audioRemainder;
    CFAbsoluteTime _lastAudioTime;
    NSUInteger _audioBytesReceived;

    NSMutableDictionary *_poolCache;
    CIContext *_ciContext;
    CGColorSpaceRef _rgbColorSpace;
    NSTimeInterval _periodicEpoch;
    NSInteger _lastPeriodicInterval;
    BOOL _wasPeriodicEnabled;
    VTPixelTransferSessionRef _pixelTransferSession;
    BOOL _loggedFirstVideoReplace;
    BOOL _loggedFirstVideoConvert;
    BOOL _loggedFirstAudioReplace;
    BOOL _loggedFirstAudioFormat;
    BOOL _loggedTransferFail;
    QYAudioSyncMode _audioSyncMode;
    BOOL _audioPlayoutPrimed;
    BOOL _loggedAudioPrimed;
    BOOL _loggedAudioUnderflow;
    NSUInteger _audioUnderflows;
    NSUInteger _audioEmergencyTrims;
    double _audioLANLockedDelay;
    BOOL _audioLANCalibrated;
    CFAbsoluteTime _lastAudioSyncLogTime;
    double _audioLastRate;
    double _audioLastBufferedMs;
    double _audioLastTargetMs;

    NSData *_localPCMData;
    double _localPCMStartPTS;
    BOOL _localPCMHasAudio;
    BOOL _localLoop;
    BOOL _localClockValid;
    double _localClockPTS;
    double _localClockHostTime;
    double _localClockRate;
    NSUInteger _localClockGeneration;
    double _localLastMediaTime;
    float _localLastOutput;
    float _localFadeFrom;
    NSUInteger _localFadeRemaining;
    NSUInteger _localFadeTotal;
    BOOL _loggedLocalSync;

    dispatch_queue_t _videoPrepareQueue;
    BOOL _videoPreparing;
    BOOL _videoPreparePending;
    CVPixelBufferRef _preparedSource;
    uint64_t _latestVideoSerial;
    uint64_t _preparedSourceSerial;
    size_t _targetWidth;
    size_t _targetHeight;
    uint32_t _targetPixelFormat;
    NSUInteger _videoPoolPressureSkips;
    NSUInteger _videoConversionSkips;

    dispatch_queue_t _blendQueue;
    BOOL _blendBusy;
    BOOL _blendPending;
    CVPixelBufferRef _pendingBlendCamera;
    CVPixelBufferRef _blendedFrame;
    CVPixelBufferRef _blendedYUV;
    uint64_t _pendingBlendSerial;
    NSUInteger _blendFrames;
    NSUInteger _blendSkips;
    NSUInteger _cpuBlendCount;
    NSUInteger _cpuBlendFailures;
    NSLock *_ciContextLock;
    CFAbsoluteTime _lastRecycleTime;
    NSUInteger _recycleCount;
}
- (CVPixelBufferRef)copyLatestVideoBuffer CF_RETURNS_RETAINED;
- (CVPixelBufferRef)copyPixelBufferForFormat:(uint32_t)format width:(size_t)width height:(size_t)height CF_RETURNS_RETAINED;
- (void)scheduleVideoPrepare;
- (void)prepareVideoFrame;
- (void)scheduleBlend;
- (void)processBlendFrames;
@end

static NSData *QYStripH264StartCode(NSData *data) {
    if (!data || data.length == 0) return data;
    const uint8_t *b = data.bytes;
    NSUInteger off = 0;
    if (data.length >= 4 && b[0] == 0 && b[1] == 0 && b[2] == 0 && b[3] == 1) off = 4;
    else if (data.length >= 3 && b[0] == 0 && b[1] == 0 && b[2] == 1) off = 3;
    if (off == 0) return data;
    return [data subdataWithRange:NSMakeRange(off, data.length - off)];
}

static void QYCopySampleAttachments(CMSampleBufferRef original, CMSampleBufferRef outBuffer) {
    if (!original || !outBuffer) return;
    CFArrayRef srcArr = CMSampleBufferGetSampleAttachmentsArray(original, false);
    if (!srcArr || CFArrayGetCount(srcArr) == 0) return;
    CFArrayRef dstArr = CMSampleBufferGetSampleAttachmentsArray(outBuffer, true);
    if (!dstArr || CFArrayGetCount(dstArr) == 0) return;
    CFDictionaryRef src = (CFDictionaryRef)CFArrayGetValueAtIndex(srcArr, 0);
    CFMutableDictionaryRef dst = (CFMutableDictionaryRef)CFArrayGetValueAtIndex(dstArr, 0);
    if (!src || !dst) return;
    CFIndex n = CFDictionaryGetCount(src);
    if (n <= 0) return;
    const void **keys = (const void **)calloc((size_t)n, sizeof(void *));
    const void **vals = (const void **)calloc((size_t)n, sizeof(void *));
    if (!keys || !vals) {
        if (keys) free(keys);
        if (vals) free(vals);
        return;
    }
    CFDictionaryGetKeysAndValues(src, keys, vals);
    for (CFIndex i = 0; i < n; i++) {
        CFDictionarySetValue(dst, keys[i], vals[i]);
    }
    free(keys);
    free(vals);
}

@implementation QYMediaPipeline

+ (instancetype)shared {
    static QYMediaPipeline *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[QYMediaPipeline alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _lock = [[NSLock alloc] init];
        _audioBuffer = [NSMutableData data];
        _audioSyncMode = QYAudioSyncModeUSB;
        _audioLANLockedDelay = 1.0;
        _audioLastRate = 1.0;
        _localLastMediaTime = NAN;
        _videoPrepareQueue = dispatch_queue_create("com.qingfeng.video.prepare", DISPATCH_QUEUE_SERIAL);
        _blendQueue = dispatch_queue_create("com.qingfeng.video.blend", DISPATCH_QUEUE_SERIAL);
        _poolCache = [NSMutableDictionary dictionary];
        // Disable CoreImage color management to avoid double gamma/range conversion
        // (source HLS/USB frames are already display-referred BGRA).
        _ciContextLock = [[NSLock alloc] init];
        _ciContext = [CIContext contextWithOptions:@{
            kCIContextWorkingColorSpace : [NSNull null],
            kCIContextCacheIntermediates : @NO,
            kCIContextUseSoftwareRenderer : @YES,
        }];
        _rgbColorSpace = CGColorSpaceCreateDeviceRGB();
    }
    return self;
}

- (void)dealloc {
    if (_latestVideo) CVPixelBufferRelease(_latestVideo);
    if (_preparedSource) CVPixelBufferRelease(_preparedSource);
    if (_pendingBlendCamera) CVPixelBufferRelease(_pendingBlendCamera);
    if (_blendedFrame) CVPixelBufferRelease(_blendedFrame);
    if (_blendedYUV) CVPixelBufferRelease(_blendedYUV);
    if (_rgbColorSpace) CGColorSpaceRelease(_rgbColorSpace);
    if (_pixelTransferSession) CFRelease(_pixelTransferSession);
}

- (void)setLatestVideoPixelBuffer:(CVPixelBufferRef)pixelBuffer {
    if (!pixelBuffer) return;
    CVPixelBufferRetain(pixelBuffer);
    [_lock lock];
    if (_latestVideo) CVPixelBufferRelease(_latestVideo);
    _latestVideo = pixelBuffer;
    _lastVideoTime = CFAbsoluteTimeGetCurrent();
    _videoFrameCounter++;
    _latestVideoSerial++;
    [_lock unlock];
    [self scheduleVideoPrepare];
}

- (void)resetVideo {
    [_lock lock];
    if (_latestVideo) { CVPixelBufferRelease(_latestVideo); _latestVideo = NULL; }
    if (_preparedSource) { CVPixelBufferRelease(_preparedSource); _preparedSource = NULL; }
    if (_pendingBlendCamera) { CVPixelBufferRelease(_pendingBlendCamera); _pendingBlendCamera = NULL; }
    if (_blendedFrame) { CVPixelBufferRelease(_blendedFrame); _blendedFrame = NULL; }
    if (_blendedYUV) { CVPixelBufferRelease(_blendedYUV); _blendedYUV = NULL; }
    _lastVideoTime = 0;
    _preparedSourceSerial = 0;
    _latestVideoSerial++;
    _blendPending = NO;
    [_lock unlock];
}

- (void)recycleVideoResources {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    [_lock lock];
    if (now - _lastRecycleTime < 5.0) {
        [_lock unlock];
        return;
    }
    _lastRecycleTime = now;
    [_lock unlock];
    [_ciContextLock lock];
    _ciContext = [CIContext contextWithOptions:@{
        kCIContextWorkingColorSpace : [NSNull null],
        kCIContextCacheIntermediates : @NO,
        kCIContextUseSoftwareRenderer : @YES,
    }];
    [_ciContextLock unlock];
    [_lock lock];
    _poolCache = [NSMutableDictionary dictionary];
    [_lock unlock];
    _recycleCount++;
    QYLog(@"video resources recycled #%lu rss=%.1fMB avail=%.1fMB", (unsigned long)_recycleCount, QYResidentMemoryMB(), QYAvailableMemoryMB());
}

- (void)handleMemoryWarning {
    QYLog(@"memory warning: recycling caches rss=%.1fMB avail=%.1fMB", QYResidentMemoryMB(), QYAvailableMemoryMB());
    [self recycleVideoResources];
}

- (BOOL)videoReady {
    [_lock lock];
    BOOL ready = (_latestVideo != NULL) && (CFAbsoluteTimeGetCurrent() - _lastVideoTime < 3.0);
    [_lock unlock];
    return ready;
}

- (NSString *)videoInfoString {
    [_lock lock];
    size_t w = _latestVideo ? CVPixelBufferGetWidth(_latestVideo) : 0;
    size_t h = _latestVideo ? CVPixelBufferGetHeight(_latestVideo) : 0;
    double age = _lastVideoTime > 0 ? CFAbsoluteTimeGetCurrent() - _lastVideoTime : -1;
    NSUInteger frames = _videoFrameCounter;
    [_lock unlock];
    if (w == 0) return @"无画面";
    return [NSString stringWithFormat:@"%zux%zu 共%lu帧 (%.1fs前)", w, h, (unsigned long)frames, age];
}

- (double)qyAudioTargetDelaySeconds {
    if (_audioSyncMode == QYAudioSyncModeUSB) return 0.2;
    if (_audioSyncMode == QYAudioSyncModeLAN) {
        double d = _audioLANLockedDelay;
        if (d < 0.12) d = 0.12;
        if (d > 15.0) d = 15.0;
        return d;
    }
    return 0.2;
}

- (void)setAudioSyncMode:(QYAudioSyncMode)mode {
    if (mode != QYAudioSyncModeUSB && mode != QYAudioSyncModeLocal && mode != QYAudioSyncModeLAN) {
        mode = QYAudioSyncModeUSB;
    }
    [_lock lock];
    if (_audioSyncMode != mode) {
        _audioSyncMode = mode;
        _audioPlayoutPrimed = NO;
        _audioRemainder = 0;
        _loggedAudioPrimed = NO;
        _loggedAudioUnderflow = NO;
        QYLog(@"audio sync mode=%ld target=%.0fms", (long)_audioSyncMode, [self qyAudioTargetDelaySeconds] * 1000.0);
    }
    [_lock unlock];
}

- (void)setLANAudioTargetDelay:(double)seconds {
    if (!isfinite(seconds)) return;
    if (seconds < 0.12) seconds = 0.12;
    if (seconds > 15.0) seconds = 15.0;
    [_lock lock];
    double diff = fabs(seconds - _audioLANLockedDelay);
    _audioLANLockedDelay = seconds;
    _audioLANCalibrated = YES;
    if (diff > 0.1) {
        _audioPlayoutPrimed = NO;
        NSUInteger bufferedFrames = _audioBuffer.length / sizeof(int16_t);
        NSUInteger targetFrames = (NSUInteger)(seconds * (double)QY_SOURCE_SAMPLE_RATE);
        if (bufferedFrames > targetFrames) {
            NSUInteger dropBytes = (bufferedFrames - targetFrames) * sizeof(int16_t);
            if (dropBytes > _audioBuffer.length) dropBytes = _audioBuffer.length;
            [_audioBuffer replaceBytesInRange:NSMakeRange(0, dropBytes) withBytes:NULL length:0];
        }
        QYLog(@"LAN audio target delay set: %.3fs", seconds);
    }
    [_lock unlock];
}

- (void)setLocalAudioPCMData:(NSData *)pcm startPTS:(double)startPTS loops:(BOOL)loops {
    NSData *copy = pcm.length >= 2 ? [pcm copy] : nil;
    if (copy.length & 1) copy = [copy subdataWithRange:NSMakeRange(0, copy.length & ~(NSUInteger)1)];
    [_lock lock];
    _localPCMData = copy;
    _localPCMHasAudio = (copy.length >= 2);
    _localPCMStartPTS = isfinite(startPTS) ? startPTS : 0.0;
    _localLoop = loops;
    _audioSyncMode = QYAudioSyncModeLocal;
    _localLastMediaTime = NAN;
    _localFadeRemaining = 0;
    _localFadeTotal = 0;
    _localLastOutput = 0.0f;
    _localFadeFrom = 0.0f;
    _loggedLocalSync = NO;
    [_lock unlock];
    QYLog(@"local audio PCM loaded: %lu bytes startPTS=%.3f loops=%d", (unsigned long)copy.length, _localPCMStartPTS, loops ? 1 : 0);
}

- (void)setLocalVideoClockPTS:(double)pts hostTime:(double)hostTime rate:(double)rate generation:(NSUInteger)generation {
    if (!isfinite(pts) || !isfinite(hostTime) || !isfinite(rate)) return;
    [_lock lock];
    _localClockPTS = pts;
    _localClockHostTime = hostTime;
    _localClockRate = rate;
    _localClockGeneration = generation;
    _localClockValid = YES;
    if (_audioSyncMode != QYAudioSyncModeLocal) {
        _audioSyncMode = QYAudioSyncModeLocal;
    }
    [_lock unlock];
}

- (void)appendAudioPCM:(NSData *)pcm {
    if (pcm.length == 0) return;
    NSUInteger usable = pcm.length & ~(NSUInteger)1;
    if (usable == 0) return;
    [_lock lock];
    if (_audioSyncMode == 0) _audioSyncMode = QYAudioSyncModeUSB;
    [_audioBuffer appendData:(usable == pcm.length ? pcm : [pcm subdataWithRange:NSMakeRange(0, usable)])];
    _lastAudioTime = CFAbsoluteTimeGetCurrent();
    _audioBytesReceived += usable;
    const NSUInteger maxBytes = (NSUInteger)(20.0 * (double)QY_SOURCE_SAMPLE_RATE * sizeof(int16_t));
    if (_audioBuffer.length > maxBytes) {
        NSUInteger drop = _audioBuffer.length - maxBytes;
        drop &= ~(NSUInteger)1;
        if (drop > 0) [_audioBuffer replaceBytesInRange:NSMakeRange(0, drop) withBytes:NULL length:0];
    }
    [_lock unlock];
    [[QYAudioMonitor shared] appendPCM:(usable == pcm.length ? pcm : [pcm subdataWithRange:NSMakeRange(0, usable)])];
}

- (void)resetAudio {
    [_lock lock];
    [_audioBuffer setLength:0];
    _audioPlayoutPrimed = NO;
    _loggedAudioPrimed = NO;
    _loggedAudioUnderflow = NO;
    _audioUnderflows = 0;
    _audioEmergencyTrims = 0;
    _audioRemainder = 0;
    _lastAudioTime = 0;
    _audioBytesReceived = 0;
    _audioLastRate = 1.0;
    _audioLastBufferedMs = 0;
    _audioLastTargetMs = 0;
    _localPCMData = nil;
    _localPCMHasAudio = NO;
    _localPCMStartPTS = 0;
    _localClockValid = NO;
    _localClockPTS = 0;
    _localClockHostTime = 0;
    _localClockRate = 0;
    _localClockGeneration = 0;
    _localLastMediaTime = NAN;
    _localLastOutput = 0.0f;
    _localFadeFrom = 0.0f;
    _localFadeRemaining = 0;
    _localFadeTotal = 0;
    _loggedLocalSync = NO;
    [_lock unlock];
}

- (BOOL)audioReady {
    [_lock lock];
    BOOL ready;
    if (_audioSyncMode == QYAudioSyncModeLocal) {
        ready = _localPCMHasAudio && _localClockValid;
    } else {
        ready = (_audioBytesReceived > 0) && (CFAbsoluteTimeGetCurrent() - _lastAudioTime < 3.0);
    }
    [_lock unlock];
    return ready;
}

- (BOOL)qyRenderLocalFloatFrames:(NSUInteger)frames sampleRate:(double)sampleRate into:(float *)out {
    [_lock lock];
    if (!_localPCMHasAudio || !_localClockValid || !_localPCMData) {
        [_lock unlock];
        return YES;
    }
    NSData *pcm = _localPCMData;
    const int16_t *samples = (const int16_t *)pcm.bytes;
    NSUInteger totalFrames = pcm.length / sizeof(int16_t);
    if (totalFrames < 2) {
        [_lock unlock];
        return YES;
    }
    double now = CFAbsoluteTimeGetCurrent();
    double clockPTS = _localClockPTS;
    double clockHost = _localClockHostTime;
    double clockRate = _localClockRate;
    double startPTS = _localPCMStartPTS;
    BOOL loops = _localLoop;
    if (clockRate <= 0.0001) {
        _localLastMediaTime = NAN;
        _localLastOutput = 0.0f;
        _localFadeRemaining = 0;
        _localFadeTotal = 0;
        [_lock unlock];
        return YES;
    }
    if (now - clockHost > 3.0) {
        [_lock unlock];
        return YES;
    }
    double mediaNow = clockPTS + (now - clockHost) * clockRate;
    NSUInteger fadeTotal = (NSUInteger)MAX(1.0, lround(sampleRate * 0.003));
    if (!isfinite(_localLastMediaTime) || fabs(mediaNow - _localLastMediaTime) > 0.1) {
        _localFadeFrom = _localLastOutput;
        _localFadeRemaining = fadeTotal;
        _localFadeTotal = fadeTotal;
    }
    NSUInteger fadeRemain = _localFadeRemaining;
    NSUInteger fadeDenom = _localFadeTotal ? _localFadeTotal : 1;
    float fadeFrom = _localFadeFrom;
    double total = (double)totalFrames;
    double stepMedia = clockRate / sampleRate;
    double media = mediaNow;
    for (NSUInteger i = 0; i < frames; i++) {
        double pos = (media - startPTS) * (double)QY_SOURCE_SAMPLE_RATE;
        double s = 0.0;
        if (loops) {
            pos = fmod(pos, total);
            if (pos < 0.0) pos += total;
            NSUInteger idx = (NSUInteger)floor(pos);
            double frac = pos - (double)idx;
            NSUInteger idx1 = (idx + 1) % totalFrames;
            double a = (double)samples[idx];
            double b = (double)samples[idx1];
            s = (a + (b - a) * frac) / 32768.0;
        } else if (pos >= 0.0 && pos < total - 1.0) {
            NSUInteger idx = (NSUInteger)floor(pos);
            double frac = pos - (double)idx;
            double a = (double)samples[idx];
            double b = (double)samples[idx + 1];
            s = (a + (b - a) * frac) / 32768.0;
        }
        if (fadeRemain > 0) {
            double t = (double)fadeRemain / (double)fadeDenom;
            double blended = s * (1.0 - t) + (double)fadeFrom * t;
            s = blended;
            fadeRemain--;
        }
        out[i] = (float)s;
        media += stepMedia;
    }
    _localLastMediaTime = media;
    _localLastOutput = out[frames - 1];
    _localFadeRemaining = fadeRemain;
    if (fadeRemain == 0) _localFadeFrom = _localLastOutput;
    if (!_loggedLocalSync) {
        _loggedLocalSync = YES;
        QYLog(@"local audio sync active: clockPTS=%.3f hostNow=%.3f rate=%.2f pcmFrames=%lu", clockPTS, clockHost, clockRate, (unsigned long)totalFrames);
    }
    [_lock unlock];
    return YES;
}

- (BOOL)renderOBSFloatFrames:(NSUInteger)frames sampleRate:(double)sampleRate into:(float *)out {
    if (frames == 0 || !out || sampleRate < 8000.0 || sampleRate > 192000.0) return NO;
    memset(out, 0, frames * sizeof(float));
    if (_audioSyncMode == QYAudioSyncModeLocal) {
        return [self qyRenderLocalFloatFrames:frames sampleRate:sampleRate into:out];
    }
    [_lock lock];
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (_audioBytesReceived == 0 || _lastAudioTime <= 0 || (now - _lastAudioTime > 3.0)) {
        [_lock unlock];
        return NO;
    }
    if (_audioSyncMode == 0) _audioSyncMode = QYAudioSyncModeUSB;
    double targetSeconds = [self qyAudioTargetDelaySeconds];
    if (targetSeconds < 0.12) targetSeconds = 0.12;
    if (targetSeconds > 15.0) targetSeconds = 15.0;
    NSUInteger targetFrames = (NSUInteger)llround(targetSeconds * (double)QY_SOURCE_SAMPLE_RATE);
    if (targetFrames == 0) targetFrames = 1;
    double bufferedFrames = (double)(_audioBuffer.length / sizeof(int16_t));
    if (bufferedFrames > (double)targetFrames + 0.5 * (double)QY_SOURCE_SAMPLE_RATE) {
        NSUInteger dropFrames = (NSUInteger)(bufferedFrames - (double)targetFrames);
        NSUInteger dropBytes = dropFrames * sizeof(int16_t);
        if (dropBytes > _audioBuffer.length) dropBytes = _audioBuffer.length;
        [_audioBuffer replaceBytesInRange:NSMakeRange(0, dropBytes) withBytes:NULL length:0];
        bufferedFrames = (double)(_audioBuffer.length / sizeof(int16_t));
        _audioEmergencyTrims++;
    }
    double ratio = ((double)bufferedFrames - (double)targetFrames) / (double)targetFrames;
    if (ratio < -1.0) ratio = -1.0;
    double rate = 1.0 + ratio * 0.0025;
    if (rate > 1.005) rate = 1.005;
    if (rate < 0.995) rate = 0.995;
    double step = ((double)QY_SOURCE_SAMPLE_RATE / sampleRate) * rate;
    _audioLastRate = rate;
    _audioLastBufferedMs = bufferedFrames * 1000.0 / (double)QY_SOURCE_SAMPLE_RATE;
    _audioLastTargetMs = targetSeconds * 1000.0;
    if (bufferedFrames < (double)targetFrames && !_audioPlayoutPrimed) {
        _audioUnderflows++;
        if (!_loggedAudioUnderflow) {
            _loggedAudioUnderflow = YES;
            QYLog(@"audio sync wait prefill: mode=%ld buffered=%.0fms target=%.0fms", (long)_audioSyncMode, _audioLastBufferedMs, _audioLastTargetMs);
        }
        [_lock unlock];
        return YES;
    }
    if (!_audioPlayoutPrimed) {
        _audioPlayoutPrimed = YES;
    }
    if (!_loggedAudioPrimed) {
        _loggedAudioPrimed = YES;
        QYLog(@"audio sync primed: mode=%ld buffered=%.0fms target=%.0fms rate=%.4f", (long)_audioSyncMode, _audioLastBufferedMs, _audioLastTargetMs, rate);
    }
    double oldRemainder = _audioRemainder;
    double total = oldRemainder + (double)frames * step;
    NSUInteger consumedFrames = (NSUInteger)floor(total);
    NSUInteger needFrames = consumedFrames + 2;
    if ((NSUInteger)bufferedFrames < needFrames) {
        _audioUnderflows++;
        _audioPlayoutPrimed = NO;
        if (!_loggedAudioUnderflow) {
            _loggedAudioUnderflow = YES;
            QYLog(@"audio sync underflow: mode=%ld buffered=%.0fms target=%.0fms need=%.0fms", (long)_audioSyncMode, _audioLastBufferedMs, _audioLastTargetMs, needFrames * 1000.0 / (double)QY_SOURCE_SAMPLE_RATE);
        }
        [_lock unlock];
        return YES;
    }
    NSUInteger tmpFrames = needFrames;
    int16_t *tmp = (int16_t *)calloc(tmpFrames, sizeof(int16_t));
    if (!tmp) {
        _audioPlayoutPrimed = NO;
        [_lock unlock];
        return YES;
    }
    NSUInteger copyBytes = MIN(_audioBuffer.length, tmpFrames * sizeof(int16_t));
    memcpy(tmp, _audioBuffer.bytes, copyBytes);
    NSUInteger consumeBytes = MIN(_audioBuffer.length, consumedFrames * sizeof(int16_t));
    if (consumeBytes > 0) [_audioBuffer replaceBytesInRange:NSMakeRange(0, consumeBytes) withBytes:NULL length:0];
    _audioRemainder = total - (double)consumedFrames;
    if (now - _lastAudioSyncLogTime > 5.0) {
        _lastAudioSyncLogTime = now;
        NSInteger logMode = _audioSyncMode;
        double logBufferedMs = bufferedFrames * 1000.0 / (double)QY_SOURCE_SAMPLE_RATE;
        double logTargetMs = _audioLastTargetMs;
        double logRate = rate;
        NSUInteger logUnderflows = _audioUnderflows;
        NSUInteger logTrims = _audioEmergencyTrims;
        NSUInteger logVideoSkips = _videoConversionSkips;
        NSUInteger logPoolSkips = _videoPoolPressureSkips;
        NSUInteger logBlendSkips = _blendSkips;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            QYLog(@"audio sync stats: mode=%ld buffered=%.0fms target=%.0fms rate=%.4f underflows=%lu trims=%lu videoSkips=%lu poolSkips=%lu blendSkips=%lu rss=%.1fMB footprint=%.1fMB avail=%.1fMB", (long)logMode, logBufferedMs, logTargetMs, logRate, (unsigned long)logUnderflows, (unsigned long)logTrims, (unsigned long)logVideoSkips, (unsigned long)logPoolSkips, (unsigned long)logBlendSkips, QYResidentMemoryMB(), QYFootprintMB(), QYAvailableMemoryMB());
        });
    }
    [_lock unlock];
    for (NSUInteger i = 0; i < frames; i++) {
        double pos = oldRemainder + (double)i * step;
        NSUInteger idx = (NSUInteger)floor(pos);
        double frac = pos - (double)idx;
        double a = (idx < tmpFrames) ? (double)tmp[idx] : 0.0;
        double b = (idx + 1 < tmpFrames) ? (double)tmp[idx + 1] : a;
        out[i] = (float)((a + (b - a) * frac) / 32768.0);
    }
    free(tmp);
    return YES;
}

- (NSString *)audioInfoString {
    [_lock lock];
    NSUInteger bytes = _audioBytesReceived;
    double age = _lastAudioTime > 0 ? CFAbsoluteTimeGetCurrent() - _lastAudioTime : -1;
    NSUInteger buffered = _audioBuffer.length;
    double targetMs = [self qyAudioTargetDelaySeconds] * 1000.0;
    double rate = _audioLastRate > 0 ? _audioLastRate : 1.0;
    NSUInteger underflows = _audioUnderflows;
    [_lock unlock];
    if (bytes == 0) return @"无声音";
    return [NSString stringWithFormat:@"PCM %lu 字节 缓存%.0fms/目标%.0fms 速率%.3f 欠载%lu (%.1fs前)", (unsigned long)bytes, buffered / 2.0 / 48.0, targetMs, rate, (unsigned long)underflows, age];
}

- (CVPixelBufferRef)copyLatestVideoBuffer CF_RETURNS_RETAINED {
    [_lock lock];
    CVPixelBufferRef pb = NULL;
    if (_latestVideo && (CFAbsoluteTimeGetCurrent() - _lastVideoTime < 3.0)) {
        pb = CVPixelBufferRetain(_latestVideo);
    }
    [_lock unlock];
    return pb;
}

- (CVPixelBufferRef)copyPixelBufferForFormat:(uint32_t)format width:(size_t)width height:(size_t)height CF_RETURNS_RETAINED {
    if (width == 0 || height == 0) return NULL;
    NSString *key = [NSString stringWithFormat:@"%u_%zu_%zu", format, width, height];
    NSDictionary *attrs = @{
        (id)kCVPixelBufferPixelFormatTypeKey : @(format),
        (id)kCVPixelBufferWidthKey : @(width),
        (id)kCVPixelBufferHeightKey : @(height),
        (id)kCVPixelBufferIOSurfacePropertiesKey : @{},
    };
    CVPixelBufferPoolRef pool = NULL;
    [_lock lock];
    NSValue *cached = _poolCache[key];
    if (cached) {
        pool = (CVPixelBufferPoolRef)[cached pointerValue];
    }
    if (pool == NULL) {
        CVPixelBufferPoolRef newPool = NULL;
        CVReturn cr = CVPixelBufferPoolCreate(kCFAllocatorDefault,
            (__bridge CFDictionaryRef)@{(id)kCVPixelBufferPoolMinimumBufferCountKey : @3},
            (__bridge CFDictionaryRef)attrs, &newPool);
        if (cr == kCVReturnSuccess && newPool) {
            // Cache owns the +1 reference from CVPixelBufferPoolCreate.
            _poolCache[key] = [NSValue valueWithPointer:newPool];
            pool = newPool;
        }
    }
    if (pool) CVPixelBufferPoolRetain(pool); // local +1 reference for this call
    [_lock unlock];

    CVPixelBufferRef pb = NULL;
    if (pool) {
        NSDictionary *aux = @{ (id)kCVPixelBufferPoolAllocationThresholdKey : @4 };
        CVReturn cr = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(kCFAllocatorDefault, pool,
                                                                          (__bridge CFDictionaryRef)aux, &pb);
        CVPixelBufferPoolRelease(pool);
        if (cr == kCVReturnWouldExceedAllocationThreshold) {
            __sync_fetch_and_add(&_videoPoolPressureSkips, 1);
            return NULL;
        }
        if (cr != kCVReturnSuccess) return NULL;
    } else {
        CVReturn cr = CVPixelBufferCreate(kCFAllocatorDefault, width, height, format,
                                          (__bridge CFDictionaryRef)attrs, &pb);
        if (cr != kCVReturnSuccess) return NULL;
    }
    return pb;
}

- (void)scheduleVideoPrepare {
    [_lock lock];
    if (_videoPreparing) {
        _videoPreparePending = YES;
        [_lock unlock];
        return;
    }
    _videoPreparing = YES;
    _videoPreparePending = NO;
    [_lock unlock];
    dispatch_async(_videoPrepareQueue, ^{
        [self prepareVideoFrame];
    });
}

- (void)prepareVideoFrame {
    @autoreleasepool {
        CFAbsoluteTime recycleNow = CFAbsoluteTimeGetCurrent();
        double availNow = QYAvailableMemoryMB();
        if ((recycleNow - _lastRecycleTime > 30.0 && availNow > 0.0 && availNow < 200.0) ||
            (recycleNow - _lastRecycleTime > 120.0)) {
            [self recycleVideoResources];
        }
        while (YES) {
            CVPixelBufferRef src = NULL;
            size_t tw = 0, th = 0;
            uint64_t serial = 0;
            [_lock lock];
            _videoPreparePending = NO;
            tw = _targetWidth;
            th = _targetHeight;
            if (_latestVideo && tw > 0 && th > 0 && (CFAbsoluteTimeGetCurrent() - _lastVideoTime < 3.0)) {
                src = CVPixelBufferRetain(_latestVideo);
                serial = _latestVideoSerial;
            }
            [_lock unlock];
            if (src) {
                size_t srcWidth = CVPixelBufferGetWidth(src);
                size_t srcHeight = CVPixelBufferGetHeight(src);
                CVPixelBufferRef work = [self copyPixelBufferForFormat:kCVPixelFormatType_32BGRA width:tw height:th];
                if (work && srcWidth > 0 && srcHeight > 0) {
                    CVBufferSetAttachment(work, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
                    CVBufferSetAttachment(work, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
                    CVBufferSetAttachment(work, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
                    QYConfig *cfg = [QYConfig shared];
                    BOOL ok = NO;
                    if (QYCPUBlendPathEnabled(cfg)) {
                        CVBufferSetAttachment(work, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
                        CVBufferSetAttachment(work, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
                        CVBufferSetAttachment(work, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
                        ok = QYScaleBGRA(src, work);
                    } else {
                        @try {
                            CIImage *ci = [CIImage imageWithCVPixelBuffer:src options:@{kCIImageColorSpace : [NSNull null]}];
                            CGFloat workWidth = (CGFloat)srcWidth;
                            CGFloat workHeight = (CGFloat)srcHeight;
                            if (cfg.mirror) {
                                ci = [ci imageByApplyingTransform:CGAffineTransformMakeScale(-1.0, 1.0)];
                                ci = [ci imageByApplyingTransform:CGAffineTransformMakeTranslation(workWidth, 0.0)];
                            }
                            NSInteger rotation = ((cfg.rotation % 360) + 360) % 360;
                            if (rotation != 0) {
                                CGFloat radians = (CGFloat)rotation * (CGFloat)M_PI / 180.0f;
                                ci = [ci imageByApplyingTransform:CGAffineTransformMakeRotation(radians)];
                                CGRect ext = ci.extent;
                                ci = [ci imageByApplyingTransform:CGAffineTransformMakeTranslation(-ext.origin.x, -ext.origin.y)];
                                workWidth = ext.size.width;
                                workHeight = ext.size.height;
                            }
                            BOOL fitMode = [cfg.transport isEqualToString:@"local"] && cfg.localDisplayMode == 0;
                            double scale = fitMode ? MIN((double)tw / (double)workWidth, (double)th / (double)workHeight)
                                                   : MAX((double)tw / (double)workWidth, (double)th / (double)workHeight);
                            double tx = ((double)tw - (double)workWidth * scale) * 0.5;
                            double ty = ((double)th - (double)workHeight * scale) * 0.5;
                            CGAffineTransform transform = CGAffineTransformMakeTranslation(tx, ty);
                            transform = CGAffineTransformScale(transform, scale, scale);
                            ci = [ci imageByApplyingTransform:transform];
                            CGRect fullBounds = CGRectMake(0, 0, tw, th);
                            CIContext *ctx = nil;
                            [_ciContextLock lock];
                            ctx = _ciContext;
                            [_ciContextLock unlock];
                            if (fitMode) {
                                CIImage *black = [[CIImage imageWithColor:[CIColor colorWithRed:0.0 green:0.0 blue:0.0 alpha:1.0]] imageByCroppingToRect:fullBounds];
                                [ctx render:black toCVPixelBuffer:work bounds:fullBounds colorSpace:NULL];
                            }
                            [ctx render:ci toCVPixelBuffer:work bounds:fullBounds colorSpace:NULL];
                            ok = YES;
                        } @catch (NSException *e) {
                            QYLog(@"video prepare exception: %@", e);
                        }
                    }
                    if (ok) {
                        [_lock lock];
                        if (serial >= _latestVideoSerial) {
                            if (_preparedSource) CVPixelBufferRelease(_preparedSource);
                            _preparedSource = work;
                            work = NULL;
                            _preparedSourceSerial = serial;
                        }
                        [_lock unlock];
                    } else {
                        __sync_fetch_and_add(&_videoConversionSkips, 1);
                    }
                }
                if (work) CVPixelBufferRelease(work);
                CVPixelBufferRelease(src);
            }
            [_lock lock];
            BOOL pending = _videoPreparePending && _latestVideo != NULL && _targetWidth > 0 && _targetHeight > 0;
            if (!pending) {
                _videoPreparing = NO;
                [_lock unlock];
                break;
            }
            [_lock unlock];
        }
    }
}

- (void)scheduleBlend {
    [_lock lock];
    if (_blendBusy) {
        _blendPending = YES;
        [_lock unlock];
        return;
    }
    _blendBusy = YES;
    _blendPending = NO;
    [_lock unlock];
    dispatch_async(_blendQueue, ^{
        [self processBlendFrames];
    });
}

- (void)processBlendFrames {
    @autoreleasepool {
        while (YES) {
            CVPixelBufferRef cam = NULL;
            CVPixelBufferRef obs = NULL;
            size_t tw = 0, th = 0;
            [_lock lock];
            _blendPending = NO;
            tw = _targetWidth;
            th = _targetHeight;
            if (_pendingBlendCamera) {
                cam = _pendingBlendCamera;
                _pendingBlendCamera = NULL;
            }
            if (_preparedSource) obs = CVPixelBufferRetain(_preparedSource);
            [_lock unlock];
            if (cam && obs && tw > 0 && th > 0) {
                QYConfig *cfg = [QYConfig shared];
                if (cfg.blendEnabled) {
                    if (QYCPUBlendPathEnabled(cfg)) {
                        CVPixelBufferRef yuvWork = [self copyPixelBufferForFormat:kCVPixelFormatType_420YpCbCr8PlanarFullRange width:tw height:th];
                        if (yuvWork) {
                            BOOL ok = QYBlendBGRAInto420f(obs, cam, yuvWork, cfg.blendOpacity);
                            if (ok) {
                                [_lock lock];
                                if (_latestVideo != NULL) {
                                    if (_blendedYUV) CVPixelBufferRelease(_blendedYUV);
                                    _blendedYUV = yuvWork;
                                    yuvWork = NULL;
                                    _blendFrames++;
                                    _cpuBlendCount++;
                                }
                                [_lock unlock];
                            } else {
                                __sync_fetch_and_add(&_blendSkips, 1);
                                __sync_fetch_and_add(&_cpuBlendFailures, 1);
                            }
                            if (yuvWork) CVPixelBufferRelease(yuvWork);
                        } else {
                            __sync_fetch_and_add(&_blendSkips, 1);
                        }
                    } else {
                        CVPixelBufferRef work = [self copyPixelBufferForFormat:kCVPixelFormatType_32BGRA width:tw height:th];
                        if (work) {
                            BOOL ok = NO;
                            @try {
                                @autoreleasepool {
                                    CIImage *ci = [CIImage imageWithCVPixelBuffer:obs options:@{kCIImageColorSpace : [NSNull null]}];
                                    CIImage *origCI = [CIImage imageWithCVPixelBuffer:cam options:@{kCIImageColorSpace : [NSNull null]}];
                                    double opacity = MAX(0.0, MIN(1.0, cfg.blendOpacity));
                                    CIImage *layer = [ci imageByApplyingFilter:@"CIColorMatrix"
                                                           withInputParameters:@{@"inputAVector" : [CIVector vectorWithX:0 Y:0 Z:0 W:opacity]}];
                                    ci = [layer imageByApplyingFilter:@"CISourceOverCompositing"
                                                  withInputParameters:@{kCIInputBackgroundImageKey : origCI}];
                                    CGRect fullBounds = CGRectMake(0, 0, tw, th);
                                    CIContext *ctx = nil;
                                    [_ciContextLock lock];
                                    ctx = _ciContext;
                                    [_ciContextLock unlock];
                                    [ctx render:ci toCVPixelBuffer:work bounds:fullBounds colorSpace:NULL];
                                    ok = YES;
                                }
                            } @catch (NSException *e) {
                                QYLog(@"video async blend exception: %@", e);
                            }
                            if (ok) {
                                [_lock lock];
                                if (_latestVideo != NULL) {
                                    if (_blendedFrame) CVPixelBufferRelease(_blendedFrame);
                                    _blendedFrame = work;
                                    work = NULL;
                                    _blendFrames++;
                                }
                                [_lock unlock];
                            } else {
                                __sync_fetch_and_add(&_blendSkips, 1);
                            }
                            if (work) CVPixelBufferRelease(work);
                        } else {
                            __sync_fetch_and_add(&_blendSkips, 1);
                        }
                    }
                }
            }
            if (cam) CVPixelBufferRelease(cam);
            if (obs) CVPixelBufferRelease(obs);
            [_lock lock];
            BOOL pending = _blendPending && _pendingBlendCamera != NULL;
            if (!pending) {
                _blendBusy = NO;
                [_lock unlock];
                break;
            }
            [_lock unlock];
        }
    }
}

- (CMSampleBufferRef)newVideoSampleBufferForOriginal:(CMSampleBufferRef)original CF_RETURNS_RETAINED {
    if (!original) return NULL;
    QYConfig *cfg = [QYConfig shared];
    if (cfg.periodicCamera) {
        NSInteger interval = MAX((NSInteger)5, cfg.periodicInterval);
        NSInteger duration = MAX((NSInteger)1, MIN(interval - 1, cfg.periodicDuration));
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        if (!_wasPeriodicEnabled || interval != _lastPeriodicInterval) {
            _periodicEpoch = now;
            _lastPeriodicInterval = interval;
            _wasPeriodicEnabled = YES;
        }
        double elapsed = MAX(0.0, now - _periodicEpoch);
        double cycles = floor(elapsed / (double)interval);
        double phase = elapsed - cycles * (double)interval;
        if (cycles >= 1.0 && phase < (double)duration) return NULL;
    } else {
        _wasPeriodicEnabled = NO;
    }
    CVImageBufferRef origImage = CMSampleBufferGetImageBuffer(original);
    if (!origImage) return NULL;
    size_t dstWidth = CVPixelBufferGetWidth(origImage);
    size_t dstHeight = CVPixelBufferGetHeight(origImage);
    uint32_t dstFormat = CVPixelBufferGetPixelFormatType(origImage);
    if (dstWidth == 0 || dstHeight == 0) return NULL;
    BOOL targetChanged = NO;
    CVPixelBufferRef prepared = NULL;
    [_lock lock];
    if (_targetWidth != dstWidth || _targetHeight != dstHeight || _targetPixelFormat != dstFormat) {
        _targetWidth = dstWidth;
        _targetHeight = dstHeight;
        _targetPixelFormat = dstFormat;
        if (_preparedSource) {
            CVPixelBufferRelease(_preparedSource);
            _preparedSource = NULL;
        }
        targetChanged = YES;
    }
    if (_preparedSource) prepared = CVPixelBufferRetain(_preparedSource);
    uint64_t preparedSerial = _preparedSourceSerial;
    uint64_t latestSerial = _latestVideoSerial;
    [_lock unlock];
    if (targetChanged) {
        if (!_loggedFirstVideoConvert) {
            _loggedFirstVideoConvert = YES;
            QYLog(@"video target lock: orig format=%u %zux%zu", dstFormat, dstWidth, dstHeight);
        }
        [self scheduleVideoPrepare];
    }
    if (!prepared) return NULL;
    if (preparedSerial + 90 < latestSerial) {
        CVPixelBufferRelease(prepared);
        __sync_fetch_and_add(&_videoConversionSkips, 1);
        return NULL;
    }
    BOOL cpuPath = QYCPUBlendPathEnabled(cfg);
    if (cfg.blendEnabled && cpuPath) {
        CVPixelBufferRetain(origImage);
        [_lock lock];
        if (_pendingBlendCamera) CVPixelBufferRelease(_pendingBlendCamera);
        _pendingBlendCamera = origImage;
        _pendingBlendSerial++;
        _blendPending = YES;
        CVPixelBufferRef blendedYUV = _blendedYUV ? CVPixelBufferRetain(_blendedYUV) : NULL;
        [_lock unlock];
        [self scheduleBlend];
        if (blendedYUV) {
            CVPixelBufferRelease(prepared);
            if (!QYCopy420fPlanes(blendedYUV, origImage)) {
                __sync_fetch_and_add(&_videoConversionSkips, 1);
            }
            CVPixelBufferRelease(blendedYUV);
            if (!_loggedFirstVideoReplace) {
                _loggedFirstVideoReplace = YES;
                QYLog(@"first video replacement frame: CPU YUV blend format=%u %zux%zu", dstFormat, dstWidth, dstHeight);
            }
            return NULL;
        }
        CVPixelBufferRef yuvWork = [self copyPixelBufferForFormat:kCVPixelFormatType_420YpCbCr8PlanarFullRange width:dstWidth height:dstHeight];
        if (yuvWork) {
            BOOL ok = QYBlendBGRAInto420f(prepared, origImage, yuvWork, cfg.blendOpacity);
            if (ok) QYCopy420fPlanes(yuvWork, origImage);
            else __sync_fetch_and_add(&_blendSkips, 1);
            CVPixelBufferRelease(yuvWork);
        }
        CVPixelBufferRelease(prepared);
        return NULL;
    }

    if (!_pixelTransferSession) {
        OSStatus ts = VTPixelTransferSessionCreate(kCFAllocatorDefault, &_pixelTransferSession);
        if (ts != noErr) {
            QYLog(@"VTPixelTransferSessionCreate failed: %d", (int)ts);
            _pixelTransferSession = NULL;
        }
    }
    if (!_pixelTransferSession) {
        CVPixelBufferRelease(prepared);
        return NULL;
    }
    CVPixelBufferRef transferSrc = prepared;
    if (cfg.blendEnabled) {
        CVPixelBufferRetain(origImage);
        [_lock lock];
        if (_pendingBlendCamera) CVPixelBufferRelease(_pendingBlendCamera);
        _pendingBlendCamera = origImage;
        _pendingBlendSerial++;
        _blendPending = YES;
        CVPixelBufferRef blended = _blendedFrame ? CVPixelBufferRetain(_blendedFrame) : NULL;
        [_lock unlock];
        [self scheduleBlend];
        if (!blended) {
            CVPixelBufferRef work = [self copyPixelBufferForFormat:kCVPixelFormatType_32BGRA width:dstWidth height:dstHeight];
            BOOL ok = NO;
            if (work) {
                @try {
                    @autoreleasepool {
                        CIImage *ci = [CIImage imageWithCVPixelBuffer:prepared options:@{kCIImageColorSpace : [NSNull null]}];
                        CIImage *origCI = [CIImage imageWithCVPixelBuffer:origImage options:@{kCIImageColorSpace : [NSNull null]}];
                        double opacity = MAX(0.0, MIN(1.0, cfg.blendOpacity));
                        CIImage *layer = [ci imageByApplyingFilter:@"CIColorMatrix"
                                               withInputParameters:@{@"inputAVector" : [CIVector vectorWithX:0 Y:0 Z:0 W:opacity]}];
                        ci = [layer imageByApplyingFilter:@"CISourceOverCompositing"
                                      withInputParameters:@{kCIInputBackgroundImageKey : origCI}];
                        CGRect fullBounds = CGRectMake(0, 0, dstWidth, dstHeight);
                        CIContext *ctx = nil;
                        [_ciContextLock lock];
                        ctx = _ciContext;
                        [_ciContextLock unlock];
                        [ctx render:ci toCVPixelBuffer:work bounds:fullBounds colorSpace:NULL];
                        ok = YES;
                    }
                } @catch (NSException *e) {
                    QYLog(@"video fallback blend exception: %@", e);
                }
            }
            if (ok && work) {
                OSStatus fbTs = VTPixelTransferSessionTransferImage(_pixelTransferSession, work, origImage);
                if (fbTs != noErr && !_loggedTransferFail) {
                    _loggedTransferFail = YES;
                    QYLog(@"fallback VTPixelTransferSessionTransferImage failed: %d", (int)fbTs);
                }
                CVPixelBufferRelease(work);
                CVPixelBufferRelease(prepared);
                return NULL;
            }
            if (work) CVPixelBufferRelease(work);
            OSStatus obTs = VTPixelTransferSessionTransferImage(_pixelTransferSession, prepared, origImage);
            if (obTs != noErr && !_loggedTransferFail) {
                _loggedTransferFail = YES;
                QYLog(@"fallback VTPixelTransferSessionTransferImage failed: %d", (int)obTs);
            }
            CVPixelBufferRelease(prepared);
            return NULL;
        }
        CVPixelBufferRelease(prepared);
        transferSrc = blended;
    }
    OSStatus ts = VTPixelTransferSessionTransferImage(_pixelTransferSession, transferSrc, origImage);
    if (cfg.blendEnabled) CVPixelBufferRelease(transferSrc);
    else CVPixelBufferRelease(prepared);
    if (ts != noErr) {
        if (!_loggedTransferFail) {
            _loggedTransferFail = YES;
            QYLog(@"VTPixelTransferSessionTransferImage failed: %d (dst format=%u %zux%zu)", (int)ts, dstFormat, dstWidth, dstHeight);
        }
        return NULL;
    }
    if (!_loggedFirstVideoReplace) {
        _loggedFirstVideoReplace = YES;
        QYLog(@"first video replacement frame: in-place orig format=%u %zux%zu (async prepared -> VTPixelTransfer, original sample buffer kept)", dstFormat, dstWidth, dstHeight);
    }
    return NULL;
}


- (CMSampleBufferRef)newDisplaySampleBufferFromLatestVideo CF_RETURNS_RETAINED {
    CVPixelBufferRef pb = [self copyLatestVideoBuffer];
    if (!pb) return NULL;
    CMVideoFormatDescriptionRef fmtDesc = NULL;
    if (CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, pb, &fmtDesc) != noErr || !fmtDesc) {
        CVPixelBufferRelease(pb);
        return NULL;
    }
    CMSampleTimingInfo timing;
    timing.duration = CMTimeMake(1, 30);
    timing.presentationTimeStamp = CMTimeMakeWithSeconds(CACurrentMediaTime(), 600);
    timing.decodeTimeStamp = kCMTimeInvalid;
    CMSampleBufferRef sbuf = NULL;
    OSStatus st = CMSampleBufferCreateReadyWithImageBuffer(kCFAllocatorDefault, pb, fmtDesc, &timing, &sbuf);
    CFRelease(fmtDesc);
    CVPixelBufferRelease(pb);
    if (st != noErr || !sbuf) return NULL;
    CMSetAttachment(sbuf, kCMSampleAttachmentKey_DisplayImmediately, kCFBooleanTrue, kCMAttachmentMode_ShouldNotPropagate);
    return sbuf;
}

- (CMSampleBufferRef)newAudioSampleBufferForOriginal:(CMSampleBufferRef)original CF_RETURNS_RETAINED {
    if (!original) return NULL;
    CMFormatDescriptionRef fmt = CMSampleBufferGetFormatDescription(original);
    if (!fmt) return NULL;
    const AudioStreamBasicDescription *asbd = CMAudioFormatDescriptionGetStreamBasicDescription((CMAudioFormatDescriptionRef)fmt);
    if (!asbd || asbd->mFormatID != kAudioFormatLinearPCM) {
        if (!_loggedFirstAudioFormat) {
            _loggedFirstAudioFormat = YES;
            QYLog(@"audio substitute: unavailable or non-LPCM format");
        }
        return NULL;
    }

    size_t numSamples = CMSampleBufferGetNumSamples(original);
    if (!_loggedFirstAudioFormat) {
        _loggedFirstAudioFormat = YES;
        QYLog(@"audio substitute request: fmtID=%u rate=%.0f ch=%u bits=%u flags=0x%x bpf=%u bpp=%u nonInterleaved=%d samples=%zu",
              (unsigned)asbd->mFormatID, asbd->mSampleRate, (unsigned)asbd->mChannelsPerFrame,
              (unsigned)asbd->mBitsPerChannel, (unsigned)asbd->mFormatFlags,
              (unsigned)asbd->mBytesPerFrame, (unsigned)asbd->mBytesPerPacket,
              (asbd->mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0, numSamples);
    }
    if (numSamples == 0 || numSamples > 8192) return NULL;

    double destRate = asbd->mSampleRate > 0 ? asbd->mSampleRate : 44100.0;
    if (destRate < 8000.0 || destRate > 96000.0) return NULL;

    UInt32 channels = asbd->mChannelsPerFrame;
    if (channels == 0 || channels > 2) return NULL;

    BOOL isFloat = (asbd->mFormatFlags & kAudioFormatFlagIsFloat) != 0;
    UInt32 bits = asbd->mBitsPerChannel;
    BOOL isBigEndian = (asbd->mFormatFlags & kAudioFormatFlagIsBigEndian) != 0;
    if (isFloat) {
        if (bits != 32) return NULL;
    } else {
        if (bits != 16) return NULL;
    }
    if (isBigEndian) return NULL; // practically not used by iOS capture pipelines

    double step = (double)QY_SOURCE_SAMPLE_RATE / destRate;
    double oldRemainder;
    NSUInteger popFrames;
    NSMutableData *sourceChunk = [[NSMutableData alloc] init];

    [_lock lock];
    oldRemainder = _audioRemainder;
    double total = oldRemainder + (double)numSamples * step;
    popFrames = (NSUInteger)floor(total);
    _audioRemainder = total - (double)popFrames;

    NSUInteger wantBytes = (popFrames + 2) * sizeof(int16_t);
    [sourceChunk setLength:wantBytes];
    memset(sourceChunk.mutableBytes, 0, wantBytes);
    if (_audioBuffer.length > 0) {
        NSUInteger copyBytes = MIN(_audioBuffer.length, wantBytes);
        memcpy(sourceChunk.mutableBytes, _audioBuffer.bytes, copyBytes);
        NSUInteger consumeBytes = MIN(_audioBuffer.length, popFrames * sizeof(int16_t));
        if (consumeBytes > 0) {
            [_audioBuffer replaceBytesInRange:NSMakeRange(0, consumeBytes) withBytes:NULL length:0];
        }
    }
    [_lock unlock];

    if ((asbd->mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0 && channels > 1) return NULL;
    UInt32 bytesPerFrame = (isFloat ? 4 : 2) * channels;
    if (asbd->mBytesPerFrame != 0 && asbd->mBytesPerFrame != bytesPerFrame) {
        if (!_loggedFirstAudioFormat) {
            _loggedFirstAudioFormat = YES;
            QYLog(@"audio substitute: bytesPerFrame mismatch %u vs %u", (unsigned)asbd->mBytesPerFrame, (unsigned)bytesPerFrame);
        }
        return NULL;
    }
    NSUInteger outBytes = numSamples * bytesPerFrame;
    NSMutableData *outData = [NSMutableData dataWithLength:outBytes];
    if (!outData) return NULL;
    uint8_t *outPtr = outData.mutableBytes;
    const int16_t *srcPtr = (const int16_t *)sourceChunk.bytes;
    NSUInteger srcCount = sourceChunk.length / sizeof(int16_t);
    if (srcCount == 0) return NULL;

    const void *origMicPtr = NULL;
    size_t origMicLen = 0;
    CMBlockBufferRef origMicBlock = CMSampleBufferGetDataBuffer(original);
    if (origMicBlock) {
        size_t totalLen = 0;
        char *dataPtr = NULL;
        if (CMBlockBufferGetDataPointer(origMicBlock, 0, NULL, &totalLen, &dataPtr) == kCMBlockBufferNoErr) {
            origMicPtr = dataPtr;
            origMicLen = totalLen;
        }
    }
    if (origMicLen < outBytes) origMicPtr = NULL;
    double micGain = [QYConfig shared].micMixVolume;
    if (micGain < 0.0) micGain = 0.0;
    if (micGain > 1.0) micGain = 1.0;

    for (NSUInteger i = 0; i < numSamples; i++) {
        double pos = oldRemainder + (double)i * step;
        NSUInteger idx = (NSUInteger)floor(pos);
        double frac = pos - (double)idx;
        double a = (idx < srcCount) ? (double)srcPtr[idx] : 0.0;
        double b = (idx + 1 < srcCount) ? (double)srcPtr[idx + 1] : a;
        double s = (a + (b - a) * frac) / 32768.0;
        for (UInt32 ch = 0; ch < channels; ch++) {
            double micSample = 0.0;
            if (origMicPtr && micGain > 0.0) {
                NSUInteger mi = i * channels + ch;
                if (isFloat) {
                    micSample = (double)((const float *)origMicPtr)[mi];
                } else {
                    micSample = (double)((const int16_t *)origMicPtr)[mi] / 32768.0;
                }
            }
            double m = s + micSample * micGain;
            if (m > 1.0) m = 1.0;
            if (m < -1.0) m = -1.0;
            if (isFloat) {
                float *dstF = (float *)outPtr;
                dstF[i * channels + ch] = (float)m;
            } else {
                int16_t *dstI = (int16_t *)outPtr;
                long v = lrint(m * 32767.0);
                if (v > 32767) v = 32767;
                if (v < -32768) v = -32768;
                dstI[i * channels + ch] = (int16_t)v;
            }
        }
    }

    CMBlockBufferRef block = NULL;
    OSStatus st = CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault, NULL, outBytes, kCFAllocatorDefault,
                                                      NULL, 0, outBytes, 0, &block);
    if (st != noErr || !block) return NULL;
    st = CMBlockBufferReplaceDataBytes(outData.bytes, block, 0, outBytes);
    if (st != noErr) { CFRelease(block); return NULL; }

    CMSampleTimingInfo timing;
    memset(&timing, 0, sizeof(timing));
    timing.duration = CMSampleBufferGetDuration(original);
    if (CMTIME_IS_INVALID(timing.duration) || CMTIME_IS_INDEFINITE(timing.duration) ||
        CMTIME_COMPARE_INLINE(timing.duration, <=, kCMTimeZero)) {
        timing.duration = CMTimeMake((int64_t)numSamples, (int32_t)destRate);
    }
    timing.presentationTimeStamp = CMSampleBufferGetPresentationTimeStamp(original);
    if (CMTIME_IS_INVALID(timing.presentationTimeStamp)) {
        timing.presentationTimeStamp = CMTimeMakeWithSeconds(CACurrentMediaTime(), 600);
    }
    timing.decodeTimeStamp = kCMTimeInvalid;

    size_t sampleSize = bytesPerFrame;
    CMSampleBufferRef outBuffer = NULL;
    st = CMSampleBufferCreateReady(kCFAllocatorDefault, block, fmt, numSamples, 1, &timing, 1, &sampleSize, &outBuffer);
    CFRelease(block);
    if (st != noErr) return NULL;
    QYCopySampleAttachments(original, outBuffer);
    if (!_loggedFirstAudioReplace) {
        _loggedFirstAudioReplace = YES;
        QYLog(@"first audio replacement frame: numSamples=%zu rate=%.0f ch=%u %@ micMix=%.0f%% micData=%@",
              numSamples, destRate, (unsigned)channels, isFloat ? @"float32" : @"int16",
              micGain * 100.0, origMicPtr ? @"yes" : @"no");
    }
    return outBuffer;
}

@end


#pragma mark - QYAudioMonitor

@interface QYAudioMonitor () {
    NSLock *_lock;
    NSMutableData *_pending;
    dispatch_queue_t _queue;
    dispatch_source_t _timer;
    AVAudioEngine *_engine;
    AVAudioPlayerNode *_player;
    AVAudioFormat *_format;
    BOOL _active;
    BOOL _sessionConfigured;
    NSString *_prevCategory;
    NSString *_prevMode;
    AVAudioSessionCategoryOptions _prevOptions;
}
- (void)startOnQueue;
- (void)stopOnQueue;
- (void)pump;
- (void)configureSession;
- (void)restoreSession;
@end

@implementation QYAudioMonitor

+ (instancetype)shared {
    static QYAudioMonitor *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[QYAudioMonitor alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _lock = [[NSLock alloc] init];
        _pending = [NSMutableData data];
        _queue = dispatch_queue_create("com.qingyun.audiomonitor", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (BOOL)isRunning {
    [_lock lock];
    BOOL r = _active;
    [_lock unlock];
    return r;
}

- (void)appendPCM:(NSData *)pcm {
    if (pcm.length == 0) return;
    [_lock lock];
    if (!_active) {
        [_lock unlock];
        return;
    }
    [_pending appendData:pcm];
    // Keep at most 0.5s of 48k mono s16le to stay close to real time.
    const NSUInteger maxBytes = 48000;
    if (_pending.length > maxBytes) {
        NSUInteger drop = _pending.length - maxBytes;
        drop -= (drop % 2);
        if (drop > 0) [_pending replaceBytesInRange:NSMakeRange(0, drop) withBytes:NULL length:0];
    }
    [_lock unlock];
}

- (void)start {
    dispatch_async(_queue, ^{ [self startOnQueue]; });
}

- (void)stop {
    dispatch_async(_queue, ^{ [self stopOnQueue]; });
}

- (void)configureSession {
    if (_sessionConfigured) return;
    AVAudioSession *session = [AVAudioSession sharedInstance];
    _prevCategory = session.category;
    _prevMode = session.mode;
    _prevOptions = session.categoryOptions;
    NSError *err = nil;
    if (![session setCategory:AVAudioSessionCategoryPlayAndRecord
                  withOptions:AVAudioSessionCategoryOptionDefaultToSpeaker
                        error:&err]) {
        QYLog(@"audio monitor setCategory failed: %@", err.localizedDescription);
    }
    err = nil;
    if (![session setActive:YES error:&err]) {
        QYLog(@"audio monitor setActive failed: %@", err.localizedDescription);
    }
    err = nil;
    if (![session overrideOutputAudioPort:AVAudioSessionPortOverrideSpeaker error:&err]) {
        QYLog(@"audio monitor override speaker failed: %@", err.localizedDescription);
    }
    _sessionConfigured = YES;
}

- (void)restoreSession {
    if (!_sessionConfigured) return;
    AVAudioSession *session = [AVAudioSession sharedInstance];
    NSError *err = nil;
    [session overrideOutputAudioPort:AVAudioSessionPortOverrideNone error:&err];
    if (_prevCategory) {
        err = nil;
        if (![session setCategory:_prevCategory withOptions:_prevOptions error:&err]) {
            QYLog(@"audio monitor restore category failed: %@", err.localizedDescription);
        }
    }
    if (_prevMode) {
        err = nil;
        [session setMode:_prevMode error:&err];
    }
    _sessionConfigured = NO;
}

- (void)startOnQueue {
    if (_active) return;
    [_lock lock];
    _active = YES;
    [_pending setLength:0];
    [_lock unlock];

    [self configureSession];
    _format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:1];
    _engine = [[AVAudioEngine alloc] init];
    _player = [[AVAudioPlayerNode alloc] init];
    [_engine attachNode:_player];
    [_engine connect:_player to:_engine.mainMixerNode format:_format];
    [_engine prepare];
    NSError *err = nil;
    if (![_engine startAndReturnError:&err]) {
        QYLog(@"audio monitor engine start failed: %@", err.localizedDescription);
        _engine = nil;
        _player = nil;
        _format = nil;
        [self restoreSession];
        [_lock lock];
        _active = NO;
        [_lock unlock];
        return;
    }
    [_player play];
    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_timer(_timer, dispatch_time(DISPATCH_TIME_NOW, 0), 10 * NSEC_PER_MSEC, 2 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(_timer, ^{ [weakSelf pump]; });
    dispatch_resume(_timer);
    QYLog(@"audio monitor started (speaker playback)");
}

- (void)stopOnQueue {
    if (!_active && !_engine) return;
    [_lock lock];
    _active = NO;
    [_pending setLength:0];
    [_lock unlock];
    if (_timer) {
        dispatch_source_cancel(_timer);
        _timer = nil;
    }
    if (_player) {
        [_player stop];
        _player = nil;
    }
    if (_engine) {
        [_engine stop];
        _engine = nil;
    }
    _format = nil;
    [self restoreSession];
    QYLog(@"audio monitor stopped");
}

- (void)pump {
    if (!_active || !_player || !_engine || !_format) return;
    const NSUInteger frames = 960; // 20ms at 48k
    const NSUInteger bytes = frames * sizeof(int16_t);
    for (int guard = 0; guard < 8; guard++) {
        int16_t samples[960];
        BOOL got = NO;
        [_lock lock];
        if (_pending.length >= bytes) {
            memcpy(samples, _pending.bytes, bytes);
            [_pending replaceBytesInRange:NSMakeRange(0, bytes) withBytes:NULL length:0];
            got = YES;
        }
        [_lock unlock];
        if (!got) break;
        AVAudioPCMBuffer *buf = [[AVAudioPCMBuffer alloc] initWithPCMFormat:_format frameCapacity:(AVAudioFrameCount)frames];
        if (!buf) break;
        buf.frameLength = (AVAudioFrameCount)frames;
        float *dst = buf.floatChannelData[0];
        for (NSUInteger i = 0; i < frames; i++) {
            dst[i] = (float)samples[i] / 32768.0f;
        }
        [_player scheduleBuffer:buf completionHandler:nil];
    }
}

@end

#pragma mark - QYHLSVideoSource

@interface QYHLSVideoSource () {
    NSURL *_url;
    AVPlayer *_player;
    AVPlayerItem *_item;
    AVPlayerItemVideoOutput *_output;
    CADisplayLink *_displayLink;
    BOOL _running;
    NSUInteger _generation;
    CFAbsoluteTime _lastPlayAttempt;
    BOOL _restartScheduled;
    BOOL _loggedFirstFrame;
    NSURLSession *_clockSession;
    NSURLSessionDataTask *_clockTask;
    NSLock *_clockLock;
    CFAbsoluteTime _clockLastPoll;
    double _hlsServerNowEpoch;
    double _hlsReceivedHost;
    double _hlsEndDate;
    double _hlsTargetDuration;
    BOOL _hlsDiscontinuity;
    BOOL _hlsClockValid;
    NSInteger _hlsLastMediaSequence;
    double _lanSampleValue;
    NSUInteger _lanSampleCount;
    double _lanCommittedDelay;
    BOOL _lanCommitted;
}
- (void)setupPlayer;
- (void)teardownPlayer;
- (void)onTick:(CADisplayLink *)link;
- (void)scheduleRestart;
- (void)pollHLSClock;
- (void)updateLANClockCalibration;
@end

@implementation QYHLSVideoSource

- (instancetype)initWithURL:(NSURL *)url {
    self = [super init];
    if (self) {
        _url = url;
        _clockLock = [[NSLock alloc] init];
        _hlsLastMediaSequence = -1;
    }
    return self;
}

- (void)start {
    if (_running) return;
    _running = YES;
    _generation++;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self setupPlayer];
        if (!_displayLink) {
            _displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(onTick:)];
            _displayLink.preferredFramesPerSecond = 30;
            [_displayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
        }
    });
}

- (void)setupPlayer {
    _restartScheduled = NO;
    [self teardownPlayer];
    if (!_running || !_url) return;
    [_clockLock lock];
    _hlsClockValid = NO;
    _hlsLastMediaSequence = -1;
    _lanSampleCount = 0;
    _lanCommitted = NO;
    _clockLastPoll = 0;
    [_clockLock unlock];
    [[QYMediaPipeline shared] setAudioSyncMode:QYAudioSyncModeLAN];
    NSDictionary *assetOpts = @{ AVURLAssetPreferPreciseDurationAndTimingKey : @NO };
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:_url options:assetOpts];
    _item = [AVPlayerItem playerItemWithAsset:asset];
    _item.preferredForwardBufferDuration = 1.0;
    NSDictionary *pbAttrs = @{
        (id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA),
        (id)kCVPixelBufferIOSurfacePropertiesKey : @{},
    };
    _output = [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:pbAttrs];
    [_item addOutput:_output];
    _player = [AVPlayer playerWithPlayerItem:_item];
    _player.automaticallyWaitsToMinimizeStalling = NO;
    _player.actionAtItemEnd = AVPlayerActionAtItemEndNone;
    _lastPlayAttempt = 0;
    [_player play];
    if (_onStatus) _onStatus([NSString stringWithFormat:@"局域网 HLS 连接中 %@", _url.absoluteString]);
    QYLog(@"HLS start %@", _url);
}

- (void)teardownPlayer {
    [_clockTask cancel];
    _clockTask = nil;
    [_clockSession invalidateAndCancel];
    _clockSession = nil;
    if (_output && _item) { [_item removeOutput:_output]; }
    [_player pause];
    _player = nil;
    _item = nil;
    _output = nil;
}

- (void)onTick:(CADisplayLink *)link {
    if (!_running) return;
    if (!_item || !_player || !_output) return;

    if (_item.status == AVPlayerItemStatusFailed) {
        if (!_restartScheduled) {
            if (_onStatus) _onStatus(@"HLS 连接失败，2秒后重连");
            [self scheduleRestart];
        }
        return;
    }
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (_item.status == AVPlayerItemStatusReadyToPlay && _player.rate == 0 && now - _lastPlayAttempt > 1.0) {
        _lastPlayAttempt = now;
        [_player play];
    }
    if (now - _clockLastPoll >= 2.0) {
        _clockLastPoll = now;
        [self pollHLSClock];
    }
    [self updateLANClockCalibration];
    CFTimeInterval hostTime = CACurrentMediaTime();
    CMTime itemTime = [_output itemTimeForHostTime:hostTime];
    if (!CMTIME_IS_VALID(itemTime)) return;
    if ([_output hasNewPixelBufferForItemTime:itemTime]) {
        CMTime displayTime = kCMTimeZero;
        CVPixelBufferRef pb = [_output copyPixelBufferForItemTime:itemTime itemTimeForDisplay:&displayTime];
        if (pb) {
            if (!_loggedFirstFrame) {
                _loggedFirstFrame = YES;
                QYLog(@"HLS first frame: %zux%zu format=%u", CVPixelBufferGetWidth(pb), CVPixelBufferGetHeight(pb), CVPixelBufferGetPixelFormatType(pb));
            }
            if (_onPixelBuffer) _onPixelBuffer(pb);
            CVPixelBufferRelease(pb);
        }
    }
}

- (void)pollHLSClock {
    if (!_running || !_url) return;
    if (!_clockSession) {
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.timeoutIntervalForRequest = 3.0;
        cfg.timeoutIntervalForResource = 4.0;
        cfg.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        _clockSession = [NSURLSession sessionWithConfiguration:cfg];
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:_url
                                                       cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                   timeoutInterval:3.0];
    [req setValue:@"no-cache" forHTTPHeaderField:@"Cache-Control"];
    NSUInteger gen = _generation;
    __weak typeof(self) weakSelf = self;
    [_clockTask cancel];
    _clockTask = [_clockSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        QYHLSVideoSource *ss = weakSelf;
        if (!ss || ss->_generation != gen) return;
        if (error || !data || data.length == 0) return;
        double serverNow = [[NSDate date] timeIntervalSince1970];
        if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
            NSHTTPURLResponse *http = (NSHTTPURLResponse *)response;
            NSString *dateStr = http.allHeaderFields[@"Date"] ?: http.allHeaderFields[@"date"];
            if ([dateStr isKindOfClass:[NSString class]]) {
                NSDateFormatter *df = [[NSDateFormatter alloc] init];
                df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
                df.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
                df.dateFormat = @"EEE, dd MMM yyyy HH:mm:ss zzz";
                NSDate *date = [df dateFromString:(NSString *)dateStr];
                if (date) serverNow = date.timeIntervalSince1970;
            }
        }
        NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        if (!text) return;
        double targetDuration = 0.0;
        double lastPDT = NAN;
        double accum = 0.0;
        double endDate = NAN;
        BOOL havePDT = NO;
        NSInteger mediaSeq = -1;
        for (NSString *rawLine in [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
            NSString *line = [rawLine stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            if ([line hasPrefix:@"#EXT-X-TARGETDURATION:"]) {
                targetDuration = [[line substringFromIndex:22] doubleValue];
            } else if ([line hasPrefix:@"#EXT-X-MEDIA-SEQUENCE:"]) {
                mediaSeq = [[line substringFromIndex:22] integerValue];
            } else if ([line hasPrefix:@"#EXT-X-PROGRAM-DATE-TIME:"]) {
                NSString *ds = [[line substringFromIndex:25] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                NSDate *date = nil;
                if (@available(iOS 10.0, *)) {
                    static NSISO8601DateFormatter *iso = nil;
                    static dispatch_once_t onceToken;
                    dispatch_once(&onceToken, ^{ iso = [[NSISO8601DateFormatter alloc] init]; });
                    date = [iso dateFromString:ds];
                }
                if (!date) {
                    NSDateFormatter *df = [[NSDateFormatter alloc] init];
                    df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
                    df.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
                    df.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss.SSSZZZZZ";
                    date = [df dateFromString:ds];
                }
                if (date) {
                    lastPDT = date.timeIntervalSince1970;
                    accum = 0.0;
                    havePDT = YES;
                }
            } else if ([line hasPrefix:@"#EXTINF:"]) {
                NSString *rest = [line substringFromIndex:8];
                NSRange comma = [rest rangeOfString:@","];
                NSString *num = (comma.location != NSNotFound) ? [rest substringToIndex:comma.location] : rest;
                double dur = [num doubleValue];
                if (havePDT && dur > 0.0) accum += dur;
            }
        }
        if (havePDT && isfinite(lastPDT)) endDate = lastPDT + accum;
        if (!(targetDuration > 0.0)) targetDuration = 2.0;
        double receivedHost = CACurrentMediaTime();
        BOOL discontinuity = NO;
        [ss->_clockLock lock];
        if (ss->_hlsLastMediaSequence >= 0 && mediaSeq >= 0 && mediaSeq < ss->_hlsLastMediaSequence) discontinuity = YES;
        ss->_hlsServerNowEpoch = serverNow;
        ss->_hlsReceivedHost = receivedHost;
        ss->_hlsEndDate = endDate;
        ss->_hlsTargetDuration = targetDuration;
        ss->_hlsDiscontinuity = discontinuity;
        ss->_hlsClockValid = YES;
        ss->_hlsLastMediaSequence = mediaSeq;
        [ss->_clockLock unlock];
    }];
    [_clockTask resume];
}

- (void)updateLANClockCalibration {
    if (!_item || !_player) return;
    double serverNowEpoch = 0.0, receivedHost = 0.0, endDate = NAN, targetDuration = 2.0;
    BOOL valid = NO, discontinuity = NO;
    [_clockLock lock];
    valid = _hlsClockValid;
    serverNowEpoch = _hlsServerNowEpoch;
    receivedHost = _hlsReceivedHost;
    endDate = _hlsEndDate;
    targetDuration = _hlsTargetDuration;
    discontinuity = _hlsDiscontinuity;
    [_clockLock unlock];
    if (!valid) return;
    double nowHost = CACurrentMediaTime();
    double serverNow = serverNowEpoch + (nowHost - receivedHost);
    double delay = NAN;
    NSString *source = @"";
    NSDate *currentDate = _item.currentDate;
    if (currentDate) {
        double candidate = serverNow - currentDate.timeIntervalSince1970;
        if (isfinite(candidate) && candidate >= 0.12 && candidate <= 15.0) {
            delay = candidate;
            source = @"节目日期+服务器时钟";
        }
    }
    if (!isfinite(delay)) {
        NSArray *ranges = _item.seekableTimeRanges;
        if (ranges.count > 0) {
            CMTimeRange range = [ranges.lastObject CMTimeRangeValue];
            CMTime end = CMTimeRangeGetEnd(range);
            CMTime cur = _player.currentTime;
            if (CMTIME_IS_VALID(end) && CMTIME_IS_VALID(cur)) {
                double behind = CMTimeGetSeconds(end) - CMTimeGetSeconds(cur);
                if (isfinite(behind) && behind >= 0.0 && behind <= 15.0) {
                    double extra = 0.0;
                    if (isfinite(endDate)) {
                        extra = serverNow - endDate;
                        if (!isfinite(extra) || extra < 0.0 || extra > 15.0) extra = 0.0;
                    } else {
                        extra = targetDuration;
                    }
                    double candidate = behind + extra;
                    if (candidate >= 0.12 && candidate <= 15.0) {
                        delay = candidate;
                        source = @"可寻址范围+HLS清单估算";
                    }
                }
            }
        }
    }
    if (!isfinite(delay)) return;
    if (discontinuity) {
        _lanSampleCount = 1;
        _lanSampleValue = delay;
        return;
    }
    if (_lanSampleCount > 0 && fabs(delay - _lanSampleValue) <= 0.1) {
        _lanSampleCount++;
        _lanSampleValue = _lanSampleValue + (delay - _lanSampleValue) * 0.25;
    } else {
        _lanSampleCount = 1;
        _lanSampleValue = delay;
    }
    if (_lanSampleCount >= 3) {
        if (!_lanCommitted || fabs(_lanSampleValue - _lanCommittedDelay) > 0.1) {
            _lanCommittedDelay = _lanSampleValue;
            _lanCommitted = YES;
            [[QYMediaPipeline shared] setLANAudioTargetDelay:_lanCommittedDelay];
            QYLog(@"LAN sync locked: delay=%.3fs source=%@", _lanCommittedDelay, source);
        }
    }
}

- (void)scheduleRestart {
    if (!_running || _restartScheduled) return;
    _restartScheduled = YES;
    NSUInteger gen = _generation;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!_running || gen != self->_generation) { return; }
        _restartScheduled = NO;
        [self setupPlayer];
    });
}

- (void)stop {
    if (!_running && !_player) return;
    _running = NO;
    _generation++;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (_displayLink) {
            [_displayLink invalidate];
            _displayLink = nil;
        }
        [self teardownPlayer];
    });
}

- (void)dealloc {
    [_displayLink invalidate];
    [self teardownPlayer];
}

@end


#pragma mark - QYLocalVideoSource

@interface QYLocalVideoSource () {
    NSURL *_url;
    AVPlayer *_player;
    AVPlayerItem *_item;
    AVPlayerItemVideoOutput *_output;
    CADisplayLink *_displayLink;
    id _endObserver;
    BOOL _running;
    NSUInteger _generation;
    volatile BOOL _audioStop;
    NSUInteger _audioGeneration;
    NSUInteger _clockGeneration;
}
- (void)setupPlayer;
- (void)teardownPlayer;
- (void)onTick:(CADisplayLink *)link;
- (void)startAudioReader;
- (void)stopAudioReader;
- (void)audioThreadMain:(NSNumber *)genNum;
@end

@implementation QYLocalVideoSource

- (instancetype)initWithURL:(NSURL *)url {
    self = [super init];
    if (self) {
        _url = url;
        _loops = YES;
    }
    return self;
}

- (void)start {
    if (_running) return;
    _running = YES;
    _generation++;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self setupPlayer];
        if (!_displayLink) {
            _displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(onTick:)];
            _displayLink.preferredFramesPerSecond = 30;
            [_displayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
        }
    });
}

- (void)setupPlayer {
    [self teardownPlayer];
    if (!_running || !_url) return;
    if (![[NSFileManager defaultManager] fileExistsAtPath:_url.path]) {
        if (_onStatus) _onStatus(@"本地视频文件不存在");
        return;
    }
    _clockGeneration++;
    [[QYMediaPipeline shared] setAudioSyncMode:QYAudioSyncModeLocal];
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:_url options:@{AVURLAssetPreferPreciseDurationAndTimingKey : @YES}];
    _item = [AVPlayerItem playerItemWithAsset:asset];
    NSDictionary *pbAttrs = @{
        (id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA),
        (id)kCVPixelBufferIOSurfacePropertiesKey : @{},
    };
    _output = [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:pbAttrs];
    [_item addOutput:_output];
    _player = [AVPlayer playerWithPlayerItem:_item];
    _player.muted = YES;
    _player.actionAtItemEnd = AVPlayerActionAtItemEndNone;
    __weak typeof(self) weakSelf = self;
    _endObserver = [[NSNotificationCenter defaultCenter] addObserverForName:AVPlayerItemDidPlayToEndTimeNotification
                                                                     object:_item
                                                                      queue:[NSOperationQueue mainQueue]
                                                                 usingBlock:^(NSNotification * _Nonnull note) {
        QYLocalVideoSource *strongSelf = weakSelf;
        if (strongSelf && strongSelf->_running && strongSelf->_loops) {
            strongSelf->_clockGeneration++;
            [strongSelf->_player seekToTime:kCMTimeZero];
            [strongSelf->_player play];
            [[QYMediaPipeline shared] setLocalVideoClockPTS:0.0 hostTime:CACurrentMediaTime() rate:strongSelf->_player.rate generation:strongSelf->_clockGeneration];
        }
    }];
    [_player play];
    [self startAudioReader];
    if (_onStatus) _onStatus([NSString stringWithFormat:@"本地视频播放中：%@", _url.lastPathComponent]);
}

- (void)startAudioReader {
    _audioStop = YES;
    _audioGeneration++;
    if (!_url || !_onAudioPCM) return;
    _audioStop = NO;
    NSUInteger gen = _audioGeneration;
    [NSThread detachNewThreadSelector:@selector(audioThreadMain:) toTarget:self withObject:@(gen)];
}

- (void)stopAudioReader {
    _audioStop = YES;
    _audioGeneration++;
}

- (void)audioThreadMain:(NSNumber *)genNum {
    @autoreleasepool {
        NSUInteger gen = genNum.unsignedIntegerValue;
        NSURL *url = _url;
        if (!url || _audioStop || gen != _audioGeneration) return;
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:@{AVURLAssetPreferPreciseDurationAndTimingKey : @NO}];
        NSArray<AVAssetTrack *> *tracks = [asset tracksWithMediaType:AVMediaTypeAudio];
        if (tracks.count == 0) {
            QYLog(@"local video has no audio track: %@", url.lastPathComponent);
            return;
        }
        AVAssetTrack *track = tracks.firstObject;
        NSDictionary *settings = @{
            AVFormatIDKey : @(kAudioFormatLinearPCM),
            AVSampleRateKey : @48000.0,
            AVNumberOfChannelsKey : @1,
            AVLinearPCMBitDepthKey : @16,
            AVLinearPCMIsFloatKey : @NO,
            AVLinearPCMIsBigEndianKey : @NO,
            AVLinearPCMIsNonInterleaved : @NO,
        };
        NSError *error = nil;
        AVAssetReader *reader = [[AVAssetReader alloc] initWithAsset:asset error:&error];
        if (!reader) {
            QYLog(@"local audio reader init failed: %@", error.localizedDescription);
            return;
        }
        AVAssetReaderTrackOutput *out = [[AVAssetReaderTrackOutput alloc] initWithTrack:track outputSettings:settings];
        out.alwaysCopiesSampleData = NO;
        if (![reader canAddOutput:out]) {
            QYLog(@"local audio reader cannot add output");
            return;
        }
        [reader addOutput:out];
        if (![reader startReading]) {
            QYLog(@"local audio reader start failed: %@", reader.error.localizedDescription);
            return;
        }
        NSMutableData *allPCM = [NSMutableData data];
        double firstPTS = NAN;
        while (!_audioStop && _running && gen == _audioGeneration && reader.status == AVAssetReaderStatusReading) {
            @autoreleasepool {
                CMSampleBufferRef sb = [out copyNextSampleBuffer];
                if (!sb) break;
                if (isnan(firstPTS)) {
                    CMTime pts = CMSampleBufferGetPresentationTimeStamp(sb);
                    if (CMTIME_IS_VALID(pts)) firstPTS = CMTimeGetSeconds(pts);
                }
                CMBlockBufferRef bb = CMSampleBufferGetDataBuffer(sb);
                if (bb) {
                    size_t totalLen = 0;
                    char *dataPtr = NULL;
                    if (CMBlockBufferGetDataPointer(bb, 0, NULL, &totalLen, &dataPtr) == kCMBlockBufferNoErr && dataPtr && totalLen >= 2) {
                        totalLen &= ~(size_t)1;
                        if (totalLen > 0) [allPCM appendBytes:dataPtr length:totalLen];
                    }
                }
                CFRelease(sb);
            }
        }
        AVAssetReaderStatus st = reader.status;
        if (st == AVAssetReaderStatusFailed) {
            QYLog(@"local audio reader failed: %@", reader.error.localizedDescription);
        }
        [reader cancelReading];
        out = nil;
        reader = nil;
        if (_audioStop || !_running || gen != _audioGeneration) return;
        if (allPCM.length == 0) {
            QYLog(@"local video audio empty or undecodable: %@", url.lastPathComponent);
            return;
        }
        if (isnan(firstPTS)) firstPTS = 0.0;
        [[QYMediaPipeline shared] setLocalAudioPCMData:allPCM startPTS:firstPTS loops:_loops];
    }
}

- (void)teardownPlayer {
    [self stopAudioReader];
    if (_endObserver) {
        [[NSNotificationCenter defaultCenter] removeObserver:_endObserver];
        _endObserver = nil;
    }
    if (_output && _item) { [_item removeOutput:_output]; }
    [_player pause];
    _player = nil;
    _item = nil;
    _output = nil;
}

- (void)onTick:(CADisplayLink *)link {
    if (!_running || !_output || !_player) return;
    CFTimeInterval hostTime = CACurrentMediaTime();
    CMTime playerTime = _player.currentTime;
    double pts = CMTIME_IS_VALID(playerTime) ? CMTimeGetSeconds(playerTime) : 0.0;
    double rate = _player.rate;
    [[QYMediaPipeline shared] setLocalVideoClockPTS:pts hostTime:hostTime rate:rate generation:_clockGeneration];
    CMTime itemTime = [_output itemTimeForHostTime:hostTime];
    if (!CMTIME_IS_VALID(itemTime)) return;
    if ([_output hasNewPixelBufferForItemTime:itemTime]) {
        CMTime displayTime = kCMTimeZero;
        CVPixelBufferRef pb = [_output copyPixelBufferForItemTime:itemTime itemTimeForDisplay:&displayTime];
        if (pb) {
            if (_onPixelBuffer) _onPixelBuffer(pb);
            CVPixelBufferRelease(pb);
        }
    }
}

- (void)stop {
    if (!_running && !_player) return;
    _running = NO;
    _generation++;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (_displayLink) {
            [_displayLink invalidate];
            _displayLink = nil;
        }
        [self teardownPlayer];
        if (_onStatus) _onStatus(@"本地视频已停止");
    });
}

- (void)dealloc {
    [_displayLink invalidate];
    [self teardownPlayer];
}

@end

#pragma mark - QYHttpAudioSource

@interface QYHttpAudioSource () <NSURLSessionDataDelegate> {
    NSURL *_url;
    NSURLSession *_session;
    NSURLSessionDataTask *_task;
    BOOL _running;
    NSUInteger _generation;
    BOOL _gotResponse;
    BOOL _reconnectScheduled;
    BOOL _loggedFirstData;
}
- (void)beginRequest;
- (void)scheduleReconnect;
@end

@implementation QYHttpAudioSource

- (instancetype)initWithURL:(NSURL *)url {
    self = [super init];
    if (self) _url = url;
    return self;
}

- (void)beginRequest {
    [_task cancel];
    [_session invalidateAndCancel];
    _task = nil;
    _session = nil;
    _gotResponse = NO;
    if (_onStatus) _onStatus([NSString stringWithFormat:@"局域网 PCM 连接中 %@", _url.absoluteString]);
    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    cfg.timeoutIntervalForRequest = 10;
    cfg.timeoutIntervalForResource = 3600;
    NSOperationQueue *q = [[NSOperationQueue alloc] init];
    q.maxConcurrentOperationCount = 1;
    _session = [NSURLSession sessionWithConfiguration:cfg delegate:self delegateQueue:q];
    _task = [_session dataTaskWithURL:_url];
    [_task resume];
    QYLog(@"HTTP PCM start %@", _url);
}

- (void)start {
    if (_running) return;
    _running = YES;
    _generation++;
    _reconnectScheduled = NO;
    [self beginRequest];
}

- (void)stop {
    _running = NO;
    _generation++;
    [_task cancel];
    [_session invalidateAndCancel];
    _task = nil;
    _session = nil;
}

- (void)scheduleReconnect {
    if (!_running || _reconnectScheduled) return;
    _reconnectScheduled = YES;
    NSUInteger gen = _generation;
    if (_onStatus) _onStatus(@"PCM 连接断开，2秒后重连");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_global_queue(0, 0), ^{
        if (!_running || gen != _generation) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!self->_running || gen != self->_generation) return;
            self->_reconnectScheduled = NO;
            [self beginRequest];
        });
    });
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
        NSInteger code = [(NSHTTPURLResponse *)response statusCode];
        if (code != 200) {
            completionHandler(NSURLSessionResponseCancel);
            [self scheduleReconnect];
            return;
        }
    }
    _gotResponse = YES;
    if (_onStatus) _onStatus(@"已连接电脑声音 PCM");
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask didReceiveData:(NSData *)data {
    if (!_running) return;
    if (!_loggedFirstData) {
        _loggedFirstData = YES;
        QYLog(@"HTTP PCM first data: %lu bytes", (unsigned long)data.length);
    }
    if (_onData) _onData(data);
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if (!_running) return;
    if (error) QYLog(@"PCM error: %@", error.localizedDescription);
    [self scheduleReconnect];
}

@end

#pragma mark - QYH264Decoder

static void QYVTDecompressionOutputCallback(void *decompressionOutputRefCon,
                                             void *sourceFrameRefCon,
                                             OSStatus status,
                                             VTDecodeInfoFlags infoFlags,
                                             CVImageBufferRef imageBuffer,
                                             CMTime presentationTimeStamp,
                                             CMTime presentationDuration) {
    if (status != noErr || !imageBuffer) return;
    @autoreleasepool {
        QYH264Decoder *decoder = (__bridge QYH264Decoder *)decompressionOutputRefCon;
        if (decoder.onPixelBuffer) {
            decoder.onPixelBuffer(imageBuffer);
        }
    }
}

@interface QYH264Decoder () {
    NSRecursiveLock *_lock;
    CMVideoFormatDescriptionRef _formatDesc;
    VTDecompressionSessionRef _session;
    NSData *_sps;
    NSData *_pps;
}
@end

@implementation QYH264Decoder

- (instancetype)init {
    self = [super init];
    if (self) _lock = [[NSRecursiveLock alloc] init];
    return self;
}

- (void)dealloc {
    [self reset];
}

- (void)reset {
    [_lock lock];
    if (_session) {
        VTDecompressionSessionInvalidate(_session);
        CFRelease(_session);
        _session = NULL;
    }
    if (_formatDesc) {
        CFRelease(_formatDesc);
        _formatDesc = NULL;
    }
    _sps = nil;
    _pps = nil;
    [_lock unlock];
}

- (void)setSPS:(NSData *)sps pps:(NSData *)pps {
    sps = QYStripH264StartCode(sps);
    pps = QYStripH264StartCode(pps);
    if (sps.length < 4 || pps.length < 2) {
        QYLog(@"H264 SPS/PPS too short: sps=%lu pps=%lu", (unsigned long)sps.length, (unsigned long)pps.length);
        return;
    }
    [_lock lock];
    if (_sps && _pps && [_sps isEqualToData:sps] && [_pps isEqualToData:pps]) {
        [_lock unlock];
        return;
    }
    if (_session) {
        VTDecompressionSessionInvalidate(_session);
        CFRelease(_session);
        _session = NULL;
    }
    if (_formatDesc) {
        CFRelease(_formatDesc);
        _formatDesc = NULL;
    }
    _sps = [sps copy];
    _pps = [pps copy];

    const uint8_t *paramPtrs[2] = { (const uint8_t *)sps.bytes, (const uint8_t *)pps.bytes };
    size_t paramSizes[2] = { sps.length, pps.length };
    OSStatus st = CMVideoFormatDescriptionCreateFromH264ParameterSets(kCFAllocatorDefault, 2, paramPtrs, paramSizes, 4, &_formatDesc);
    if (st != noErr || !_formatDesc) {
        QYLog(@"H264 format desc failed: %d", (int)st);
        _formatDesc = NULL;
        [_lock unlock];
        return;
    }
    NSDictionary *destAttrs = @{
        (id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA),
        (id)kCVPixelBufferIOSurfacePropertiesKey : @{},
    };
    NSDictionary *spec = @{
        (id)kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder : @YES,
    };
    VTDecompressionOutputCallbackRecord cb;
    cb.decompressionOutputCallback = QYVTDecompressionOutputCallback;
    cb.decompressionOutputRefCon = (__bridge void *)self;
    st = VTDecompressionSessionCreate(kCFAllocatorDefault, _formatDesc, (__bridge CFDictionaryRef)spec,
                                      (__bridge CFDictionaryRef)destAttrs, &cb, &_session);
    if (st != noErr || !_session) {
        QYLog(@"VTDecompressionSessionCreate failed: %d", (int)st);
        _session = NULL;
    } else {
        CMVideoDimensions dims = CMVideoFormatDescriptionGetDimensions(_formatDesc);
        QYLog(@"H264 decoder ready: %dx%d sps=%lu pps=%lu", (int)dims.width, (int)dims.height, (unsigned long)sps.length, (unsigned long)pps.length);
    }
    [_lock unlock];
}

- (void)decodeAVCCPayload:(NSData *)payload {
    if (payload.length == 0) return;
    [_lock lock];
    if (!_session || !_formatDesc) { [_lock unlock]; return; }
    VTDecompressionSessionRef session = (VTDecompressionSessionRef)CFRetain(_session);
    CMVideoFormatDescriptionRef fmt = (CMVideoFormatDescriptionRef)CFRetain(_formatDesc);
    [_lock unlock];

    CMBlockBufferRef block = NULL;
    OSStatus st = CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault, NULL, payload.length, kCFAllocatorDefault,
                                                      NULL, 0, payload.length, 0, &block);
    CMSampleBufferRef sampleBuffer = NULL;
    if (st == noErr && block) {
        CMBlockBufferReplaceDataBytes(payload.bytes, block, 0, payload.length);
        st = CMSampleBufferCreateReady(kCFAllocatorDefault, block, fmt, 1, 0, NULL, 0, NULL, &sampleBuffer);
        if (st == noErr && sampleBuffer) {
            VTDecodeInfoFlags flagsOut = 0;
            st = VTDecompressionSessionDecodeFrame(session, sampleBuffer, 0, NULL, &flagsOut);
            if (st != noErr) QYLog(@"VT decode failed: %d", (int)st);
            CFRelease(sampleBuffer);
        }
        CFRelease(block);
    }
    CFRelease(session);
    CFRelease(fmt);
}

@end

#pragma mark - QYTCPServer

@interface QYTCPServer () {
    int _listenFd;
    int _activeClientFd;
    BOOL _running;
    NSLock *_fdLock;
}
@end

@implementation QYTCPServer

- (instancetype)initWithPort:(int)port {
    self = [super init];
    if (self) {
        _port = port;
        _listenFd = -1;
        _activeClientFd = -1;
        _fdLock = [[NSLock alloc] init];
    }
    return self;
}

- (void)start {
    if (_running) return;
    _running = YES;
    [_fdLock lock];
    _activeClientFd = -1;
    [_fdLock unlock];
    [NSThread detachNewThreadSelector:@selector(acceptLoop) toTarget:self withObject:nil];
}

- (void)stop {
    _running = NO;
    [_fdLock lock];
    if (_activeClientFd >= 0) {
        shutdown(_activeClientFd, SHUT_RDWR);
        _activeClientFd = -1;
    }
    if (_listenFd >= 0) {
        shutdown(_listenFd, SHUT_RDWR);
        close(_listenFd);
        _listenFd = -1;
    }
    [_fdLock unlock];
}

- (void)acceptLoop {
    @autoreleasepool {
        int listenFd = -1;
        while (_running && listenFd < 0) {
            listenFd = socket(AF_INET, SOCK_STREAM, 0);
            if (listenFd < 0) {
                [NSThread sleepForTimeInterval:1.0];
                continue;
            }
            int yes = 1;
            setsockopt(listenFd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
            struct sockaddr_in addr;
            memset(&addr, 0, sizeof(addr));
            addr.sin_family = AF_INET;
            addr.sin_addr.s_addr = htonl(INADDR_ANY);
            addr.sin_port = htons((uint16_t)_port);
            if (bind(listenFd, (struct sockaddr *)&addr, sizeof(addr)) != 0 ||
                listen(listenFd, 8) != 0) {
                QYLog(@"USB listen failed on %d: %s", _port, strerror(errno));
                close(listenFd);
                listenFd = -1;
                [NSThread sleepForTimeInterval:1.0];
                continue;
            }
            [_fdLock lock];
            _listenFd = listenFd;
            [_fdLock unlock];
            QYLog(@"USB listener ready on port %d", _port);
            if (_onConnectionState) _onConnectionState(NO, @"");
        }
        if (listenFd < 0) return;

        while (_running) {
            struct sockaddr_in peer;
            socklen_t peerLen = sizeof(peer);
            int client = accept(listenFd, (struct sockaddr *)&peer, &peerLen);
            if (client < 0) {
                if (errno == EINTR) continue;
                if (!_running) break;
                usleep(50 * 1000);
                continue;
            }
            int nodelay = 1;
            setsockopt(client, IPPROTO_TCP, TCP_NODELAY, &nodelay, sizeof(nodelay));
            struct timeval tv;
            tv.tv_sec = 1;
            tv.tv_usec = 0;
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
            [_fdLock lock];
            if (_activeClientFd >= 0 && _activeClientFd != client) {
                shutdown(_activeClientFd, SHUT_RDWR);
                QYLog(@"USB port %d: new client replaces old connection", _port);
            }
            _activeClientFd = client;
            [_fdLock unlock];
            [NSThread detachNewThreadSelector:@selector(clientThread:) toTarget:self withObject:@(client)];
        }
        [_fdLock lock];
        if (_listenFd >= 0) { close(_listenFd); _listenFd = -1; }
        [_fdLock unlock];
    }
}

- (void)clientThread:(NSNumber *)fdNumber {
    @autoreleasepool {
        int fd = [fdNumber intValue];
        NSMutableData *buffer = [NSMutableData data];
        uint8_t temp[8192];
        NSString *peer = [NSString stringWithFormat:@"port %d", _port];
        if (_onConnectionState) _onConnectionState(YES, peer);
        while (_running) {
            ssize_t n = recv(fd, temp, sizeof(temp), 0);
            if (n > 0) {
                [buffer appendBytes:temp length:(NSUInteger)n];
                BOOL closeConn = NO;
                while (buffer.length >= QY_WIRE_HEADER_SIZE) {
                    const uint8_t *hdr = (const uint8_t *)buffer.bytes;
                    if (memcmp(hdr, "BLM1", 4) != 0) {
                        QYLog(@"USB bad magic on port %d", _port);
                        closeConn = YES;
                        break;
                    }
                    uint8_t type = hdr[5];
                    uint8_t flags = hdr[6];
                    uint32_t length = QYReadBE32(hdr + 8);
                    uint64_t timestamp = QYReadBE64(hdr + 12);
                    if (length > QY_WIRE_MAX_PAYLOAD) {
                        QYLog(@"USB payload too large %u on port %d", length, _port);
                        closeConn = YES;
                        break;
                    }
                    NSUInteger fullLen = QY_WIRE_HEADER_SIZE + length;
                    if (buffer.length < fullLen) break;
                    NSData *payload = [buffer subdataWithRange:NSMakeRange(QY_WIRE_HEADER_SIZE, length)];
                    if (_onPacket) _onPacket(type, flags, timestamp, payload);
                    [buffer replaceBytesInRange:NSMakeRange(0, fullLen) withBytes:NULL length:0];
                }
                if (closeConn) break;
            } else if (n == 0) {
                break;
            } else {
                if (errno == EAGAIN || errno == EWOULDBLOCK) {
                    if (!_running) break;
                    continue;
                }
                if (errno == EINTR) continue;
                break;
            }
        }
        BOOL wasActive = NO;
        [_fdLock lock];
        if (_activeClientFd == fd) {
            _activeClientFd = -1;
            wasActive = YES;
        }
        [_fdLock unlock];
        close(fd);
        if (wasActive && _onConnectionState) _onConnectionState(NO, peer);
    }
}

@end
