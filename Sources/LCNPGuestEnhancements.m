// LCNPGuestEnhancements.m
// 客体增强：
// 1. 侧滑回主页（安卓 predictive back 式）：悬浮球隐藏
//    （「显示悬浮球」关）且开关开时，容器内应用左边缘右滑、
//    右边缘左滑都可以，边缘伸出小箭头胶囊（小啾啾）跟手指，
//    应用窗口轻微缩放+小幅平移（不整窗滑出），松手过阈值
//    胶囊伸满确认后回主页面，未过弹回。回主页前同步还原
//    窗口——旧版靠延迟定时器还原，客体被收起后进程挂起、
//    定时器不跑，多次返回后卡白/灰屏（真机录屏确认）。
//    多任务客体在 LiveProcess 里识别手势、播滑动动画，再发 Darwin
//    通知让宿主收起客体回桌面；经典客体直接回宿主首页。
// 2. 强制 120Hz：开关开时 hook CADisplayLink 两个帧率设置入口，
//    强制 {80,120,120} / 120；开关关时放行应用原值。
// 全部防御性：任何异常降级不做，绝不带崩客体/宿主。

#import "LCNPGuestEnhancements.h"
#import "LCNPCommon.h"
#import "LCNPSettings.h"
#import "LCNPGuest.h"
#import "LCNPDesktop.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

static NSString *const LCNPGuestEdgeSwipeHomeNotification =
    @"com.boshao1996.LC-iOSNative.guestEdgeSwipeHome";

#pragma mark - 强制 120Hz

static void (*LCNPOrigSetFrameRateRange)(id, SEL, CAFrameRateRange) = NULL;
static void (*LCNPOrigSetFramesPerSecond)(id, SEL, NSInteger) = NULL;

static void LCNPForce120SetRange(id self, SEL _cmd, CAFrameRateRange range) {
    if ([LCNPSettings force120HzEnabled]) {
        range = CAFrameRateRangeMake(80.0f, 120.0f, 120.0f);
    }
    if (LCNPOrigSetFrameRateRange != NULL) {
        LCNPOrigSetFrameRateRange(self, _cmd, range);
    }
}

static void LCNPForce120SetFPS(id self, SEL _cmd, NSInteger fps) {
    if ([LCNPSettings force120HzEnabled]) {
        fps = 120;
    }
    if (LCNPOrigSetFramesPerSecond != NULL) {
        LCNPOrigSetFramesPerSecond(self, _cmd, fps);
    }
}

/// 只在客体进程装（宿主桌面不强制）。重复调用无副作用。
/// 开关每次设置时实时读，关掉后新设的帧率恢复应用原值。
static void LCNPInstallForce120Hook(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        @try {
            Method rangeMethod = class_getInstanceMethod(
                [CADisplayLink class],
                @selector(setPreferredFrameRateRange:));
            if (rangeMethod != NULL &&
                method_getImplementation(rangeMethod) !=
                    (IMP)LCNPForce120SetRange) {
                LCNPOrigSetFrameRateRange =
                    (void (*)(id, SEL, CAFrameRateRange))
                        method_setImplementation(
                            rangeMethod, (IMP)LCNPForce120SetRange);
            }
            Method fpsMethod = class_getInstanceMethod(
                [CADisplayLink class],
                @selector(setPreferredFramesPerSecond:));
            if (fpsMethod != NULL &&
                method_getImplementation(fpsMethod) !=
                    (IMP)LCNPForce120SetFPS) {
                LCNPOrigSetFramesPerSecond =
                    (void (*)(id, SEL, NSInteger))
                        method_setImplementation(
                            fpsMethod, (IMP)LCNPForce120SetFPS);
            }
        } @catch (NSException *exception) {
        }
    });
}

#pragma mark - 侧滑回主页（客体侧手势 + 滑动动画）

@interface LCNPGuestEnhancements () <UIGestureRecognizerDelegate>
@property (nonatomic, assign) BOOL classicMode;
@property (nonatomic, assign) BOOL gestureInstalled;
@property (nonatomic, strong) UIWindow *backdropWindow;
@property (nonatomic, strong) UIWindow *pillWindow;
@property (nonatomic, strong) UIView *pillView;
@property (nonatomic, weak) UIWindow *swipeWindow;
@property (nonatomic, assign) CGAffineTransform swipeOriginalTransform;
@property (nonatomic, assign) CGFloat swipeDirection; // +1 左边缘右滑，-1 右边缘左滑
@property (nonatomic, assign) CGFloat swipeTouchY;
@property (nonatomic, assign) BOOL swipeActive;
@property (nonatomic, assign) BOOL swipeGestureEnded;
@end

