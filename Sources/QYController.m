#import "QYController.h"
#import "QYMediaPipeline.h"
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>

static const void *kQYPreviewDisplayLayerKey = &kQYPreviewDisplayLayerKey;

@interface QYController () {
    QYHLSVideoSource *_hlsSource;
    QYLocalVideoSource *_localSource;
    QYHttpAudioSource *_httpAudioSource;
    QYTCPServer *_videoServer;
    QYTCPServer *_audioServer;
    QYH264Decoder *_decoder;
    NSHashTable *_previewLayers;
    CADisplayLink *_previewLink;
    BOOL _started;
    NSString *_lanKey;
    NSString *_localKey;
    NSString *_usbKey;
    BOOL _usbVideoConnected;
    BOOL _usbAudioConnected;
    NSString *_lanVideoStatus;
    NSString *_lanAudioStatus;
    NSString *_localStatus;
    NSString *_usbStatus;
    BOOL _usbFPSOptimized;
    BOOL _usbFrameRateOverridden;
    CMTime _usbOriginalMinFrameDuration;
    CMTime _usbOriginalMaxFrameDuration;
    BOOL _loggedFirstUSBPacket;
    BOOL _loggedFirstUSBFrame;
    BOOL _loggedFirstUSBAudio;
    BOOL _loggedFirstAudioHook;
    BOOL _appInBackground;
}
- (void)startUSBServers;
- (void)stopUSBServers;
- (BOOL)usbTransportActive;
- (void)updateUSBListeners;
- (void)updateSources;
- (void)stopLANSources;
- (void)stopLocalSource;
- (void)optimizeUSBCameraFrameRate;
- (void)handleVideoChannelPacketType:(uint8_t)type flags:(uint8_t)flags timestamp:(uint64_t)ts payload:(NSData *)payload;
- (void)handleAudioChannelPacketType:(uint8_t)type flags:(uint8_t)flags timestamp:(uint64_t)ts payload:(NSData *)payload;
- (void)handleDecodedVideo:(CVPixelBufferRef)pixelBuffer;
- (void)setupPreviewLink;
- (void)updateAudioMonitor;
@end

@implementation QYController

+ (instancetype)shared {
    static QYController *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[QYController alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _previewLayers = [NSHashTable weakObjectsHashTable];
        _decoder = [[QYH264Decoder alloc] init];
        _lanKey = @"";
        _localKey = @"";
        _usbKey = @"";
        _lanVideoStatus = @"未启动";
        _lanAudioStatus = @"未启动";
        _localStatus = @"未选择本地视频";
        _usbStatus = @"USB 监听未启动";
        __weak typeof(self) weakSelf = self;
        _decoder.onPixelBuffer = ^(CVPixelBufferRef pixelBuffer) {
            [weakSelf handleDecodedVideo:pixelBuffer];
        };
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(configDidChange:)
                                                     name:QYConfigChangedNotification
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(appDidEnterBackground:)
                                                     name:UIApplicationDidEnterBackgroundNotification
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(appWillEnterForeground:)
                                                     name:UIApplicationWillEnterForegroundNotification
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(memoryWarning:)
                                                     name:UIApplicationDidReceiveMemoryWarningNotification
                                                   object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)start {
    if (_started) return;
    _started = YES;
    // 启动时画面替换默认关闭；麦克风替换默认打开（开播前可关闭以开启外放试听）
    QYConfig *cfg = [QYConfig shared];
    cfg.enabled = NO;
    cfg.micEnabled = YES;
    cfg.audioInjectDelayMs = 0;
    [cfg save];
    QYLog(@"QYController start (enabled=off, mic=on default, audio delay=0)");
    dispatch_async(dispatch_get_main_queue(), ^{
        [self setupPreviewLink];
        [self updateUSBListeners];
        [self updateSources];
        [self updateAudioMonitor];
    });
}

- (void)memoryWarning:(NSNotification *)note {
    [[QYMediaPipeline shared] handleMemoryWarning];
}

- (void)configDidChange:(NSNotification *)note {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updateUSBListeners];
        [self updateSources];
        [self updateAudioMonitor];
    });
}

