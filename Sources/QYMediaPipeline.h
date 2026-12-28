#ifndef QYMediaPipeline_h
#define QYMediaPipeline_h

#import "QYCommon.h"

// ---------------------------------------------------------------------------
// Pipeline: owns the latest remote video frame and PCM ring buffer, and builds
// replacement CMSampleBuffers that match the original camera/microphone buffers.
// ---------------------------------------------------------------------------
typedef NS_ENUM(NSInteger, QYAudioSyncMode) {
    QYAudioSyncModeUSB = 1,
    QYAudioSyncModeLocal = 2,
    QYAudioSyncModeLAN = 3,
};

@interface QYMediaPipeline : NSObject

+ (instancetype)shared;

- (void)setAudioSyncMode:(QYAudioSyncMode)mode;
- (void)setLANAudioTargetDelay:(double)seconds;
- (void)setLocalAudioPCMData:(NSData *)pcm startPTS:(double)startPTS loops:(BOOL)loops;
- (void)setLocalVideoClockPTS:(double)pts hostTime:(double)hostTime rate:(double)rate generation:(NSUInteger)generation;
- (void)handleMemoryWarning;

- (void)setLatestVideoPixelBuffer:(CVPixelBufferRef)pixelBuffer;
- (void)resetVideo;
- (BOOL)videoReady;
- (NSString *)videoInfoString;

- (void)appendAudioPCM:(NSData *)pcm;
- (void)resetAudio;
- (BOOL)audioReady;
- (NSString *)audioInfoString;
// Render resampled mono OBS PCM as float (-1..1) for arbitrary capture paths.
- (BOOL)renderOBSFloatFrames:(NSUInteger)frames sampleRate:(double)sampleRate into:(float *)out;

// Return +1 retained replacement sample buffer, or NULL to keep original.
- (CMSampleBufferRef)newVideoSampleBufferForOriginal:(CMSampleBufferRef)original CF_RETURNS_RETAINED;
- (CMSampleBufferRef)newAudioSampleBufferForOriginal:(CMSampleBufferRef)original CF_RETURNS_RETAINED;

// Frame for the floating preview overlay (AVSampleBufferDisplayLayer).
- (CMSampleBufferRef)newDisplaySampleBufferFromLatestVideo CF_RETURNS_RETAINED;

@end

// ---------------------------------------------------------------------------
// Speaker monitor: plays OBS/PC PCM through the phone speaker when mic
// replacement is OFF (external monitoring before going live).
// ---------------------------------------------------------------------------
@interface QYAudioMonitor : NSObject
+ (instancetype)shared;
- (void)appendPCM:(NSData *)pcm;
- (void)start;
- (void)stop;
@property (nonatomic, readonly, getter=isRunning) BOOL running;
@end

// ---------------------------------------------------------------------------
// LAN video source: pulls HLS from the PC MediaMTX server and extracts frames.
// ---------------------------------------------------------------------------
@interface QYHLSVideoSource : NSObject
@property (nonatomic, copy) void (^onPixelBuffer)(CVPixelBufferRef pixelBuffer);
@property (nonatomic, copy) void (^onStatus)(NSString *status);
- (instancetype)initWithURL:(NSURL *)url;
- (void)start;
- (void)stop;
@end

// ---------------------------------------------------------------------------
// Local video source: loop-play a video selected from Photos / Files.
// ---------------------------------------------------------------------------
@interface QYLocalVideoSource : NSObject
@property (nonatomic, assign) BOOL loops;
@property (nonatomic, copy) void (^onPixelBuffer)(CVPixelBufferRef pixelBuffer);
@property (nonatomic, copy) void (^onAudioPCM)(NSData *pcm);
@property (nonatomic, copy) void (^onStatus)(NSString *status);
- (instancetype)initWithURL:(NSURL *)url;
- (void)start;
- (void)stop;
@end

// ---------------------------------------------------------------------------
// LAN audio source: streams raw pcm_s16le 48k mono from the PC audio service.
// ---------------------------------------------------------------------------
@interface QYHttpAudioSource : NSObject
@property (nonatomic, copy) void (^onData)(NSData *data);
@property (nonatomic, copy) void (^onStatus)(NSString *status);
- (instancetype)initWithURL:(NSURL *)url;
- (void)start;
- (void)stop;
@end

// ---------------------------------------------------------------------------
// H.264 decoder used for USB direct mode (AVCC NALUs + SPS/PPS config packet).
// ---------------------------------------------------------------------------
@interface QYH264Decoder : NSObject
@property (nonatomic, copy) void (^onPixelBuffer)(CVPixelBufferRef pixelBuffer);
- (void)setSPS:(NSData *)sps pps:(NSData *)pps;
- (void)decodeAVCCPayload:(NSData *)payload;
- (void)reset;
@end

// ---------------------------------------------------------------------------
// TCP listener for USB direct mode (usbmux connects to device ports 29100/29101)
// and parses the "BLM1" packet framing.
// ---------------------------------------------------------------------------
@interface QYTCPServer : NSObject
@property (nonatomic, assign, readonly) int port;
@property (nonatomic, copy) void (^onPacket)(uint8_t type, uint8_t flags, uint64_t timestampMs, NSData *payload);
@property (nonatomic, copy) void (^onConnectionState)(BOOL connected, NSString *peer);
- (instancetype)initWithPort:(int)port;
- (void)start;
- (void)stop;
@end

#endif /* QYMediaPipeline_h */
