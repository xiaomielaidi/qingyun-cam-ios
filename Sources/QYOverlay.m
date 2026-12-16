#import "QYOverlay.h"
#import "QYConfig.h"
#import "QYController.h"
#import <UIKit/UIKit.h>

@interface QYOverlayWindow : UIWindow
@end

@implementation QYOverlayWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self.rootViewController.view) return nil;
    return hit;
}

- (BOOL)canBecomeKeyWindow {
    return YES;
}

@end

@interface QYOverlayRootViewController : UIViewController <UITextFieldDelegate>
@property (nonatomic, strong) UIButton *floatButton;
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UISegmentedControl *transportControl;
@property (nonatomic, strong) UITextField *hostField;
@property (nonatomic, strong) UISwitch *enableSwitch;
@property (nonatomic, strong) UISwitch *micSwitch;
@property (nonatomic, strong) UIButton *applyButton;
@property (nonatomic, strong) UIButton *closeButton;
@property (nonatomic, strong) UILabel *hintLabel;
@property (nonatomic, strong) NSTimer *statusTimer;
@end

@implementation QYOverlayRootViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];

    // Floating button
    self.floatButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.floatButton.titleLabel.font = [UIFont boldSystemFontOfSize:11];
    self.floatButton.titleLabel.numberOfLines = 2;
    self.floatButton.layer.cornerRadius = 29;
    self.floatButton.layer.borderWidth = 1.5;
    self.floatButton.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.86];
    [self.floatButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [self.floatButton addTarget:self action:@selector(onFloatTap:) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.floatButton];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onPan:)];
    [self.floatButton addGestureRecognizer:pan];
    UILongPressGestureRecognizer *longPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(onLongPress:)];
    longPress.minimumPressDuration = 0.5;
    [self.floatButton addGestureRecognizer:longPress];

    // Panel
    self.panel = [[UIView alloc] initWithFrame:CGRectZero];
    self.panel.backgroundColor = [UIColor colorWithRed:0.06 green:0.09 blue:0.12 alpha:0.96];
    self.panel.layer.cornerRadius = 16;
    self.panel.layer.borderWidth = 1;
    self.panel.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.12].CGColor;
    self.panel.hidden = YES;
    [self.view addSubview:self.panel];

    self.titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.titleLabel.text = @"箐云推流插件";
    self.titleLabel.textColor = [UIColor whiteColor];
    self.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    [self.panel addSubview:self.titleLabel];

    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.statusLabel.textColor = [UIColor colorWithWhite:0.86 alpha:1];
    self.statusLabel.font = [UIFont monospacedSystemFontOfSize:10.5 weight:UIFontWeightRegular];
    self.statusLabel.numberOfLines = 0;
    self.statusLabel.lineBreakMode = NSLineBreakByWordWrapping;
    self.statusLabel.text = @"正在初始化…";
    [self.panel addSubview:self.statusLabel];

    self.transportControl = [[UISegmentedControl alloc] initWithItems:@[@"自动", @"局域网", @"USB"]];
    self.transportControl.selectedSegmentIndex = 0;
    [self.transportControl addTarget:self action:@selector(onTransportChanged:) forControlEvents:UIControlEventValueChanged];
    [self.panel addSubview:self.transportControl];

    self.hostField = [[UITextField alloc] initWithFrame:CGRectZero];
    self.hostField.placeholder = @"电脑局域网 IP，例如 192.168.1.100";
    self.hostField.textColor = [UIColor whiteColor];
    self.hostField.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
    self.hostField.layer.cornerRadius = 8;
    self.hostField.font = [UIFont systemFontOfSize:13];
    self.hostField.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    self.hostField.returnKeyType = UIReturnKeyDone;
    self.hostField.delegate = self;
    self.hostField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.hostField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.hostField.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 8, 1)];
    self.hostField.leftViewMode = UITextFieldViewModeAlways;
    [self.panel addSubview:self.hostField];

    UILabel *enableLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    enableLabel.tag = 101;
    enableLabel.text = @"替换摄像头";
    enableLabel.textColor = [UIColor whiteColor];
    enableLabel.font = [UIFont systemFontOfSize:13];
    [self.panel addSubview:enableLabel];

    self.enableSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
    [self.enableSwitch addTarget:self action:@selector(onEnableSwitch:) forControlEvents:UIControlEventValueChanged];
    [self.panel addSubview:self.enableSwitch];

    UILabel *micLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    micLabel.tag = 102;
    micLabel.text = @"替换麦克风";
    micLabel.textColor = [UIColor whiteColor];
    micLabel.font = [UIFont systemFontOfSize:13];
    [self.panel addSubview:micLabel];

    self.micSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
    [self.micSwitch addTarget:self action:@selector(onMicSwitch:) forControlEvents:UIControlEventValueChanged];
    [self.panel addSubview:self.micSwitch];

    self.hintLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.hintLabel.textColor = [UIColor colorWithWhite:0.62 alpha:1];
    self.hintLabel.font = [UIFont systemFontOfSize:10.5];
    self.hintLabel.numberOfLines = 0;
    [self.panel addSubview:self.hintLabel];

    self.applyButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.applyButton setTitle:@"保存并重连" forState:UIControlStateNormal];
    [self.applyButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.applyButton.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    self.applyButton.backgroundColor = [UIColor colorWithRed:0.23 green:0.51 blue:0.96 alpha:1];
    self.applyButton.layer.cornerRadius = 8;
    [self.applyButton addTarget:self action:@selector(onApply:) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:self.applyButton];

    self.closeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.closeButton setTitle:@"收起面板" forState:UIControlStateNormal];
    [self.closeButton setTitleColor:[UIColor colorWithWhite:0.85 alpha:1] forState:UIControlStateNormal];
    self.closeButton.titleLabel.font = [UIFont systemFontOfSize:12];
    self.closeButton.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
    self.closeButton.layer.cornerRadius = 8;
    [self.closeButton addTarget:self action:@selector(onClosePanel:) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:self.closeButton];

    [self syncUIFromConfig];

    self.statusTimer = [NSTimer scheduledTimerWithTimeInterval:0.5 target:self selector:@selector(onTimer:) userInfo:nil repeats:YES];
}

