// DKPlusKey —— 把 DYKiller 的发作品加号（gPlusKey）藏起来的独立插件。
//
// 用户要求：加号单独做一个插件，不要整合进 DYKiller。
// 这个 dylib 只干一件事：让加号一直藏着。装上它，加号就没了；
// 卸掉它，加号就回来。DYKiller 本体（v24 起）不再碰加号。
//
// 做法：
//  1. 通过 dlsym 拿 DYKiller 导出的 DKGlassPlusKeyCurrent()（C 链接，
//     声明在 DKGlassTabBar.h 里），直接拿到加号本尊，不用猜位置。
//  2. 玻璃栏布局/进窗口、托盘布局、启动后 1 秒和 3 秒，各藏一次。
//  3. 最后防线：hook UIVisualEffectView 的 setHidden:，任何人想把
//     加号重新显示出来都直接改回藏起来。只认加号这一个指针，
//     别的 view 原样放过。
// DYKiller 没加载、符号找不到时什么都不做，不会崩。
//
// 二进制验证标记（编译后用 strings 查这个串确认本文件已编入）：
// DKPlusKeyV1-20261202

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <dlfcn.h>

static NSString *const kDKPlusKeyMarker = @"DKPlusKeyV1-20261202";

// DYKiller 导出的取加号函数（C 链接），运行时解析，找不到就返回 nil。
typedef UIVisualEffectView *(*DKGlassPlusKeyCurrentFn)(void);

static UIVisualEffectView *DKPlusKeyCurrentView(void) {
    static DKGlassPlusKeyCurrentFn fn = NULL;
    static BOOL lookedUp = NO;
    if (!lookedUp) {
        lookedUp = YES;
        fn = (DKGlassPlusKeyCurrentFn)dlsym(RTLD_DEFAULT, "DKGlassPlusKeyCurrent");
    }
    if (!fn) return nil;
    return fn();
}

static void DKPlusKeyHide(void) {
    UIVisualEffectView *plusKey = DKPlusKeyCurrentView();
    if (plusKey && !plusKey.hidden) plusKey.hidden = YES;
}

// 玻璃栏自己的布局/进窗口：DYKiller 在这里排加号，排完立刻藏掉。
// 只认 delegate 是 DKGlassTabBarProxy 的那个玻璃栏，抖音自己的
// AWEFakeTabBar / AWENormalModeTabBar 不动。
%hook UITabBar
- (void)didMoveToWindow {
    %orig;
    id delegate = self.delegate;
    if (delegate && [NSStringFromClass(((NSObject *)delegate).class) isEqualToString:@"DKGlassTabBarProxy"]) {
        DKPlusKeyHide();
    }
}
- (void)layoutSubviews {
    %orig;
    id delegate = self.delegate;
    if (delegate && [NSStringFromClass(((NSObject *)delegate).class) isEqualToString:@"DKGlassTabBarProxy"]) {
        DKPlusKeyHide();
    }
}
%end

// 托盘出现/布局时也藏一次（侧栏刚出现的那一刻）。
%hook _UITabBarItemPlatterView
- (void)layoutSubviews {
    %orig;
    DKPlusKeyHide();
}
- (void)didMoveToWindow {
    %orig;
    DKPlusKeyHide();
}
%end

// 最后防线：任何人想把加号显示出来，都改回藏起来。
// 只认加号这一个指针，别的 view 原样放过。
%hook UIVisualEffectView
- (void)setHidden:(BOOL)hidden {
    if (!hidden) {
        UIVisualEffectView *plusKey = DKPlusKeyCurrentView();
        if (plusKey && self == plusKey) {
            %orig(YES);
            return;
        }
    }
    %orig;
}
%end

// 启动后补藏两次：加号是 DYKiller 启动时才建的，刚加载时可能还没建好。
%ctor {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        DKPlusKeyHide();
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        DKPlusKeyHide();
    });
}