@implementation LCNPGuestEnhancements

+ (instancetype)sharedInstance {
    static LCNPGuestEnhancements *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[LCNPGuestEnhancements alloc] init];
    });
    return instance;
}

/// 侧滑当前是否该生效：开关开 + 悬浮球隐藏（显示悬浮球关）。
/// 悬浮球开着（含闲置隐藏摸屏唤回）时不抢手势，照常摸屏唤回用球。
+ (BOOL)edgeSwipeHomeActive {
    return [LCNPSettings edgeSwipeHomeEnabled] &&
           ![LCNPSettings floatingBallEnabled];
}

+ (void)installLiveProcessEnhancements {
    LCNPInstallForce120Hook();
    [[self sharedInstance] installEdgeSwipeGestureClassic:NO];
}

+ (void)installClassicGuestEnhancements {
    LCNPInstallForce120Hook();
    [[self sharedInstance] installEdgeSwipeGestureClassic:YES];
}

- (void)installEdgeSwipeGestureClassic:(BOOL)classic {
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            self.classicMode = classic;
            if (self.gestureInstalled) {
                [self attachGestureToKeyWindow];
                return;
            }
            self.gestureInstalled = YES;
            // 窗口会换（客体场景重建、弹窗成 key）：每次有窗口成 key
            // 都补装手势，已装过的窗口不重复装。
            [[NSNotificationCenter defaultCenter]
                addObserver:self
                   selector:@selector(handleWindowDidBecomeKey:)
                       name:UIWindowDidBecomeKeyNotification
                     object:nil];
            [[NSNotificationCenter defaultCenter]
                addObserver:self
                   selector:@selector(handleDidBecomeActive)
                       name:UIApplicationDidBecomeActiveNotification
                     object:nil];
            [self attachGestureToKeyWindow];
        } @catch (NSException *exception) {
        }
    });
}

/// 白屏保险：手势已结束但 swipe 状态残留（动画 completion
/// 没跑、进程被挂起过），回前台/窗口成 key 时强制还原。
- (void)teardownStaleSwipeIfNeeded {
    if (self.swipeActive && self.swipeGestureEnded) {
        [self teardownSwipeOverlay];
    }
}

- (void)handleWindowDidBecomeKey:(NSNotification *)notification {
    [self teardownStaleSwipeIfNeeded];
    if ([notification.object isKindOfClass:[UIWindow class]]) {
        [self attachGestureToWindow:(UIWindow *)notification.object];
    }
}

- (void)handleDidBecomeActive {
    [self teardownStaleSwipeIfNeeded];
    [self attachGestureToKeyWindow];
}

- (void)attachGestureToKeyWindow {
    UIWindow *window = [LCNPEnv currentKeyWindow];
    if (window != nil) [self attachGestureToWindow:window];
}

- (void)attachGestureToWindow:(UIWindow *)window {
    @try {
        if (window == nil || window == self.backdropWindow ||
            window == self.pillWindow) return;
        // 插件自己的悬浮/覆盖窗口不装（windowLevel 高于普通应用窗口）。
        if (window.windowLevel > UIWindowLevelNormal + 1.0) return;
        // 左右两边各装一个（安卓式双边侧滑），已装的边不重复装。
        UIRectEdge installed = UIRectEdgeNone;
        for (UIGestureRecognizer *recognizer in window.gestureRecognizers) {
            if ([recognizer isKindOfClass:
                    [UIScreenEdgePanGestureRecognizer class]] &&
                recognizer.delegate == (id)self) {
                installed |=
                    ((UIScreenEdgePanGestureRecognizer *)recognizer).edges;
            }
        }
        for (NSNumber *edgeNumber in @[ @(UIRectEdgeLeft),
                                        @(UIRectEdgeRight) ]) {
            UIRectEdge edge = (UIRectEdge)edgeNumber.unsignedIntegerValue;
            if (installed & edge) continue;
            UIScreenEdgePanGestureRecognizer *gesture =
                [[UIScreenEdgePanGestureRecognizer alloc]
                    initWithTarget:self
                            action:@selector(handleEdgeSwipe:)];
            gesture.edges = edge;
            gesture.delegate = self;
            [window addGestureRecognizer:gesture];
        }
    } @catch (NSException *exception) {
    }
}