- (void)updateAudioMonitor {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self updateAudioMonitor]; });
        return;
    }
    QYConfig *cfg = [QYConfig shared];
    BOOL shouldMonitor = (!cfg.micEnabled) && !_appInBackground;
    if (shouldMonitor) {
        [[QYAudioMonitor shared] start];
    } else {
        [[QYAudioMonitor shared] stop];
    }
}

- (BOOL)isEnabled {
    return [QYConfig shared].enabled;
}

- (BOOL)isMicEnabled {
    return [QYConfig shared].micEnabled;
}

- (void)setEnabled:(BOOL)enabled {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self setEnabled:enabled]; });
        return;
    }
    QYConfig *cfg = [QYConfig shared];
    if (cfg.enabled == enabled) return;
    cfg.enabled = enabled;
    QYLog(@"replacement %@", enabled ? @"ON" : @"OFF");
    if (enabled) {
        [[QYMediaPipeline shared] resetAudio];
    }
    [cfg save];
}

- (void)setMicEnabled:(BOOL)enabled {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self setMicEnabled:enabled]; });
        return;
    }
    QYConfig *cfg = [QYConfig shared];
    if (cfg.micEnabled == enabled) return;
    cfg.micEnabled = enabled;
    QYLog(@"mic replacement %@ (micMix=%.0f%%)", enabled ? @"ON" : @"OFF", cfg.micMixVolume * 100.0);
    if (enabled) {
        // Drop stale buffered PCM collected while monitoring before switching to mic injection.
        [[QYMediaPipeline shared] resetAudio];
    }
    [cfg save];
}

- (void)applyConfigAndRestart {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self applyConfigAndRestart]; });
        return;
    }
    QYConfig *cfg = [QYConfig shared];
    // Force LAN sources to be rebuilt with the new host/ports.
    _lanKey = @"__force__";
    [[QYMediaPipeline shared] resetAudio];
    [[QYMediaPipeline shared] resetVideo];
    [self updateUSBListeners];
    [self updateSources];
    [self updateAudioMonitor];
}

#pragma mark - USB direct mode

- (void)updateUSBListeners {
    QYConfig *cfg = [QYConfig shared];
    NSString *key = [NSString stringWithFormat:@"%ld|%ld", (long)cfg.videoPort, (long)cfg.audioPort];
    if ([key isEqualToString:_usbKey] && _videoServer && _audioServer) return;
    _usbKey = key;
    [self stopUSBServers];
    [self startUSBServers];
}

- (void)startUSBServers {
    QYConfig *cfg = [QYConfig shared];
    __weak typeof(self) weakSelf = self;
    _videoServer = [[QYTCPServer alloc] initWithPort:(int)cfg.videoPort];
    _videoServer.onPacket = ^(uint8_t type, uint8_t flags, uint64_t timestampMs, NSData *payload) {
        [weakSelf handleVideoChannelPacketType:type flags:flags timestamp:timestampMs payload:payload];
    };
    _videoServer.onConnectionState = ^(BOOL connected, NSString *peer) {
        if (connected) {
            QYLog(@"USB video client connected: %@", peer);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            QYController *strongSelf = weakSelf;
            if (strongSelf) {
                strongSelf->_usbVideoConnected = connected;
                strongSelf->_usbStatus = connected ? @"USB 画面通道已连接" : @"USB 等待电脑连接";
                [strongSelf updateSources];
            }
        });
    };
    _audioServer = [[QYTCPServer alloc] initWithPort:(int)cfg.audioPort];
    _audioServer.onPacket = ^(uint8_t type, uint8_t flags, uint64_t timestampMs, NSData *payload) {
        [weakSelf handleAudioChannelPacketType:type flags:flags timestamp:timestampMs payload:payload];
    };
    _audioServer.onConnectionState = ^(BOOL connected, NSString *peer) {
        if (connected) {
            QYLog(@"USB audio client connected: %@", peer);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            QYController *strongSelf = weakSelf;
            if (strongSelf) {
                strongSelf->_usbAudioConnected = connected;
                if (connected && strongSelf->_usbStatus.length == 0) strongSelf->_usbStatus = @"USB 声音通道已连接";
                [strongSelf updateSources];
            }
        });
    };
    [_videoServer start];
    [_audioServer start];
    _usbStatus = [NSString stringWithFormat:@"USB 等待电脑连接 %ld/%ld", (long)cfg.videoPort, (long)cfg.audioPort];
}

