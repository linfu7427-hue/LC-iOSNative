// LCNPEntry.m
// LC原生插件（LC-iOSNative）v1.2
// 入口：延迟后按宿主 / 经典客体 / 其他分流，全程防御，绝不闪退。

#import "LCNPCommon.h"
#import "LCNPDesktop.h"
#import "LCNPGuest.h"
#import "LCNPFloatingBall.h"
#import "LCNPGuestEnhancements.h"

static BOOL LCNPEntryInstalled = NO;
static NSInteger LCNPEntryAttempts = 0;

static void LCNPEntryAttempt(void) {
    @try {
        if (LCNPEntryInstalled) {
            return;
        }
        if ([LCNPEnv isLiveProcess]) {
            // LiveProcess（多任务客体）里不建桌面/悬浮球，只旁听触摸
            // 跨进程通知宿主唤回闲置隐藏的悬浮球：客体触摸不进宿主
            // 事件入口，不装这个在应用里摸任意处球不出来。
            [LCNPFloatingBallManager installLiveProcessTouchListener];
            // 视频自动暂停：播放器在客体进程里，宿主只按应用+容器
            // 发信号，这里暂停/恢复自己真正在播的视频。
            [LCNPGuestManager startGuestVideoAutoPauseClassic:NO];
            [LCNPGuestManager startBackgroundKeepAlive];
            // 客体增强：侧滑回主页手势 + 强制 120Hz（开关在悬浮球设置）。
            [LCNPGuestEnhancements installLiveProcessEnhancements];
            LCNPEntryInstalled = YES;
            return;
        }
        if ([LCNPEnv isHostProcess]) {
            // 插件默认多任务：宿主一进来就打开 LC 全局多任务启动，
            // 未单独指定为否/经典模式的应用都多客体保活。
            // 先装应用设置合并保护，再建桌面：宿主旧内存 save 不冲插件设置。
            [LCNPEnv installAppInfoSaveMergeProtection];
            [LCNPEnv ensureMultitaskLaunchDefaultsWithVirtualWindow:NO];
            [[LCNPDesktopManager sharedManager] installDesktop];
            [[LCNPGuestManager sharedManager] startHostMonitoring];
            // 客体侧滑回主页：收多任务客体发来的通知收起客体。
            [LCNPGuestEnhancements installHostEdgeSwipeHomeListener];
            [LCNPGuestManager startBackgroundKeepAlive];
            LCNPEntryInstalled = YES;
            return;
        }
        if ([LCNPEnv isClassicGuestProcess]) {
            [LCNPGuestManager startGuestVideoAutoPauseClassic:YES];
            [LCNPGuestManager startBackgroundKeepAlive];
            [[LCNPFloatingBallManager sharedManager] installClassicFloatingBall];
            [LCNPGuestEnhancements installClassicGuestEnhancements];
            LCNPEntryInstalled = YES;
            return;
        }
        // 宿主状态可能还没就绪（各 LC 版本启动时序不同），重试 20 秒后放弃。
        LCNPEntryAttempts += 1;
        if (LCNPEntryAttempts < 20) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(1.0 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCNPEntryAttempt();
            });
        }
    } @catch (NSException *exception) {
        // 入口异常绝不带崩宿主/客体；未装成则按重试节奏再试，
        // 不因一次异常整进程放弃。
        if (!LCNPEntryInstalled && LCNPEntryAttempts < 20) {
            LCNPEntryAttempts += 1;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(1.0 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCNPEntryAttempt();
            });
        }
    }
}

__attribute__((constructor))
static void LCNPEntryPoint(void) {
    @try {
        dispatch_async(dispatch_get_main_queue(), ^{
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCNPEntryAttempt();
            });
        });
    } @catch (NSException *exception) {
        // 静默放弃。
    }
}
