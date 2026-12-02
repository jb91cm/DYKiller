// DKDuoTab —— Duo 侧栏适配，独立插件，不依赖 DYKiller。
// 用户要求：不走 DYKiller 这条路，自己做一个插件。
// 之前没改 DYKiller 的时候不会卡第一帧（用户 2026-12-02 ~23:39 说的），
// 卡第一帧是改了 DYKiller 之后才出现的，根子在我这边的代码上。
// v17 没卡、v18 开始卡——v18 加的三个东西里，定时器（v19 去了）、
// 加号移动（v21 去了）都排除了，剩下的是托盘 layoutSubviews 钩子
// 里跑完整同步：切标签时托盘反复布局，完整同步（扫整棵树、修 8 个
// 图标、查评论区）每次都在主线程上撞播放器恢复。所以这个插件：
//  - 托盘 layoutSubviews 只做轻量再藏，绝不跑完整同步；
//  - 完整同步加节流（0.5 秒内只跑一次）；
//  - 图标只在缺失时才写，写过了就跳过，不反复设。
// 做法（不用 DYKiller，自己建桥）：
//  - 建一个隐藏的 UITabBarController，4 个假 VC，各带一个
//    UITabBarItem（标题 首页/朋友/消息/我，图从抖音真按钮上取），
//    它的 view 以 1×1、alpha=0 挂在主窗口上；iOS 27.1 的 Duo 系统
//    从它生成官方侧栏（_UITabBarItemPlatterView）。
//  - 抖音自己的底栏（AWENormalModeTabBar）内容藏掉（alpha=0）。
//  - 侧栏点按由 DKDuoTabProxy 接住，转调抖音真按钮的点击回调
//    tabBarButtonDidTouchUpInside:gestureRecognizer:（带 singleTapGes），
//    和 DYKiller 转发用的同一个回调。
//  - 互动栈夹回、评论区开着藏托盘、图标修补，和之前一样，
//    只是图标源只剩抖音真按钮（DKTabIconOverlay → AWEFakeTabBar），
//    没有玻璃栏那一路。
// 装法：LCSign 里只勾 DKDuoTab 一个 dylib，不装 DYKiller。
// 只装它、抖音里没有 DYKiller 时，调试探针（在 DYKiller 里）不存在，
// 所以本插件没有导出日志的路；看效果靠截图和行为。
// 诊断入口 DKDuoAvoidanceStatus 还是留着（extern "C"），
// DYKiller 和本插件一起装时，探针用 dlsym 调它，照常出“Duo 侧栏适配”那节。

#import "DouyinHeaders.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>

static NSString *const kDKDuoV4Marker = @"DKDuoTabV1-20261202";

// 右侧为系统侧栏预留的宽度。
static const CGFloat kDKDuoSideBarReserve = 110.0;
// 完整同步节流：两次之间至少隔这么久。
static const NSTimeInterval kDKDuoSyncMinInterval = 0.5;

// 桥：隐藏的标签栏控制器，系统从它生成侧栏。
static UITabBarController *gDKDuoTabHost = nil;
static id gDKDuoTabProxy = nil;
// 完整同步的缓存（轻量再藏和图标修补用）。
static UIView *gDKDuoSideBar = nil;
static NSTimeInterval gDKDuoLastSync = 0;
// 栈请重新布局的时间戳（每个栈最多 1 秒请一次），防布局循环。
static const char kDKDuoStackRelayoutKey = 0;

#pragma mark - 工具

// 在 view 的子树里找第一个类名等于 name 的视图。
static UIView *DKDuoFindClass(UIView *view, NSString *name) {
    if (!view) return nil;
    if ([NSStringFromClass(view.class) isEqualToString:name]) return view;
    for (UIView *sub in view.subviews) {
        UIView *found = DKDuoFindClass(sub, name);
        if (found) return found;
    }
    return nil;
}

// 在 view 的子树里找第一个类名以 suffix 结尾的视图。
static UIView *DKDuoFindClassSuffix(UIView *view, NSString *suffix) {
    if (!view) return nil;
    if ([NSStringFromClass(view.class) hasSuffix:suffix]) return view;
    for (UIView *sub in view.subviews) {
        UIView *found = DKDuoFindClassSuffix(sub, suffix);
        if (found) return found;
    }
    return nil;
}