- (void)stopUSBServers {
    [_videoServer stop];
    [_audioServer stop];
    _videoServer = nil;
    _audioServer = nil;
    if (_usbFrameRateOverridden) {
        AVCaptureDevice *videoDevice = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo];
        if (videoDevice) {
            NSError *error = nil;
            if ([videoDevice lockForConfiguration:&error]) {
                if (CMTIME_IS_VALID(_usbOriginalMinFrameDuration)) videoDevice.activeVideoMinFrameDuration = _usbOriginalMinFrameDuration;
                if (CMTIME_IS_VALID(_usbOriginalMaxFrameDuration)) videoDevice.activeVideoMaxFrameDuration = _usbOriginalMaxFrameDuration;
                [videoDevice unlockForConfiguration];
            }
        }
        _usbFrameRateOverridden = NO;
    }
}

- (BOOL)usbTransportActive {
    QYConfig *cfg = [QYConfig shared];
    return [cfg.transport isEqualToString:@"usb"] || [cfg.transport isEqualToString:@"auto"];
}

- (void)handleVideoChannelPacketType:(uint8_t)type flags:(uint8_t)flags timestamp:(uint64_t)ts payload:(NSData *)payload {
    if (![self usbTransportActive]) return;
    QYConfig *cfg = [QYConfig shared];
    if (type == QY_PKT_CONFIG) {
        if (payload.length < 4) return;
        const uint8_t *bytes = payload.bytes;
        uint16_t spsLen = QYReadBE16(bytes);
        if (payload.length < 2 + spsLen + 2) return;
        NSData *sps = [payload subdataWithRange:NSMakeRange(2, spsLen)];
        uint16_t ppsLen = QYReadBE16(bytes + 2 + spsLen);
        if (payload.length < 4 + spsLen + ppsLen) return;
        NSData *pps = [payload subdataWithRange:NSMakeRange(4 + spsLen, ppsLen)];
        QYLog(@"USB config SPS=%u bytes, PPS=%u bytes", (unsigned)spsLen, (unsigned)ppsLen);
        [_decoder setSPS:sps pps:pps];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_usbStatus = @"USB 已收到视频配置(SPS/PPS)";
        });
        if (!self->_usbFPSOptimized) {
            self->_usbFPSOptimized = YES;
            dispatch_async(dispatch_get_main_queue(), ^{ [self optimizeUSBCameraFrameRate]; });
        }
    } else if (type == QY_PKT_VIDEO) {
        if (payload.length == 0) return;
        if (!self->_loggedFirstUSBPacket) {
            self->_loggedFirstUSBPacket = YES;
            QYLog(@"USB first video packet: len=%lu flags=%u ts=%llu", (unsigned long)payload.length, flags, (unsigned long long)ts);
            dispatch_async(dispatch_get_main_queue(), ^{
                self->_usbStatus = @"USB 已收到视频数据，等待解码";
            });
        }
        if (!self->_usbFPSOptimized) {
            self->_usbFPSOptimized = YES;
            dispatch_async(dispatch_get_main_queue(), ^{ [self optimizeUSBCameraFrameRate]; });
        }
        [_decoder decodeAVCCPayload:payload];
    } else if (type == QY_PKT_HEARTBEAT) {
        // heartbeat, keep alive
    }
}

- (void)handleDecodedVideo:(CVPixelBufferRef)pixelBuffer {
    QYConfig *cfg = [QYConfig shared];
    if ([cfg.transport isEqualToString:@"lan"]) return;
    if (!_loggedFirstUSBFrame) {
        _loggedFirstUSBFrame = YES;
        QYLog(@"USB first decoded frame: %zux%zu format=%u", CVPixelBufferGetWidth(pixelBuffer), CVPixelBufferGetHeight(pixelBuffer), CVPixelBufferGetPixelFormatType(pixelBuffer));
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_usbStatus = @"USB 已解码画面，请在面板点开始替换";
        });
    }
    [[QYMediaPipeline shared] setLatestVideoPixelBuffer:pixelBuffer];
}

