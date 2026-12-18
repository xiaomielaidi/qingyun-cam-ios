#import "QYCommon.h"
#import "QYConfig.h"
#import "QYMediaPipeline.h"
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <objc/runtime.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <dlfcn.h>
#import <string.h>
#import <stdlib.h>
#import <math.h>
#import <unistd.h>
#import <mach/mach.h>

#pragma mark - Shared helpers

static float *QYRenderOBSForFrames(NSUInteger frames, double rate) {
    if (frames == 0 || rate < 8000.0 || rate > 192000.0) return NULL;
    QYMediaPipeline *pipeline = [QYMediaPipeline shared];
    if (![pipeline audioReady]) return NULL;
    float *obs = (float *)calloc(frames, sizeof(float));
    if (!obs) return NULL;
    if (![pipeline renderOBSFloatFrames:frames sampleRate:rate into:obs]) {
        free(obs);
        return NULL;
    }
    return obs;
}

static inline float QYClampMix(double v) {
    if (v > 1.0) return 1.0f;
    if (v < -1.0) return -1.0f;
    return (float)v;
}

#pragma mark - AVAudioEngine input tap

static BOOL gQYLoggedTapCallback = NO;
static BOOL gQYLoggedTapMixed = NO;
static BOOL gQYLoggedTapUnsupported = NO;

static void QYMixAVAudioBuffer(AVAudioPCMBuffer *buffer) {
    if (!buffer || buffer.frameLength == 0) return;
    AVAudioFormat *fmt = buffer.format;
    if (!fmt) return;
    NSUInteger frames = buffer.frameLength;
    UInt32 channels = fmt.channelCount;
    double rate = fmt.sampleRate;
    if (!gQYLoggedTapCallback) {
        gQYLoggedTapCallback = YES;
        QYLog(@"AVAudioEngine input tap callback: frames=%lu rate=%.0f ch=%u interleaved=%d common=%ld",
              (unsigned long)frames, rate, (unsigned)channels, fmt.isInterleaved ? 1 : 0, (long)fmt.commonFormat);
    }
    QYConfig *cfg = [QYConfig shared];
    if (!cfg.enabled || !cfg.micEnabled) return;
    if (channels == 0 || channels > 8) return;
    if (fmt.commonFormat != AVAudioPCMFormatFloat32) {
        if (!gQYLoggedTapUnsupported) {
            gQYLoggedTapUnsupported = YES;
            QYLog(@"AVAudioEngine tap format unsupported: common=%ld", (long)fmt.commonFormat);
        }
        return;
    }
    float *obs = QYRenderOBSForFrames(frames, rate);
    if (!obs) return;
    double gain = cfg.micMixVolume;
    if (gain < 0.0) gain = 0.0;
    if (gain > 1.0) gain = 1.0;
    if (fmt.isInterleaved) {
        float *data = buffer.floatChannelData[0];
        if (!data) { free(obs); return; }
        for (NSUInteger i = 0; i < frames; i++) {
            double o = (double)obs[i];
            for (UInt32 ch = 0; ch < channels; ch++) {
                NSUInteger idx = i * channels + ch;
                double v = o + (double)data[idx] * gain;
                data[idx] = QYClampMix(v);
            }
        }
    } else {
        float *const *planes = buffer.floatChannelData;
        if (!planes) { free(obs); return; }
        for (UInt32 ch = 0; ch < channels; ch++) {
            float *p = planes[ch];
            if (!p) continue;
            for (NSUInteger i = 0; i < frames; i++) {
                double v = (double)obs[i] + (double)p[i] * gain;
                p[i] = QYClampMix(v);
            }
        }
    }
    free(obs);
    if (!gQYLoggedTapMixed) {
        gQYLoggedTapMixed = YES;
        QYLog(@"AVAudioEngine tap mixed: frames=%lu rate=%.0f ch=%u interleaved=%d micMix=%.0f%%",
              (unsigned long)frames, rate, (unsigned)channels, fmt.isInterleaved ? 1 : 0, gain * 100.0);
    }
}

static void (*gOrigInstallTapOnBus)(id, SEL, AVAudioNodeBus, AVAudioFrameCount, AVAudioFormat *, AVAudioNodeTapBlock) = NULL;
static void (*gOrigInstallTapOnBusInput)(id, SEL, AVAudioNodeBus, AVAudioFrameCount, AVAudioFormat *, AVAudioNodeTapBlock) = NULL;

