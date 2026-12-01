// DKDuoAvoidance.xm — iPhone Duo 展开时把抖音界面往左移，避开右侧系统侧栏。
// 系统侧栏是 iOS 27.1 在 Duo 上自动生成的，不是我们做的；这里只做避让与修复。
//
// v3（2026-12-02）：强开 iOS 27.1 SDK 后抖音布局会坏掉，互动界面（点赞/评论/
// 转发、头像、标题）整个看不见，底栏也不左移。这一版做三件事：
//  1. 互动列：强制显示 + 把跑出屏幕的栈夹回可见区（不用 transform 覆盖，
//     避免和 DYKiller 自身的上下移 transform 打架；只在需要时修正位置）。
//  2. 标题/描述：同样强制显示 + 夹回可见区。
//  3. 底部玻璃栏：修宽屏判定（v2 用 UIScreen.mainScreen.bounds.size.width
//     >= 700，在 @3x 的 Duo 上宽度只有约 683pt，判定失败导致完全不生效；
//     改用窗口宽度，阈值 600）。
//  4. 发作品按钮（+）：强开 SDK 后会被顶到屏幕顶部，把它移回底部。
// 原生侧栏本身（只有一个没图标的标签）不动，用户说了那不是要修的。
//
// 二进制验证标记（编译后用 strings 查这个串确认本文件已编入）：
// DKDuoAvoidanceV3-20261202

#import "DouyinHeaders.h"

#import <objc/runtime.h>

static NSString *const kDKDuoV3Marker = @"DKDuoAvoidanceV3-20261202";

// Duo 展开时系统侧栏大约占用的宽度。
static const CGFloat kDKDuoAvoidanceShift = 90.0;
// 判定为 Duo 展开（宽屏）的最小窗口宽度。
static const CGFloat kDKDuoWideWidth = 600.0;
// 右侧为系统侧栏预留的宽度。
static const CGFloat kDKDuoSideBarReserve = 110.0;

#pragma mark - 工具

// 宽屏判定：用窗口宽度（当前方向），不要用 UIScreen.mainScreen.bounds，
// 后者在 @3x 的 Duo 上只有约 683pt，会误判为窄屏。
static BOOL DKDuoIsWideView(UIView *view) {
    UIWindow *window = view.window;
    CGFloat w = window ? CGRectGetWidth(window.bounds) : 0;
    if (w < 1) {
        CGSize s = UIScreen.mainScreen.bounds.size;
        w = MAX(s.width, s.height);
        // 屏幕最长边也要够宽才算展开；竖屏手机最长边也很大，所以这里
        // 要求短边也 >= 600（展开后的 Duo 短边约 600+，手机短边约 400）。
        return w >= 700 && MIN(s.width, s.height) >= 600;
    }
    return w >= kDKDuoWideWidth;
}

