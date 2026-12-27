#import "QYOverlay.h"
#import "QYConfig.h"
#import "QYController.h"
#import <UIKit/UIKit.h>
#import <PhotosUI/PhotosUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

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

static NSString *QYFormatPeriodicInterval(NSInteger seconds) {
    if (seconds == 15) return @"15秒测试";
    if (seconds < 60) return [NSString stringWithFormat:@"%ld秒", (long)seconds];
    if (seconds < 3600) return [NSString stringWithFormat:@"%ld分钟", (long)(seconds / 60)];
    NSInteger h = seconds / 3600;
    NSInteger m = (seconds % 3600) / 60;
    if (m == 0) return [NSString stringWithFormat:@"%ld小时", (long)h];
    return [NSString stringWithFormat:@"%ld小时%ld分钟", (long)h, (long)m];
}

@interface QYLogViewController : UIViewController
@property (nonatomic, copy) NSString *logText;
@property (nonatomic, strong) UITextView *textView;
@end

@interface QYOverlayRootViewController : UIViewController <UITextFieldDelegate, PHPickerViewControllerDelegate>
@property (nonatomic, strong) UIButton *floatButton;
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIView *contentView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UISegmentedControl *transportControl;
@property (nonatomic, strong) UITextField *hostField;
@property (nonatomic, strong) UISwitch *enableSwitch;
@property (nonatomic, strong) UISwitch *micSwitch;
@property (nonatomic, strong) UIButton *applyButton;
@property (nonatomic, strong) UIButton *closeButton;
@property (nonatomic, strong) UIButton *startButton;
@property (nonatomic, strong) UIButton *logButton;
@property (nonatomic, strong) UISlider *micMixSlider;
@property (nonatomic, strong) UILabel *micMixValueLabel;
@property (nonatomic, strong) UITextField *delayField;
@property (nonatomic, strong) UIButton *delayApplyButton;
@property (nonatomic, strong) UILabel *hintLabel;
@property (nonatomic, strong) UIButton *localVideoButton;
@property (nonatomic, strong) UIButton *clearLocalVideoButton;
@property (nonatomic, strong) UILabel *localVideoLabel;
@property (nonatomic, strong) UIButton *rotationButton;
@property (nonatomic, strong) UISwitch *mirrorSwitch;
@property (nonatomic, strong) UISwitch *blendSwitch;
@property (nonatomic, strong) UISlider *blendSlider;
@property (nonatomic, strong) UILabel *blendValueLabel;
@property (nonatomic, strong) UISwitch *periodicSwitch;
@property (nonatomic, strong) UILabel *periodicHintLabel;
@property (nonatomic, strong) UIButton *periodicIntervalButton;
@property (nonatomic, strong) UISegmentedControl *periodicDurationControl;
@property (nonatomic, strong) UISegmentedControl *localDisplayControl;
@property (nonatomic, strong) UISwitch *localLoopSwitch;
@property (nonatomic, assign) BOOL bubbleRestored;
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
    self.panel.clipsToBounds = YES;
    [self.view addSubview:self.panel];

    self.scrollView = [[UIScrollView alloc] initWithFrame:CGRectZero];
    self.scrollView.alwaysBounceVertical = YES;
    self.scrollView.showsVerticalScrollIndicator = YES;
    self.scrollView.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    [self.panel addSubview:self.scrollView];
    self.contentView = [[UIView alloc] initWithFrame:CGRectZero];
    [self.scrollView addSubview:self.contentView];

    self.titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.titleLabel.text = @"清风推流插件";
    self.titleLabel.textColor = [UIColor whiteColor];
    self.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    [self.contentView addSubview:self.titleLabel];

    self.logButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.logButton setTitle:@"日志" forState:UIControlStateNormal];
    [self.logButton setTitleColor:[UIColor colorWithWhite:0.9 alpha:1] forState:UIControlStateNormal];
    self.logButton.titleLabel.font = [UIFont systemFontOfSize:11];
    self.logButton.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
    self.logButton.layer.cornerRadius = 6;
    [self.logButton addTarget:self action:@selector(onShowLogs:) forControlEvents:UIControlEventTouchUpInside];
    [self.contentView addSubview:self.logButton];

    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.statusLabel.textColor = [UIColor colorWithWhite:0.86 alpha:1];
    self.statusLabel.font = [UIFont monospacedSystemFontOfSize:9.5 weight:UIFontWeightRegular];
    self.statusLabel.numberOfLines = 0;
    self.statusLabel.lineBreakMode = NSLineBreakByWordWrapping;
    self.statusLabel.text = @"正在初始化…";
    [self.contentView addSubview:self.statusLabel];

    self.startButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.startButton setTitle:@"▶ 开始替换" forState:UIControlStateNormal];
    [self.startButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.startButton.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    self.startButton.backgroundColor = [UIColor colorWithRed:0.13 green:0.68 blue:0.40 alpha:1];
    self.startButton.layer.cornerRadius = 9;
    [self.startButton addTarget:self action:@selector(onStartButton:) forControlEvents:UIControlEventTouchUpInside];
    [self.contentView addSubview:self.startButton];

    self.transportControl = [[UISegmentedControl alloc] initWithItems:@[@"自动", @"局域网", @"USB", @"本地视频"]];
    self.transportControl.selectedSegmentIndex = 0;
    [self.transportControl addTarget:self action:@selector(onTransportChanged:) forControlEvents:UIControlEventValueChanged];
    [self.contentView addSubview:self.transportControl];

    self.hostField = [[UITextField alloc] initWithFrame:CGRectZero];
    self.hostField.placeholder = @"电脑局域网 IP，例如 192.168.1.100";
    self.hostField.textColor = [UIColor whiteColor];
    self.hostField.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
    self.hostField.layer.cornerRadius = 10;
    self.hostField.layer.borderWidth = 1;
    self.hostField.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.22].CGColor;
    self.hostField.clearButtonMode = UITextFieldViewModeWhileEditing;
    self.hostField.font = [UIFont systemFontOfSize:14];
    self.hostField.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    self.hostField.returnKeyType = UIReturnKeyDone;
    self.hostField.delegate = self;
    self.hostField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.hostField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.hostField.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 8, 1)];
    self.hostField.leftViewMode = UITextFieldViewModeAlways;
    [self.contentView addSubview:self.hostField];

    UILabel *enableLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    enableLabel.tag = 101;
    enableLabel.text = @"替换摄像头";
    enableLabel.textColor = [UIColor whiteColor];
    enableLabel.font = [UIFont systemFontOfSize:13];
    [self.contentView addSubview:enableLabel];

    self.enableSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
    [self.enableSwitch addTarget:self action:@selector(onEnableSwitch:) forControlEvents:UIControlEventValueChanged];
    [self.contentView addSubview:self.enableSwitch];

    UILabel *micLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    micLabel.tag = 102;
    micLabel.text = @"替换麦克风";
    micLabel.textColor = [UIColor whiteColor];
    micLabel.font = [UIFont systemFontOfSize:13];
    [self.contentView addSubview:micLabel];

    self.micSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
    [self.micSwitch addTarget:self action:@selector(onMicSwitch:) forControlEvents:UIControlEventValueChanged];
    [self.contentView addSubview:self.micSwitch];

    UILabel *micMixLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    micMixLabel.tag = 107;
    micMixLabel.text = @"原麦混入";
    micMixLabel.textColor = [UIColor whiteColor];
    micMixLabel.font = [UIFont systemFontOfSize:12];
    [self.contentView addSubview:micMixLabel];

    self.micMixSlider = [[UISlider alloc] initWithFrame:CGRectZero];
    self.micMixSlider.minimumValue = 0.0;
    self.micMixSlider.maximumValue = 1.0;
    self.micMixSlider.value = 0.1;
    [self.micMixSlider addTarget:self action:@selector(onMicMixSlider:) forControlEvents:UIControlEventValueChanged];
    [self.contentView addSubview:self.micMixSlider];

    self.micMixValueLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.micMixValueLabel.textColor = [UIColor colorWithWhite:0.78 alpha:1];
    self.micMixValueLabel.font = [UIFont systemFontOfSize:11];
    self.micMixValueLabel.text = @"10%";
    [self.contentView addSubview:self.micMixValueLabel];

    UILabel *delayLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    delayLabel.tag = 108;
    delayLabel.text = @"声音延迟";
    delayLabel.textColor = [UIColor whiteColor];
    delayLabel.font = [UIFont systemFontOfSize:12];
    [self.contentView addSubview:delayLabel];

    self.delayField = [[UITextField alloc] initWithFrame:CGRectZero];
    self.delayField.text = @"185";
    self.delayField.textColor = [UIColor whiteColor];
    self.delayField.backgroundColor = [UIColor colorWithWhite:1 alpha:0.10];
    self.delayField.layer.cornerRadius = 8;
    self.delayField.layer.borderWidth = 1;
    self.delayField.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.22].CGColor;
    self.delayField.font = [UIFont systemFontOfSize:14];
    self.delayField.textAlignment = NSTextAlignmentCenter;
    self.delayField.keyboardType = UIKeyboardTypeNumberPad;
    self.delayField.returnKeyType = UIReturnKeyDone;
    self.delayField.delegate = self;
    [self.contentView addSubview:self.delayField];

    UILabel *delayUnit = [[UILabel alloc] initWithFrame:CGRectZero];
    delayUnit.tag = 109;
    delayUnit.text = @"ms";
    delayUnit.textColor = [UIColor colorWithWhite:0.72 alpha:1];
    delayUnit.font = [UIFont systemFontOfSize:11];
    [self.contentView addSubview:delayUnit];

    self.delayApplyButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.delayApplyButton setTitle:@"应用" forState:UIControlStateNormal];
    [self.delayApplyButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.delayApplyButton.titleLabel.font = [UIFont systemFontOfSize:12];
    self.delayApplyButton.backgroundColor = [UIColor colorWithRed:0.23 green:0.51 blue:0.96 alpha:1];
    self.delayApplyButton.layer.cornerRadius = 8;
    [self.delayApplyButton addTarget:self action:@selector(onDelayApply:) forControlEvents:UIControlEventTouchUpInside];
    [self.contentView addSubview:self.delayApplyButton];

    self.localVideoButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.localVideoButton setTitle:@"选择本地视频" forState:UIControlStateNormal];
    [self.localVideoButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.localVideoButton.titleLabel.font = [UIFont systemFontOfSize:12];
    self.localVideoButton.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
    self.localVideoButton.layer.cornerRadius = 7;
    [self.localVideoButton addTarget:self action:@selector(onSelectLocalVideo:) forControlEvents:UIControlEventTouchUpInside];
    [self.contentView addSubview:self.localVideoButton];

    self.clearLocalVideoButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.clearLocalVideoButton setTitle:@"清除" forState:UIControlStateNormal];
    [self.clearLocalVideoButton setTitleColor:[UIColor colorWithWhite:0.85 alpha:1] forState:UIControlStateNormal];
    self.clearLocalVideoButton.titleLabel.font = [UIFont systemFontOfSize:12];
    self.clearLocalVideoButton.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
    self.clearLocalVideoButton.layer.cornerRadius = 7;
    [self.clearLocalVideoButton addTarget:self action:@selector(onClearLocalVideo:) forControlEvents:UIControlEventTouchUpInside];
    [self.contentView addSubview:self.clearLocalVideoButton];

    self.localVideoLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.localVideoLabel.textColor = [UIColor colorWithWhite:0.65 alpha:1];
    self.localVideoLabel.font = [UIFont systemFontOfSize:10.5];
    self.localVideoLabel.text = @"未选择本地视频";
    [self.contentView addSubview:self.localVideoLabel];

    self.localDisplayControl = [[UISegmentedControl alloc] initWithItems:@[@"完整显示", @"铺满画面"]];
    [self.localDisplayControl addTarget:self action:@selector(onLocalDisplayChanged:) forControlEvents:UIControlEventValueChanged];
    [self.contentView addSubview:self.localDisplayControl];

    UILabel *localLoopLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    localLoopLabel.tag = 106;
    localLoopLabel.text = @"循环播放";
    localLoopLabel.textColor = [UIColor whiteColor];
    localLoopLabel.font = [UIFont systemFontOfSize:12];
    [self.contentView addSubview:localLoopLabel];

    self.localLoopSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
    [self.localLoopSwitch addTarget:self action:@selector(onLocalLoopSwitch:) forControlEvents:UIControlEventValueChanged];
    [self.contentView addSubview:self.localLoopSwitch];

    UILabel *mirrorLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    mirrorLabel.tag = 103;
    mirrorLabel.text = @"镜像画面";
    mirrorLabel.textColor = [UIColor whiteColor];
    mirrorLabel.font = [UIFont systemFontOfSize:13];
    [self.contentView addSubview:mirrorLabel];

    self.mirrorSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
    [self.mirrorSwitch addTarget:self action:@selector(onMirrorSwitch:) forControlEvents:UIControlEventValueChanged];
    [self.contentView addSubview:self.mirrorSwitch];

    self.rotationButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.rotationButton setTitle:@"旋转 0°" forState:UIControlStateNormal];
    [self.rotationButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.rotationButton.titleLabel.font = [UIFont systemFontOfSize:12];
    self.rotationButton.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
    self.rotationButton.layer.cornerRadius = 7;
    [self.rotationButton addTarget:self action:@selector(onRotation:) forControlEvents:UIControlEventTouchUpInside];
    [self.contentView addSubview:self.rotationButton];

    UILabel *blendLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    blendLabel.tag = 104;
    blendLabel.text = @"画面融合";
    blendLabel.textColor = [UIColor whiteColor];
    blendLabel.font = [UIFont systemFontOfSize:13];
    [self.contentView addSubview:blendLabel];

    self.blendSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
    [self.blendSwitch addTarget:self action:@selector(onBlendSwitch:) forControlEvents:UIControlEventValueChanged];
    [self.contentView addSubview:self.blendSwitch];

    self.blendSlider = [[UISlider alloc] initWithFrame:CGRectZero];
    self.blendSlider.minimumValue = 0.0;
    self.blendSlider.maximumValue = 1.0;
    self.blendSlider.value = 0.5;
    [self.blendSlider addTarget:self action:@selector(onBlendSlider:) forControlEvents:UIControlEventValueChanged];
    [self.contentView addSubview:self.blendSlider];

    self.blendValueLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.blendValueLabel.textColor = [UIColor colorWithWhite:0.75 alpha:1];
    self.blendValueLabel.font = [UIFont systemFontOfSize:11];
    self.blendValueLabel.text = @"50%";
    [self.contentView addSubview:self.blendValueLabel];

    UILabel *periodicLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    periodicLabel.tag = 105;
    periodicLabel.text = @"定时真实镜头";
    periodicLabel.textColor = [UIColor whiteColor];
    periodicLabel.font = [UIFont systemFontOfSize:13];
    [self.contentView addSubview:periodicLabel];

    self.periodicSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
    [self.periodicSwitch addTarget:self action:@selector(onPeriodicSwitch:) forControlEvents:UIControlEventValueChanged];
    [self.contentView addSubview:self.periodicSwitch];

    self.periodicHintLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.periodicHintLabel.textColor = [UIColor colorWithWhite:0.62 alpha:1];
    self.periodicHintLabel.font = [UIFont systemFontOfSize:10.5];
    self.periodicHintLabel.text = @"每隔2小时完整显示真实镜头2秒；OBS 断流时暂停。";
    [self.contentView addSubview:self.periodicHintLabel];

    self.periodicIntervalButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.periodicIntervalButton setTitle:@"2小时" forState:UIControlStateNormal];
    [self.periodicIntervalButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.periodicIntervalButton.titleLabel.font = [UIFont systemFontOfSize:12];
    self.periodicIntervalButton.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
    self.periodicIntervalButton.layer.cornerRadius = 7;
    [self.periodicIntervalButton addTarget:self action:@selector(onPeriodicInterval:) forControlEvents:UIControlEventTouchUpInside];
    [self.contentView addSubview:self.periodicIntervalButton];

    self.periodicDurationControl = [[UISegmentedControl alloc] initWithItems:@[@"1秒", @"2秒", @"3秒"]];
    [self.periodicDurationControl addTarget:self action:@selector(onPeriodicDuration:) forControlEvents:UIControlEventValueChanged];
    [self.contentView addSubview:self.periodicDurationControl];

    self.hintLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.hintLabel.textColor = [UIColor colorWithWhite:0.62 alpha:1];
    self.hintLabel.font = [UIFont systemFontOfSize:10.5];
    self.hintLabel.numberOfLines = 0;
    [self.contentView addSubview:self.hintLabel];

    self.applyButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.applyButton setTitle:@"保存并重连" forState:UIControlStateNormal];
    [self.applyButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.applyButton.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    self.applyButton.backgroundColor = [UIColor colorWithRed:0.23 green:0.51 blue:0.96 alpha:1];
    self.applyButton.layer.cornerRadius = 8;
    [self.applyButton addTarget:self action:@selector(onApply:) forControlEvents:UIControlEventTouchUpInside];
    [self.contentView addSubview:self.applyButton];

    self.closeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.closeButton setTitle:@"收起面板" forState:UIControlStateNormal];
    [self.closeButton setTitleColor:[UIColor colorWithWhite:0.85 alpha:1] forState:UIControlStateNormal];
    self.closeButton.titleLabel.font = [UIFont systemFontOfSize:12];
    self.closeButton.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
    self.closeButton.layer.cornerRadius = 8;
    [self.closeButton addTarget:self action:@selector(onClosePanel:) forControlEvents:UIControlEventTouchUpInside];
    [self.contentView addSubview:self.closeButton];

    [self syncUIFromConfig];

    self.statusTimer = [NSTimer scheduledTimerWithTimeInterval:0.5 target:self selector:@selector(onTimer:) userInfo:nil repeats:YES];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyboardWillShow:) name:UIKeyboardWillShowNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyboardWillHide:) name:UIKeyboardWillHideNotification object:nil];
}