static void QYInstallTapOnBus(id self, SEL _cmd, AVAudioNodeBus bus, AVAudioFrameCount bufferSize, AVAudioFormat *format, AVAudioNodeTapBlock block) {
    Class inputCls = NSClassFromString(@"AVAudioInputNode");
    BOOL isInput = (inputCls && [self isKindOfClass:inputCls]) ||
                   [[NSStringFromClass([self class]) lowercaseString] containsString:@"input"];
    void (*origTap)(id, SEL, AVAudioNodeBus, AVAudioFrameCount, AVAudioFormat *, AVAudioNodeTapBlock) =
        (isInput && gOrigInstallTapOnBusInput) ? gOrigInstallTapOnBusInput : gOrigInstallTapOnBus;
    if (!origTap) return;
    if (!block) {
        origTap(self, _cmd, bus, bufferSize, format, block);
        return;
    }
    QYLog(@"AVAudioNode installTap: node=%@ bus=%u size=%u input=%d format=%@",
          NSStringFromClass([self class]), (unsigned)bus, (unsigned)bufferSize, isInput ? 1 : 0, format);
    AVAudioNodeTapBlock copied = [block copy];
    AVAudioNodeTapBlock wrapped = ^(AVAudioPCMBuffer *buffer, AVAudioTime *when) {
        if (isInput) {
            @try {
                QYMixAVAudioBuffer(buffer);
            } @catch (NSException *e) {
                QYLog(@"AVAudioEngine tap mix exception: %@", e);
            }
        }
        if (copied) copied(buffer, when);
    };
    origTap(self, _cmd, bus, bufferSize, format, wrapped);
}

#pragma mark - AudioQueue input

@interface QYAudioQueueContext : NSObject
@property (nonatomic, assign) AudioQueueInputCallback callback;
@property (nonatomic, assign) void *userData;
@property (nonatomic, assign) AudioStreamBasicDescription format;
@end

@implementation QYAudioQueueContext
@end

static NSMutableDictionary *gQYAudioQueueContexts = nil;
static NSLock *gQYAudioQueueLock = nil;
static BOOL gQYLoggedAudioQueueMix = NO;
static BOOL gQYLoggedAudioQueueUnsupported = NO;

static OSStatus (*gOrigAudioQueueNewInput)(const AudioStreamBasicDescription *, AudioQueueInputCallback, void *, CFRunLoopRef, CFStringRef, UInt32, AudioQueueRef *) = NULL;

static void QYMixAudioQueueBuffer(QYAudioQueueContext *ctx, AudioQueueBufferRef buffer) {
    if (!ctx || !buffer || !buffer->mAudioData || buffer->mAudioDataByteSize == 0) return;
    QYConfig *cfg = [QYConfig shared];
    if (!cfg.enabled || !cfg.micEnabled) return;
    AudioStreamBasicDescription f = ctx.format;
    if (f.mFormatID != kAudioFormatLinearPCM) return;
    if (f.mFormatFlags & kAudioFormatFlagIsBigEndian) return;
    UInt32 channels = f.mChannelsPerFrame;
    if (channels == 0 || channels > 8) return;
    if ((f.mFormatFlags & kAudioFormatFlagIsNonInterleaved) && channels > 1) {
        if (!gQYLoggedAudioQueueUnsupported) {
            gQYLoggedAudioQueueUnsupported = YES;
            QYLog(@"AudioQueue input format unsupported: non-interleaved ch=%u", (unsigned)channels);
        }
        return;
    }
    BOOL isFloat = (f.mFormatFlags & kAudioFormatFlagIsFloat) != 0;
    if ((isFloat && f.mBitsPerChannel != 32) || (!isFloat && f.mBitsPerChannel != 16)) return;
    UInt32 bytesPerSample = isFloat ? 4 : 2;
    UInt32 bytesPerFrame = bytesPerSample * channels;
    if (f.mBytesPerFrame != 0 && f.mBytesPerFrame != bytesPerFrame) return;
    UInt32 frames = buffer->mAudioDataByteSize / bytesPerFrame;
    if (frames == 0) return;
    double rate = f.mSampleRate > 0 ? f.mSampleRate : 48000.0;
    float *obs = QYRenderOBSForFrames(frames, rate);
    if (!obs) return;
    double gain = cfg.micMixVolume;
    if (gain < 0.0) gain = 0.0;
    if (gain > 1.0) gain = 1.0;
    if (isFloat) {
        float *p = (float *)buffer->mAudioData;
        for (NSUInteger i = 0; i < frames; i++) {
            double o = (double)obs[i];
            for (UInt32 ch = 0; ch < channels; ch++) {
                NSUInteger idx = i * channels + ch;
                double v = o + (double)p[idx] * gain;
                p[idx] = QYClampMix(v);
            }
        }
    } else {
        int16_t *p = (int16_t *)buffer->mAudioData;
        for (NSUInteger i = 0; i < frames; i++) {
            double o = (double)obs[i];
            for (UInt32 ch = 0; ch < channels; ch++) {
                NSUInteger idx = i * channels + ch;
                double v = o + ((double)p[idx] / 32768.0) * gain;
                float c = QYClampMix(v);
                long iv = lrint((double)c * 32767.0);
                if (iv > 32767) iv = 32767;
                if (iv < -32768) iv = -32768;
                p[idx] = (int16_t)iv;
            }
        }
    }
    free(obs);
    if (!gQYLoggedAudioQueueMix) {
        gQYLoggedAudioQueueMix = YES;
        QYLog(@"AudioQueue input mixed: frames=%lu rate=%.0f ch=%u %@ micMix=%.0f%%",
              (unsigned long)frames, rate, (unsigned)channels, isFloat ? @"float32" : @"int16", gain * 100.0);
    }
}

