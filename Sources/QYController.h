#ifndef QYController_h
#define QYController_h

#import "QYCommon.h"
#import "QYConfig.h"

@interface QYController : NSObject

+ (instancetype)shared;

- (void)start;
- (BOOL)isEnabled;
- (BOOL)isMicEnabled;
- (void)setEnabled:(BOOL)enabled;
- (void)setMicEnabled:(BOOL)enabled;
- (void)applyConfigAndRestart;

// Hooks call these on AVFoundation capture queues. Return +1 retained or NULL.
- (CMSampleBufferRef)newVideoSampleBufferForOriginal:(CMSampleBufferRef)original CF_RETURNS_RETAINED;
- (CMSampleBufferRef)newAudioSampleBufferForOriginal:(CMSampleBufferRef)original CF_RETURNS_RETAINED;

// Preview overlay support.
- (void)registerPreviewLayer:(AVCaptureVideoPreviewLayer *)previewLayer;

// Multi-line status text for the floating panel.
- (NSString *)statusText;

@end

#endif /* QYController_h */