- (void)handleAudioChannelPacketType:(uint8_t)type flags:(uint8_t)flags timestamp:(uint64_t)ts payload:(NSData *)payload {
    if (![self usbTransportActive]) return;
    if (type == QY_PKT_AUDIO && payload.length > 0) {
        if (!_loggedFirstUSBAudio) {
            _loggedFirstUSBAudio = YES;
            QYLog(@"USB first audio packet: len=%lu", (unsigned long)payload.length);
            dispatch_async(dispatch_get_main_queue(), ^{
                self->_usbStatus = @"USB 已收到音频数据";
            });
        }
        [[QYMediaPipeline shared] setAudioSyncMode:QYAudioSyncModeUSB];
        [[QYMediaPipeline shared] appendAudioPCM:payload];
    }
}

#pragma mark - LAN mode

- (void)stopLANSources {
    [_hlsSource stop];
    [_httpAudioSource stop];
    _hlsSource = nil;
    _httpAudioSource = nil;
    _lanVideoStatus = @"未启动";
    _lanAudioStatus = @"未启动";
}

- (void)updateSources {
    QYConfig *cfg = [QYConfig shared];
    BOOL isLANMode = [cfg.transport isEqualToString:@"lan"] || [cfg.transport isEqualToString:@"auto"];
    BOOL isLocalMode = [cfg.transport isEqualToString:@"local"];
    BOOL autoWithUSB = [cfg.transport isEqualToString:@"auto"] && (_usbVideoConnected || _usbAudioConnected);
    BOOL wantLAN = cfg.enabled && isLANMode && !autoWithUSB;
    NSURL *hlsURL = [cfg hlsURL];
    NSURL *audioURL = [cfg httpAudioURL];
    NSString *key = [NSString stringWithFormat:@"%d|%@|%@", wantLAN, hlsURL.absoluteString ?: @"", audioURL.absoluteString ?: @""];
    if (![key isEqualToString:_lanKey]) {
        _lanKey = key;
        BOOL wasLAN = (_hlsSource != nil || _httpAudioSource != nil);
        if (!wantLAN) {
            if (wasLAN) [self stopLANSources];
        } else if (!hlsURL || !audioURL) {
            _lanVideoStatus = @"未填写电脑 IP";
            _lanAudioStatus = @"未填写电脑 IP";
        } else {
            if (wasLAN) [self stopLANSources];
            __weak typeof(self) weakSelf = self;
            _hlsSource = [[QYHLSVideoSource alloc] initWithURL:hlsURL];
            _hlsSource.onPixelBuffer = ^(CVPixelBufferRef pixelBuffer) {
                if (weakSelf) [[QYMediaPipeline shared] setLatestVideoPixelBuffer:pixelBuffer];
            };
            _hlsSource.onStatus = ^(NSString *status) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    QYController *strongSelf = weakSelf;
                    if (strongSelf) strongSelf->_lanVideoStatus = status ?: @"";
                });
            };
            _httpAudioSource = [[QYHttpAudioSource alloc] initWithURL:audioURL];
            _httpAudioSource.onData = ^(NSData *data) {
                [[QYMediaPipeline shared] setAudioSyncMode:QYAudioSyncModeLAN];
                [[QYMediaPipeline shared] appendAudioPCM:data];
            };
            _httpAudioSource.onStatus = ^(NSString *status) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    QYController *strongSelf = weakSelf;
                    if (strongSelf) strongSelf->_lanAudioStatus = status ?: @"";
                });
            };
            [_hlsSource start];
            [_httpAudioSource start];
        }
    }

    BOOL wantLocal = cfg.enabled && isLocalMode && cfg.localVideoPath.length > 0;
    NSString *localKey = [NSString stringWithFormat:@"%d|%@|%d", wantLocal, cfg.localVideoPath ?: @"", cfg.localLoop];
    if (![localKey isEqualToString:_localKey]) {
        _localKey = localKey;
        [self stopLocalSource];
        if (!wantLocal) {
            _localStatus = isLocalMode ? (cfg.localVideoPath.length ? @"本地视频未启用" : @"未选择本地视频") : @"本地视频未启用";
        } else {
            _localStatus = @"本地视频启动中";
            __weak typeof(self) weakSelf = self;
            [[QYMediaPipeline shared] resetAudio];
            _localSource = [[QYLocalVideoSource alloc] initWithURL:[NSURL fileURLWithPath:cfg.localVideoPath]];
            _localSource.loops = cfg.localLoop;
            _localSource.onPixelBuffer = ^(CVPixelBufferRef pixelBuffer) {
                if (weakSelf) [[QYMediaPipeline shared] setLatestVideoPixelBuffer:pixelBuffer];
            };
            _localSource.onAudioPCM = ^(NSData *pcm) {
                [[QYMediaPipeline shared] setAudioSyncMode:QYAudioSyncModeLocal];
                [[QYMediaPipeline shared] appendAudioPCM:pcm];
            };
            _localSource.onStatus = ^(NSString *status) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    QYController *strongSelf = weakSelf;
                    if (strongSelf) strongSelf->_localStatus = status ?: @"";
                });
            };
            [_localSource start];
        }
    }
    (void)isLANMode;
}