static void QYAudioQueueCallback(void *inUserData, AudioQueueRef inAQ, AudioQueueBufferRef inBuffer,
                                 const AudioTimeStamp *inStartTime, UInt32 inNumberPacketDescriptions,
                                 const AudioStreamPacketDescription *inPacketDescs) {
    QYAudioQueueContext *ctx = (__bridge QYAudioQueueContext *)inUserData;
    if (!ctx) return;
    @try {
        QYMixAudioQueueBuffer(ctx, inBuffer);
    } @catch (NSException *e) {
        QYLog(@"AudioQueue mix exception: %@", e);
    }
    if (ctx.callback) {
        ctx.callback(ctx.userData, inAQ, inBuffer, inStartTime, inNumberPacketDescriptions, inPacketDescs);
    }
}

static OSStatus QY_AudioQueueNewInput(const AudioStreamBasicDescription *inFormat, AudioQueueInputCallback inCallbackProc,
                                      void *inUserData, CFRunLoopRef inCallbackRunLoop, CFStringRef inCallbackRunLoopMode,
                                      UInt32 inFlags, AudioQueueRef *outAQ) {
    if (!gOrigAudioQueueNewInput) return -50;
    QYAudioQueueContext *ctx = [[QYAudioQueueContext alloc] init];
    ctx.callback = inCallbackProc;
    ctx.userData = inUserData;
    if (inFormat) ctx.format = *inFormat;
    OSStatus st = gOrigAudioQueueNewInput(inFormat, QYAudioQueueCallback, (__bridge void *)ctx,
                                          inCallbackRunLoop, inCallbackRunLoopMode, inFlags, outAQ);
    if (st == noErr && outAQ && *outAQ) {
        [gQYAudioQueueLock lock];
        if (!gQYAudioQueueContexts) gQYAudioQueueContexts = [NSMutableDictionary dictionary];
        NSValue *key = [NSValue valueWithPointer:(const void *)(*outAQ)];
        gQYAudioQueueContexts[key] = ctx;
        [gQYAudioQueueLock unlock];
        QYLog(@"AudioQueueNewInput hooked: aq=%p rate=%.0f ch=%u flags=0x%x", *outAQ,
              inFormat ? inFormat->mSampleRate : 0.0, inFormat ? inFormat->mChannelsPerFrame : 0,
              inFormat ? inFormat->mFormatFlags : 0);
    }
    return st;
}

#pragma mark - AudioUnit input

static OSStatus (*gOrigAudioUnitRender)(AudioUnit, AudioUnitRenderActionFlags *, const AudioTimeStamp *,
                                        UInt32, UInt32, AudioBufferList *) = NULL;
static BOOL gQYLoggedAudioUnitMix = NO;
static BOOL gQYLoggedAudioUnitUnsupported = NO;
static uint32_t gQYLoggedAudioUnitBuses = 0;
static double gQYAudioUnitRate = 0.0;

