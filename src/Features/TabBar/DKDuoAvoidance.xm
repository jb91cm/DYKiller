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
// v10（2026-12-02）：诊断（扳手导出）证明系统侧栏根本不是 UITabBar，
// 而是一个 SwiftUI 托盘：UIPlatformGlassInteractionView（48x212，右边缘）
// 里面是 _UITabBarItemPlatterView，装着 4 个 _UITabButton（44x58）。
// 所以按 UITabBar 找永远找不到（v5 的教训）。v10 改按托盘找侧栏，
// 并直接钩 _UITabButton 的点按转发到抖音真按钮；删掉 UITabBar 代理。
//
// v11（2026-12-02）：v10 编译失败——%hook _UITabButton 里的 self 是
// _UITabButton *，编译器不知道它是 UIView 的子类，不能直接传给
// UIView * 参数。修法：两处调用都显式转成 (UIView *)self。
//
// v12（2026-12-02）：用户说 v6 没用——装过 v9（里面有 v6），有的视频
// 还是不显示互动按钮。诊断（v9 的扳手导出）证明了原因：栈不是被隐藏
// （hidden=NO，alpha=1），而是 transform 的 ty 叠到了 5000 多，
// 按钮被推出屏幕外。根因是我的夹回修正用“叠加平移”，切视频、折叠展开
// 时位置变了，旧的修正量不清掉就越叠越偏。v8 只清了横向，纵向还留着。
// v12 改成把修正量记在 view 身上，每次先减掉旧的再重算，不再累积。
//
// v13（2026-12-02）：v12 编译失败——两个 static const char 键没写初始值，
// C++ 不允许 const 对象默认初始化。修法：两处都加上 = 0。
//
// v14（2026-12-02）：用户说侧栏能点了但图标不显示。诊断里看到
// _UITabButton 里的图标只有 1.33x1.33，标题容器 alpha=0。修法：
// 钩 _UITabButton 的 layoutSubviews，侧栏里的按钮每次布局都把图标
// 点亮（没图就从 AWEFakeTabBar 的 item 拿对应标签的图补上，放大到
// 28x28 居中），标题容器 alpha 抬回 1；同时顺手把底栏藏掉（只靠
// 底栏自己的 layoutSubviews 不够，展开/折叠切换时它可能不重新布局）。
//
// v15（2026-12-02）：v14 编译失败——_UITabButton 的 layoutSubviews 里
// 调用 DKDuoFindGlassBar 时没传参数，但这个函数要求传入一个 UIView *
//（要搜哪棵子树）。修法：侧栏按钮自己不在抖音底栏那棵树上，直接传
// self.window 也不稳（托盘可能在别的窗口），改成遍历所有窗口找玻璃栏，
// 和 DKDuoFindSideBarPlatter 同一个做法。
//
// v16（2026-12-02）：v15 出了回归——展开时在我和消息之间切几下，
// 标签栏整个没了（加号还在），然后卡住。根因是 _UITabButton 的
// layoutSubviews 里每次布局都把玻璃栏藏掉：切标签时系统会重建托盘，
// 按钮布局时藏了玻璃栏，但托盘随后可能短暂消失，AWENormalModeTabBar
// 的 layoutSubviews 又不一定重跑去恢复，玻璃栏就一直藏着，侧栏也没了，
// 两边都没了就卡住。修法：把藏玻璃栏从 _UITabButton 的 layoutSubviews
// 里删掉（只留图标修复），改成一个 DKDuoSyncGlassBar 同步函数，由
// AWENormalModeTabBar 的 layoutSubviews 和播放页 VC 的
// viewDidLayoutSubviews 一起调用——VC 布局在切标签、折叠展开时都会跑，
// 托盘在就藏、托盘不在就恢复，不会只藏不恢复。图标修复加幂等保护
// （只在值真的变了时才改），避免在 layoutSubviews 里反复改 frame
// 引发布局循环。图标来源改成先读抖音真按钮上的 DKTabIconOverlay
//（DYKiller 自己的图标，一定有图），AWEFakeTabBar 的 item 作兜底。
//
// v18（2026-12-02）：v17 测下来三个问题：
//  1. 底栏启动时还在、重进抖音又回来了——同步只在底栏布局和播放页布局时
//     跑，托盘是切标签时才出现，那会儿底栏/播放页不一定重新布局，同步
//     就没跑，玻璃栏一直亮着；切几下标签后同步跑了，底栏才没。修法：
//     加一个 0.5 秒的定时器一直调 DKDuoSyncGlassBar，再钩托盘自己的
//     layoutSubviews，不管托盘什么时候出现，半秒内就藏掉；重进也一样。
//  2. 打开评论区侧栏不消失——评论面板盖住大半屏，侧栏还立在右边。
//     修法：同步时查有没有大的 Comment 面板开着，有就把托盘 hidden=YES，
//     关了再恢复。找托盘时要忽略 hidden（不然藏了就找不到了，玻璃栏
//     会被误恢复），所以 DKDuoFindSideBarPlatter 加一个忽略 hidden 的版本。
//  3. 发作品加号没变——之前修的是抖音自己的 + 按钮，但它被 DYKiller
//     藏了（alpha=0），用户看到的是 DYKiller 自己的 gPlusKey（胶囊右边
//     那个圆钮），一直浮在右下角。修法：托盘在时用 transform 把 gPlusKey
//     挪到托盘正下方（排成侧栏第五个钮），没托盘/评论区开着就恢复原位。
//     用 transform 不用改 frame（DYKiller 每次布局都会重写 frame，
//     transform 它不管），移动量记在 view 身上，先减旧的再算新的，不累积。
//
// 二进制验证标记（编译后用 strings 查这个串确认本文件已编入）：
// DKDuoAvoidanceV18-20261202