- (void)dealloc {
    [self.statusTimer invalidate];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect b = self.view.bounds;
    if (self.floatButton.frame.size.width == 0) {
        self.floatButton.frame = CGRectMake(b.size.width - 58 - 10, 120, 58, 58);
    }
    CGFloat panelW = MIN(342.0, b.size.width - 24.0);
    CGFloat panelH = MIN(452.0, b.size.height - 60.0);
    self.panel.frame = CGRectMake((b.size.width - panelW) / 2.0, (b.size.height - panelH) / 2.0, panelW, panelH);

    CGFloat x = 16, y = 14, w = panelW - 32;
    self.titleLabel.frame = CGRectMake(x, y, w, 22); y += 28;
    self.statusLabel.frame = CGRectMake(x, y, w, 112); y += 118;
    self.transportControl.frame = CGRectMake(x, y, w, 32); y += 40;
    self.hostField.frame = CGRectMake(x, y, w, 36); y += 44;
    UILabel *enableLabel = (UILabel *)[self.panel viewWithTag:101];
    UILabel *micLabel = (UILabel *)[self.panel viewWithTag:102];
    enableLabel.frame = CGRectMake(x, y, 140, 30);
    self.enableSwitch.frame = CGRectMake(x + w - 51, y - 1, 51, 31); y += 38;
    micLabel.frame = CGRectMake(x, y, 140, 30);
    self.micSwitch.frame = CGRectMake(x + w - 51, y - 1, 51, 31); y += 38;
    self.hintLabel.frame = CGRectMake(x, y, w, 34); y += 38;
    CGFloat bw = (w - 10) / 2.0;
    self.applyButton.frame = CGRectMake(x, y, bw, 36);
    self.closeButton.frame = CGRectMake(x + bw + 10, y, bw, 36);
}

- (void)syncUIFromConfig {
    QYConfig *cfg = [QYConfig shared];
    if ([cfg.transport isEqualToString:@"lan"]) self.transportControl.selectedSegmentIndex = 1;
    else if ([cfg.transport isEqualToString:@"usb"]) self.transportControl.selectedSegmentIndex = 2;
    else self.transportControl.selectedSegmentIndex = 0;
    self.hostField.text = cfg.pcHost;
    self.enableSwitch.on = cfg.enabled;
    self.micSwitch.on = cfg.micEnabled;
    self.hintLabel.text = [NSString stringWithFormat:@"LAN: %@:%ld (HLS) / %ld (PCM)\nUSB: 手机监听端口 %ld/%ld (PC 自动连)",
                           cfg.pcHost, (long)cfg.hlsPort, (long)cfg.httpAudioPort,
                           (long)cfg.videoPort, (long)cfg.audioPort];
    [self updateFloatButton];
}