static double QYAudioUnitSampleRate(AudioUnit unit, UInt32 bus) {
    if (gQYAudioUnitRate >= 8000.0 && gQYAudioUnitRate <= 192000.0) return gQYAudioUnitRate;
    AudioStreamBasicDescription asbd;
    UInt32 size = sizeof(asbd);
    OSStatus st = AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, bus, &asbd, &size);
    if (st != noErr || asbd.mSampleRate < 8000.0) {
        size = sizeof(asbd);
        st = AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, bus, &asbd, &size);
    }
    if (st == noErr && asbd.mSampleRate >= 8000.0) {
        gQYAudioUnitRate = asbd.mSampleRate;
    } else {
        AVAudioSession *session = [AVAudioSession sharedInstance];
        double sr = session.sampleRate;
        gQYAudioUnitRate = (sr >= 8000.0) ? sr : 48000.0;
    }
    return gQYAudioUnitRate;
}

static void QYMixAudioUnitData(AudioBufferList *ioData, UInt32 frames, UInt32 bus, AudioUnit unit) {
    if (!ioData || frames == 0) return;
    QYConfig *cfg = [QYConfig shared];
    if (!cfg.enabled || !cfg.micEnabled) return;
    double rate = QYAudioUnitSampleRate(unit, bus);
    float *obs = QYRenderOBSForFrames(frames, rate);
    if (!obs) return;
    double gain = cfg.micMixVolume;
    if (gain < 0.0) gain = 0.0;
    if (gain > 1.0) gain = 1.0;
    BOOL mixed = NO;
    UInt32 bufCount = ioData->mNumberBuffers;
    for (UInt32 bi = 0; bi < bufCount; bi++) {
        AudioBuffer *ab = &ioData->mBuffers[bi];
        if (!ab->mData || ab->mNumberChannels == 0 || ab->mDataByteSize == 0) continue;
        UInt32 channels = ab->mNumberChannels;
        size_t denom = (size_t)frames * (size_t)channels;
        if (denom == 0 || (ab->mDataByteSize % denom) != 0) continue;
        UInt32 bytesPerSample = (UInt32)(ab->mDataByteSize / denom);
        if (bytesPerSample == 4) {
            float *p = (float *)ab->mData;
            for (NSUInteger i = 0; i < frames; i++) {
                double o = (double)obs[i];
                for (UInt32 ch = 0; ch < channels; ch++) {
                    NSUInteger idx = i * channels + ch;
                    double v = o + (double)p[idx] * gain;
                    p[idx] = QYClampMix(v);
                }
            }
            mixed = YES;
        } else if (bytesPerSample == 2) {
            int16_t *p = (int16_t *)ab->mData;
            for (NSUInteger i = 0; i < frames; i++) {
                double o = (double)obs[i];
                for (UInt32 ch = 0; ch < channels; ch++) {
                    NSUInteger idx = i * channels + ch;
                    double v = o + ((double)p[idx] / 32768.0) * gain;
                    float c = QYClampMix(v);
                    long iv = lrint((double)c * 32767.0);
                    if (iv > 32767) iv = 32767;
                    if (iv < -32768) iv = -32768;
                    p[idx] = (int16_t)iv;
                }
            }
            mixed = YES;
        } else if (!gQYLoggedAudioUnitUnsupported) {
            gQYLoggedAudioUnitUnsupported = YES;
            QYLog(@"AudioUnit input unsupported bytesPerSample=%u", (unsigned)bytesPerSample);
        }
    }
    free(obs);
    if (mixed && !gQYLoggedAudioUnitMix) {
        gQYLoggedAudioUnitMix = YES;
        QYLog(@"AudioUnit input mixed: bus=%u frames=%u buffers=%u rate=%.0f micMix=%.0f%%",
              (unsigned)bus, (unsigned)frames, (unsigned)bufCount, rate, gain * 100.0);
    }
}

static OSStatus QY_AudioUnitRender(AudioUnit inUnit, AudioUnitRenderActionFlags *ioActionFlags,
                                  const AudioTimeStamp *inTimeStamp, UInt32 inBusNumber,
                                  UInt32 inNumberFrames, AudioBufferList *ioData) {
    if (!gOrigAudioUnitRender) return -50;
    OSStatus st = gOrigAudioUnitRender(inUnit, ioActionFlags, inTimeStamp, inBusNumber, inNumberFrames, ioData);
    if (st != noErr) return st;
    if (!ioData || inNumberFrames == 0) return st;
    if (inBusNumber < 32) {
        uint32_t bit = 1u << inBusNumber;
        if ((gQYLoggedAudioUnitBuses & bit) == 0) {
            gQYLoggedAudioUnitBuses |= bit;
            QYLog(@"AudioUnitRender call: unit=%p bus=%u frames=%u buffers=%u", inUnit,
                  (unsigned)inBusNumber, (unsigned)inNumberFrames, (unsigned)ioData->mNumberBuffers);
        }
    }
    if (inBusNumber != 0) {
        @try {
            QYMixAudioUnitData(ioData, inNumberFrames, inBusNumber, inUnit);
        } @catch (NSException *e) {
            QYLog(@"AudioUnit mix exception: %@", e);
        }
    }
    return st;
}