- (void)dealloc {
    [self.statusTimer invalidate];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)keyboardWillShow:(NSNotification *)note {
    CGRect kb = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect kbInView = [self.view convertRect:kb fromView:nil];
    CGFloat overlap = MAX(0.0, CGRectGetMaxY(self.panel.frame) - CGRectGetMinY(kbInView));
    UIEdgeInsets inset = self.scrollView.contentInset;
    inset.bottom = overlap + 16.0;
    self.scrollView.contentInset = inset;
    self.scrollView.scrollIndicatorInsets = inset;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *target = self.delayField.isFirstResponder ? self.delayField : self.hostField;
        CGRect rect = [target convertRect:target.bounds toView:self.contentView];
        [self.scrollView scrollRectToVisible:CGRectInset(rect, 0, -16) animated:YES];
    });
}

- (void)keyboardWillHide:(NSNotification *)note {
    UIEdgeInsets inset = self.scrollView.contentInset;
    inset.bottom = 0;
    self.scrollView.contentInset = inset;
    self.scrollView.scrollIndicatorInsets = inset;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect b = self.view.bounds;
    if (self.floatButton.frame.size.width == 0) {
        self.floatButton.frame = CGRectMake(b.size.width - 58 - 10, 120, 58, 58);
        if (!self.bubbleRestored) {
            self.bubbleRestored = YES;
            NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
            if ([d objectForKey:@"CameraBridge.BubbleLeft"] && [d objectForKey:@"CameraBridge.BubbleY"]) {
                CGFloat cx = [d doubleForKey:@"CameraBridge.BubbleLeft"];
                CGFloat cy = [d doubleForKey:@"CameraBridge.BubbleY"];
                if (cx > 0 && cy > 0) self.floatButton.center = CGPointMake(cx, cy);
            }
        }
    }
    CGFloat panelW = MIN(342.0, b.size.width - 24.0);
    CGFloat panelH = MIN(620.0, b.size.height - 24.0);
    self.panel.frame = CGRectMake((b.size.width - panelW) / 2.0, (b.size.height - panelH) / 2.0, panelW, panelH);
    self.scrollView.frame = self.panel.bounds;

    CGFloat x = 16, y = 8, w = panelW - 32;
    self.titleLabel.frame = CGRectMake(x, y, w - 64, 24);
    self.logButton.frame = CGRectMake(x + w - 56, y - 1, 56, 28); y += 31;
    self.statusLabel.frame = CGRectMake(x, y, w, 82); y += 88;
    self.startButton.frame = CGRectMake(x, y, w, 42); y += 48;
    self.transportControl.frame = CGRectMake(x, y, w, 34); y += 40;
    self.hostField.frame = CGRectMake(x, y, w, 46); y += 52;
    self.localVideoButton.frame = CGRectMake(x, y, 108, 34);
    self.clearLocalVideoButton.frame = CGRectMake(x + 112, y, 52, 34);
    self.localVideoLabel.frame = CGRectMake(x + 168, y, w - 168, 34); y += 38;
    self.localDisplayControl.frame = CGRectMake(x, y, 150, 34);
    UILabel *localLoopLabel = (UILabel *)[self.contentView viewWithTag:106];
    localLoopLabel.frame = CGRectMake(x + 160, y, 90, 34);
    self.localLoopSwitch.frame = CGRectMake(x + w - 51, y, 51, 31); y += 38;
    UILabel *enableLabel = (UILabel *)[self.contentView viewWithTag:101];
    UILabel *micLabel = (UILabel *)[self.contentView viewWithTag:102];
    UILabel *mirrorLabel = (UILabel *)[self.contentView viewWithTag:103];
    UILabel *blendLabel = (UILabel *)[self.contentView viewWithTag:104];
    UILabel *periodicLabel = (UILabel *)[self.contentView viewWithTag:105];
    UILabel *micMixLabel = (UILabel *)[self.contentView viewWithTag:107];
    enableLabel.frame = CGRectMake(x, y, 140, 34);
    self.enableSwitch.frame = CGRectMake(x + w - 51, y, 51, 31); y += 36;
    micLabel.frame = CGRectMake(x, y, 140, 34);
    self.micSwitch.frame = CGRectMake(x + w - 51, y, 51, 31); y += 36;
    micMixLabel.frame = CGRectMake(x, y, 78, 30);
    self.micMixSlider.frame = CGRectMake(x + 82, y + 2, w - 82 - 44, 28);
    self.micMixValueLabel.frame = CGRectMake(x + w - 40, y, 40, 30); y += 34;
    UILabel *delayLabel = (UILabel *)[self.contentView viewWithTag:108];
    UILabel *delayUnit = (UILabel *)[self.contentView viewWithTag:109];
    delayLabel.frame = CGRectMake(x, y, 78, 34);
    self.delayField.frame = CGRectMake(x + 82, y, 78, 34);
    delayUnit.frame = CGRectMake(x + 166, y, 30, 34);
    self.delayApplyButton.frame = CGRectMake(x + w - 64, y, 64, 34); y += 38;
    mirrorLabel.frame = CGRectMake(x, y, 100, 34);
    self.mirrorSwitch.frame = CGRectMake(x + 100, y, 51, 31);
    self.rotationButton.frame = CGRectMake(x + w - 104, y, 104, 34); y += 36;
    blendLabel.frame = CGRectMake(x, y, 100, 34);
    self.blendSwitch.frame = CGRectMake(x + 100, y, 51, 31);
    self.blendValueLabel.frame = CGRectMake(x + w - 40, y, 40, 34);
    self.blendSlider.frame = CGRectMake(x + 158, y + 3, w - 158 - 44, 28); y += 36;
    periodicLabel.frame = CGRectMake(x, y, 130, 34);
    self.periodicSwitch.frame = CGRectMake(x + w - 51, y, 51, 31); y += 34;
    self.periodicIntervalButton.frame = CGRectMake(x, y, 112, 34);
    self.periodicDurationControl.frame = CGRectMake(x + 118, y, w - 118, 34); y += 38;
    self.periodicHintLabel.frame = CGRectMake(x, y, w, 18); y += 22;
    self.hintLabel.frame = CGRectMake(x, y, w, 32); y += 38;
    CGFloat bw = (w - 10) / 2.0;
    self.applyButton.frame = CGRectMake(x, y, bw, 40);
    self.closeButton.frame = CGRectMake(x + bw + 10, y, bw, 40); y += 48;
    self.contentView.frame = CGRectMake(0, 0, panelW, y);
    self.scrollView.contentSize = CGSizeMake(panelW, y);
}