// 在 view 的子树里找第一个类名包含 fragment 的视图。
static UIView *DKDuoFindClassContains(UIView *view, NSString *fragment) {
    if (!view) return nil;
    if ([NSStringFromClass(view.class) containsString:fragment]) return view;
    for (UIView *sub in view.subviews) {
        UIView *found = DKDuoFindClassContains(sub, fragment);
        if (found) return found;
    }
    return nil;
}

// 主窗口（取 keyWindow，拿不到就取第一个非调试窗口）。
static UIWindow *DKDuoKeyWindow(void) {
    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        if (w.keyWindow) return w;
    }
    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        if (![NSStringFromClass(w.class) containsString:@"Debug"]) return w;
    }
    return nil;
}

// 在主窗口里找系统侧栏托盘。includeHidden=YES 时把被我藏起来的也算上。
static UIView *DKDuoFindSideBarPlatterWithHidden(BOOL includeHidden) {
    UIWindow *win = DKDuoKeyWindow();
    if (!win) return nil;
    // 托盘是 _UITabBarItemPlatterView，直接按类名找。
    UIView *platter = DKDuoFindClassSuffix(win, @"_UITabBarItemPlatterView");
    if (!platter) return nil;
    if (!includeHidden && platter.hidden) return nil;
    return platter;
}

// 评论区是否开着：找一个类名含 Comment、高度超过窗口 1/3 的可见视图。
static BOOL DKDuoCommentSearch(UIView *v, CGFloat minH) {
    if (!v) return NO;
    if (v.hidden || v.alpha < 0.01) return NO;
    NSString *name = NSStringFromClass(v.class);
    if ([name containsString:@"Comment"] && v.bounds.size.height > minH) return YES;
    for (UIView *sub in v.subviews) {
        if (DKDuoCommentSearch(sub, minH)) return YES;
    }
    return NO;
}

static BOOL DKDuoIsCommentPanelOpen(void) {
    UIWindow *win = DKDuoKeyWindow();
    if (!win) return NO;
    return DKDuoCommentSearch(win, win.bounds.size.height / 3.0);
}

// 抖音自己的底栏。
static UIView *DKDuoDouyinTabBar(void) {
    UIWindow *win = DKDuoKeyWindow();
    if (!win) return nil;
    return DKDuoFindClass(win, @"AWENormalModeTabBar");
}

// 抖音真按钮（4 个），按 validIndex 排序。返回 nil 表示还没建好。
static NSArray *DKDuoDouyinTabButtons(void) {
    UIView *bar = DKDuoDouyinTabBar();
    if (!bar) return nil;
    NSMutableArray *out = [NSMutableArray array];
    void (^collect)(UIView *) = ^(UIView *v) {
        if (!v) return;
        if ([NSStringFromClass(v.class) isEqualToString:@"AWENormalModeTabBarGeneralButton"]) {
            [out addObject:v];
        }
        for (UIView *sub in v.subviews) collect(sub);
    };
    collect(bar);
    // 按 validIndex 排（0 首页，1 朋友，2 消息，3 我）
    [out sortUsingComparator:^NSComparisonResult(id a, id b) {
        NSInteger ia = [[a valueForKey:@"validIndex"] integerValue];
        NSInteger ib = [[b valueForKey:@"validIndex"] integerValue];
        return ia < ib ? NSOrderedAscending : (ia > ib ? NSOrderedDescending : NSOrderedSame);
    }];
    return out.count == 4 ? out : nil;
}