#pragma mark - Extra detection hooks

static OSStatus (*gOrigAudioComponentInstanceNew)(AudioComponent, AudioComponentInstance *) = NULL;
static OSStatus (*gOrigAudioOutputUnitStart)(AudioUnit) = NULL;
static OSStatus (*gOrigAudioUnitSetProperty)(AudioUnit, AudioUnitPropertyID, AudioUnitScope, AudioUnitElement, const void *, UInt32) = NULL;
static OSStatus (*gOrigAudioQueueStart)(AudioQueueRef, const AudioTimeStamp *) = NULL;
static CMSampleBufferRef (*gOrigCMSampleBufferGetImageBuffer)(CMSampleBufferRef) = NULL;
static OSStatus (*gOrigAudioUnitAddRenderNotify)(AudioUnit, AURenderCallback, void *) = NULL;

static CMSampleBufferRef QY_CMSampleBufferGetImageBuffer(CMSampleBufferRef sbuf) {
    static int count = 0;
    if (count++ < 3) QYLog(@"TEST interpose CMSampleBufferGetImageBuffer called #%d", count);
    return gOrigCMSampleBufferGetImageBuffer ? gOrigCMSampleBufferGetImageBuffer(sbuf) : NULL;
}

static OSStatus QY_AudioComponentInstanceNew(AudioComponent inComponent, AudioComponentInstance *outInstance) {
    static int count = 0;
    OSStatus st = gOrigAudioComponentInstanceNew ? gOrigAudioComponentInstanceNew(inComponent, outInstance) : -50;
    if (count++ < 12) {
        QYLog(@"AudioComponentInstanceNew call: comp=%p -> unit=%p st=%d", inComponent, outInstance ? *outInstance : NULL, (int)st);
    }
    return st;
}

static OSStatus QY_AudioOutputUnitStart(AudioUnit ci) {
    static int count = 0;
    if (count++ < 12) QYLog(@"AudioOutputUnitStart call: unit=%p", ci);
    return gOrigAudioOutputUnitStart ? gOrigAudioOutputUnitStart(ci) : -50;
}

static OSStatus QY_AudioUnitSetProperty(AudioUnit inUnit, AudioUnitPropertyID inID, AudioUnitScope inScope,
                                        AudioUnitElement inElement, const void *inData, UInt32 inDataSize) {
    static int count = 0;
    if (count++ < 60) {
        QYLog(@"AudioUnitSetProperty call: unit=%p id=%u scope=%u elem=%u size=%u", inUnit, (unsigned)inID, (unsigned)inScope, (unsigned)inElement, (unsigned)inDataSize);
    }
    return gOrigAudioUnitSetProperty ? gOrigAudioUnitSetProperty(inUnit, inID, inScope, inElement, inData, inDataSize) : -50;
}

static OSStatus QY_AudioQueueStart(AudioQueueRef inAQ, const AudioTimeStamp *inStartTime) {
    static int count = 0;
    if (count++ < 12) QYLog(@"AudioQueueStart call: aq=%p", inAQ);
    return gOrigAudioQueueStart ? gOrigAudioQueueStart(inAQ, inStartTime) : -50;
}

static OSStatus QY_AudioUnitAddRenderNotify(AudioUnit inUnit, AURenderCallback inCallback, void *inRefCon) {
    static int count = 0;
    if (count++ < 12) QYLog(@"AudioUnitAddRenderNotify call: unit=%p cb=%p", inUnit, (void *)inCallback);
    return gOrigAudioUnitAddRenderNotify ? gOrigAudioUnitAddRenderNotify(inUnit, inCallback, inRefCon) : -50;
}

#pragma mark - Image interposition (manual GOT patching)

static const struct mach_header *gQYInterposedImages[256];
static int gQYInterposedImageCount = 0;

typedef struct {
    const char *name;
    void *original;
    void *replacement;
} QYRebindTarget;