- (void)syncUIFromConfig {
    QYConfig *cfg = [QYConfig shared];
    if ([cfg.transport isEqualToString:@"lan"]) self.transportControl.selectedSegmentIndex = 1;
    else if ([cfg.transport isEqualToString:@"usb"]) self.transportControl.selectedSegmentIndex = 2;
    else if ([cfg.transport isEqualToString:@"local"]) self.transportControl.selectedSegmentIndex = 3;
    else self.transportControl.selectedSegmentIndex = 0;
    self.hostField.text = cfg.pcHost;
    self.enableSwitch.on = cfg.enabled;
    self.micSwitch.on = cfg.micEnabled;
    self.mirrorSwitch.on = cfg.mirror;
    self.blendSwitch.on = cfg.blendEnabled;
    self.blendSlider.value = (float)cfg.blendOpacity;
    self.blendValueLabel.text = [NSString stringWithFormat:@"%.0f%%", cfg.blendOpacity * 100.0];
    self.periodicSwitch.on = cfg.periodicCamera;
    [self.rotationButton setTitle:[NSString stringWithFormat:@"旋转 %ld°", (long)cfg.rotation] forState:UIControlStateNormal];
    self.localVideoLabel.text = cfg.localVideoPath.length ? cfg.localVideoPath.lastPathComponent : @"未选择本地视频";
    self.localDisplayControl.selectedSegmentIndex = (cfg.localDisplayMode == 1) ? 1 : 0;
    self.localLoopSwitch.on = cfg.localLoop;
    self.micMixSlider.value = (float)cfg.micMixVolume;
    self.micMixValueLabel.text = [NSString stringWithFormat:@"%.0f%%", cfg.micMixVolume * 100.0];
    if (!self.delayField.isFirstResponder) {
        self.delayField.text = [NSString stringWithFormat:@"%ld", (long)cfg.audioInjectDelayMs];
    }
    NSString *intervalText = QYFormatPeriodicInterval(cfg.periodicInterval);
    [self.periodicIntervalButton setTitle:intervalText forState:UIControlStateNormal];
    NSInteger durIdx = MAX(1, MIN(3, cfg.periodicDuration)) - 1;
    self.periodicDurationControl.selectedSegmentIndex = durIdx;
    self.periodicHintLabel.text = [NSString stringWithFormat:@"每隔%@完整显示真实镜头%ld秒；OBS 断流时暂停。",
                                   intervalText, (long)cfg.periodicDuration];
    self.hintLabel.text = [NSString stringWithFormat:@"点悬浮球打开面板，再点开始替换。LAN: %@:%ld / %ld  USB: %ld/%ld",
                           cfg.pcHost, (long)cfg.hlsPort, (long)cfg.httpAudioPort,
                           (long)cfg.videoPort, (long)cfg.audioPort];
    [self updateFloatButton];
    [self updateStartButton];
}