- (void)stopLocalSource {
    if (_localSource) {
        [_localSource stop];
        _localSource = nil;
        [[QYMediaPipeline shared] resetAudio];
    }
}

#pragma mark - Hook entry points

- (CMSampleBufferRef)newVideoSampleBufferForOriginal:(CMSampleBufferRef)original CF_RETURNS_RETAINED {
    QYConfig *cfg = [QYConfig shared];
    if (!cfg.enabled) return NULL;
    QYMediaPipeline *pipeline = [QYMediaPipeline shared];
    if (![pipeline videoReady]) return NULL;
    return [pipeline newVideoSampleBufferForOriginal:original];
}

- (CMSampleBufferRef)newAudioSampleBufferForOriginal:(CMSampleBufferRef)original CF_RETURNS_RETAINED {
    QYConfig *cfg = [QYConfig shared];
    QYMediaPipeline *pipeline = [QYMediaPipeline shared];
    if (!_loggedFirstAudioHook) {
        _loggedFirstAudioHook = YES;
        QYLog(@"audio hook first call: enabled=%d mic=%d audioReady=%d (%@)", cfg.enabled, cfg.micEnabled, [pipeline audioReady], [pipeline audioInfoString]);
    }
    if (!cfg.enabled || !cfg.micEnabled) return NULL;
    if (![pipeline audioReady]) return NULL;
    return [pipeline newAudioSampleBufferForOriginal:original];
}


- (void)optimizeUSBCameraFrameRate {
    AVCaptureDevice *device = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo];
    if (!device) return;
    BOOL supports30 = NO;
    for (AVFrameRateRange *range in device.activeFormat.videoSupportedFrameRateRanges) {
        if (range.maxFrameRate >= 30.0) { supports30 = YES; break; }
    }
    if (!supports30) return;
    NSError *error = nil;
    if ([device lockForConfiguration:&error]) {
        if (!_usbFrameRateOverridden) {
            _usbOriginalMinFrameDuration = device.activeVideoMinFrameDuration;
            _usbOriginalMaxFrameDuration = device.activeVideoMaxFrameDuration;
            _usbFrameRateOverridden = YES;
        }
        CMTime fps = CMTimeMake(1, 30);
        device.activeVideoMinFrameDuration = fps;
        device.activeVideoMaxFrameDuration = fps;
        [device unlockForConfiguration];
        QYLog(@"USB frame rate set to 30fps on %@", device.localizedName);
    } else if (error) {
        QYLog(@"USB frame rate config failed: %@", error.localizedDescription);
    }
}

- (void)appDidEnterBackground:(NSNotification *)note {
    dispatch_async(dispatch_get_main_queue(), ^{
        self->_appInBackground = YES;
        [self updateAudioMonitor];
        [self stopUSBServers];
        self->_usbKey = @"__background__";
        self->_usbStatus = @"后台释放 USB 端口";
    });
}

