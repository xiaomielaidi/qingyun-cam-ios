#import "QYConfig.h"

NSString *const QYConfigChangedNotification = @"QYConfigChangedNotification";

static NSString *const kQYKeyEnabled         = @"qy.enabled";
static NSString *const kQYKeyMicEnabled      = @"qy.micEnabled";
static NSString *const kQYKeyTransport       = @"qy.transport";
static NSString *const kQYKeyPcHost          = @"qy.pcHost";
static NSString *const kQYKeyHlsPort         = @"qy.hlsPort";
static NSString *const kQYKeyHttpAudioPort   = @"qy.httpAudioPort";
static NSString *const kQYKeyVideoPort       = @"qy.videoPort";
static NSString *const kQYKeyAudioPort       = @"qy.audioPort";
static NSString *const kQYKeyAutoEnableUSB   = @"qy.autoEnableUSB";
static NSString *const kQYKeyMirror          = @"qy.videoMirror";
static NSString *const kQYKeyRotation        = @"qy.videoRotation";
static NSString *const kQYKeyBlendEnabled    = @"qy.blendEnabled";
static NSString *const kQYKeyBlendOpacity    = @"qy.blendOpacity";
static NSString *const kQYKeyPeriodicCamera  = @"qy.periodicCamera";
static NSString *const kQYKeyPeriodicInterval= @"qy.periodicInterval";
static NSString *const kQYKeyPeriodicDuration= @"qy.periodicDuration";
static NSString *const kQYKeyLocalVideoPath  = @"qy.localVideoPath";
static NSString *const kQYKeyLocalDisplayMode= @"qy.localDisplayMode";
static NSString *const kQYKeyLocalLoop       = @"qy.localLoop";
static NSString *const kQYKeyAudioMode       = @"qy.audioMode";
static NSString *const kQYKeyAudioFollowVideo= @"qy.audioFollowVideo";
static NSString *const kQYKeyMicMixVolume    = @"qy.micMixVolume";
static NSString *const kQYKeyAudioInjectDelay= @"qy.audioInjectDelayMs";
static NSString *const kQYKeyDefaultsVersion = @"qy.defaultsVersion";

@implementation QYConfig

+ (instancetype)shared {
    static QYConfig *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[QYConfig alloc] init];
        [instance reload];
    });
    return instance;
}

- (void)reload {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d registerDefaults:@{
        kQYKeyEnabled       : @NO,
        kQYKeyMicEnabled    : @YES,
        kQYKeyTransport     : @"auto",
        kQYKeyPcHost        : @"192.168.1.100",
        kQYKeyHlsPort       : @(QY_DEFAULT_HLS_PORT),
        kQYKeyHttpAudioPort : @(QY_DEFAULT_HTTP_AUDIO_PORT),
        kQYKeyVideoPort     : @(QY_DEFAULT_VIDEO_PORT),
        kQYKeyAudioPort     : @(QY_DEFAULT_AUDIO_PORT),
        kQYKeyAutoEnableUSB : @NO,
        kQYKeyMirror        : @NO,
        kQYKeyRotation      : @0,
        kQYKeyBlendEnabled  : @YES,
        kQYKeyBlendOpacity  : @0.95,
        kQYKeyPeriodicCamera: @NO,
        kQYKeyPeriodicInterval : @7200,
        kQYKeyPeriodicDuration : @2,
        kQYKeyLocalVideoPath   : @"",
        kQYKeyLocalDisplayMode : @0,
        kQYKeyLocalLoop        : @YES,
        kQYKeyAudioMode        : @0,
        kQYKeyAudioFollowVideo : @YES,
        kQYKeyMicMixVolume     : @0.05,
        kQYKeyAudioInjectDelay : @0,
    }];
    NSInteger defaultsVersion = [d integerForKey:kQYKeyDefaultsVersion];
    if (defaultsVersion < 2) {
        [d setBool:YES forKey:kQYKeyBlendEnabled];
        [d setDouble:0.95 forKey:kQYKeyBlendOpacity];
        [d setDouble:0.05 forKey:kQYKeyMicMixVolume];
        [d setInteger:2 forKey:kQYKeyDefaultsVersion];
        [d synchronize];
    }
    _enabled       = [d boolForKey:kQYKeyEnabled];
    _micEnabled    = [d boolForKey:kQYKeyMicEnabled];
    _transport     = [d stringForKey:kQYKeyTransport] ?: @"auto";
    _pcHost        = [d stringForKey:kQYKeyPcHost] ?: @"192.168.1.100";
    _hlsPort       = [d integerForKey:kQYKeyHlsPort];
    _httpAudioPort = [d integerForKey:kQYKeyHttpAudioPort];
    _videoPort     = [d integerForKey:kQYKeyVideoPort];
    _audioPort     = [d integerForKey:kQYKeyAudioPort];
    _autoEnableUSB = [d boolForKey:kQYKeyAutoEnableUSB];
    _mirror        = [d boolForKey:kQYKeyMirror];
    _rotation      = [d integerForKey:kQYKeyRotation];
    _blendEnabled  = [d boolForKey:kQYKeyBlendEnabled];
    _blendOpacity  = [d doubleForKey:kQYKeyBlendOpacity];
    _periodicCamera = [d boolForKey:kQYKeyPeriodicCamera];
    _periodicInterval = [d integerForKey:kQYKeyPeriodicInterval];
    _periodicDuration = [d integerForKey:kQYKeyPeriodicDuration];
    _localVideoPath = [d stringForKey:kQYKeyLocalVideoPath] ?: @"";
    _localDisplayMode = [d integerForKey:kQYKeyLocalDisplayMode];
    _localLoop      = [d boolForKey:kQYKeyLocalLoop];
    _audioMode      = [d integerForKey:kQYKeyAudioMode];
    _audioFollowVideo = [d boolForKey:kQYKeyAudioFollowVideo];
    _micMixVolume   = [d doubleForKey:kQYKeyMicMixVolume];
    _audioInjectDelayMs = [d integerForKey:kQYKeyAudioInjectDelay];
    if (_hlsPort <= 0 || _hlsPort > 65535) _hlsPort = QY_DEFAULT_HLS_PORT;
    if (_httpAudioPort <= 0 || _httpAudioPort > 65535) _httpAudioPort = QY_DEFAULT_HTTP_AUDIO_PORT;
    if (_videoPort <= 0 || _videoPort > 65535) _videoPort = QY_DEFAULT_VIDEO_PORT;
    if (_audioPort <= 0 || _audioPort > 65535) _audioPort = QY_DEFAULT_AUDIO_PORT;
    if (_pcHost.length == 0) _pcHost = @"192.168.1.100";
    if (_rotation % 90 != 0) _rotation = 0;
    _rotation = ((_rotation % 360) + 360) % 360;
    if (_localDisplayMode != 0 && _localDisplayMode != 1) _localDisplayMode = 0;
    if (_audioMode != 0 && _audioMode != 1) _audioMode = 0;
    if (_periodicInterval < 5) _periodicInterval = 7200;
    if (_periodicDuration < 1) _periodicDuration = 2;
    if (_periodicDuration >= _periodicInterval) _periodicDuration = MAX(1, _periodicInterval / 4);
    if (_blendOpacity < 0.0) _blendOpacity = 0.0;
    if (_blendOpacity > 1.0) _blendOpacity = 1.0;
    if (_micMixVolume < 0.0) _micMixVolume = 0.0;
    if (_micMixVolume > 1.0) _micMixVolume = 1.0;
    if (_audioInjectDelayMs < 0) _audioInjectDelayMs = 0;
    if (_audioInjectDelayMs > 5000) _audioInjectDelayMs = 5000;
    if (![_transport isEqualToString:@"lan"] &&
        ![_transport isEqualToString:@"usb"] &&
        ![_transport isEqualToString:@"local"]) {
        _transport = @"auto";
    }
}