- (void)updateStartButton {
    BOOL on = [QYConfig shared].enabled;
    [self.startButton setTitle:(on ? @"■ 停止替换" : @"▶ 开始替换") forState:UIControlStateNormal];
    self.startButton.backgroundColor = on ? [UIColor colorWithRed:0.78 green:0.28 blue:0.24 alpha:1]
                                          : [UIColor colorWithRed:0.13 green:0.68 blue:0.40 alpha:1];
}

- (void)updateFloatButton {
    BOOL on = [QYConfig shared].enabled;
    [self.floatButton setTitle:on ? @"替换\n中" : @"设置\n面板" forState:UIControlStateNormal];
    self.floatButton.layer.borderColor = (on ? [UIColor colorWithRed:0.13 green:0.78 blue:0.45 alpha:1] : [UIColor colorWithWhite:0.55 alpha:1]).CGColor;
    self.floatButton.backgroundColor = on ? [UIColor colorWithRed:0.06 green:0.42 blue:0.24 alpha:0.92]
                                          : [UIColor colorWithWhite:0.08 alpha:0.86];
}

- (void)onTimer:(NSTimer *)timer {
    self.statusLabel.text = [[QYController shared] statusText];
    [self updateFloatButton];
    [self updateStartButton];
    QYConfig *cfg = [QYConfig shared];
    if (self.enableSwitch.on != cfg.enabled) self.enableSwitch.on = cfg.enabled;
    if (self.micSwitch.on != cfg.micEnabled) self.micSwitch.on = cfg.micEnabled;
    if (self.mirrorSwitch.on != cfg.mirror) self.mirrorSwitch.on = cfg.mirror;
    if (self.blendSwitch.on != cfg.blendEnabled) self.blendSwitch.on = cfg.blendEnabled;
    if (self.periodicSwitch.on != cfg.periodicCamera) self.periodicSwitch.on = cfg.periodicCamera;
    if (self.localLoopSwitch.on != cfg.localLoop) self.localLoopSwitch.on = cfg.localLoop;
    if (!self.micMixSlider.isTracking && fabs(self.micMixSlider.value - cfg.micMixVolume) > 0.005) {
        self.micMixSlider.value = (float)cfg.micMixVolume;
        self.micMixValueLabel.text = [NSString stringWithFormat:@"%.0f%%", cfg.micMixVolume * 100.0];
    }
    if (!self.delayField.isFirstResponder) {
        NSString *want = [NSString stringWithFormat:@"%ld", (long)cfg.audioInjectDelayMs];
        if (![self.delayField.text isEqualToString:want]) self.delayField.text = want;
    }
}