static CGFloat DKDuoShiftForView(UIView *view) {
    return DKDuoIsWideView(view) ? kDKDuoAvoidanceShift : 0.0;
}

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
static void DKDuoClampIntoView(UIView *view, CGFloat sideBarReserve) {
    if (!view || !view.window) return;
    UIWindow *window = view.window;
    CGFloat winW = CGRectGetWidth(window.bounds);
    CGFloat winH = CGRectGetHeight(window.bounds);
    if (winW < 1 || winH < 1) return;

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

#pragma mark - 底部玻璃栏左移

// DYKiller 的玻璃底栏是一个 UITabBar（gBar），挂在 AWENormalModeTabBar 内部的
// host 视图里。抖音原底栏可能也含 UITabBar（隐藏的），所以必须按“可见 + 有
// items”筛选，不能拿第一个。
%hook AWENormalModeTabBar
- (void)layoutSubviews {
    %orig;
    CGFloat shift = DKDuoShiftForView(self);
    NSMutableArray<UIView *> *bars = [NSMutableArray array];
    DKDuoCollectClass(self, @"UITabBar", bars);
    UITabBar *glassBar = nil;
    for (UIView *candidate in bars) {
        UITabBar *bar = (UITabBar *)candidate;
        if (bar.hidden || bar.alpha < 0.01) continue;
        if (bar.items.count == 0) continue;
        if (CGRectGetWidth(bar.bounds) < 50) continue;
        glassBar = bar;
        break;
    }
    // 兜底：没找到带 items 的，就拿最宽的可见 UITabBar。
    if (!glassBar) {
        CGFloat bestW = 0;
        for (UIView *candidate in bars) {
            if (candidate.hidden || candidate.alpha < 0.01) continue;
            CGFloat w = CGRectGetWidth(candidate.bounds);
            if (w > bestW) { bestW = w; glassBar = (UITabBar *)candidate; }
        }
    }
    if (glassBar) {
        CGAffineTransform t = shift > 0 ? CGAffineTransformMakeTranslation(-shift, 0)
                                        : CGAffineTransformIdentity;
        if (!CGAffineTransformEqualToTransform(glassBar.transform, t)) glassBar.transform = t;
    }

    // 发作品按钮（+）：强开 SDK 后会被顶到屏幕顶部，移回底部。
    if (shift > 0) {
        UIView *plus = DKDuoFindClass(self, @"AWENormalModeTabBarGeneralPlusButton");
        if (plus && plus.window) {
            CGRect winFrame = [plus convertRect:plus.bounds toView:nil];
            CGFloat winH = CGRectGetHeight(plus.window.bounds);
            if (!CGRectIsEmpty(winFrame) && CGRectGetMidY(winFrame) < winH * 0.5) {
                CGFloat dy = (winH - 90) - CGRectGetMidY(winFrame);
                if (fabs(dy) > 2) plus.transform = CGAffineTransformTranslate(plus.transform, 0, dy);
            }
        }
    }
    (void)kDKDuoV3Marker;
}
%end

#pragma mark - 右侧互动列 + 标题修复

// 强开 27.1 SDK 后，右侧互动列（头像、点赞/评论/转发、音乐）和左下标题
// 整个看不见。原因一般是布局把它们排到了屏幕外或压进了侧栏区。
// 这里在每一帧布局后：强制显示 + 把跑出屏幕的夹回可见区。
// 钩 AWEPlayInteractionViewController 的 viewDidLayoutSubviews 跟随每一帧。
%hook AWEPlayInteractionViewController
- (void)viewDidLayoutSubviews {
    %orig;
    UIView *root = self.view;
    if (!root || !root.window) return;
    BOOL wide = DKDuoIsWideView(root);
    CGFloat reserve = wide ? kDKDuoSideBarReserve : 0;

    // 右侧互动栈：找所有 AWEElementStackView，取是右侧栈的那个。
    NSMutableArray<UIView *> *stacks = [NSMutableArray array];
    DKDuoCollectClass(root, @"AWEElementStackView", stacks);
    for (UIView *stack in stacks) {
        if (!DKDuoIsRightStack(stack)) continue;
        DKDuoForceVisible(stack);
        // 栈里的按钮、头像、音乐逐个强制显示。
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

    // 左下标题/描述：找到描述 label，沿祖先找到它的容器栈，强制显示 + 夹回可见区。
    UIView *desc = DKDuoFindClass(root, @"AWEPlayInteractionDescriptionLabel");
    if (desc) {
        DKDuoForceVisible(desc);
        UIView *container = DKDuoFindAncestor(desc, @"AWEElementStackView");
        if (!container) container = desc.superview;
        if (container) {
            DKDuoForceVisible(container);
            // 标题在左下，一般不会压到右侧栏；只夹屏幕边界，不预留侧栏。
            DKDuoClampIntoView(container, 0);
        }
        // 描述滚动容器也强制显示。
        UIView *scroll = DKDuoFindAncestor(desc, @"AWEPlayInteractionDescriptionScrollView");
        if (scroll) DKDuoForceVisible(scroll);
    }

    // 头像视图（有的版本不在右侧栈里）也强制显示。
    UIView *avatar = DKDuoFindClass(root, @"AWEPlayInteractionAvatarView");
    if (avatar) DKDuoForceVisible(avatar);
}
%end
