// DKDuoAvoidance.xm — iPhone Duo 侧栏适配。
//
// 背景：DYKiller 的液态玻璃底栏本身就是一个真的 UITabBar（gBar，配一个
// UITabBarController gBarHost）。强开 iOS 27.1 SDK 后，iOS 会把这套标签栏
// 挪到 Duo 右侧的系统侧栏里显示，但点按没有功能；原来的底部玻璃栏还留在
// 下面。用户要的是：整个标签栏移过去（侧栏要有功能），原来的底栏不要。
//
// v4（2026-12-02）做三件事：
//  1. 侧栏点按转发：找到系统侧栏那个竖着的 UITabBar，给它挂一个代理，
//     点哪个标签就去点抖音对应的真按钮（首页/朋友/消息/我），让侧栏有功能。
//  2. 侧栏出现时隐藏底部玻璃栏（整个移过去，不留两份）。
//  3. 保留 v3 的修复：强开 SDK 后互动界面（点赞/标题/头像）整个看不见，
//     强制显示 + 把跑出屏幕的夹回可见区；发作品按钮（+）从顶部移回底部。
// 原生侧栏本身（只有一个没图标的标签那个）不动，用户说了那不是要修的。
//
// 二进制验证标记（编译后用 strings 查这个串确认本文件已编入）：
// DKDuoAvoidanceV9-20261202

#import "DouyinHeaders.h"

#import <objc/runtime.h>
#import <objc/message.h>

static NSString *const kDKDuoV4Marker = @"DKDuoAvoidanceV9-20261202";

// 右侧为系统侧栏预留的宽度。
static const CGFloat kDKDuoSideBarReserve = 110.0;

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

// 在 view 的子树里收集所有类名等于 name 的视图。
static void DKDuoCollectClass(UIView *view, NSString *name, NSMutableArray<UIView *> *out) {
    if (!view) return;
    if ([NSStringFromClass(view.class) isEqualToString:name]) [out addObject:view];
    for (UIView *sub in view.subviews) DKDuoCollectClass(sub, name, out);
}

// 从 view 往上找第一个类名等于 name 的祖先视图（含自己）。
static UIView *DKDuoFindAncestor(UIView *view, NSString *name) {
    for (UIView *v = view; v; v = v.superview) {
        if ([NSStringFromClass(v.class) isEqualToString:name]) return v;
    }
    return nil;
}

// 统计子树里某类视图的个数。
static NSUInteger DKDuoCountClass(UIView *view, NSString *name) {
    if (!view) return 0;
    NSUInteger count = [NSStringFromClass(view.class) isEqualToString:name] ? 1 : 0;
    for (UIView *sub in view.subviews) count += DKDuoCountClass(sub, name);
    return count;
}