#pragma mark - Actions

- (void)onFloatTap:(UIButton *)sender {
    [self showPanel];
}

- (void)showPanel {
    self.panel.hidden = NO;
    [self syncUIFromConfig];
    [self.view bringSubviewToFront:self.panel];
    [self.scrollView setContentOffset:CGPointZero animated:NO];
}

- (void)onStartButton:(UIButton *)sender {
    QYController *controller = [QYController shared];
    [controller setEnabled:![controller isEnabled]];
    [self updateFloatButton];
    [self updateStartButton];
    if (self.enableSwitch.on != [QYConfig shared].enabled) {
        self.enableSwitch.on = [QYConfig shared].enabled;
    }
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
    if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
        [d setDouble:c.x forKey:@"CameraBridge.BubbleLeft"];
        [d setDouble:c.y forKey:@"CameraBridge.BubbleY"];
    }
}

- (void)onLongPress:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    [self showPanel];
}

- (void)onTransportChanged:(UISegmentedControl *)sc {
    // Applied when the user taps "保存并重连".
}

- (void)onEnableSwitch:(UISwitch *)sw {
    [[QYController shared] setEnabled:sw.on];
    [self updateFloatButton];
    [self updateStartButton];
}

- (void)onMicSwitch:(UISwitch *)sw {
    [[QYController shared] setMicEnabled:sw.on];
}

