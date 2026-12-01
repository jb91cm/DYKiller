// DKDuoAvoidance.xm — iPhone Duo 展开时把抖音界面往左移，避开右侧系统侧栏。
// 系统侧栏是 iOS 27.1 在 Duo 上自动生成的，不是我们做的；这里只做避让：
// 宽屏（>=700pt）时，底部玻璃栏与右侧互动列整体左移，避开右侧系统栏。
// v2 修复：
// - 底栏：不要拿第一个 UITabBar（抖音原底栏里可能有个隐藏的），要拿可见且有
//   items 的那个玻璃栏（DYKiller 自建的 gBar）。
// - 互动列：不要只移单个按钮的父视图，要找到整根右侧 AWEElementStackView
//  （头像、名字、标题、点赞评论转发、音乐都在这一根栈里），整根左移。

#import "DouyinHeaders.h"

#import <objc/runtime.h>

// Duo 展开时系统侧栏大约占用的宽度。
static const CGFloat kDKDuoAvoidanceShift = 90.0;
// 判定为 Duo 展开（宽屏）的最小宽度。
static const CGFloat kDKDuoWideWidth = 700.0;

static BOOL DKDuoIsWide(void) {
    return UIScreen.mainScreen.bounds.size.width >= kDKDuoWideWidth;
}

static CGFloat DKDuoShift(void) {
    return DKDuoIsWide() ? kDKDuoAvoidanceShift : 0.0;
}

static void DKDuoApplyShift(UIView *view, CGFloat shift) {
    if (!view) return;
    CGAffineTransform t = shift > 0 ? CGAffineTransformMakeTranslation(-shift, 0)
                                    : CGAffineTransformIdentity;
    if (!CGAffineTransformEqualToTransform(view.transform, t)) view.transform = t;
}

// 在 view 的子树里收集所有类名等于 name 的视图。
static void DKDuoCollectClass(UIView *view, NSString *name, NSMutableArray<UIView *> *out) {
    if (!view) return;
    if ([NSStringFromClass(view.class) isEqualToString:name]) [out addObject:view];
    for (UIView *sub in view.subviews) DKDuoCollectClass(sub, name, out);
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

// 从 view 往上找第一个类名等于 name 的祖先视图（含自己）。
static UIView *DKDuoFindAncestor(UIView *view, NSString *name) {
    for (UIView *v = view; v; v = v.superview) {
        if ([NSStringFromClass(v.class) isEqualToString:name]) return v;
    }
    return nil;
}

#pragma mark - 底部玻璃栏左移

// DYKiller 的玻璃底栏是一个 UITabBar（gBar），挂在 AWENormalModeTabBar 内部的
// host 视图里。抖音原底栏可能也含 UITabBar（隐藏的），所以必须按“可见 + 有
// items”筛选，不能拿第一个。
%hook AWENormalModeTabBar
- (void)layoutSubviews {
    %orig;
    CGFloat shift = DKDuoShift();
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
    if (!glassBar && bars.count > 0) glassBar = (UITabBar *)bars.lastObject;
    DKDuoApplyShift(glassBar, shift);
}
%end

#pragma mark - 右侧互动列左移

// 右侧整列（头像、名字、标题、点赞/评论/转发、音乐）都在一根
// AWEElementStackView 里。从任一 AWEFeedVideoButton 往上找到这根栈，整根左移。
// 钩 AWEPlayInteractionViewController 的 viewDidLayoutSubviews 跟随每一帧。
%hook AWEPlayInteractionViewController
- (void)viewDidLayoutSubviews {
    %orig;
    CGFloat shift = DKDuoShift();
    UIView *root = self.view;
    if (!root) return;
    UIView *button = DKDuoFindClass(root, @"AWEFeedVideoButton");
    if (!button) return;
    UIView *stack = DKDuoFindAncestor(button, @"AWEElementStackView");
    if (!stack) stack = button.superview;
    DKDuoApplyShift(stack, shift);
}
%end