- (void)updateFloatButton {
    BOOL on = [QYConfig shared].enabled;
    [self.floatButton setTitle:on ? @"替换\n中" : @"替换\n画面" forState:UIControlStateNormal];
    self.floatButton.layer.borderColor = (on ? [UIColor colorWithRed:0.13 green:0.78 blue:0.45 alpha:1] : [UIColor colorWithWhite:0.55 alpha:1]).CGColor;
    self.floatButton.backgroundColor = on ? [UIColor colorWithRed:0.06 green:0.42 blue:0.24 alpha:0.92]
                                          : [UIColor colorWithWhite:0.08 alpha:0.86];
}

- (void)onTimer:(NSTimer *)timer {
    self.statusLabel.text = [[QYController shared] statusText];
    [self updateFloatButton];
    QYConfig *cfg = [QYConfig shared];
    if (self.enableSwitch.on != cfg.enabled) self.enableSwitch.on = cfg.enabled;
    if (self.micSwitch.on != cfg.micEnabled) self.micSwitch.on = cfg.micEnabled;
}

#pragma mark - Actions

- (void)onFloatTap:(UIButton *)sender {
    QYController *controller = [QYController shared];
    [controller setEnabled:![controller isEnabled]];
    [self updateFloatButton];
}

- (void)onPan:(UIPanGestureRecognizer *)pan {
    UIView *v = pan.view;
    CGPoint t = [pan translationInView:self.view];
    CGPoint c = v.center;
    c.x += t.x;
    c.y += t.y;
    CGRect b = self.view.bounds;
    CGFloat half = v.bounds.size.width / 2.0;
    c.x = MAX(half + 2, MIN(b.size.width - half - 2, c.x));
    c.y = MAX(half + 24, MIN(b.size.height - half - 2, c.y));
    v.center = c;
    [pan setTranslation:CGPointZero inView:self.view];
}

- (void)onLongPress:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    self.panel.hidden = !self.panel.hidden;
    if (!self.panel.hidden) {
        [self syncUIFromConfig];
        [self.view bringSubviewToFront:self.panel];
    }
}

- (void)onTransportChanged:(UISegmentedControl *)sc {
    // Applied when the user taps "保存并重连".
}

- (void)onEnableSwitch:(UISwitch *)sw {
    [[QYController shared] setEnabled:sw.on];
    [self updateFloatButton];
}

- (void)onMicSwitch:(UISwitch *)sw {
    [[QYController shared] setMicEnabled:sw.on];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

- (void)onApply:(UIButton *)sender {
    QYConfig *cfg = [QYConfig shared];
    NSString *host = [self.hostField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (host.length == 0) {
        host = @"192.168.1.100";
        self.hostField.text = host;
    }
    switch (self.transportControl.selectedSegmentIndex) {
        case 1: cfg.transport = @"lan"; break;
        case 2: cfg.transport = @"usb"; break;
        default: cfg.transport = @"auto"; break;
    }
    cfg.pcHost = host;
    cfg.enabled = self.enableSwitch.on;
    cfg.micEnabled = self.micSwitch.on;
    [cfg save];
    [[QYController shared] applyConfigAndRestart];
    [self syncUIFromConfig];
    self.hintLabel.text = @"已保存并重连";
    [self.hostField resignFirstResponder];
}

- (void)onClosePanel:(UIButton *)sender {
    self.panel.hidden = YES;
}

@end

@interface QYOverlayController ()
@property (nonatomic, strong) QYOverlayWindow *window;
@property (nonatomic, strong) QYOverlayRootViewController *root;
@property (nonatomic, assign) NSInteger retryCount;
@end

@implementation QYOverlayController

+ (instancetype)shared {
    static QYOverlayController *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[QYOverlayController alloc] init];
    });
    return instance;
}

- (void)show {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self showInternal];
    });
}

- (void)showInternal {
    if (self.window) {
        self.window.hidden = NO;
        return;
    }
    UIWindowScene *scene = nil;
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        if (s.activationState == UISceneActivationStateForegroundActive) { scene = (UIWindowScene *)s; break; }
        if (!scene) scene = (UIWindowScene *)s;
    }
    if (!scene) {
        if (self.retryCount++ < 40) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [self showInternal];
            });
        }
        return;
    }
    QYOverlayWindow *w = [[QYOverlayWindow alloc] initWithWindowScene:scene];
    w.frame = scene.coordinateSpace.bounds;
    w.windowLevel = UIWindowLevelAlert + 100;
    w.backgroundColor = [UIColor clearColor];
    w.rootViewController = [[QYOverlayRootViewController alloc] init];
    w.hidden = NO;
    self.window = w;
    self.root = (QYOverlayRootViewController *)w.rootViewController;
    QYLog(@"overlay window shown in scene %@", scene);
}

@end