- (void)appWillEnterForeground:(NSNotification *)note {
    dispatch_async(dispatch_get_main_queue(), ^{
        self->_appInBackground = NO;
        if (![self->_usbKey isEqualToString:@"__background__"]) {
            [self updateAudioMonitor];
            return;
        }
        self->_usbKey = @"";
        [self updateUSBListeners];
        [self updateSources];
        [self updateAudioMonitor];
    });
}

#pragma mark - Preview overlay

- (void)setupPreviewLink {
    if (_previewLink) return;
    _previewLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(onPreviewTick:)];
    _previewLink.preferredFramesPerSecond = 15;
    [_previewLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
}

- (void)registerPreviewLayer:(AVCaptureVideoPreviewLayer *)previewLayer {
    if (!previewLayer) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!previewLayer) return;
        @synchronized (self->_previewLayers) {
            [self->_previewLayers addObject:previewLayer];
        }
        AVSampleBufferDisplayLayer *dl = objc_getAssociatedObject(previewLayer, kQYPreviewDisplayLayerKey);
        if (!dl) {
            dl = [[AVSampleBufferDisplayLayer alloc] init];
            dl.videoGravity = AVLayerVideoGravityResizeAspectFill;
            dl.backgroundColor = [UIColor blackColor].CGColor;
            dl.hidden = YES;
            objc_setAssociatedObject(previewLayer, kQYPreviewDisplayLayerKey, dl, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            QYLog(@"attached preview overlay to %@", previewLayer);
        }
        dl.frame = previewLayer.bounds;
        if (dl.superlayer != previewLayer) {
            [previewLayer addSublayer:dl];
        }
    });
}

- (void)onPreviewTick:(CADisplayLink *)link {
    NSArray *layers;
    @synchronized (_previewLayers) {
        layers = [_previewLayers.allObjects copy];
    }
    if (layers.count == 0) return;
    QYConfig *cfg = [QYConfig shared];
    BOOL show = cfg.enabled && [[QYMediaPipeline shared] videoReady];
    CMSampleBufferRef sampleBuffer = NULL;
    if (show) {
        sampleBuffer = [[QYMediaPipeline shared] newDisplaySampleBufferFromLatestVideo];
    }
    for (AVCaptureVideoPreviewLayer *preview in layers) {
        AVSampleBufferDisplayLayer *dl = objc_getAssociatedObject(preview, kQYPreviewDisplayLayerKey);
        if (!dl) continue;
        if (dl.superlayer != preview) {
            dl.frame = preview.bounds;
            [preview addSublayer:dl];
        } else if (!CGRectEqualToRect(dl.frame, preview.bounds)) {
            dl.frame = preview.bounds;
        }
        if (!show || !sampleBuffer) {
            dl.hidden = YES;
            continue;
        }
        dl.hidden = NO;
        if (dl.status == AVQueuedSampleBufferRenderingStatusFailed) {
            [dl flush];
        }
        if (dl.readyForMoreMediaData) {
            [dl enqueueSampleBuffer:sampleBuffer];
        }
    }
    if (sampleBuffer) CFRelease(sampleBuffer);
}

#pragma mark - Status

- (NSString *)statusText {
    QYConfig *cfg = [QYConfig shared];
    QYMediaPipeline *pipeline = [QYMediaPipeline shared];
    NSString *state = cfg.enabled ? @"已开启" : @"未开启";
    return [NSString stringWithFormat:
            @"开关: %@  麦克风: %@\n模式: %@  电脑: %@\n视频: %@\n音频: %@\nLAN: %@ / %@\n本地: %@\nUSB: %@ (通道 视频:%@ 音频:%@)",
            state,
            cfg.micEnabled ? @"替换" : @"原声",
            [cfg transportDisplayName],
            cfg.pcHost ?: @"",
            [pipeline videoInfoString],
            [pipeline audioInfoString],
            _lanVideoStatus ?: @"-",
            _lanAudioStatus ?: @"-",
            _localStatus ?: @"-",
            _usbStatus ?: @"-",
            _usbVideoConnected ? @"连" : @"断",
            _usbAudioConnected ? @"连" : @"断"];
}

@end