- (void)onMicMixSlider:(UISlider *)slider {
    QYConfig *cfg = [QYConfig shared];
    cfg.micMixVolume = slider.value;
    self.micMixValueLabel.text = [NSString stringWithFormat:@"%.0f%%", slider.value * 100.0];
    [cfg save];
}


- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    if (textField == self.delayField) {
        [self applyDelayFromField];
    }
    [textField resignFirstResponder];
    return YES;
}

- (void)textFieldDidEndEditing:(UITextField *)textField {
    if (textField == self.delayField) {
        [self applyDelayFromField];
    }
}

- (void)applyDelayFromField {
    NSInteger ms = [[self.delayField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] integerValue];
    if (ms < 0) ms = 0;
    if (ms > 5000) ms = 5000;
    self.delayField.text = [NSString stringWithFormat:@"%ld", (long)ms];
    QYConfig *cfg = [QYConfig shared];
    if (cfg.audioInjectDelayMs == ms) return;
    cfg.audioInjectDelayMs = ms;
    [cfg save];
    self.hintLabel.text = [NSString stringWithFormat:@"声音延迟已设为 %ld ms（USB 模式生效）", (long)ms];
}

- (void)onDelayApply:(UIButton *)sender {
    [self.delayField resignFirstResponder];
    [self applyDelayFromField];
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
        case 3: cfg.transport = @"local"; break;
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


- (void)onLocalDisplayChanged:(UISegmentedControl *)sc {
    QYConfig *cfg = [QYConfig shared];
    cfg.localDisplayMode = (sc.selectedSegmentIndex == 1) ? 1 : 0;
    [cfg save];
}

- (void)onLocalLoopSwitch:(UISwitch *)sw {
    QYConfig *cfg = [QYConfig shared];
    cfg.localLoop = sw.on;
    [cfg save];
}

- (void)onPeriodicInterval:(UIButton *)sender {
    static const NSInteger presets[] = {15, 1800, 3600, 7200, 21600, 28800, 43200};
    QYConfig *cfg = [QYConfig shared];
    NSInteger next = presets[0];
    for (int i = 0; i < 7; i++) {
        if (presets[i] == cfg.periodicInterval) {
            next = presets[(i + 1) % 7];
            break;
        }
    }
    if (next == cfg.periodicInterval) next = 7200;
    cfg.periodicInterval = next;
    if (cfg.periodicDuration >= next) cfg.periodicDuration = 1;
    [cfg save];
    [self syncUIFromConfig];
}

- (void)onPeriodicDuration:(UISegmentedControl *)sc {
    QYConfig *cfg = [QYConfig shared];
    cfg.periodicDuration = sc.selectedSegmentIndex + 1;
    if (cfg.periodicDuration >= cfg.periodicInterval) cfg.periodicDuration = MAX(1, cfg.periodicInterval / 4);
    [cfg save];
    [self syncUIFromConfig];
}

- (void)onMirrorSwitch:(UISwitch *)sw {
    QYConfig *cfg = [QYConfig shared];
    cfg.mirror = sw.on;
    [cfg save];
}

- (void)onRotation:(UIButton *)sender {
    QYConfig *cfg = [QYConfig shared];
    NSInteger next = (cfg.rotation + 90) % 360;
    cfg.rotation = next;
    [cfg save];
    [sender setTitle:[NSString stringWithFormat:@"旋转 %ld°", (long)next] forState:UIControlStateNormal];
}

- (void)onBlendSwitch:(UISwitch *)sw {
    QYConfig *cfg = [QYConfig shared];
    cfg.blendEnabled = sw.on;
    [cfg save];
}

- (void)onBlendSlider:(UISlider *)slider {
    QYConfig *cfg = [QYConfig shared];
    cfg.blendOpacity = slider.value;
    self.blendValueLabel.text = [NSString stringWithFormat:@"%.0f%%", slider.value * 100.0];
    [cfg save];
}

- (void)onPeriodicSwitch:(UISwitch *)sw {
    QYConfig *cfg = [QYConfig shared];
    cfg.periodicCamera = sw.on;
    [cfg save];
}

- (void)onSelectLocalVideo:(UIButton *)sender {
    PHPickerConfiguration *config = [[PHPickerConfiguration alloc] init];
    config.filter = [PHPickerFilter videosFilter];
    config.selectionLimit = 1;
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:config];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    if (results.count == 0) return;
    PHPickerResult *result = results.firstObject;
    NSItemProvider *provider = result.itemProvider;
    if (![provider hasItemConformingToTypeIdentifier:UTTypeMovie.identifier]) return;
    self.localVideoLabel.text = @"正在导入…";
    __weak typeof(self) weakSelf = self;
    [provider loadFileRepresentationForTypeIdentifier:UTTypeMovie.identifier completionHandler:^(NSURL *url, NSError *error) {
        if (!url || error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                QYOverlayRootViewController *strongSelf = weakSelf;
                if (strongSelf) strongSelf.localVideoLabel.text = @"导入失败";
            });
            return;
        }
        NSArray *supportDirs = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES);
        NSString *supportDir = supportDirs.firstObject ?: NSTemporaryDirectory();
        NSString *dir = [supportDir stringByAppendingPathComponent:@"QingyunCamLocal"];
        [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *ext = url.pathExtension.length ? url.pathExtension : @"mp4";
        NSString *dest = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"local_video.%@", ext]];
        [[NSFileManager defaultManager] removeItemAtPath:dest error:nil];
        NSError *copyError = nil;
        BOOL ok = [[NSFileManager defaultManager] copyItemAtURL:url toURL:[NSURL fileURLWithPath:dest] error:&copyError];
        dispatch_async(dispatch_get_main_queue(), ^{
            QYOverlayRootViewController *strongSelf = weakSelf;
            if (!strongSelf) return;
            if (!ok) {
                strongSelf.localVideoLabel.text = @"保存失败";
                return;
            }
            QYConfig *cfg = [QYConfig shared];
            cfg.localVideoPath = dest;
            cfg.transport = @"local";
            [cfg save];
            [[QYController shared] applyConfigAndRestart];
            [strongSelf syncUIFromConfig];
        });
    }];
}