#pragma mark 手势代理

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    // 每次起手实时核开关：设置改了立刻按新口径，不用重启应用。
    return [[self class] edgeSwipeHomeActive] && !self.swipeActive;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:
        (UIGestureRecognizer *)otherGestureRecognizer {
    return NO;
}

#pragma mark 滑动动画与回主页

- (void)handleEdgeSwipe:(UIScreenEdgePanGestureRecognizer *)gesture {
    @try {
        UIView *hostView = gesture.view;
        if (hostView == nil) return;
        CGFloat width = CGRectGetWidth(hostView.bounds);
        if (width <= 0) return;
        // 左边缘右滑 direction=+1，右边缘左滑 direction=-1。
        CGFloat direction = (gesture.edges & UIRectEdgeLeft) ? 1.0 : -1.0;
        CGFloat translationX = [gesture translationInView:hostView].x;
        CGFloat progress =
            LCNPClamp(direction * translationX / width, 0.0, 1.0);
        self.swipeTouchY = [gesture locationInView:hostView].y;

        switch (gesture.state) {
            case UIGestureRecognizerStateBegan:
                [self beginSwipeOnWindow:(UIWindow *)hostView
                               direction:direction];
                [self updateSwipeProgress:progress];
                break;
            case UIGestureRecognizerStateChanged:
                [self updateSwipeProgress:progress];
                break;
            case UIGestureRecognizerStateEnded: {
                self.swipeGestureEnded = YES;
                CGFloat velocityX = [gesture velocityInView:hostView].x;
                // 滑过约 1/4 屏，或朝返回方向快速甩，都算回主页。
                if (progress > 0.25 || direction * velocityX > 600.0) {
                    [self finishSwipeToHome];
                } else {
                    [self cancelSwipe];
                }
                break;
            }
            case UIGestureRecognizerStateCancelled:
            case UIGestureRecognizerStateFailed:
                self.swipeGestureEnded = YES;
                [self cancelSwipe];
                break;
            default:
                break;
        }
    } @catch (NSException *exception) {
        [self teardownSwipeOverlay];
    }
}

/// 起手：安卓 predictive back 式——边缘小箭头胶囊（小啾啾）
/// 放在独立 overlay 窗口（不抢 key、不吃触摸），应用窗口
/// 本身只轻微缩放+小幅平移，窗口下垫暗色背景窗渐显。
- (void)beginSwipeOnWindow:(UIWindow *)window direction:(CGFloat)direction {
    if (self.swipeActive || window == nil) return;
    self.swipeWindow = window;
    self.swipeOriginalTransform = window.transform;
    self.swipeDirection = direction;
    self.swipeActive = YES;
    self.swipeGestureEnded = NO;

    UIWindowScene *scene = window.windowScene;
    if (scene == nil) scene = [LCNPEnv foregroundWindowScene];
    if (scene != nil) {
        UIWindow *backdrop = [[UIWindow alloc] initWithWindowScene:scene];
        backdrop.frame = scene.coordinateSpace.bounds;
        backdrop.windowLevel = UIWindowLevelNormal - 1.0;
        backdrop.backgroundColor = [UIColor blackColor];
        backdrop.alpha = 0.0;
        backdrop.userInteractionEnabled = NO;
        UIViewController *root = [[UIViewController alloc] init];
        root.view.backgroundColor = [UIColor blackColor];
        backdrop.rootViewController = root;
        backdrop.hidden = NO;
        self.backdropWindow = backdrop;

        // 小啾啾：深色半透明胶囊 + 白色箭头，箭头朝返回
        // 方向（左边缘朝左、右边缘朝右），随 progress 伸出。
        UIWindow *pillWindow = [[UIWindow alloc] initWithWindowScene:scene];
        pillWindow.frame = scene.coordinateSpace.bounds;
        pillWindow.windowLevel = UIWindowLevelNormal + 10.0;
        pillWindow.backgroundColor = [UIColor clearColor];
        pillWindow.userInteractionEnabled = NO;
        UIViewController *pillRoot = [[UIViewController alloc] init];
        pillRoot.view.backgroundColor = [UIColor clearColor];
        pillRoot.view.userInteractionEnabled = NO;
        pillWindow.rootViewController = pillRoot;

        UIView *pill = [[UIView alloc] initWithFrame:CGRectZero];
        pill.backgroundColor = [[UIColor blackColor]
            colorWithAlphaComponent:0.55];
        pill.layer.masksToBounds = YES;
        pill.userInteractionEnabled = NO;
        NSString *symbolName = direction > 0 ? @"chevron.left"
                                             : @"chevron.right";
        UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration
            configurationWithPointSize:17.0
                              weight:UIImageSymbolWeightSemibold];
        UIImageView *arrow = [[UIImageView alloc]
            initWithImage:[UIImage systemImageNamed:symbolName
                                  withConfiguration:config]];
        arrow.tintColor = [UIColor whiteColor];
        arrow.contentMode = UIViewContentModeCenter;
        arrow.autoresizingMask = UIViewAutoresizingFlexibleWidth |
            UIViewAutoresizingFlexibleHeight;
        arrow.frame = pill.bounds;
        [pill addSubview:arrow];
        [pillRoot.view addSubview:pill];
        pillWindow.hidden = NO;
        self.pillWindow = pillWindow;
        self.pillView = pill;
    }
    // 窗口圆角+阴影，缩放时有整页被推走的层次感。
    window.layer.cornerRadius = 28.0;
    window.layer.masksToBounds = YES;
    window.layer.shadowColor = [UIColor blackColor].CGColor;
    window.layer.shadowOpacity = 0.35;
    window.layer.shadowRadius = 18.0;
    window.layer.shadowOffset = CGSizeMake(-direction * 6.0, 0.0);
}

