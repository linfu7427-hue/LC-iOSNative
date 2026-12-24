// LCNPDesktop.h
// LC原生插件（LC-iOSNative）v1.2
// 桌面：分页图标、Dock、搜索、进应用放大动画、回原生界面逃生口。

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "LCNPCommon.h"

NS_ASSUME_NONNULL_BEGIN

@interface LCNPDesktopManager : NSObject

+ (instancetype)sharedManager;

/// 安装桌面（宿主进程调用）。场景未就绪时等前台通知再试。
- (void)installDesktop;
/// 桌面当前是否显示（自动被客体盖住或逃生隐藏时为 NO）。
@property (nonatomic, readonly, getter=isDesktopVisible) BOOL desktopVisible;

/// 后台重扫应用并刷新桌面。
- (void)refreshApps;
/// 逃生口：隐藏桌面回 LC 原生界面，显示可拖动的「桌面」浮动按钮。
- (void)hideDesktopToNativeInterface;
/// 商店/源内更新交 LC 安装完成：回插件商店页（最近更新），
/// 不把人留在 LC 原生界面靠逃生按钮自己找回。
- (void)showAppUpdatesPageAfterInstall;
/// 手动导入同包已在宿主选项里选新装/覆盖：回插件桌面，
/// 让安装进度直接显示在桌面图标上。客体在前台时不抢回。
- (void)showDesktopForManualImportInstallProgress;
/// 当前插件页顶层 VC（源下载页等当前页）：宿主安装选项框
/// 搬到当前页弹时从它呈现，不跳 LC 原生界面。桌面隐藏
/// 逃生/客体前台时返回 nil，调用方回退原弹窗不抢回。
- (nullable UIViewController *)installPromptPresentingViewController;

/// 客体可见性变化（客体模块轮询回调）：可见时自动藏桌面，全关后恢复。
/// 逃生到原生界面期间只同步浮动按钮显隐，不抢回桌面。
- (void)guestVisibilityChanged:(BOOL)guestVisible;
/// 回桌面动画开始前同步露出并锁定插件桌面。客体与 LC 原生列表同在
/// LC 主窗口，桌面绝不能压到该窗口之下，否则客体缩小会先露原生列表；
/// 调用方随后在桌面之上播放客体快照收回图标动画。
- (void)prepareDesktopForGuestReturn;
/// 原生标题栏/灰坞最小化、关闭或客体退出前调用：同步露并锁定插件
/// 桌面防闪 LC 原生列表。逃生回原生界面期间返回 NO 不抢回。
- (BOOL)prepareDesktopForNativeGuestDismissal;
/// 恢复保活客体动画的桌面底：同步显示桌面（不锁定回首页），
/// 客体/快照在桌面之上放大，动画完成再由客体模块藏桌面。
- (void)showDesktopUnderGuestWindow:(nullable UIWindow *)guestWindow;
/// 回桌面完成/关闭客体后，桌面恢复正常层级并显示。
- (void)showDesktopAfterGuestDismissed;
/// 客体重新回到前台（降级恢复完成等）：桌面藏到客体之后。
- (void)guestReturnedToForeground;

/// 某应用图标在桌面 window 中的 frame；不在当前页或找不到返回 CGRectZero。
- (CGRect)iconFrameForApp:(LCNPAppModel *)app;
/// 按客体标识找图标 frame（bundleId / dataUUID / 标题任一匹配）。
- (CGRect)iconFrameForGuestBundleId:(nullable NSString *)bundleId
                              title:(nullable NSString *)title
                           dataUUID:(nullable NSString *)dataUUID;
/// Dock 区域 frame（找不到图标时的缩小动画落点）。
- (CGRect)dockFrame;
/// 记一次最近打开（更新 Dock 顺序）。
- (void)noteAppLaunched:(LCNPAppModel *)app;
/// 插件主动启动/唤回应用前调用：解除回首页的桌面锁定，清客体最小化标记。
- (void)prepareForGuestLaunch:(LCNPAppModel *)app;
/// 启动应用前把 key window 还给 LC 原生窗口（桌面窗口仍盖在上面显示动画）。
/// LC 多任务启动取 keyWindow.rootViewController 当客体父 VC，桌面若是 key window
/// 会把客体挂到桌面 VC 下，容器不一致可致闪退。
- (void)resignKeyToNativeWindow;
/// 启动失败回桌面时把 key window 拿回来（桌面弹窗/搜索键盘需要）。
- (void)reclaimKeyWindow;
/// 设置里改了功能开关后即时生效（Dock、搜索、悬浮球、布局/背景）。桌面默认常开、无开关。
- (void)applyModuleSettings;
/// 只刷新桌面背景不透明度（滑杆拖动时用，不重建桌面）。
- (void)applyWallpaperOpacity;
/// 只刷新 Dock 背景透明度（不重建桌面，图标不受影响）。
- (void)applyDockOpacity;
/// 悬浮球：显示插件桌面（客体已收起或无客体时）。
- (void)showDesktopFromFloatingBall;
/// 悬浮球竖列设置：显示插件桌面并直接进设置页（tab 3）。
- (void)showSettingsFromFloatingBall;
/// 仅供切换器给已打开/运行客体匹配图标与名称：全部已安装真实应用
/// （含文件夹代表本身，不含伪应用）。绝不作为切换器卡片数据源，
/// 未打开的应用不会因此进卡片。
- (NSArray<LCNPAppModel *> *)installedAppsForSwitcherIconLookup;
/// 软件源打开已装应用：切换/启动该应用（保活恢复不重启，
/// 打开动画照常）。
- (void)launchAppFromFloatingDock:(LCNPAppModel *)app;
/// 切换卡/竖列点应用：直接进入，不播卡片放大、快照展开或
/// 冷启动克隆打开动画（保活恢复不重启，冷启动也不做克隆）。
- (void)launchAppDirectlyFromSwitcherOrDock:(LCNPAppModel *)app;
/// 软件源管理长按卸载：真删应用与数据（同桌面减号删除口径）。
- (void)deleteInstalledAppFromSourceManager:(LCNPAppModel *)app;

@end

NS_ASSUME_NONNULL_END