- (void)onClearLocalVideo:(UIButton *)sender {
    QYConfig *cfg = [QYConfig shared];
    if (cfg.localVideoPath.length) {
        [[NSFileManager defaultManager] removeItemAtPath:cfg.localVideoPath error:nil];
    }
    cfg.localVideoPath = @"";
    if ([cfg.transport isEqualToString:@"local"]) cfg.transport = @"auto";
    [cfg save];
    [[QYController shared] applyConfigAndRestart];
    [self syncUIFromConfig];
}

- (void)onShowLogs:(UIButton *)sender {
    QYLogViewController *vc = [[QYLogViewController alloc] init];
    vc.logText = QYLogText();
    vc.modalPresentationStyle = UIModalPresentationOverFullScreen;
    [self presentViewController:vc animated:YES completion:nil];
}

- (void)onClosePanel:(UIButton *)sender {
    [self.view endEditing:YES];
    self.panel.hidden = YES;
}

@end

#pragma mark - Log viewer

@implementation QYLogViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0.04 alpha:0.98];
    self.textView = [[UITextView alloc] initWithFrame:CGRectZero];
    self.textView.editable = NO;
    self.textView.selectable = YES;
    self.textView.backgroundColor = [UIColor colorWithWhite:1 alpha:0.06];
    self.textView.textColor = [UIColor colorWithWhite:0.92 alpha:1];
    self.textView.font = [UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightRegular];
    self.textView.text = self.logText.length ? self.logText : @"暂无日志";
    [self.view addSubview:self.textView];

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setTitle:@"关闭" forState:UIControlStateNormal];
    [close setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    close.backgroundColor = [UIColor colorWithRed:0.23 green:0.51 blue:0.96 alpha:1];
    close.layer.cornerRadius = 8;
    close.tag = 201;
    [close addTarget:self action:@selector(onClose:) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:close];

    UIButton *copy = [UIButton buttonWithType:UIButtonTypeSystem];
    [copy setTitle:@"复制日志" forState:UIControlStateNormal];
    [copy setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    copy.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    copy.backgroundColor = [UIColor colorWithRed:0.13 green:0.68 blue:0.40 alpha:1];
    copy.layer.cornerRadius = 8;
    copy.tag = 202;
    [copy addTarget:self action:@selector(onCopy:) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:copy];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect b = self.view.bounds;
    CGFloat top = 44;
    self.textView.frame = CGRectMake(12, top, b.size.width - 24, b.size.height - top - 64);
    UIButton *close = [self.view viewWithTag:201];
    UIButton *copy = [self.view viewWithTag:202];
    CGFloat bw = 124, gap = 12;
    CGFloat x0 = (b.size.width - bw * 2 - gap) / 2.0;
    copy.frame = CGRectMake(x0, b.size.height - 52, bw, 38);
    close.frame = CGRectMake(x0 + bw + gap, b.size.height - 52, bw, 38);
}

- (void)onCopy:(UIButton *)sender {
    [UIPasteboard generalPasteboard].string = self.logText.length ? self.logText : @"暂无日志";
    [sender setTitle:@"已复制" forState:UIControlStateNormal];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [sender setTitle:@"复制日志" forState:UIControlStateNormal];
    });
}

- (void)onClose:(UIButton *)sender {
    [self dismissViewControllerAnimated:YES completion:nil];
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