/// 胶囊按 stretch（0–1）从边缘伸出：宽 0→46、高 52→72，
/// 纵向中心跟手指（钳在屏内），靠屏边一侧直角、内侧圆角。
- (void)layoutPillWithStretch:(CGFloat)stretch {
    if (self.pillView == nil || self.pillWindow == nil) return;
    CGRect bounds = self.pillWindow.bounds;
    CGFloat pillWidth = 46.0 * stretch;
    CGFloat pillHeight = 52.0 + 20.0 * stretch;
    CGFloat centerY = LCNPClamp(self.swipeTouchY,
                                pillHeight / 2.0 + 8.0,
                                CGRectGetHeight(bounds) -
                                    pillHeight / 2.0 - 8.0);
    CGFloat x = self.swipeDirection > 0
        ? 0.0
        : CGRectGetWidth(bounds) - pillWidth;
    self.pillView.frame = CGRectMake(x, centerY - pillHeight / 2.0,
                                     pillWidth, pillHeight);
    self.pillView.layer.cornerRadius = pillHeight / 2.0;
    self.pillView.layer.maskedCorners = self.swipeDirection > 0
        ? (kCALayerMaxXMinYCorner | kCALayerMaxXMaxYCorner)
        : (kCALayerMinXMinYCorner | kCALayerMinXMaxYCorner);
    self.pillView.alpha = LCNPClamp(stretch * 2.0, 0.0, 1.0);
}

- (void)updateSwipeProgress:(CGFloat)progress {
    if (!self.swipeActive || self.swipeWindow == nil) return;
    CGFloat width = CGRectGetWidth(self.swipeWindow.bounds);
    // 安卓 predictive back：窗口缩到约 0.92 + 小幅平移，
    // 不整窗滑出；胶囊在滑过 1/4 屏（回主页阈值）时伸满。
    CGFloat eased = LCNPClamp(progress * 2.0, 0.0, 1.0);
    CGFloat scale = 1.0 - eased * 0.08;
    CGAffineTransform move = CGAffineTransformMakeTranslation(
        self.swipeDirection * eased * width * 0.06, 0.0);
    self.swipeWindow.transform = CGAffineTransformConcat(
        CGAffineTransformConcat(self.swipeOriginalTransform,
                                CGAffineTransformMakeScale(scale, scale)),
        move);
    self.backdropWindow.alpha = eased * 0.25;
    [self layoutPillWithStretch:LCNPClamp(progress / 0.25, 0.0, 1.0)];
}