- (void)save {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setBool:_enabled forKey:kQYKeyEnabled];
    [d setBool:_micEnabled forKey:kQYKeyMicEnabled];
    [d setObject:_transport forKey:kQYKeyTransport];
    [d setObject:_pcHost forKey:kQYKeyPcHost];
    [d setInteger:_hlsPort forKey:kQYKeyHlsPort];
    [d setInteger:_httpAudioPort forKey:kQYKeyHttpAudioPort];
    [d setInteger:_videoPort forKey:kQYKeyVideoPort];
    [d setInteger:_audioPort forKey:kQYKeyAudioPort];
    [d setBool:_autoEnableUSB forKey:kQYKeyAutoEnableUSB];
    [d setBool:_mirror forKey:kQYKeyMirror];
    [d setInteger:_rotation forKey:kQYKeyRotation];
    [d setBool:_blendEnabled forKey:kQYKeyBlendEnabled];
    [d setDouble:_blendOpacity forKey:kQYKeyBlendOpacity];
    [d setBool:_periodicCamera forKey:kQYKeyPeriodicCamera];
    [d setInteger:_periodicInterval forKey:kQYKeyPeriodicInterval];
    [d setInteger:_periodicDuration forKey:kQYKeyPeriodicDuration];
    [d setObject:_localVideoPath ?: @"" forKey:kQYKeyLocalVideoPath];
    [d setInteger:_localDisplayMode forKey:kQYKeyLocalDisplayMode];
    [d setBool:_localLoop forKey:kQYKeyLocalLoop];
    [d setInteger:_audioMode forKey:kQYKeyAudioMode];
    [d setBool:_audioFollowVideo forKey:kQYKeyAudioFollowVideo];
    [d setDouble:_micMixVolume forKey:kQYKeyMicMixVolume];
    [d setInteger:_audioInjectDelayMs forKey:kQYKeyAudioInjectDelay];
    [d setInteger:2 forKey:kQYKeyDefaultsVersion];
    [d synchronize];
    [[NSNotificationCenter defaultCenter] postNotificationName:QYConfigChangedNotification object:self];
}

- (NSURL *)hlsURL {
    NSString *host = [self.pcHost stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (host.length == 0) return nil;
    if ([host containsString:@":"] && ![host hasPrefix:@"["]) {
        host = [NSString stringWithFormat:@"[%@]", host];
    }
    NSString *s = [NSString stringWithFormat:@"http://%@:%ld/obs/index.m3u8", host, (long)self.hlsPort];
    return [NSURL URLWithString:s];
}

- (NSURL *)httpAudioURL {
    NSString *host = [self.pcHost stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (host.length == 0) return nil;
    if ([host containsString:@":"] && ![host hasPrefix:@"["]) {
        host = [NSString stringWithFormat:@"[%@]", host];
    }
    NSString *s = [NSString stringWithFormat:@"http://%@:%ld/obs/audio.pcm", host, (long)self.httpAudioPort];
    return [NSURL URLWithString:s];
}

- (NSString *)transportDisplayName {
    if ([self.transport isEqualToString:@"lan"]) return @"局域网";
    if ([self.transport isEqualToString:@"usb"]) return @"数据线直连";
    if ([self.transport isEqualToString:@"local"]) return @"本地视频";
    return @"自动";
}

@end