static QYRebindTarget gQYRebindTargets[12];
static size_t gQYRebindTargetCount = 0;

static void QYAddRebindTarget(const char *name, void *orig, void *repl) {
    if (!orig || !repl) return;
    if (gQYRebindTargetCount < 12) {
        gQYRebindTargets[gQYRebindTargetCount].name = name;
        gQYRebindTargets[gQYRebindTargetCount].original = orig;
        gQYRebindTargets[gQYRebindTargetCount].replacement = repl;
        gQYRebindTargetCount++;
    }
}

// Patch every 8-byte slot in lazy/non-lazy symbol pointer sections whose value == target.
static int QYPatchImageForTargets(const struct mach_header *mh, const QYRebindTarget *targets, size_t targetCount) {
    if (!mh || mh->magic != MH_MAGIC_64 || targetCount == 0) return 0;
    int total = 0;
    const uint8_t *base = (const uint8_t *)mh;
    const struct load_command *lc = (const struct load_command *)(base + sizeof(struct mach_header_64));
    size_t page = (size_t)getpagesize();
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            const struct section_64 *sec = (const struct section_64 *)(seg + 1);
            for (uint32_t j = 0; j < seg->nsects; j++, sec++) {
                uint32_t stype = sec->flags & SECTION_TYPE;
                if (stype != S_LAZY_SYMBOL_POINTERS && stype != S_NON_LAZY_SYMBOL_POINTERS) continue;
                if (sec->size == 0) continue;
                uintptr_t start = (uintptr_t)base + sec->addr;
                uintptr_t pstart = start & ~(uintptr_t)(page - 1);
                size_t plen = (start + sec->size) - pstart;
                vm_protect(mach_task_self(), (vm_address_t)pstart, (vm_size_t)plen, FALSE, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
                for (size_t off = 0; off + sizeof(uintptr_t) <= sec->size; off += sizeof(uintptr_t)) {
                    uintptr_t cur = 0;
                    memcpy(&cur, (const void *)(start + off), sizeof(uintptr_t));
                    for (size_t t = 0; t < targetCount; t++) {
                        if (cur == (uintptr_t)targets[t].original) {
                            uintptr_t repl = (uintptr_t)targets[t].replacement;
                            memcpy((void *)(start + off), &repl, sizeof(uintptr_t));
                            total++;
                            break;
                        }
                    }
                }
                vm_protect(mach_task_self(), (vm_address_t)pstart, (vm_size_t)plen, FALSE, VM_PROT_READ);
            }
        }
        lc = (const struct load_command *)((const uint8_t *)lc + lc->cmdsize);
    }
    return total;
}

static pid_t (*gOrigGetPid)(void) = NULL;
static volatile int gQYGetPidTestHits = 0;
static pid_t QY_TestGetPid(void) {
    gQYGetPidTestHits++;
    return gOrigGetPid ? gOrigGetPid() : -1;
}

static void *(*gOrigAutoreleasePoolPush)(void) = NULL;
static volatile int gQYAutoreleaseHits = 0;
static void *QY_AutoreleasePoolPush(void) {
    if (gQYAutoreleaseHits < 5) QYLog(@"TEST app-image rebind objc_autoreleasePoolPush hit #%d", gQYAutoreleaseHits + 1);
    gQYAutoreleaseHits++;
    return gOrigAutoreleasePoolPush ? gOrigAutoreleasePoolPush() : NULL;
}

static void QYRunRebindSelfTest(void) {
    gOrigGetPid = (pid_t (*)(void))dlsym(RTLD_DEFAULT, "getpid");
    if (!gOrigGetPid) {
        QYLog(@"rebind self-test skipped: getpid unresolved");
        return;
    }
    Dl_info info;
    memset(&info, 0, sizeof(info));
    if (!dladdr((const void *)&QYRunRebindSelfTest, &info) || !info.dli_fbase) {
        QYLog(@"rebind self-test dladdr failed");
        return;
    }
    QYRebindTarget t = { "getpid", (void *)gOrigGetPid, (void *)QY_TestGetPid };
    int before = gQYGetPidTestHits;
    int patched = QYPatchImageForTargets((const struct mach_header *)info.dli_fbase, &t, 1);
    pid_t p = getpid();
    QYLog(@"rebind self-test: patched=%d hits %d->%d pid=%d", patched, before, gQYGetPidTestHits, (int)p);
}