#import "DouyinHeaders.h"

#import <objc/runtime.h>

// DYKiller 的 + 按钮（gPlusKey），在 DKGlassTabBar.xm 里，用这个函数拿。
// 只做前置声明，不引整个头文件，避免牵连别的依赖。
// 注意：DKGlassTabBar.h 里这个函数在 extern "C" 块里声明，定义是 C 链接；
// 这里必须同样写 extern "C"，否则 .xm 按 C++ 编译会生成修饰过的符号名，
// 链接时报 Undefined symbols（构建 #18 就是这么失败的）。
extern "C" UIVisualEffectView *DKGlassPlusKeyCurrent(void);

// 加号上次的移动量（DKDuoMovePlusKey 用，先减旧的再算新的，不累积）。
static const char kDKDuoPlusDxKey = 0;
static const char kDKDuoPlusDyKey = 0;
#import <objc/message.h>

static NSString *const kDKDuoV4Marker = @"DKDuoAvoidanceV18-20261202";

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
// 修正量用“叠加平移”的方式加到现有 transform 上，不覆盖 transform，
// 这样 DYKiller 的上下移（垂直平移）能继续生效。
// 但叠加有个坑：栈切到新视频、折叠展开时位置会变，上一次的修正量就过期了，
// 如果不清掉就越叠越偏（诊断里栈的 transform ty 叠到了 5000 多，按钮被推出屏幕）。
// 所以把上一次的修正量（dx, dy）记在 view 身上，每次先减掉旧的再重算，
// 修正量永远从零开始算，不会累积。DYKiller 自己的上下移不受影响（只减我自己的）。
static const char kDKDuoClampDxKey = 0;
static const char kDKDuoClampDyKey = 0;