// 抖音真按钮的图标（第 index 个）：先找 DKTabIconOverlay 上的图，
// 再找 AWEFakeTabBar 对应项的 image。拿不到就返回 nil。
static UIImage *DKDuoTabIconImageForIndex(NSInteger index) {
    NSArray *buttons = DKDuoDouyinTabButtons();
    if (!buttons || index < 0 || index >= buttons.count) return nil;
    UIView *btn = buttons[index];
    // DKTabIconOverlay：DYKiller 时代验证过，折叠态 8/8 有图就靠它。
    for (UIView *sub in btn.subviews) {
        if ([NSStringFromClass(sub.class) containsString:@"DKTabIconOverlay"]) {
            for (UIView *iv in sub.subviews) {
                if ([iv isKindOfClass:[UIImageView class]]) {
                    UIImage *img = ((UIImageView *)iv).image;
                    if (img) return img;
                }
            }
        }
    }
    // 按钮自己的 imageView
    for (UIView *sub in btn.subviews) {
        if ([sub isKindOfClass:[UIImageView class]]) {
            UIImage *img = ((UIImageView *)sub).image;
            if (img) return img;
        }
    }
    // AWEFakeTabBar：抖音自己的镜像 tab bar，items 带 image。
    UIWindow *win = DKDuoKeyWindow();
    UIView *fake = win ? DKDuoFindClass(win, @"AWEFakeTabBar") : nil;
    if (fake) {
        UITabBar *tb = (UITabBar *)fake;
        if ([tb isKindOfClass:[UITabBar class]] && tb.items.count > index) {
            UIImage *img = tb.items[index].image;
            if (img) return img;
            img = tb.items[index].selectedImage;
            if (img) return img;
        }
    }
    return nil;
}

#pragma mark - 桥：隐藏的标签栏控制器

// 侧栏点按转发：侧栏（系统托盘）点一下，接住后转调抖音真按钮的点击回调。
// 回调名和 DYKiller 转发用的是同一个：
// tabBarButtonDidTouchUpInside:gestureRecognizer:，带 singleTapGes。
@interface DKDuoTabProxy : NSObject <UITabBarDelegate>
@end

static void DKDuoForwardSelectionAtIndex(NSInteger index) {
    NSArray *buttons = DKDuoDouyinTabButtons();
    if (!buttons || index < 0 || index >= buttons.count) return;
    UIView *btn = buttons[index];
    id ges = [btn valueForKey:@"singleTapGes"];
    SEL sel = NSSelectorFromString(@"tabBarButtonDidTouchUpInside:gestureRecognizer:");
    if (![btn respondsToSelector:sel]) return;
    ((void (*)(id, SEL, id, id))objc_msgSend)(btn, sel, btn, ges);
}

@implementation DKDuoTabProxy
- (void)tabBar:(UITabBar *)tabBar didSelectItem:(UITabBarItem *)item {
    NSInteger index = [tabBar.items indexOfObject:item];
    if (index == NSNotFound) return;
    DKDuoForwardSelectionAtIndex(index);
}
@end

// 桥的 4 个标签名。
static NSArray *DKDuoTabTitles(void) {
    return @[@"首页", @"朋友", @"消息", @"我"];
}

// 建桥（幂等）：建隐藏的 UITabBarController，4 个假 VC 各带一个 item；
// 每次调用都把 item 的图按当前抖音真按钮刷新一遍（图冷启动时可能是空的，
// 之后热了再刷就有图了）。
static void DKDuoInstallBridge(void) {
    UIWindow *win = DKDuoKeyWindow();
    if (!win) return;
    if (!gDKDuoTabHost) {
        gDKDuoTabHost = [[UITabBarController alloc] init];
        gDKDuoTabProxy = [[DKDuoTabProxy alloc] init];
        NSMutableArray *vcs = [NSMutableArray array];
        NSArray *titles = DKDuoTabTitles();
        for (NSInteger i = 0; i < 4; i++) {
            UIViewController *vc = [[UIViewController alloc] init];
            vc.view.backgroundColor = [UIColor clearColor];
            UIImage *img = DKDuoTabIconImageForIndex(i);
            vc.tabBarItem = [[UITabBarItem alloc] initWithTitle:titles[i] image:img selectedImage:img];
            [vcs addObject:vc];
        }
        gDKDuoTabHost.viewControllers = vcs;
        gDKDuoTabHost.tabBar.delegate = (id<UITabBarDelegate>)gDKDuoTabProxy;
        // 1×1、alpha=0 挂在主窗口上：不占地方、不显示，但要在层级里，
        // 系统才从它生成侧栏。不要 hidden=YES（DYYY 桥藏起来只出两个标签）。
        gDKDuoTabHost.view.frame = CGRectMake(0, 0, 1, 1);
        gDKDuoTabHost.view.alpha = 0;
        [win addSubview:gDKDuoTabHost.view];
    } else {
        // 刷新 item 的图（冷启动时没图，之后补上）。
        NSArray *titles = DKDuoTabTitles();
        NSArray *vcs = gDKDuoTabHost.viewControllers;
        for (NSInteger i = 0; i < vcs.count && i < 4; i++) {
            UIImage *img = DKDuoTabIconImageForIndex(i);
            if (!img) continue;
            UITabBarItem *item = ((UIViewController *)vcs[i]).tabBarItem;
            if (item.image != img) {
                item.image = img;
                item.selectedImage = img;
            }
            if (![item.title isEqualToString:titles[i]]) item.title = titles[i];
        }
    }
}

