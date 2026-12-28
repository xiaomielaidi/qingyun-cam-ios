#import "QYCommon.h"
#import "QYController.h"
#import "QYOverlay.h"
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#import <unistd.h>

static const void *kQYVideoProxyKey = &kQYVideoProxyKey;
static const void *kQYAudioProxyKey = &kQYAudioProxyKey;

@class QYVideoDelegateProxy;
@class QYAudioDelegateProxy;

#pragma mark - Video delegate proxy

@interface QYVideoDelegateProxy : NSObject <AVCaptureVideoDataOutputSampleBufferDelegate>
@property (nonatomic, strong) id originalDelegate;
@property (nonatomic, weak) AVCaptureVideoDataOutput *output;
@end

@implementation QYVideoDelegateProxy

- (void)captureOutput:(AVCaptureOutput *)output didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer fromConnection:(AVCaptureConnection *)connection {
    @autoreleasepool {
        id delegate = self.originalDelegate;
        CMSampleBufferRef replacement = NULL;
        @try {
            replacement = [[QYController shared] newVideoSampleBufferForOriginal:sampleBuffer];
        } @catch (NSException *e) {
            QYLog(@"substitute video exception: %@", e);
        }
        CMSampleBufferRef toSend = replacement ? replacement : sampleBuffer;
        if ([delegate respondsToSelector:@selector(captureOutput:didOutputSampleBuffer:fromConnection:)]) {
            @try {
                [delegate captureOutput:output didOutputSampleBuffer:toSend fromConnection:connection];
            } @catch (NSException *e) {
                QYLog(@"host video delegate exception: %@", e);
            }
        }
        if (replacement) CFRelease(replacement);
    }
}


- (BOOL)respondsToSelector:(SEL)aSelector {
    if ([super respondsToSelector:aSelector]) return YES;
    return [self.originalDelegate respondsToSelector:aSelector];
}

- (id)forwardingTargetForSelector:(SEL)aSelector {
    if ([self.originalDelegate respondsToSelector:aSelector]) return self.originalDelegate;
    return [super forwardingTargetForSelector:aSelector];
}

@end

#pragma mark - Audio delegate proxy

@interface QYAudioDelegateProxy : NSObject <AVCaptureAudioDataOutputSampleBufferDelegate>
@property (nonatomic, strong) id originalDelegate;
@property (nonatomic, weak) AVCaptureAudioDataOutput *output;
@end

@implementation QYAudioDelegateProxy

- (void)captureOutput:(AVCaptureOutput *)output didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer fromConnection:(AVCaptureConnection *)connection {
    @autoreleasepool {
        id delegate = self.originalDelegate;
        CMSampleBufferRef replacement = NULL;
        @try {
            replacement = [[QYController shared] newAudioSampleBufferForOriginal:sampleBuffer];
        } @catch (NSException *e) {
            QYLog(@"substitute audio exception: %@", e);
        }
        CMSampleBufferRef toSend = replacement ? replacement : sampleBuffer;
        if ([delegate respondsToSelector:@selector(captureOutput:didOutputSampleBuffer:fromConnection:)]) {
            @try {
                [delegate captureOutput:output didOutputSampleBuffer:toSend fromConnection:connection];
            } @catch (NSException *e) {
                QYLog(@"host audio delegate exception: %@", e);
            }
        }
        if (replacement) CFRelease(replacement);
    }
}


- (BOOL)respondsToSelector:(SEL)aSelector {
    if ([super respondsToSelector:aSelector]) return YES;
    return [self.originalDelegate respondsToSelector:aSelector];
}

- (id)forwardingTargetForSelector:(SEL)aSelector {
    if ([self.originalDelegate respondsToSelector:aSelector]) return self.originalDelegate;
    return [super forwardingTargetForSelector:aSelector];
}

@end

#pragma mark - Swizzles