/// 过阈值：胶囊伸满确认、窗口缩到 0.92，随后同步还原
/// 窗口再回主页面。还原绝不能靠延迟定时器——客体被宿主
/// 收起后进程挂起，定时器不跑，残留 transform/backdrop
/// 会让下次打开卡白/灰屏（旧版真机 bug）。
- (void)finishSwipeToHome {
    if (!self.swipeActive || self.swipeWindow == nil) {
        [self teardownSwipeOverlay];
        [self performReturnHome];
        return;
    }
    CGFloat width = CGRectGetWidth(self.swipeWindow.bounds);
    __weak typeof(self) weakSelf = self;
    [UIView animateWithDuration:0.18
                          delay:0.0
                        options:UIViewAnimationOptionCurveEaseOut |
                                UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf == nil) return;
        CGAffineTransform move = CGAffineTransformMakeTranslation(
            strongSelf.swipeDirection * width * 0.06, 0.0);
        strongSelf.swipeWindow.transform = CGAffineTransformConcat(
            CGAffineTransformConcat(strongSelf.swipeOriginalTransform,
                                    CGAffineTransformMakeScale(0.92, 0.92)),
            move);
        strongSelf.backdropWindow.alpha = 0.25;
        [strongSelf layoutPillWithStretch:1.0];
    } completion:^(BOOL finished) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf == nil) return;
        // 先同步 teardown 还原，再回主页；finished 真假都一样。
        [strongSelf teardownSwipeOverlay];
        [strongSelf performReturnHome];
    }];
}

/// 没过阈值：窗口弹簧弹回原位、胶囊收回边缘。
- (void)cancelSwipe {
    if (!self.swipeActive) return;
    if (self.swipeWindow == nil) {
        [self teardownSwipeOverlay];
        return;
    }
    __weak typeof(self) weakSelf = self;
    [UIView animateWithDuration:0.35
                          delay:0.0
         usingSpringWithDamping:0.85
          initialSpringVelocity:0.2
                        options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf == nil) return;
        strongSelf.swipeWindow.transform =
            strongSelf.swipeOriginalTransform;
        strongSelf.backdropWindow.alpha = 0.0;
        [strongSelf layoutPillWithStretch:0.0];
    } completion:^(BOOL finished) {
        // finished 真假都 teardown，绝不留残留状态。
        [weakSelf teardownSwipeOverlay];
    }];
}

- (void)teardownSwipeOverlay {
    if (self.swipeWindow != nil) {
        // 先停掉窗口上未跑完的动画，再同步还原，防动画
        // completion 之后又把 transform 写回去。
        [self.swipeWindow.layer removeAllAnimations];
        self.swipeWindow.transform = self.swipeOriginalTransform;
        self.swipeWindow.layer.cornerRadius = 0.0;
        self.swipeWindow.layer.masksToBounds = NO;
        self.swipeWindow.layer.shadowOpacity = 0.0;
        self.swipeWindow.layer.shadowOffset = CGSizeZero;
    }
    self.backdropWindow.hidden = YES;
    self.backdropWindow = nil;
    self.pillWindow.hidden = YES;
    self.pillWindow = nil;
    self.pillView = nil;
    self.swipeWindow = nil;
    self.swipeActive = NO;
    self.swipeGestureEnded = NO;
}

- (void)performReturnHome {
    @try {
        if (self.classicMode) {
            // 经典客体：记待露插件桌面，再回宿主首页（照悬浮球口径，
            // 但滑动动画已播完，不再叠缩小动画）。
            NSUserDefaults *defaults = [LCNPEnv pluginDefaults];
            [defaults setBool:YES forKey:[LCNPDefaultsPrefix
                stringByAppendingString:@"pendingHomeDesktop"]];
            [defaults synchronize];
            if (![LCNPEnv returnToHostHome]) {
                [[LCNPGuestManager sharedManager]
                    classicReturnHomeFromFloatingBall];
            }
            return;
        }
        // 多任务客体：通知宿主收起客体回桌面。
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            (__bridge CFStringRef)LCNPGuestEdgeSwipeHomeNotification,
            NULL, NULL, YES);
    } @catch (NSException *exception) {
    }
}

#pragma mark - 宿主侧监听

static void LCNPGuestEdgeSwipeHomeCallback(
    CFNotificationCenterRef center, void *observer, CFStringRef name,
    const void *object, CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            if (![LCNPGuestEnhancements edgeSwipeHomeActive]) return;
            [[LCNPGuestManager sharedManager] dismissAppSwitcher];
            BOOL returned = [[LCNPGuestManager sharedManager]
                returnVisibleGuestToDesktop];
            if (!returned) {
                [[LCNPDesktopManager sharedManager]
                    showDesktopFromFloatingBall];
            }
        } @catch (NSException *exception) {
        }
    });
}

+ (void)installHostEdgeSwipeHomeListener {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), NULL,
            LCNPGuestEdgeSwipeHomeCallback,
            (__bridge CFStringRef)LCNPGuestEdgeSwipeHomeNotification,
            NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    });
}

@end
