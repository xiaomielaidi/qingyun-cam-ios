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

+ (instancetype)shared;

- (NSURL *)hlsURL;
- (NSURL *)httpAudioURL;
- (NSString *)transportDisplayName;
- (void)save;
- (void)reload;

@end

#endif /* QYConfig_h */