static BOOL QYImageShouldInterpose(const struct mach_header *mh) {
    if (!mh) return NO;
    for (int i = 0; i < gQYInterposedImageCount; i++) {
        if (gQYInterposedImages[i] == mh) return NO;
    }
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        if (_dyld_get_image_header(i) == mh) {
            const char *name = _dyld_get_image_name(i);
            if (!name) return NO;
            if (strstr(name, "QingyunCam") != NULL) return NO;
            if (strstr(name, ".app/") != NULL) return YES;
            if (strstr(name, "AudioToolbox") != NULL) return YES;
            if (strstr(name, "AVFAudio") != NULL) return YES;
            if (strstr(name, "AVFoundation") != NULL) return YES;
            return NO;
        }
    }
    return NO;
}

static void QYInterposeImage(const struct mach_header *mh) {
    if (!QYImageShouldInterpose(mh)) return;
    int patched = QYPatchImageForTargets(mh, gQYRebindTargets, gQYRebindTargetCount);
    if (gQYInterposedImageCount < 256) {
        gQYInterposedImages[gQYInterposedImageCount++] = mh;
    }
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        if (_dyld_get_image_header(i) == mh) {
            const char *name = _dyld_get_image_name(i);
            if (name) {
                const char *base = strrchr(name, '/');
                QYLog(@"rebound image: %s (patched=%d)", base ? base + 1 : name, patched);
            }
            break;
        }
    }
}

static void QYImageAdded(const struct mach_header *mh, intptr_t slide) {
    (void)slide;
    QYInterposeImage(mh);
}

static void QYBuildRebindTargets(void) {
    gQYRebindTargetCount = 0;
    QYAddRebindTarget("AudioUnitRender", (void *)gOrigAudioUnitRender, (void *)QY_AudioUnitRender);
    QYAddRebindTarget("AudioUnitSetProperty", (void *)gOrigAudioUnitSetProperty, (void *)QY_AudioUnitSetProperty);
    QYAddRebindTarget("AudioOutputUnitStart", (void *)gOrigAudioOutputUnitStart, (void *)QY_AudioOutputUnitStart);
    QYAddRebindTarget("AudioQueueNewInput", (void *)gOrigAudioQueueNewInput, (void *)QY_AudioQueueNewInput);
    QYAddRebindTarget("AudioQueueStart", (void *)gOrigAudioQueueStart, (void *)QY_AudioQueueStart);
    QYAddRebindTarget("AudioComponentInstanceNew", (void *)gOrigAudioComponentInstanceNew, (void *)QY_AudioComponentInstanceNew);
    QYAddRebindTarget("AudioUnitAddRenderNotify", (void *)gOrigAudioUnitAddRenderNotify, (void *)QY_AudioUnitAddRenderNotify);
    gOrigAutoreleasePoolPush = (void *(*)(void))dlsym(RTLD_DEFAULT, "objc_autoreleasePoolPush");
    QYAddRebindTarget("objc_autoreleasePoolPush", (void *)gOrigAutoreleasePoolPush, (void *)QY_AutoreleasePoolPush);
}

static void QYInstallAudioInterpose(void) {
    QYBuildRebindTargets();
    if (gQYRebindTargetCount == 0) {
        QYLog(@"no rebind targets; audio hooks disabled");
        return;
    }
    QYRunRebindSelfTest();
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        QYInterposeImage(_dyld_get_image_header(i));
    }
    _dyld_register_func_for_add_image(QYImageAdded);
    QYLog(@"audio rebind installed: images=%d targets=%zu (AudioUnit=%d AudioQueue=%d)",
          gQYInterposedImageCount, gQYRebindTargetCount,
          gOrigAudioUnitRender ? 1 : 0, gOrigAudioQueueNewInput ? 1 : 0);
}

#pragma mark - Install