// 抖音自己的底栏显隐：藏 = 整个底栏 alpha=0，同时把 4 个真按钮的 alpha
// 也置 0（防止抖音布局把底栏 alpha 恢复了，按钮还藏着）。
// 显示 = 都恢复 1。
static void DKDuoSetDouyinBarVisible(BOOL visible) {
    UIView *bar = DKDuoDouyinTabBar();
    if (!bar) return;
    CGFloat a = visible ? 1.0 : 0.0;
    if (bar.alpha != a) bar.alpha = a;
    NSArray *buttons = DKDuoDouyinTabButtons();
    for (UIView *btn in buttons) {
        if (btn.alpha != a) btn.alpha = a;
    }
}

#pragma mark - 同步

// 完整同步：建桥（没有就建，有就刷新图）、按托盘在不在决定抖音底栏显隐、
// 评论区开着就藏托盘、修托盘图标。加节流，0.5 秒内只跑一次。
// 注意：绝不在托盘 layoutSubviews 里调这个（v18 就是这么把播放器拖死的）。
static void DKDuoSyncTabBar(void) {
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - gDKDuoLastSync < kDKDuoSyncMinInterval) return;
    gDKDuoLastSync = now;
    DKDuoInstallBridge();
    UIView *platter = DKDuoFindSideBarPlatterWithHidden(YES);
    if (platter) gDKDuoSideBar = platter;
    // 托盘在 = 系统侧栏起来了，抖音底栏藏掉；托盘不在 = 恢复抖音底栏。
    DKDuoSetDouyinBarVisible(platter == nil);
    if (!platter) return;
    // 评论区开着，托盘藏起来；关了，恢复。
    BOOL commentOpen = DKDuoIsCommentPanelOpen();
    if (platter.hidden != commentOpen) platter.hidden = commentOpen;
}

// 轻量再藏：只改抖音底栏显隐，不遍历、不修图标。
// 抖音底栏自己的 layoutSubviews 跑在抖音布局后面，在这里再藏一次
// 就是“最后说话”，把拉锯停掉。托盘先读缓存，缓存空就现找一次。
static void DKDuoRehideDouyinBar(void) {
    UIView *platter = gDKDuoSideBar;
    if (!platter) platter = DKDuoFindSideBarPlatterWithHidden(YES);
    if (platter) gDKDuoSideBar = platter;
    DKDuoSetDouyinBarVisible(platter == nil);
}

#pragma mark - 图标修补、夹回、诊断

// 修托盘按钮的图标：图从抖音真按钮上取。幂等——imageView 已经有图
// 就跳过，不反复设（v18 之后每次布局都设图，是拖死播放器的帮凶之一）。
static void DKDuoFixSideBarButtonIcon(UIView *button, NSInteger index) {
    if (!button) return;
    UIImageView *iv = nil;
    for (UIView *sub in button.subviews) {
        if ([sub isKindOfClass:[UIImageView class]]) { iv = (UIImageView *)sub; break; }
    }
    if (!iv) return;
    if (iv.image) return; // 已经有图，不动。
    UIImage *img = DKDuoTabIconImageForIndex(index);
    if (!img) return;
    iv.image = img;
    // 28×28 居中，和 v15 之后的做法一样。
    CGFloat s = 28.0;
    iv.frame = CGRectMake((button.bounds.size.width - s) / 2.0,
                          (button.bounds.size.height - s) / 2.0, s, s);
    iv.contentMode = UIViewContentModeScaleAspectFit;
    iv.hidden = NO;
    iv.alpha = 1.0;
}

