// LCNPGuestEnhancements.m
// 客体增强：
// 1. 侧滑回主页（安卓式）：悬浮球隐藏（「显示悬浮球」关）且开关开时，
//    容器内应用左边缘右滑、右边缘左滑都可以，应用窗口本身跟手
//    滑动（不用快照覆盖层——客体进程里覆盖窗口常不显示），松手
//    过阈值整页滑出回主页面，未过弹回。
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
@property (nonatomic, strong) UIWindow *backdropWindow;
@property (nonatomic, weak) UIWindow *swipeWindow;
@property (nonatomic, assign) CGAffineTransform swipeOriginalTransform;
@property (nonatomic, assign) CGFloat swipeDirection; // +1 左边缘右滑，-1 右边缘左滑
@property (nonatomic, assign) BOOL swipeActive;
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

- (void)handleWindowDidBecomeKey:(NSNotification *)notification {
    if ([notification.object isKindOfClass:[UIWindow class]]) {
        [self attachGestureToWindow:(UIWindow *)notification.object];
    }
}

- (void)handleDidBecomeActive {
    [self attachGestureToKeyWindow];
}

- (void)attachGestureToKeyWindow {
    UIWindow *window = [LCNPEnv currentKeyWindow];
    if (window != nil) [self attachGestureToWindow:window];
}

- (void)attachGestureToWindow:(UIWindow *)window {
    @try {
        if (window == nil || window == self.backdropWindow) return;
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
                [self cancelSwipe];
                break;
            default:
                break;
        }
    } @catch (NSException *exception) {
        [self teardownSwipeOverlay];
    }
}

/// 起手：不截快照，直接动应用窗口本身——客体进程里另开覆盖
/// 窗口常不显示（上一版看不到动画的原因）。窗口下垫一层暗色
/// 背景窗，滑开时露出，像安卓把应用页推走。
- (void)beginSwipeOnWindow:(UIWindow *)window direction:(CGFloat)direction {
    if (self.swipeActive || window == nil) return;
    self.swipeWindow = window;
    self.swipeOriginalTransform = window.transform;
    self.swipeDirection = direction;
    self.swipeActive = YES;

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
    }
    // 窗口圆角+阴影，滑动时有整页被推走的层次感。
    window.layer.cornerRadius = 28.0;
    window.layer.masksToBounds = YES;
    window.layer.shadowColor = [UIColor blackColor].CGColor;
    window.layer.shadowOpacity = 0.35;
    window.layer.shadowRadius = 18.0;
    window.layer.shadowOffset = CGSizeMake(-direction * 6.0, 0.0);
}

- (void)updateSwipeProgress:(CGFloat)progress {
    if (!self.swipeActive || self.swipeWindow == nil) return;
    CGFloat width = CGRectGetWidth(self.swipeWindow.bounds);
    // 窗口跟手移动，轻微缩小，背景暗层渐显。
    CGFloat scale = 1.0 - progress * 0.05;
    CGAffineTransform move = CGAffineTransformMakeTranslation(
        self.swipeDirection * progress * width, 0.0);
    self.swipeWindow.transform = CGAffineTransformConcat(
        CGAffineTransformConcat(self.swipeOriginalTransform,
                                CGAffineTransformMakeScale(scale, scale)),
        move);
    self.backdropWindow.alpha = progress * 0.45;
}

/// 过阈值：窗口加速滑出屏幕，随后真正回主页面。
- (void)finishSwipeToHome {
    if (!self.swipeActive || self.swipeWindow == nil) {
        [self performReturnHome];
        return;
    }
    CGFloat width = CGRectGetWidth(self.swipeWindow.bounds);
    __weak typeof(self) weakSelf = self;
    [UIView animateWithDuration:0.30
                          delay:0.0
                        options:UIViewAnimationOptionCurveEaseIn |
                                UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf == nil) return;
        strongSelf.swipeWindow.transform = CGAffineTransformConcat(
            strongSelf.swipeOriginalTransform,
            CGAffineTransformMakeTranslation(
                strongSelf.swipeDirection * width, 0.0));
        strongSelf.backdropWindow.alpha = 0.45;
    } completion:^(BOOL finished) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf == nil) return;
        [strongSelf performReturnHome];
        // 回主页接管后还原窗口；没接管成功也还原，不挡应用。
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(0.40 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [strongSelf teardownSwipeOverlay];
        });
    }];
}

/// 没过阈值：窗口弹簧弹回原位。
- (void)cancelSwipe {
    if (!self.swipeActive || self.swipeWindow == nil) return;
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
    } completion:^(BOOL finished) {
        [weakSelf teardownSwipeOverlay];
    }];
}

- (void)teardownSwipeOverlay {
    if (self.swipeWindow != nil) {
        self.swipeWindow.transform = self.swipeOriginalTransform;
        self.swipeWindow.layer.cornerRadius = 0.0;
        self.swipeWindow.layer.masksToBounds = NO;
        self.swipeWindow.layer.shadowOpacity = 0.0;
    }
    self.backdropWindow.hidden = YES;
    self.backdropWindow = nil;
    self.swipeWindow = nil;
    self.swipeActive = NO;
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