static void (*origSetVideoDelegate)(id, SEL, id, dispatch_queue_t) = NULL;
static void qySetVideoDelegate(id self, SEL _cmd, id delegate, dispatch_queue_t queue) {
    if (!delegate) {
        objc_setAssociatedObject(self, kQYVideoProxyKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (origSetVideoDelegate) origSetVideoDelegate(self, _cmd, nil, queue);
        return;
    }
    if ([delegate isKindOfClass:[QYVideoDelegateProxy class]]) {
        if (origSetVideoDelegate) origSetVideoDelegate(self, _cmd, delegate, queue);
        return;
    }
    QYLog(@"AVCaptureVideoDataOutput setSampleBufferDelegate: %@ queue=%p", NSStringFromClass([delegate class]), queue);
    QYVideoDelegateProxy *proxy = [[QYVideoDelegateProxy alloc] init];
    proxy.originalDelegate = delegate;
    proxy.output = (AVCaptureVideoDataOutput *)self;
    objc_setAssociatedObject(self, kQYVideoProxyKey, proxy, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (origSetVideoDelegate) origSetVideoDelegate(self, _cmd, proxy, queue);
}

static void (*origSetAudioDelegate)(id, SEL, id, dispatch_queue_t) = NULL;
static void qySetAudioDelegate(id self, SEL _cmd, id delegate, dispatch_queue_t queue) {
    if (!delegate) {
        objc_setAssociatedObject(self, kQYAudioProxyKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (origSetAudioDelegate) origSetAudioDelegate(self, _cmd, nil, queue);
        return;
    }
    if ([delegate isKindOfClass:[QYAudioDelegateProxy class]]) {
        if (origSetAudioDelegate) origSetAudioDelegate(self, _cmd, delegate, queue);
        return;
    }
    QYLog(@"AVCaptureAudioDataOutput setSampleBufferDelegate: %@ queue=%p", NSStringFromClass([delegate class]), queue);
    QYAudioDelegateProxy *proxy = [[QYAudioDelegateProxy alloc] init];
    proxy.originalDelegate = delegate;
    proxy.output = (AVCaptureAudioDataOutput *)self;
    objc_setAssociatedObject(self, kQYAudioProxyKey, proxy, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (origSetAudioDelegate) origSetAudioDelegate(self, _cmd, proxy, queue);
}

static id (*origPreviewInitWithSession)(id, SEL, AVCaptureSession *) = NULL;
static id qyPreviewInitWithSession(id self, SEL _cmd, AVCaptureSession *session) {
    self = origPreviewInitWithSession(self, _cmd, session);
    if (self) {
        [[QYController shared] registerPreviewLayer:(AVCaptureVideoPreviewLayer *)self];
    }
    return self;
}

static void (*origPreviewSetSession)(id, SEL, AVCaptureSession *) = NULL;
static void qyPreviewSetSession(id self, SEL _cmd, AVCaptureSession *session) {
    origPreviewSetSession(self, _cmd, session);
    if ([self isKindOfClass:[AVCaptureVideoPreviewLayer class]]) {
        [[QYController shared] registerPreviewLayer:(AVCaptureVideoPreviewLayer *)self];
    }
}

static void (*origSessionStartRunning)(id, SEL) = NULL;
static void qySessionStartRunning(id self, SEL _cmd) {
    AVCaptureSession *session = (AVCaptureSession *)self;
    @try {
        NSArray *outputs = session.outputs;
        NSMutableArray *desc = [NSMutableArray array];
        for (AVCaptureOutput *out in outputs) {
            [desc addObject:NSStringFromClass([out class])];
            if ([out isKindOfClass:[AVCaptureAudioDataOutput class]]) {
                AVCaptureAudioDataOutput *ao = (AVCaptureAudioDataOutput *)out;
                id del = ao.sampleBufferDelegate;
                dispatch_queue_t q = ao.sampleBufferCallbackQueue;
                QYLog(@"AVCaptureSession startRunning: audio output delegate=%@ queue=%p", del ? NSStringFromClass([del class]) : @"nil", q);
                if (del && q && ![del isKindOfClass:[QYAudioDelegateProxy class]]) {
                    qySetAudioDelegate(ao, @selector(setSampleBufferDelegate:queue:), del, q);
                }
            }
        }
        QYLog(@"AVCaptureSession startRunning outputs=%@", desc);
    } @catch (NSException *e) {
        QYLog(@"startRunning inspect exception: %@", e);
    }
    if (origSessionStartRunning) origSessionStartRunning(self, _cmd);
}

static BOOL (*origEngineStart)(id, SEL, NSError **) = NULL;
static BOOL qyEngineStart(id self, SEL _cmd, NSError **error) {
    QYLog(@"AVAudioEngine startAndReturnError called: %@", self);
    return origEngineStart ? origEngineStart(self, _cmd, error) : NO;
}

static IMP QYSwizzle(Class cls, SEL sel, IMP newImp) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) {
        QYLog(@"swizzle: method %@ not found on %@", NSStringFromSelector(sel), NSStringFromClass(cls));
        return NULL;
    }
    IMP old = method_getImplementation(m);
    method_setImplementation(m, newImp);
    return old;
}

__attribute__((constructor)) static void QYPluginInit(void) {
    @autoreleasepool {
        QYInstallCrashHandlers();
        QYLog(@"plugin loaded pid=%d bundle=%@", getpid(), NSBundle.mainBundle.bundleIdentifier);
        [QYConfig shared];
        origSetVideoDelegate = (void (*)(id, SEL, id, dispatch_queue_t))QYSwizzle([AVCaptureVideoDataOutput class],
                  @selector(setSampleBufferDelegate:queue:),
                  (IMP)qySetVideoDelegate);
        origSetAudioDelegate = (void (*)(id, SEL, id, dispatch_queue_t))QYSwizzle([AVCaptureAudioDataOutput class],
                  @selector(setSampleBufferDelegate:queue:),
                  (IMP)qySetAudioDelegate);
        // Preview layer overlay: cover the real camera preview with the virtual frame.
        origPreviewInitWithSession = (id (*)(id, SEL, AVCaptureSession *))QYSwizzle([AVCaptureVideoPreviewLayer class],
                  @selector(initWithSession:),
                  (IMP)qyPreviewInitWithSession);
        origPreviewSetSession = (void (*)(id, SEL, AVCaptureSession *))QYSwizzle([AVCaptureVideoPreviewLayer class],
                  @selector(setSession:),
                  (IMP)qyPreviewSetSession);
        origSessionStartRunning = (void (*)(id, SEL))QYSwizzle([AVCaptureSession class],
                  @selector(startRunning), (IMP)qySessionStartRunning);
        origEngineStart = (BOOL (*)(id, SEL, NSError **))QYSwizzle([AVAudioEngine class],
                  @selector(startAndReturnError:), (IMP)qyEngineStart);
        QYInstallAudioHooks();
        [[QYController shared] start];
        dispatch_async(dispatch_get_main_queue(), ^{
            [[QYOverlayController shared] show];
        });
    }
}