static void DKDuoClampIntoView(UIView *view, CGFloat sideBarReserve) {
    if (!view || !view.window) return;
    UIWindow *window = view.window;
    CGFloat winW = CGRectGetWidth(window.bounds);
    CGFloat winH = CGRectGetHeight(window.bounds);
    if (winW < 1 || winH < 1) return;

    // 先减掉上一次我加的修正量，还原到 DYKiller / 抖音的原始位置再重算。
    NSNumber *oldDx = objc_getAssociatedObject(view, &kDKDuoClampDxKey);
    NSNumber *oldDy = objc_getAssociatedObject(view, &kDKDuoClampDyKey);
    CGFloat prevDx = oldDx ? oldDx.doubleValue : 0;
    CGFloat prevDy = oldDy ? oldDy.doubleValue : 0;
    if (prevDx != 0 || prevDy != 0) {
        view.transform = CGAffineTransformTranslate(view.transform, -prevDx, -prevDy);
    }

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
    if (fabs(dx) < 2 && fabs(dy) < 2) {
        objc_setAssociatedObject(view, &kDKDuoClampDxKey, @(0), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(view, &kDKDuoClampDyKey, @(0), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    view.transform = CGAffineTransformTranslate(view.transform, dx, dy);
    objc_setAssociatedObject(view, &kDKDuoClampDxKey, @(dx), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(view, &kDKDuoClampDyKey, @(dy), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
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

#pragma mark - 侧栏：SwiftUI 托盘检测

// 系统侧栏根本不是 UITabBar（诊断已证实），而是一个 SwiftUI 托盘。
// 找到的侧栏托盘（_UITabBarItemPlatterView），没找到是 nil。
// 注意：_UITabBarItemPlatterView 是 Swift 类，类名带 UIKit. 前缀，
// 所以按后缀匹配，不能用 isEqualToString。
static UIView *gDKDuoSideBar = nil;

// 在 view 的子树里收集所有类名以 suffix 结尾的视图（Swift 类带模块前缀）。
static void DKDuoCollectClassSuffix(UIView *view, NSString *suffix, NSMutableArray<UIView *> *out) {
    if (!view) return;
    if ([NSStringFromClass(view.class) hasSuffix:suffix]) [out addObject:view];
    for (UIView *sub in view.subviews) DKDuoCollectClassSuffix(sub, suffix, out);
}

// 在 view 的子树里收集所有类名包含 substr 的视图（比如 Comment 面板）。
static void DKDuoCollectClassContains(UIView *view, NSString *substr, NSMutableArray<UIView *> *out) {
    if (!view) return;
    if ([NSStringFromClass(view.class) rangeOfString:substr].location != NSNotFound) [out addObject:view];
    for (UIView *sub in view.subviews) DKDuoCollectClassContains(sub, substr, out);
}

// 从 view 往上找第一个类名以 suffix 结尾的祖先视图（含自己）。
static UIView *DKDuoFindAncestorSuffix(UIView *view, NSString *suffix) {
    for (UIView *v = view; v; v = v.superview) {
        if ([NSStringFromClass(v.class) hasSuffix:suffix]) return v;
    }
    return nil;
}

// 在 view 的子树里收集所有 UITabBar（含子类，诊断用）。
static void DKDuoCollectTabBars(UIView *view, NSMutableArray<UITabBar *> *out) {
    if (!view) return;
    if ([view isKindOfClass:UITabBar.class]) [out addObject:(UITabBar *)view];
    for (UIView *sub in view.subviews) DKDuoCollectTabBars(sub, out);
}

// 在所有窗口里找系统侧栏托盘：竖着的（高 > 宽×1.5）、靠右边的
// _UITabBarItemPlatterView。诊断里它在 {{879, 433}, {48, 212}}。
// ignoreHidden=YES 时连藏起来的也找——评论区开着时托盘是我藏的，
// 同步还得找得到它，不然会以为托盘没了，把玻璃栏误恢复。
static UIView *DKDuoFindSideBarPlatterWithHidden(BOOL ignoreHidden) {
    for (UIWindow *window in UIApplication.sharedApplication.windows) {
        if (!window || window.hidden || window.alpha < 0.01) continue;
        CGFloat winW = CGRectGetWidth(window.bounds);
        if (winW < 1) continue;
        NSMutableArray<UIView *> *platters = [NSMutableArray array];
        DKDuoCollectClassSuffix(window, @"_UITabBarItemPlatterView", platters);
        for (UIView *candidate in platters) {
            if (!ignoreHidden && (candidate.hidden || candidate.alpha < 0.01)) continue;
            CGRect f = [candidate convertRect:candidate.bounds toView:nil];
            CGFloat w = CGRectGetWidth(f), h = CGRectGetHeight(f);
            if (w < 1 || h < w * 1.5) continue;          // 必须是竖着的
            if (CGRectGetMinX(f) < winW * 0.6) continue; // 必须靠右
            return candidate;
        }
    }
    return nil;
}

static UIView *DKDuoFindSideBarPlatter(void) {
    return DKDuoFindSideBarPlatterWithHidden(NO);
}

// 评论面板是不是开着：找一个可见的、类名带 Comment、高度超过屏高 1/3 的视图。
// 评论面板是半屏大面板，小的评论按钮（高度不够）不会误判。
static BOOL DKDuoIsCommentPanelOpen(void) {
    for (UIWindow *window in UIApplication.sharedApplication.windows) {
        if (!window || window.hidden || window.alpha < 0.01) continue;
        CGFloat winH = CGRectGetHeight(window.bounds);
        if (winH < 1) continue;
        NSMutableArray<UIView *> *found = [NSMutableArray array];
        DKDuoCollectClassContains(window, @"Comment", found);
        for (UIView *v in found) {
            if (v.hidden || v.alpha < 0.01) continue;
            CGRect f = [v convertRect:v.bounds toView:nil];
            if (CGRectGetHeight(f) > winH * 0.33) return YES;
        }
    }
    return NO;
}

// 判断一个按钮是不是在侧栏托盘里（竖托盘、靠右）。底栏玻璃条的托盘是横的，不算。
static UIView *DKDuoSideBarPlatterForButton(UIView *button) {
    if (!button || !button.window) return nil;
    UIView *platter = DKDuoFindAncestorSuffix(button, @"_UITabBarItemPlatterView");
    if (!platter) return nil;
    CGRect f = [platter convertRect:platter.bounds toView:nil];
    CGFloat w = CGRectGetWidth(f), h = CGRectGetHeight(f);
    if (w < 1 || h < w * 1.5) return nil; // 必须是竖着的
    CGFloat winW = CGRectGetWidth(button.window.bounds);
    if (CGRectGetMinX(f) < winW * 0.6) return nil; // 必须靠右
    return platter;
}

// 侧栏托盘里一个标签有两个 _UITabButton 副本（y 相同），按不同的 y 排第几算下标。
static NSInteger DKDuoSideBarButtonIndex(UIView *button, UIView *platter) {
    NSMutableArray<UIView *> *buttons = [NSMutableArray array];
    DKDuoCollectClass(platter, @"_UITabButton", buttons);
    NSMutableArray<NSNumber *> *ys = [NSMutableArray array];
    for (UIView *b in buttons) {
        CGRect f = [b convertRect:b.bounds toView:platter];
        NSNumber *y = @(round(CGRectGetMinY(f)));
        if (![ys containsObject:y]) [ys addObject:y];
    }
    [ys sortUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
        return [a compare:b];
    }];
    CGRect selfFrame = [button convertRect:button.bounds toView:platter];
    NSNumber *selfY = @(round(CGRectGetMinY(selfFrame)));
    return [ys indexOfObject:selfY];
}

// 在抖音底栏里找 DYKiller 的玻璃栏 gBar。
// 注意：不能用“横着的（w>h）”认栏——gBar 这个 UITabBar 视图本身是全高的
//（诊断里 392x678），可见的玻璃胶囊只是它里面的托盘，w<h 会把它筛掉，
// 这就是 v16 以前底栏从来没藏掉的原因。改按 delegate 是不是
// DKGlassTabBarProxy 认（DYKiller 自己的代理，唯一），找不到再退回最宽横栏。
static UITabBar *DKDuoFindGlassBar(UIView *douyinBar) {
    if (!douyinBar) return nil;
    NSMutableArray<UIView *> *bars = [NSMutableArray array];
    DKDuoCollectClass(douyinBar, @"UITabBar", bars);
    for (UIView *candidate in bars) {
        UITabBar *bar = (UITabBar *)candidate;
        if (bar.items.count == 0) continue;
        id del = bar.delegate;
        if (del && [NSStringFromClass(((NSObject *)del).class) isEqualToString:@"DKGlassTabBarProxy"]) return bar;
    }
    UITabBar *best = nil;
    CGFloat bestW = 0;
    for (UIView *candidate in bars) {
        if (candidate.hidden || candidate.alpha < 0.01) continue;
        if ([(UITabBar *)candidate items].count == 0) continue;
        CGFloat w = CGRectGetWidth(candidate.bounds);
        CGFloat h = CGRectGetHeight(candidate.bounds);
        if (w < h) continue; // 兜底：横着的
        if (w > bestW) { bestW = w; best = (UITabBar *)candidate; }
    }
    return best;
}

#pragma mark - 底栏：侧栏接管 + 发作品按钮

// 前置声明：图标修复函数定义在后面（第 480 行附近），但同步函数
// DKDuoSyncGlassBar 在前面就要调用它，没有声明会编不过（v17 构建 #15
// 就是栽在这：DKDuoAvoidance.xm:412 use of undeclared identifier）。
static void DKDuoFixSideBarButtonIcon(UIView *button, NSInteger index);

// 发作品加号（DYKiller 的 gPlusKey）挪到托盘正下方，排成侧栏第五个钮。
// platter=nil 就恢复原位。用 transform 不用改 frame（DYKiller 每次布局
// 都会重写 frame，但它不管 transform），移动量记在 view 身上，先减旧的
// 再算新的，不累积。只在值真的变了时才写。
static void DKDuoMovePlusKey(UIView *platter) {
    UIVisualEffectView *plusKey = DKGlassPlusKeyCurrent();
    if (!plusKey) return;
    NSNumber *oldDx = objc_getAssociatedObject(plusKey, &kDKDuoPlusDxKey);
    NSNumber *oldDy = objc_getAssociatedObject(plusKey, &kDKDuoPlusDyKey);
    CGFloat dx = oldDx ? oldDx.doubleValue : 0, dy = oldDy ? oldDy.doubleValue : 0;
    CGAffineTransform t = CGAffineTransformTranslate(plusKey.transform, -dx, -dy);
    if (!platter || !platter.window || platter.hidden) {
        if (dx != 0 || dy != 0) {
            plusKey.transform = t;
            objc_setAssociatedObject(plusKey, &kDKDuoPlusDxKey, @(0), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(plusKey, &kDKDuoPlusDyKey, @(0), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return;
    }
    CGRect platterFrame = [platter convertRect:platter.bounds toView:nil];
    CGRect plusFrame = [plusKey convertRect:plusKey.bounds toView:nil];
    if (CGRectIsEmpty(platterFrame) || CGRectIsEmpty(plusFrame)) return;
    CGFloat ndx = CGRectGetMidX(platterFrame) - CGRectGetMidX(plusFrame);
    CGFloat ndy = (CGRectGetMaxY(platterFrame) + 8 + CGRectGetHeight(plusFrame) / 2) - CGRectGetMidY(plusFrame);
    if (fabs(ndx) > 1 || fabs(ndy) > 1) {
        plusKey.transform = CGAffineTransformTranslate(t, ndx, ndy);
        objc_setAssociatedObject(plusKey, &kDKDuoPlusDxKey, @(ndx), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(plusKey, &kDKDuoPlusDyKey, @(ndy), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else {
        objc_setAssociatedObject(plusKey, &kDKDuoPlusDxKey, @(0), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(plusKey, &kDKDuoPlusDyKey, @(0), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

// 托盘在就藏玻璃栏，托盘不在就恢复。只改真的变了的状态，避免反复赋值。
// 调用点：AWENormalModeTabBar 的 layoutSubviews、播放页 VC 的
// viewDidLayoutSubviews、托盘自己的 layoutSubviews，还有一个 0.5 秒的
// 定时器（见文件末尾 %ctor）。只靠布局不够：托盘是切标签时才出现的，
// 那会儿底栏/播放页不一定重新布局，同步就没跑，玻璃栏一直亮着，
// 切几下才没——定时器保证托盘出现半秒内就藏掉，重进也一样。
// 也绝不在 _UITabButton 的 layoutSubviews 里藏（v15 的教训：那会只藏
// 不恢复，标签栏整个消失）。
static void DKDuoSyncGlassBar(void) {
    UIView *sideBarPlatter = DKDuoFindSideBarPlatterWithHidden(YES);
    UITabBar *glassBar = nil;
    for (UIWindow *w in UIApplication.sharedApplication.windows) {
        if (!w || w.hidden || w.alpha < 0.01) continue;
        glassBar = DKDuoFindGlassBar(w);
        if (glassBar) break;
    }
    BOOL commentOpen = DKDuoIsCommentPanelOpen();
    if (sideBarPlatter) {
        gDKDuoSideBar = sideBarPlatter;
        if (glassBar && !glassBar.hidden) glassBar.hidden = YES;
        // 评论区开着就藏托盘，关了恢复。
        if (commentOpen) {
            if (!sideBarPlatter.hidden) sideBarPlatter.hidden = YES;
        } else {
            if (sideBarPlatter.hidden) sideBarPlatter.hidden = NO;
        }
        // 顺手把托盘里所有按钮的图标修一遍：只靠按钮自己的 layoutSubviews
        // 不够，启动时可能还没跑到，点一下才出来。同步函数在底栏布局和
        // 播放页布局时都会跑，覆盖启动、切标签、折叠展开。
        if (!commentOpen) {
            NSMutableArray<UIView *> *btns = [NSMutableArray array];
            DKDuoCollectClass(sideBarPlatter, @"_UITabButton", btns);
            for (UIView *b in btns) {
                NSInteger idx = DKDuoSideBarButtonIndex(b, sideBarPlatter);
                if (idx >= 0) DKDuoFixSideBarButtonIcon(b, idx);
            }
        }
        // 加号：托盘可见时挪到托盘正下方；评论区开着就恢复原位。
        DKDuoMovePlusKey(commentOpen ? nil : sideBarPlatter);
    } else {
        gDKDuoSideBar = nil;
        if (glassBar && glassBar.hidden) glassBar.hidden = NO;
        DKDuoMovePlusKey(nil);
    }
}

%hook AWENormalModeTabBar
- (void)layoutSubviews {
    %orig;
    UIWindow *window = self.window;
    if (!window) return;

    DKDuoSyncGlassBar();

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

// v14：侧栏能点了但图标不显示。诊断里看到 _UITabButton 里的图标
// UIImageView 只有 1.33x1.33，标题容器 TitleWrapperView 的 alpha=0，
// 所以侧栏看起来是空的。修法：每次布局时把按钮里的图标点亮——
// 有图标就放大居中显示，没图标就从抖音 AWEFakeTabBar 的 item 里拿
// 对应标签的图补上；标题容器也把 alpha 抬回 1。
static UIImage *DKDuoTabIconForIndex(NSUInteger index) {
    // 首选：抖音真按钮上的 DKTabIconOverlay（DYKiller 自己的图标，一定有图）。
    NSArray<UIView *> *buttons = DKDuoDouyinTabButtons();
    if (index < (NSUInteger)buttons.count) {
        UIView *btn = buttons[index];
        NSMutableArray<UIView *> *overlays = [NSMutableArray array];
        DKDuoCollectClass(btn, @"DKTabIconOverlay", overlays);
        for (UIView *ov in overlays) {
            NSMutableArray<UIView *> *ivs = [NSMutableArray array];
            DKDuoCollectClass(ov, @"UIImageView", ivs);
            for (UIView *iv in ivs) {
                UIImage *img = [(UIImageView *)iv image];
                if (img) return img;
            }
        }
    }
    // 兜底：AWEFakeTabBar 的 item.image（有的版本 item 可能没图）。
    UIWindow *window = UIApplication.sharedApplication.keyWindow;
    if (!window) return nil;
    NSMutableArray<UIView *> *bars = [NSMutableArray array];
    DKDuoCollectClass(window, @"UITabBar", bars);
    for (UIView *bar in bars) {
        if (![NSStringFromClass(bar.class) isEqualToString:@"AWEFakeTabBar"]) continue;
        NSArray *items = [bar valueForKey:@"items"];
        if (items && index < (NSUInteger)items.count) {
            id item = items[index];
            UIImage *image = [item valueForKey:@"image"];
            if (image) return image;
        }
    }
    return nil;
}

static void DKDuoFixSideBarButtonIcon(UIView *button, NSInteger index) {
    if (!button) return;
    UIImage *icon = (index >= 0) ? DKDuoTabIconForIndex((NSUInteger)index) : nil;
    NSMutableArray<UIView *> *imageViews = [NSMutableArray array];
    DKDuoCollectClass(button, @"UIImageView", imageViews);
    for (UIView *iv in imageViews) {
        UIImageView *imageView = (UIImageView *)iv;
        if (icon && !imageView.image) imageView.image = icon;
        if (imageView.hidden) imageView.hidden = NO;
        if (imageView.alpha != 1.0) imageView.alpha = 1.0;
        // 图标放大到看得见的尺寸，居中偏上（按钮 44x58）。
        // 只在真的变了时才改 frame，避免在 layoutSubviews 里反复改
        // frame 引发布局循环（v15 展开切标签卡住的另一个嫌疑）。
        CGFloat size = 28;
        CGRect target = CGRectMake((CGRectGetWidth(button.bounds) - size) / 2.0, 8, size, size);
        if (!CGRectEqualToRect(imageView.frame, target)) imageView.frame = target;
        if (imageView.contentMode != UIViewContentModeScaleAspectFit) imageView.contentMode = UIViewContentModeScaleAspectFit;
    }
    // 标题容器默认 alpha=0，点亮它（标题本身是空字串，不会多出文字）。
    NSMutableArray<UIView *> *wrappers = [NSMutableArray array];
    DKDuoCollectClassSuffix(button, @"TitleWrapperView", wrappers);
    for (UIView *w in wrappers) {
        if (w.hidden) w.hidden = NO;
        if (w.alpha != 1.0) w.alpha = 1.0;
    }
}

// 侧栏按钮点按转发：_UITabButton 是 UIControl，点按会走
// sendActionsForControlEvents:。只拦截侧栏托盘里的按钮（竖托盘、靠右），
// 按它在托盘里的上下顺序算出是第几个标签，转发去点抖音对应的真按钮。
// 底栏玻璃条里的按钮不动（那是横托盘，DYKiller 自己的代理在管）。
%hook _UITabButton
- (void)sendActionsForControlEvents:(UIControlEvents)controlEvents {
    UIView *platter = DKDuoSideBarPlatterForButton((UIView *)self);
    if (platter) {
        NSInteger index = DKDuoSideBarButtonIndex((UIView *)self, platter);
        if (index >= 0) DKDuoTapDouyinTab(nil, (NSUInteger)index);
    }
    %orig;
}

- (void)layoutSubviews {
    %orig;
    UIView *platter = DKDuoSideBarPlatterForButton((UIView *)self);
    if (platter) {
        NSInteger index = DKDuoSideBarButtonIndex((UIView *)self, platter);
        if (index >= 0) DKDuoFixSideBarButtonIcon((UIView *)self, index);
        // 注意：这里只修图标，绝不藏玻璃栏。藏玻璃栏只走 DKDuoSyncGlassBar
        //（底栏布局 + 播放页 VC 布局），v15 在这里藏栏导致切标签时
        // 标签栏整个消失、卡住。
    }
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
    // 切标签、折叠展开时 VC 布局都会跑，顺手同步一次玻璃栏显隐。
    DKDuoSyncGlassBar();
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

// v18：托盘自己的布局——托盘出现/移动时就同步一次，
// 不用等底栏或播放页布局（它们不一定跑）。
// 注意：%hook 必须在顶层，不能写进函数里（v18 构建 #17 就是栽在这：
// hook 被误插进了诊断函数体，编译器报 %hook does not make sense inside a block）。
%hook _UITabBarItemPlatterView
- (void)layoutSubviews {
    %orig;
    DKDuoSyncGlassBar();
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

    // 侧栏托盘（SwiftUI 托盘，不是 UITabBar）。
    UIView *platter = DKDuoFindSideBarPlatter();
    [out appendFormat:@"侧栏托盘已找到=%@\n", platter ? @"YES" : @"NO"];
    if (platter) {
        [out appendFormat:@"  托盘 %@ frame=%@ hidden=%@ alpha=%.2f\n",
            NSStringFromClass(platter.class),
            NSStringFromCGRect([platter convertRect:platter.bounds toView:nil]),
            platter.hidden ? @"YES" : @"NO", platter.alpha];
        NSMutableArray<UIView *> *tabButtons = [NSMutableArray array];
        DKDuoCollectClass(platter, @"_UITabButton", tabButtons);
        [out appendFormat:@"  侧栏按钮数=%lu\n", (unsigned long)tabButtons.count];
        for (UIView *b in tabButtons) {
            CGRect f = [b convertRect:b.bounds toView:nil];
            [out appendFormat:@"    _UITabButton frame=%@ 下标=%ld hidden=%@\n",
                NSStringFromCGRect(f), (long)DKDuoSideBarButtonIndex(b, platter),
                b.hidden ? @"YES" : @"NO"];
        }
    }
    {
        UITabBar *glassBar = nil;
        for (UIWindow *w in windows) {
            glassBar = DKDuoFindGlassBar(w);
            if (glassBar) break;
        }
        [out appendFormat:@"玻璃栏实际hidden=%@（托盘在=%@）\n",
            glassBar ? (glassBar.hidden ? @"YES" : @"NO") : @"(没找到)",
            gDKDuoSideBar ? @"YES" : @"NO"];
    }
    [out appendFormat:@"评论区开着=%@\n", DKDuoIsCommentPanelOpen() ? @"YES" : @"NO"];
    {
        UIVisualEffectView *plusKey = DKGlassPlusKeyCurrent();
        if (plusKey) {
            CGRect pf = plusKey.window ? [plusKey convertRect:plusKey.bounds toView:nil] : plusKey.frame;
            [out appendFormat:@"加号 frame=%@ hidden=%@ transform=[%.2f, %.2f, %.2f, %.2f, %.1f, %.1f]\n",
                NSStringFromCGRect(pf), plusKey.hidden ? @"YES" : @"NO",
                plusKey.transform.a, plusKey.transform.b, plusKey.transform.c,
                plusKey.transform.d, plusKey.transform.tx, plusKey.transform.ty];
        } else {
            [out appendFormat:@"加号=(没找到)\n"];
        }
    }
    // 侧栏按钮的图标到底有没有图（区分“框对了但没图”和“压根没修”）。
    if (platter) {
        NSMutableArray<UIView *> *siv = [NSMutableArray array];
        DKDuoCollectClass(platter, @"UIImageView", siv);
        NSUInteger withImg = 0;
        for (UIView *iv in siv) if ([(UIImageView *)iv image]) withImg++;
        [out appendFormat:@"侧栏图标 imageView 数=%lu 有图=%lu\n",
            (unsigned long)siv.count, (unsigned long)withImg];
        for (NSUInteger i = 0; i < 4; i++) {
            UIImage *ic = DKDuoTabIconForIndex(i);
            [out appendFormat:@"  图标源 下标=%lu %@\n", (unsigned long)i, ic ? @"有图" : @"无图"];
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

// v18：0.5 秒定时器，一直调 DKDuoSyncGlassBar。只靠布局不够——
// 托盘是切标签时才出现的，那会儿底栏/播放页不一定重新布局，
// 同步就没跑，玻璃栏一直亮着。定时器保证托盘出现半秒内就藏掉，
// 重进抖音也一样。同步函数本身只改真的变了的状态，空跑不花什么。
%ctor {
    %init;
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
            (void)timer;
            DKDuoSyncGlassBar();
        }];
    });
}