static id DKDuoValue(id object, NSString *key) {
    if (!object || key.length == 0) return nil;
    @try {
        return [object valueForKey:key];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

// 是否是右侧互动栈（照搬 DYKiller 自身的判定逻辑）。
static BOOL DKDuoIsRightStack(UIView *stack) {
    if (!stack) return NO;
    if (![NSStringFromClass(stack.class) isEqualToString:@"AWEElementStackView"]) return NO;
    if ([stack.accessibilityLabel isEqualToString:@"right"]) return YES;
    if (DKDuoFindClass(stack, @"AWEPlayInteractionUserProfileContainerView")) return YES;
    if (DKDuoFindClass(stack, @"AWEPlayInteractionListenFeedView")) return YES;
    NSUInteger buttons = DKDuoCountClass(stack, @"AWEFeedVideoButton");
    BOOL hasLeftAnchor = DKDuoFindClass(stack, @"AWEFeedAnchorContainerView") != nil;
    return buttons >= 2 && !hasLeftAnchor;
}

// 强制一个视图可见（只动自身，不递归，避免误开本该隐藏的子元素）。
static void DKDuoForceVisible(UIView *view) {
    if (!view) return;
    if (view.hidden) view.hidden = NO;
    if (view.alpha < 0.99) view.alpha = 1.0;
}

// 把 view 夹回窗口可见区：
//  - 完全跑出屏幕时，移回屏幕内；
//  - 右缘压进系统侧栏预留区时（仅宽屏），往左挪到预留区之外；
//  - 其余情况不动，不和抖音原生布局、DYKiller 的上下移打架。
// 用“在现有 transform 基础上叠加平移”的方式修正，不覆盖 transform，
// 这样 DYKiller 的上下移（垂直平移）能继续生效。
// 折叠/展开切换时窗口尺寸会变：先清掉上一次尺寸留下的横向位移（只保留纵向），
// 再按新尺寸重算，不然旧的横向位移会把按钮推到错误的位置。
// DYKiller 只给栈加纵向平移，所以 transform 里的 tx 一定是之前留下的旧修正。
static void DKDuoClampIntoView(UIView *view, CGFloat sideBarReserve) {
    if (!view || !view.window) return;
    UIWindow *window = view.window;
    CGFloat winW = CGRectGetWidth(window.bounds);
    CGFloat winH = CGRectGetHeight(window.bounds);
    if (winW < 1 || winH < 1) return;

    CGAffineTransform t = view.transform;
    if (t.tx != 0) view.transform = CGAffineTransformMakeTranslation(0, t.ty);

    CGRect winFrame = [view convertRect:view.bounds toView:nil];
    if (CGRectIsEmpty(winFrame) || CGRectIsNull(winFrame)) return;

    CGFloat dx = 0, dy = 0;
    // 水平：完全在左/右屏幕外，或右缘压进侧栏区。
    if (CGRectGetMaxX(winFrame) <= 0) {
        dx = 12 - CGRectGetMinX(winFrame);
    } else if (CGRectGetMinX(winFrame) >= winW) {
        dx = (winW - sideBarReserve - 12 - CGRectGetWidth(winFrame)) - CGRectGetMinX(winFrame);
    } else if (sideBarReserve > 0 && CGRectGetMaxX(winFrame) > winW - sideBarReserve) {
        dx = (winW - sideBarReserve - 12) - CGRectGetMaxX(winFrame);
    }
    // 垂直：完全在上/下屏幕外才动；只露一半的不动，避免和上下移打架。
    if (CGRectGetMaxY(winFrame) <= 0) {
        dy = winH * 0.5 - CGRectGetMidY(winFrame);
    } else if (CGRectGetMinY(winFrame) >= winH) {
        dy = winH * 0.5 - CGRectGetMidY(winFrame);
    }
    if (fabs(dx) < 2 && fabs(dy) < 2) return;
    view.transform = CGAffineTransformTranslate(view.transform, dx, dy);
}

#pragma mark - 抖音真按钮

// 找到抖音底栏里的真按钮（AWENormalModeTabBarGeneralButton），按 validIndex 排好序。
// 返回的数组和标签栏 items 顺序一致（不含发作品 + 按钮）。
static NSArray<UIView *> *DKDuoDouyinTabButtons(void) {
    UIWindow *window = UIApplication.sharedApplication.keyWindow;
    if (!window) {
        for (UIWindow *w in UIApplication.sharedApplication.windows) {
            if (w.isKeyWindow) { window = w; break; }
        }
    }
    if (!window) return @[];
    UIView *douyinBar = DKDuoFindClass(window, @"AWENormalModeTabBar");
    if (!douyinBar) return @[];
    NSMutableArray<UIView *> *buttons = [NSMutableArray array];
    DKDuoCollectClass(douyinBar, @"AWENormalModeTabBarGeneralButton", buttons);
    // 按 validIndex 排序；取不到的按原顺序排最后。
    [buttons sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        NSInteger ia = [DKDuoValue(a, @"validIndex") integerValue];
        NSInteger ib = [DKDuoValue(b, @"validIndex") integerValue];
        if (ia < ib) return NSOrderedAscending;
        if (ia > ib) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    return buttons;
}

// 从 view 的响应链往上找 UITabBarController（照搬 DYKiller 的做法）。
static UITabBarController *DKDuoControllerForView(UIView *view) {
    for (UIResponder *responder = view.nextResponder; responder; responder = responder.nextResponder) {
        if ([responder isKindOfClass:UITabBarController.class]) return (UITabBarController *)responder;
    }
    return nil;
}

// 按标题（首页/朋友/消息/我）或下标，找到侧栏 item 对应的抖音真按钮，点它。
// 必须走抖音底栏控制器的 tabBarButtonDidTouchUpInside:gestureRecognizer: 回调
// 并回传按钮的手势，只调 sendActionsForControlEvents 切不了页（DYKiller 的注释）。
static void DKDuoTapDouyinTab(UITabBarItem *item, NSUInteger index) {
    NSArray<UIView *> *buttons = DKDuoDouyinTabButtons();
    if (buttons.count == 0) return;
    UIView *target = nil;
    NSString *title = item.title;
    if (title.length > 0) {
        for (UIView *b in buttons) {
            NSString *label = b.accessibilityLabel;
            if (label.length > 0 && [label isEqualToString:title]) { target = b; break; }
        }
    }
    if (!target && index < buttons.count) target = buttons[index];
    if (!target) return;
    UIView *douyinBar = target;
    while (douyinBar.superview && ![NSStringFromClass(douyinBar.class) isEqualToString:@"AWENormalModeTabBar"]) {
        douyinBar = douyinBar.superview;
    }
    UITabBarController *controller = DKDuoControllerForView(douyinBar);
    SEL selector = NSSelectorFromString(@"tabBarButtonDidTouchUpInside:gestureRecognizer:");
    if (controller && [controller respondsToSelector:selector]) {
        id gesture = DKDuoValue(target, @"singleTapGes");
        ((void (*)(id, SEL, id, id))objc_msgSend)(controller, selector, target, gesture);
        return;
    }
    // 兜底：控制器回调不可用时，再试一次 UIControl 点按。
    if ([target isKindOfClass:UIControl.class]) {
        [(UIControl *)target sendActionsForControlEvents:UIControlEventTouchUpInside];
    }
}

#pragma mark - 侧栏代理

// 系统侧栏那个竖着的 UITabBar 的代理：点哪个标签，就去点抖音对应的真按钮。
@interface DKDuoSideBarProxy : NSObject <UITabBarDelegate>
@end

@implementation DKDuoSideBarProxy
- (void)tabBar:(UITabBar *)tabBar didSelectItem:(UITabBarItem *)item {
    DKDuoTapDouyinTab(item, [tabBar.items indexOfObjectIdenticalTo:item]);
}
@end

static DKDuoSideBarProxy *gDKDuoSideBarProxy = nil;
static UITabBar *gDKDuoSideBar = nil;

// 在 view 的子树里收集所有 UITabBar（含子类，系统侧栏可能是 UITabBar 的子类）。
static void DKDuoCollectTabBars(UIView *view, NSMutableArray<UITabBar *> *out) {
    if (!view) return;
    if ([view isKindOfClass:UITabBar.class]) [out addObject:(UITabBar *)view];
    for (UIView *sub in view.subviews) DKDuoCollectTabBars(sub, out);
}

// 在所有窗口里找系统侧栏：竖着的（高 > 宽）、靠右边的 UITabBar。
// 侧栏可能不在抖音自己的窗口里，所以要搜全部窗口。
// 返回找到的侧栏（可能就是 gBar 本体，也可能是一个独立的镜像栏）。
static UITabBar *DKDuoFindSideBar(void) {
    for (UIWindow *window in UIApplication.sharedApplication.windows) {
        if (!window || window.hidden || window.alpha < 0.01) continue;
        CGFloat winW = CGRectGetWidth(window.bounds);
        if (winW < 1) continue;
        NSMutableArray<UITabBar *> *bars = [NSMutableArray array];
        DKDuoCollectTabBars(window, bars);
        for (UITabBar *candidate in bars) {
            if (candidate.hidden || candidate.alpha < 0.01) continue;
            CGRect f = [candidate convertRect:candidate.bounds toView:nil];
            CGFloat w = CGRectGetWidth(f), h = CGRectGetHeight(f);
            if (w < 1 || h < w * 1.5) continue;          // 必须是竖着的
            if (CGRectGetMinX(f) < winW * 0.6) continue; // 必须靠右
            if (candidate.items.count == 0) continue;
            return candidate;
        }
    }
    return nil;
}

// 在抖音底栏里找 DYKiller 的玻璃栏 gBar：横着的、有 items 的 UITabBar。
static UITabBar *DKDuoFindGlassBar(UIView *douyinBar) {
    if (!douyinBar) return nil;
    NSMutableArray<UIView *> *bars = [NSMutableArray array];
    DKDuoCollectClass(douyinBar, @"UITabBar", bars);
    UITabBar *best = nil;
    CGFloat bestW = 0;
    for (UIView *candidate in bars) {
        if (candidate.hidden || candidate.alpha < 0.01) continue;
        if ([(UITabBar *)candidate items].count == 0) continue;
        CGFloat w = CGRectGetWidth(candidate.bounds);
        CGFloat h = CGRectGetHeight(candidate.bounds);
        if (w < h) continue; // 玻璃栏是横着的
        if (w > bestW) { bestW = w; best = (UITabBar *)candidate; }
    }
    return best;
}

#pragma mark - 底栏：侧栏接管 + 发作品按钮

%hook AWENormalModeTabBar
- (void)layoutSubviews {
    %orig;
    UIWindow *window = self.window;
    if (!window) return;

    UITabBar *sideBar = DKDuoFindSideBar();
    UITabBar *glassBar = DKDuoFindGlassBar(self);

    if (sideBar) {
        // 侧栏出现：给它挂上代理，让点按有功能。
        if (!gDKDuoSideBarProxy) gDKDuoSideBarProxy = [[DKDuoSideBarProxy alloc] init];
        if (sideBar.delegate != gDKDuoSideBarProxy) sideBar.delegate = gDKDuoSideBarProxy;
        gDKDuoSideBar = sideBar;
        // 侧栏和玻璃栏是两个东西时，把底部的玻璃栏藏掉（整个移过去）。
        if (glassBar && glassBar != sideBar) {
            if (!glassBar.hidden) glassBar.hidden = YES;
        }
    } else {
        // 没有侧栏：恢复底部玻璃栏。
        gDKDuoSideBar = nil;
        if (glassBar && glassBar.hidden) glassBar.hidden = NO;
    }

    // 发作品按钮（+）：强开 SDK 后会被顶到屏幕顶部，移回底部。
    UIView *plus = DKDuoFindClass(self, @"AWENormalModeTabBarGeneralPlusButton");
    if (plus && plus.window) {
        CGRect winFrame = [plus convertRect:plus.bounds toView:nil];
        CGFloat winH = CGRectGetHeight(plus.window.bounds);
        if (!CGRectIsEmpty(winFrame) && CGRectGetMidY(winFrame) < winH * 0.5) {
            CGFloat dy = (winH - 90) - CGRectGetMidY(winFrame);
            if (fabs(dy) > 2) plus.transform = CGAffineTransformTranslate(plus.transform, 0, dy);
        }
    }
    (void)kDKDuoV4Marker;
}
%end

#pragma mark - 右侧互动列 + 标题修复

// 强开 27.1 SDK 后，右侧互动列（头像、点赞/评论/转发、音乐）和左下标题
// 整个看不见。原因一般是布局把它们排到了屏幕外或压进了侧栏区。
// 这里在每一帧布局后：强制显示 + 把跑出屏幕的夹回可见区。
//
// 注意：只钩 VC 的 viewDidLayoutSubviews 不够——有的视频切过来时 VC 不重新
// 布局，新的互动栈是后加上去的，VC 的钩子根本不跑，按钮就一直看不见
// （切一下作者主页再回来会触发重建，所以又出现了）。所以同时钩栈自己的
// layoutSubviews，每个栈每次布局都修一次，才跟得上每个视频。
static void DKDuoFixStack(UIView *stack) {
    if (!stack || !stack.window) return;
    CGFloat reserve = gDKDuoSideBar ? kDKDuoSideBarReserve : 0;
    DKDuoForceVisible(stack);
    NSMutableArray<UIView *> *buttons = [NSMutableArray array];
    DKDuoCollectClass(stack, @"AWEFeedVideoButton", buttons);
    for (UIView *b in buttons) DKDuoForceVisible(b);
    NSMutableArray<UIView *> *avatars = [NSMutableArray array];
    DKDuoCollectClass(stack, @"AWEPlayInteractionUserProfileContainerView", avatars);
    for (UIView *a in avatars) DKDuoForceVisible(a);
    NSMutableArray<UIView *> *musics = [NSMutableArray array];
    DKDuoCollectClass(stack, @"AWEMusicCoverButton", musics);
    for (UIView *m in musics) { DKDuoForceVisible(m); DKDuoForceVisible(m.superview); }
    DKDuoClampIntoView(stack, reserve);
}

%hook AWEElementStackView
- (void)layoutSubviews {
    %orig;
    if (DKDuoIsRightStack(self)) {
        DKDuoFixStack(self);
    } else if (DKDuoFindClass(self, @"AWEPlayInteractionDescriptionLabel")) {
        // 左下标题/描述所在的栈：强制显示 + 夹回可见区。
        DKDuoForceVisible(self);
        DKDuoClampIntoView(self, 0);
    }
}
%end

%hook AWEPlayInteractionViewController
- (void)viewDidLayoutSubviews {
    %orig;
    UIView *root = self.view;
    if (!root || !root.window) return;
    CGFloat reserve = gDKDuoSideBar ? kDKDuoSideBarReserve : 0;

    // 右侧互动栈：找所有 AWEElementStackView，取是右侧栈的那个。
    NSMutableArray<UIView *> *stacks = [NSMutableArray array];
    DKDuoCollectClass(root, @"AWEElementStackView", stacks);
    for (UIView *stack in stacks) {
        if (!DKDuoIsRightStack(stack)) continue;
        DKDuoFixStack(stack);
    }

    // 左下标题/描述：找到描述 label，沿祖先找到它的容器栈，强制显示 + 夹回可见区。
    UIView *desc = DKDuoFindClass(root, @"AWEPlayInteractionDescriptionLabel");
    if (desc) {
        DKDuoForceVisible(desc);
        UIView *container = DKDuoFindAncestor(desc, @"AWEElementStackView");
        if (!container) container = desc.superview;
        if (container) {
            DKDuoForceVisible(container);
            DKDuoClampIntoView(container, 0);
        }
        UIView *scroll = DKDuoFindAncestor(desc, @"AWEPlayInteractionDescriptionScrollView");
        if (scroll) DKDuoForceVisible(scroll);
    }

    UIView *avatar = DKDuoFindClass(root, @"AWEPlayInteractionAvatarView");
    if (avatar) DKDuoForceVisible(avatar);
}
%end

#pragma mark - 诊断报告

// 供调试探针（DKTabBarProbe）调用：只读采集 Duo 侧栏适配的运行时状态，
// 让用户在扳手里直接看到，不用盲猜。
NSString *DKDuoAvoidanceStatus(void) {
    NSMutableString *out = [NSMutableString string];
    NSArray<UIWindow *> *windows = UIApplication.sharedApplication.windows;
    [out appendFormat:@"窗口数=%lu\n", (unsigned long)windows.count];
    for (UIWindow *w in windows) {
        [out appendFormat:@"  窗口 %@ frame=%@ key=%@ hidden=%@\n",
            NSStringFromClass(w.class), NSStringFromCGRect(w.frame),
            w.isKeyWindow ? @"YES" : @"NO", w.hidden ? @"YES" : @"NO"];
    }

    // 所有 UITabBar（含子类），逐个列出。
    NSMutableArray<UITabBar *> *allBars = [NSMutableArray array];
    for (UIWindow *w in windows) DKDuoCollectTabBars(w, allBars);
    [out appendFormat:@"UITabBar 总数=%lu\n", (unsigned long)allBars.count];
    for (UITabBar *bar in allBars) {
        CGRect f = bar.window ? [bar convertRect:bar.bounds toView:nil] : bar.frame;
        [out appendFormat:@"  %@ frame=%@ hidden=%@ alpha=%.2f items=%lu delegate=%@\n",
            NSStringFromClass(bar.class), NSStringFromCGRect(f),
            bar.hidden ? @"YES" : @"NO", bar.alpha,
            (unsigned long)bar.items.count,
            bar.delegate ? NSStringFromClass(((NSObject *)bar.delegate).class) : @"(nil)"];
    }

    [out appendFormat:@"侧栏已找到=%@ 代理已挂=%@\n",
        gDKDuoSideBar ? @"YES" : @"NO",
        gDKDuoSideBarProxy ? @"YES" : @"NO"];
    if (gDKDuoSideBar) {
        [out appendFormat:@"  侧栏 frame=%@ items=%lu delegate=%@\n",
            NSStringFromCGRect([gDKDuoSideBar convertRect:gDKDuoSideBar.bounds toView:nil]),
            (unsigned long)gDKDuoSideBar.items.count,
            gDKDuoSideBar.delegate ? NSStringFromClass(((NSObject *)gDKDuoSideBar.delegate).class) : @"(nil)"];
        for (UITabBarItem *item in gDKDuoSideBar.items) {
            [out appendFormat:@"    侧栏项 title=%@\n", item.title ?: @"(nil)"];
        }
    }

    // 抖音真按钮。
    NSArray<UIView *> *buttons = DKDuoDouyinTabButtons();
    [out appendFormat:@"抖音真按钮数=%lu\n", (unsigned long)buttons.count];
    for (UIView *b in buttons) {
        CGRect f = b.window ? [b convertRect:b.bounds toView:nil] : b.frame;
        [out appendFormat:@"  %@ label=%@ validIndex=%@ frame=%@ hidden=%@\n",
            NSStringFromClass(b.class), b.accessibilityLabel ?: @"(nil)",
            DKDuoValue(b, @"validIndex") ?: @"(nil)", NSStringFromCGRect(f),
            b.hidden ? @"YES" : @"NO"];
    }

    // 当前播放页的互动栈状态。
    UIWindow *keyWindow = UIApplication.sharedApplication.keyWindow;
    UIView *root = keyWindow.rootViewController.view;
    NSMutableArray<UIView *> *stacks = [NSMutableArray array];
    if (root) DKDuoCollectClass(root, @"AWEElementStackView", stacks);
    [out appendFormat:@"AWEElementStackView 数=%lu\n", (unsigned long)stacks.count];
    for (UIView *stack in stacks) {
        if (!DKDuoIsRightStack(stack) && !DKDuoFindClass(stack, @"AWEPlayInteractionDescriptionLabel")) continue;
        CGRect f = stack.window ? [stack convertRect:stack.bounds toView:nil] : stack.frame;
        [out appendFormat:@"  %@ label=%@ frame=%@ hidden=%@ alpha=%.2f transform=%@\n",
            DKDuoIsRightStack(stack) ? @"右栈" : @"标题栈",
            stack.accessibilityLabel ?: @"(nil)", NSStringFromCGRect(f),
            stack.hidden ? @"YES" : @"NO", stack.alpha,
            NSStringFromCGAffineTransform(stack.transform)];
    }
    return out;
}
