// LCNPGuestEnhancements.h
// 客体增强：悬浮球隐藏时右边缘左滑回主页面（带滑动动画）、
// 容器内应用强制 120Hz。开关在设置 → 悬浮球。

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface LCNPGuestEnhancements : NSObject

/// 宿主进程：监听客体进程发来的侧滑回主页通知，收起客体回桌面。
+ (void)installHostEdgeSwipeHomeListener;
/// 多任务客体（LiveProcess）进程：装右边缘手势 + 强制 120Hz。
+ (void)installLiveProcessEnhancements;
/// 经典客体进程：装右边缘手势 + 强制 120Hz。
+ (void)installClassicGuestEnhancements;

@end

NS_ASSUME_NONNULL_END
