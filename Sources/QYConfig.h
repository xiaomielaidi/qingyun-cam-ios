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

+ (instancetype)shared;

- (NSURL *)hlsURL;
- (NSURL *)httpAudioURL;
- (NSString *)transportDisplayName;
- (void)save;
- (void)reload;

@end

#endif /* QYConfig_h */
