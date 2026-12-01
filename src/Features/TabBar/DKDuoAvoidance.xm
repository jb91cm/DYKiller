// DKDuoAvoidance.xm — iPhone Duo 展开时把抖音界面往左移，避开右侧系统侧栏。
// 系统侧栏是 iOS 27.1 在 Duo 上自动生成的，不是我们做的；这里只做避让：
// 宽屏（>=700pt）时，底部玻璃栏与右侧互动按钮整体左移，避开右侧系统栏。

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

#pragma mark - 底部玻璃栏左移

// DYKiller 的玻璃底栏是一个 UITabBar，挂在 AWENormalModeTabBar 内部。
// 宽屏时把它整体左移一个侧栏宽度；窄屏时还原。
// 用 layoutSubviews 钩子跟随每一帧，抖音自己改 frame 时也能跟上。
%hook AWENormalModeTabBar
- (void)layoutSubviews {
    %orig;
    CGFloat shift = DKDuoShift();
    UITabBar *glassBar = (UITabBar *)DKDuoFindClass(self, @"UITabBar");
    if (!glassBar) return;
    // 用 transform 平移，不动 frame，避免与 DKGlassTabBar 的居中布局打架。
    CGAffineTransform t = shift > 0 ? CGAffineTransformMakeTranslation(-shift, 0) : CGAffineTransformIdentity;
    if (!CGAffineTransformEqualToTransform(glassBar.transform, t)) glassBar.transform = t;
}
%end

#pragma mark - 右侧互动按钮左移

// 互动列（头像、点赞、评论、转发）在视频右侧，宽屏时会被系统侧栏盖住。
// 在 AWEPlayInteractionViewController 的 view 布局后，把包含互动按钮的
// 容器整体左移。容器用 AWEFeedVideoButton 的父视图定位。
%hook AWEPlayInteractionViewController
- (void)viewDidLayoutSubviews {
    %orig;
    CGFloat shift = DKDuoShift();
    UIView *root = self.view;
    if (!root) return;
    UIView *button = DKDuoFindClass(root, @"AWEFeedVideoButton");
    if (!button || !button.superview) return;
    UIView *stack = button.superview;
    CGAffineTransform t = shift > 0 ? CGAffineTransformMakeTranslation(-shift, 0) : CGAffineTransformIdentity;
    if (!CGAffineTransformEqualToTransform(stack.transform, t)) stack.transform = t;
}
%end
// retrigger build 2026-12-02
