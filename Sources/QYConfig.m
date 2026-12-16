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
        kQYKeyAutoEnableUSB : @YES,
    }];
    _enabled       = [d boolForKey:kQYKeyEnabled];
    _micEnabled    = [d boolForKey:kQYKeyMicEnabled];
    _transport     = [d stringForKey:kQYKeyTransport] ?: @"auto";
    _pcHost        = [d stringForKey:kQYKeyPcHost] ?: @"192.168.1.100";
    _hlsPort       = [d integerForKey:kQYKeyHlsPort];
    _httpAudioPort = [d integerForKey:kQYKeyHttpAudioPort];
    _videoPort     = [d integerForKey:kQYKeyVideoPort];
    _audioPort     = [d integerForKey:kQYKeyAudioPort];
    _autoEnableUSB = [d boolForKey:kQYKeyAutoEnableUSB];
    if (_hlsPort <= 0 || _hlsPort > 65535) _hlsPort = QY_DEFAULT_HLS_PORT;
    if (_httpAudioPort <= 0 || _httpAudioPort > 65535) _httpAudioPort = QY_DEFAULT_HTTP_AUDIO_PORT;
    if (_videoPort <= 0 || _videoPort > 65535) _videoPort = QY_DEFAULT_VIDEO_PORT;
    if (_audioPort <= 0 || _audioPort > 65535) _audioPort = QY_DEFAULT_AUDIO_PORT;
    if (_pcHost.length == 0) _pcHost = @"192.168.1.100";
    if (![_transport isEqualToString:@"lan"] &&
        ![_transport isEqualToString:@"usb"]) {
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
    return @"自动";
}

@end
