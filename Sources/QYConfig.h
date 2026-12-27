#import "QYCommon.h"

#ifndef QYConfig_h
#define QYConfig_h

extern NSString *const QYConfigChangedNotification;

@interface QYConfig : NSObject

@property (nonatomic, assign) BOOL enabled;          // substitute camera video
@property (nonatomic, assign) BOOL micEnabled;       // substitute microphone audio
@property (nonatomic, copy)   NSString *transport;   // @"lan" / @"usb" / @"auto"
@property (nonatomic, copy)   NSString *pcHost;      // LAN PC ip / hostname
@property (nonatomic, assign) NSInteger hlsPort;
@property (nonatomic, assign) NSInteger httpAudioPort;
@property (nonatomic, assign) NSInteger videoPort;   // USB video/control port
@property (nonatomic, assign) NSInteger audioPort;   // USB audio port
@property (nonatomic, assign) BOOL autoEnableUSB;    // auto enable when USB packets arrive
@property (nonatomic, assign) BOOL mirror;           // horizontal mirror
@property (nonatomic, assign) NSInteger rotation;    // 0 / 90 / 180 / 270
@property (nonatomic, assign) BOOL blendEnabled;     // blend virtual frame with real camera
@property (nonatomic, assign) double blendOpacity;   // 0..1 virtual opacity
@property (nonatomic, assign) BOOL periodicCamera;   // periodically pass through real camera
@property (nonatomic, assign) NSInteger periodicInterval; // seconds per cycle
@property (nonatomic, assign) NSInteger periodicDuration; // seconds to show real camera
@property (nonatomic, copy)   NSString *localVideoPath; // selected local video file
@property (nonatomic, assign) NSInteger localDisplayMode; // 0=完整显示, 1=铺满画面
@property (nonatomic, assign) BOOL localLoop;        // loop local video (default YES)
@property (nonatomic, assign) NSInteger audioMode;   // 0=外放试听, 1=内录（预留）
@property (nonatomic, assign) BOOL audioFollowVideo; // 声音跟随画面（预留）
@property (nonatomic, assign) double micMixVolume;    // 原麦克风混入音量 0..1（默认约0.1）
@property (nonatomic, assign) NSInteger audioInjectDelayMs; // 送入麦克风/PCM 的延迟补偿（毫秒，0..2000）

+ (instancetype)shared;

- (NSURL *)hlsURL;
- (NSURL *)httpAudioURL;
- (NSString *)transportDisplayName;
- (void)save;
- (void)reload;

@end

#endif /* QYConfig_h */