void QYInstallAudioHooks(void) {
    @autoreleasepool {
        gQYAudioQueueLock = [[NSLock alloc] init];
        gQYAudioQueueContexts = [NSMutableDictionary dictionary];

        SEL tapSel = @selector(installTapOnBus:bufferSize:format:block:);
        Method tapMethod = class_getInstanceMethod([AVAudioNode class], tapSel);
        if (tapMethod) {
            gOrigInstallTapOnBus = (void (*)(id, SEL, AVAudioNodeBus, AVAudioFrameCount, AVAudioFormat *, AVAudioNodeTapBlock))method_getImplementation(tapMethod);
            method_setImplementation(tapMethod, (IMP)QYInstallTapOnBus);
            Class inputCls = NSClassFromString(@"AVAudioInputNode");
            if (inputCls) {
                Method inputMethod = class_getInstanceMethod(inputCls, tapSel);
                if (inputMethod && method_getImplementation(inputMethod) != (IMP)QYInstallTapOnBus) {
                    gOrigInstallTapOnBusInput = (void (*)(id, SEL, AVAudioNodeBus, AVAudioFrameCount, AVAudioFormat *, AVAudioNodeTapBlock))method_getImplementation(inputMethod);
                    method_setImplementation(inputMethod, (IMP)QYInstallTapOnBus);
                }
            }
            QYLog(@"swizzled AVAudioNode installTapOnBus (inputOverride=%d)", gOrigInstallTapOnBusInput ? 1 : 0);
        } else {
            QYLog(@"AVAudioNode installTapOnBus not found");
        }

        void *audioToolbox = dlopen("/System/Library/Frameworks/AudioToolbox.framework/AudioToolbox", RTLD_LAZY);
        void *ath = RTLD_DEFAULT;
        gOrigAudioUnitRender = (OSStatus (*)(AudioUnit, AudioUnitRenderActionFlags *, const AudioTimeStamp *, UInt32, UInt32, AudioBufferList *))dlsym(ath, "AudioUnitRender");
        if (!gOrigAudioUnitRender) gOrigAudioUnitRender = (OSStatus (*)(AudioUnit, AudioUnitRenderActionFlags *, const AudioTimeStamp *, UInt32, UInt32, AudioBufferList *))dlsym(audioToolbox ? audioToolbox : RTLD_DEFAULT, "AudioUnitRender");
        gOrigAudioQueueNewInput = (OSStatus (*)(const AudioStreamBasicDescription *, AudioQueueInputCallback, void *, CFRunLoopRef, CFStringRef, UInt32, AudioQueueRef *))dlsym(ath, "AudioQueueNewInput");
        if (!gOrigAudioQueueNewInput) gOrigAudioQueueNewInput = (OSStatus (*)(const AudioStreamBasicDescription *, AudioQueueInputCallback, void *, CFRunLoopRef, CFStringRef, UInt32, AudioQueueRef *))dlsym(audioToolbox ? audioToolbox : RTLD_DEFAULT, "AudioQueueNewInput");
        gOrigAudioComponentInstanceNew = (OSStatus (*)(AudioComponent, AudioComponentInstance *))dlsym(ath, "AudioComponentInstanceNew");
        gOrigAudioOutputUnitStart = (OSStatus (*)(AudioUnit))dlsym(ath, "AudioOutputUnitStart");
        gOrigAudioUnitSetProperty = (OSStatus (*)(AudioUnit, AudioUnitPropertyID, AudioUnitScope, AudioUnitElement, const void *, UInt32))dlsym(ath, "AudioUnitSetProperty");
        gOrigAudioQueueStart = (OSStatus (*)(AudioQueueRef, const AudioTimeStamp *))dlsym(ath, "AudioQueueStart");
        gOrigAudioUnitAddRenderNotify = (OSStatus (*)(AudioUnit, AURenderCallback, void *))dlsym(ath, "AudioUnitAddRenderNotify");
        void *coreMedia = dlopen("/System/Library/Frameworks/CoreMedia.framework/CoreMedia", RTLD_LAZY);
        gOrigCMSampleBufferGetImageBuffer = (CMSampleBufferRef (*)(CMSampleBufferRef))dlsym(coreMedia ? coreMedia : RTLD_DEFAULT, "CMSampleBufferGetImageBuffer");
        if (!gOrigCMSampleBufferGetImageBuffer) gOrigCMSampleBufferGetImageBuffer = (CMSampleBufferRef (*)(CMSampleBufferRef))dlsym(RTLD_DEFAULT, "CMSampleBufferGetImageBuffer");
        QYLog(@"audio detect originals: newUnit=%p startUnit=%p setProp=%p qStart=%p addNotify=%p", (void*)gOrigAudioComponentInstanceNew, (void*)gOrigAudioOutputUnitStart, (void*)gOrigAudioUnitSetProperty, (void*)gOrigAudioQueueStart, (void*)gOrigAudioUnitAddRenderNotify);
        QYLog(@"audio hook originals: AudioUnitRender=%p AudioQueueNewInput=%p", (void *)gOrigAudioUnitRender, (void *)gOrigAudioQueueNewInput);
        QYInstallAudioInterpose();
    }
}