// 栈是不是当前屏那个 cell 里的：只夹包含窗口中心点的 cell 里的栈。
// 找不到 cell 就不夹（v21 的“找不到就夹”是邻格被拽上屏的根因之一）。
static BOOL DKDuoStackCellIsCurrent(UIView *stack) {
    UIWindow *win = DKDuoKeyWindow();
    if (!win) return NO;
    UIView *v = stack;
    while (v) {
        NSString *name = NSStringFromClass(v.class);
        if ([name containsString:@"TableViewCell"] || [name containsString:@"CollectionViewCell"]) {
            CGRect f = [v convertRect:v.bounds toView:win];
            CGPoint c = CGPointMake(win.bounds.size.width / 2.0, win.bounds.size.height / 2.0);
            return CGRectContainsPoint(f, c);
        }
        v = v.superview;
    }
    return NO;
}

// 把栈夹回屏内（去掉侧栏预留）：无状态，每局量当前 frame、
// 算当下需要的修正量。修正量过大说明量到的是过期位置
// （按展开态排的栈，折叠后还在用旧 frame），直接复位，
// 同时请父视图重新布局一次（每栈最多 1 秒一次），
// 让抖音按当前窗口尺寸重新排栈的位置；下一局再量新的。
static void DKDuoClampIntoView(UIView *view) {
    if (!view) return;
    UIWindow *win = DKDuoKeyWindow();
    if (!win) return;
    if (!DKDuoStackCellIsCurrent(view)) return;
    CGFloat winW = win.bounds.size.width;
    CGFloat winH = win.bounds.size.height;
    CGRect f = [view convertRect:view.bounds toView:win];
    // 只管右栈（左半边是标题栈，不管）。
    if (CGRectGetMidX(f) < winW / 2.0) return;
    CGFloat targetMaxX = winW - kDKDuoSideBarReserve;
    CGFloat dx = 0, dy = 0;
    if (CGRectGetMaxX(f) > targetMaxX) dx = targetMaxX - CGRectGetMaxX(f);
    if (CGRectGetMinX(f) < 0) dx = MAX(dx, -CGRectGetMinX(f));
    if (CGRectGetMaxY(f) > winH) dy = winH - CGRectGetMaxY(f);
    if (CGRectGetMinY(f) < 0) dy = MAX(dy, -CGRectGetMinY(f));
    if (dx == 0 && dy == 0) return;
    if (fabs(dx) > 150 || fabs(dy) > 300) {
        view.transform = CGAffineTransformIdentity;
        NSDate *last = objc_getAssociatedObject(view, &kDKDuoStackRelayoutKey);
        if (!last || [[NSDate date] timeIntervalSinceDate:last] > 1.0) {
            objc_setAssociatedObject(view, &kDKDuoStackRelayoutKey, [NSDate date], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [view.superview setNeedsLayout];
            [view setNeedsLayout];
        }
        return;
    }
    view.transform = CGAffineTransformTranslate(view.transform, dx, dy);
}

// 诊断入口：DYKiller 的探针用 dlsym("DKDuoAvoidanceStatus") 调它，
// 所以必须是 C 链接。没装 DYKiller 时没有探针，这节没人读，不影响。
extern "C" NSString *DKDuoAvoidanceStatus(void) {
    NSMutableString *out = [NSMutableString string];
    UIWindow *win = DKDuoKeyWindow();
    [out appendFormat:@"窗口数=%lu\n", (unsigned long)[UIApplication sharedApplication].windows.count];
    if (win) [out appendFormat:@"主窗口 frame=%@\n", NSStringFromCGRect(win.bounds)];
    [out appendFormat:@"桥在=%@\n", gDKDuoTabHost ? @"YES" : @"NO"];
    if (gDKDuoTabHost) {
        [out appendFormat:@"桥 items=%lu\n", (unsigned long)gDKDuoTabHost.tabBar.items.count];
        for (UITabBarItem *item in gDKDuoTabHost.tabBar.items) {
            [out appendFormat:@"  桥 %@ 图=%@\n", item.title, item.image ? @"有" : @"无"];
        }
    }
    UIView *douyinBar = DKDuoDouyinTabBar();
    [out appendFormat:@"抖音底栏在=%@ alpha=%.2f\n", douyinBar ? @"YES" : @"NO", douyinBar ? douyinBar.alpha : -1];
    UIView *platter = DKDuoFindSideBarPlatterWithHidden(YES);
    [out appendFormat:@"侧栏托盘已找到=%@\n", platter ? @"YES" : @"NO"];
    if (platter) {
        [out appendFormat:@"  托盘 frame=%@ hidden=%@\n", NSStringFromCGRect(platter.frame), platter.hidden ? @"YES" : @"NO"];
        NSInteger withImage = 0, total = 0;
        for (UIView *sub in platter.subviews) {
            if (![NSStringFromClass(sub.class) isEqualToString:@"_UITabButton"]) continue;
            total++;
            for (UIView *iv in sub.subviews) {
                if ([iv isKindOfClass:[UIImageView class]] && ((UIImageView *)iv).image) { withImage++; break; }
            }
        }
        [out appendFormat:@"  侧栏按钮数=%ld 有图=%ld\n", (long)total, (long)withImage];
    }
    [out appendFormat:@"评论区开着=%@\n", DKDuoIsCommentPanelOpen() ? @"YES" : @"NO"];
    NSArray *buttons = DKDuoDouyinTabButtons();
    [out appendFormat:@"抖音真按钮数=%lu\n", (unsigned long)buttons.count];
    return out;
}

#pragma mark - 钩子

%hook AWENormalModeTabBar
- (void)layoutSubviews {
    %orig;
    // 抖音底栏布局时：建桥（没有就建）、跑完整同步（节流 0.5 秒）、
    // 再轻藏一次抖音底栏。完整同步在这里是节流过的，不会每局都跑。
    DKDuoSyncTabBar();
    DKDuoRehideDouyinBar();
}
%end

%hook _UITabButton
- (void)layoutSubviews {
    %orig;
    // 只修图标，不转发点按——点按走桥的 delegate（DKDuoTabProxy），
    // 这里再转一次就会像 v13-v20 那样双切。图标幂等，有图就跳过。
    UIView *platter = (UIView *)self;
    while (platter && ![NSStringFromClass(platter.class) hasSuffix:@"_UITabBarItemPlatterView"]) {
        platter = platter.superview;
    }
    if (!platter) return;
    NSMutableArray *buttons = [NSMutableArray array];
    for (UIView *sub in platter.subviews) {
        if ([NSStringFromClass(sub.class) isEqualToString:@"_UITabButton"]) [buttons addObject:sub];
    }
    NSInteger pos = [buttons indexOfObject:self];
    if (pos == NSNotFound) return;
    DKDuoFixSideBarButtonIcon((UIView *)self, pos % 4);
}
%end

%hook AWEElementStackView
- (void)layoutSubviews {
    %orig;
    // 互动栈夹回。只在栈自己布局时跑，不在托盘布局时跑。
    DKDuoClampIntoView(self);
}
%end

%hook AWEPlayInteractionViewController
- (void)viewDidLayoutSubviews {
    %orig;
    // 视频页布局时只轻藏抖音底栏，不跑完整同步（v17 之后完整同步
    // 在这里跑是没事的，但托盘布局里跑才是拖死播放器的主因；
    // 为保险起见，这里也只做轻量的）。
    DKDuoRehideDouyinBar();
}
%end

%hook _UITabBarItemPlatterView
- (void)didMoveToWindow {
    %orig;
    // 托盘出现时跑一次完整同步（节流过的）。注意：这里不钩
    // layoutSubviews——v18 在托盘每次布局都跑完整同步，
    // 切标签时托盘反复布局，完整同步在主线程上撞播放器恢复，
    // 就是卡第一帧的根子。
    if (((UIView *)self).window) DKDuoSyncTabBar();
}
%end

%ctor {
    // 启动后 1 秒、3 秒各同步一次（一次性，不是定时器）。
    // 托盘出现时 didMoveToWindow 也会同步，这两下是兜底。
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        DKDuoSyncTabBar();
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        DKDuoSyncTabBar();
    });
}
