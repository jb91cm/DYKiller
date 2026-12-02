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
// v20（2026-12-02）：v18 的诊断 zip 证明了两件事：
//  1. 底栏藏掉了、图标都有图了——同步本身是起作用的。
//  2. 加号位置错了：它叠在“我”那个按钮上面了。DKDuoMovePlusKey 的
//     算法有 bug——它用“加了旧移动量之后的位置”去算到目标的距离，
//     却把这个距离套在“去掉旧移动量之后”的 transform 上，
//     每次同步都把旧量丢掉，加号在原位和目标之间来回跳，
//     诊断里抓到的 transform ty=67 就是跳了一半的样子。
//     修法：先把旧量从当前位置里减掉，得到加号的原位，
//     再算原位到目标的距离，这样每次算出来的都一样，不跳了。
// v19 去掉定时器的改动保留。
//
// v21（2026-12-02）：v20 的诊断 zip（折叠态）证明底栏藏住了、
// 图标都有图了，但也暴露了三个真问题：
//  1. 加号的 transform 跑飞到了 (15393, 7294)：v20“先减旧量再算原位”
//     有个致命前提——transform 里的平移量必须等于记的旧量。但 DYKiller
//     自己的布局每次都会重设加号的 frame（CALayer 设 frame 会把 transform
//     的视觉效果吸收掉），记的旧量和实际位置一对不上，越算越偏。
//     修法：不用 transform、不记旧量，直接定 center——定到同一个值
//     就是空操作，永远跑不飞；DYKiller 再重设 frame，下次同步再定回来。
//     另加一个同步点：玻璃栏自己的 layoutSubviews 跑完后也同步一次，
//     跟在 DYKiller 自己的布局后面。
//  2. 互动栈的 transform 叠到了 ty=4000：同款毛病——“先减旧量再重算”
//     要求 transform 里的量等于记的旧量，但 DYKiller 的互动上下移每次
//     布局都会重设栈的 transform，一对不上就越减越偏；而且切视频时
//     上下预加载的邻页栈也被一并拽到屏幕中央，切过去时按钮位置就是错的。
//     修法：夹回改成无状态——每次只量当前 frame，有多少出界就补多少，
//     不记旧量、不减旧量；cell 在屏幕外的栈直接跳过不动。
//  3. 切标签回首页偶尔没声音、停第一帧：侧栏点按走了两次切标签——
//     我的钩子转一次，%orig 再走 DYKiller 自己的代理转一次，两次切换
//     撞上播放器启动，时好时坏。用户早说过侧栏点按本来就是好的，
//     我的转发是多余的。修法：删掉转发，只走 %orig，让 DYKiller 的
//     代理自己转。另：截图里还有“目前无网络可用”，网不好本身也会让
//     视频卡在第一帧，测的时候留意一下网络。
// 注意：%hook 必须在顶层，不能写进函数里（v18 构建 #17 就是栽在这）。
//
// v25（2026-12-02）：用户看了几张截图对比，说互动图标有时候看不到，
// 刚进抖音底栏也还在。两处改动：
//  1. 启动底栏：v24 的再藏要等完整同步先把托盘/玻璃栏写进缓存，
//     玻璃栏第一次布局时缓存还是空的，再藏就是空操作，底栏就一直
//     在，直到切一次标签触发完整同步才藏掉。修法：再藏不再依赖缓存——
//     玻璃栏 layoutSubviews 钩子里的 self 就是玻璃栏本身，直接藏它；
//     托盘先读缓存，缓存空就用 self.window 现找一次（只找托盘，
//     不扫整棵树、不修图标），找到也写进缓存。
//  2. 互动图标有时候看不到：几张截图对比——展开态竖视频按钮在右边
//     是对的；折叠态横视频（上下黑边那种）按钮要么被拉到左边缘，
//     要么干脆没有。根因是栈的自然位置是按展开态（951 宽）排的，
//     折叠后（466 宽）量出来是错的；v24 的保护是修正量过大时直接
//     复位，但复位后栈还留在展开态的位置（比如 x=871，在屏外），
//     按钮就看不见了。修法：复位的同时请父视图重新布局一次
//     （setNeedsLayout），让抖音按当前窗口尺寸重新排栈的位置；
//     每个栈最多 1 秒请一次，避免自己引发布局循环。下一局布局
//     量到新位置后，正常夹回。
// 卡第一帧：侧栏点朋友不卡、点首页还卡——跟回首页恢复播放有关，
// 不是每次切标签都发生；v24 那份是在设置里导的，抓不到卡住那一刻，
// 还在等用户在抖音里、首页视频停在第一帧时直接导一份。
//
// v23（2026-12-02）：v22 的诊断 zip（22:49 导出，重开后侧栏切过标签）
// 证明了两件事：
//  1. 底栏和加号都没藏住（玻璃栏 hidden=NO、加号原位可见），图标还是 0/8，
//     但夹回的 transform 还在（dx=-122/-374、ty≈595）——说明我的钩子在跑，
//     同步也在跑，但 DYKiller 自己的布局每次都在我后面把底栏恢复显示。
//     v21 有个跟在 DYKiller 布局后面的同步点（玻璃栏自己的
//     layoutSubviews），v22 为了省主线程开销删了它，结果没人“最后说话”，
//     两边来回改显隐，切标签时正撞上播放器启动，很可能就是卡第一帧的
//     原因之一。修法：恢复玻璃栏 layoutSubviews 同步点，但只做轻量
//     “再藏一次”（只改显隐，不扫整棵树、不修图标），用缓存的托盘、
//     玻璃栏和评论区状态，不遍历。
//  2. 夹回把右栈拉到左边缘（x=12，dx=-374）：修正量太大——栈的自然位置
//     是按展开态（951 宽）排的，折叠后（466 宽）量出来就是错的，
//     越补越偏。修法：修正量过大（|dx|>150 或 |dy|>300）时直接把
//     transform 复位，让抖音自己重新排，下一局布局再量新的，不硬拉。
//  3. 图标还是 0/8：干净重装后 DKTabIconOverlay / AWEFakeTabBar
//     一直拿不到图（冷缓存）。但诊断证明玻璃栏自己的 items 有图
//     （首页/朋友/消息 30x18、我 15x18）。修法：图标来源改成先读
//     玻璃栏 items[index].image / selectedImage，拿不到再回落到
//     原来的两路。
// 卡第一帧本身：诊断里 4 个播放器的暂停图标全是透明（alpha=0），
// 即播放器自认“播放中”，画面却停在第一帧；点暂停再继续就好。
// 用户已排除别的插件和旧数据；v23 先把显隐拉锯停掉再测，
// 若还卡，下一步是对照：关掉 DYKiller 用干净抖音（Force Duo 照开）
// 刷视频、切标签——干净抖音也卡就是抖音/Force Duo/网络的问题，
// 不是插件的；不卡就是插件这边的问题。
//
// 二进制验证标记（编译后用 strings 查这个串确认本文件已编入）：
// DKDuoAvoidanceV23-20261202

#import "DouyinHeaders.h"

#import <objc/runtime.h>

// DYKiller 的 + 按钮（gPlusKey），在 DKGlassTabBar.xm 里，用这个函数拿。
// 只做前置声明，不引整个头文件，避免牵连别的依赖。
// 注意：DKGlassTabBar.h 里这个函数在 extern "C" 块里声明，定义是 C 链接；
// 这里必须同样写 extern "C"，否则 .xm 按 C++ 编译会生成修饰过的符号名，
// 链接时报 Undefined symbols（构建 #18 就是这么失败的）。
extern "C" UIVisualEffectView *DKGlassPlusKeyCurrent(void);

#import <objc/message.h>

static NSString *const kDKDuoV4Marker = @"DKDuoAvoidanceV31-20261203";

// 右侧为系统侧栏预留的宽度。
static const CGFloat kDKDuoSideBarReserve = 110.0;
// v25：栈请重新布局的时间戳（每个栈最多 1 秒请一次），防布局循环。
// 必须放在文件前面：夹回函数在 300 行左右就用它，放在 357 行会报
// “未声明”（构建 #28 就是这么失败的）；const 也必须给初始值 = 0，
// 否则报 const 默认初始化错误（构建 #29 同款问题）。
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
// v21：夹回改成无状态——每次只量当前 frame，有多少出界就补多少，
// 不记旧量、不减旧量。之前“先减旧量再重算”的做法有个前提：transform 里
// 的平移量必须等于记的旧量。但 DYKiller 自己的钩子（互动上下移）每次
// 布局都会重设栈的 transform，抖音切视频时栈也会重建，记的旧量和实际
// transform 一对不上，减的那一下本身就把栈推偏了，越减越偏，诊断里
// 栈的 ty 叠到了 4000。无状态做法不会跑飞：补的量永远等于当前量到的误差。
// 另外只修当前这一页的栈：切视频时上下预加载的邻页栈也在树里，
// 它们的 cell 在屏幕外，之前也被一并拽到屏幕中央（ty 几千），
// 切过去时按钮位置就是错的。cell 不可见的栈直接跳过不动。
// v22：改成“中心点”判定——只有祖先 cell 的窗口 frame 包含窗口中心点
// 的栈才修。v21 的判定（cell 框往外扩 8pt 后和窗口有交集就修）放过了
// 紧贴屏幕边缘的邻页 cell，诊断里 ty=1041~1216 的栈就是这么来的。
// 滑动过程中中心点只属于一个 cell，邻页一律跳过；
// 找不到 cell 时默认不修（v21 的默认照旧处理正是邻页被拽的原因之一）。
static BOOL DKDuoStackCellIsCurrent(UIView *stack) {
    UIView *v = stack.superview;
    while (v) {
        if ([v isKindOfClass:UITableViewCell.class] || [v isKindOfClass:UICollectionViewCell.class]) {
            if (!v.window) return NO;
            CGRect f = [v convertRect:v.bounds toView:nil];
            CGPoint center = CGPointMake(CGRectGetMidX(v.window.bounds), CGRectGetMidY(v.window.bounds));
            return CGRectContainsPoint(f, center);
        }
        v = v.superview;
    }
    return NO; // 找不到 cell 时默认不修，不静默乱改
}

static void DKDuoClampIntoView(UIView *view, CGFloat sideBarReserve) {
    if (!view || !view.window) return;
    UIWindow *window = view.window;
    CGFloat winW = CGRectGetWidth(window.bounds);
    CGFloat winH = CGRectGetHeight(window.bounds);
    if (winW < 1 || winH < 1) return;
    if (!DKDuoStackCellIsCurrent(view)) return;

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
    // v31（办法 4 收紧夹回）：8pt 以内的微小偏移不修，避免布局动画
    // 过程中反复加 transform 造成抖动；只有真正跑出屏幕或压进侧栏
    // 才动，之前 2pt 的死区太小，切视频时容易来回修。
    if (fabs(dx) < 8 && fabs(dy) < 8) return;
    // v23：修正量过大说明量到的是过期位置（比如按展开态排的栈，
    // 折叠后还在用旧 frame），硬拉只会把按钮拽到对面去（诊断里右栈
    // 被拉到左边缘 x=12 就是这么来的）。直接把 transform 复位，
    // 让抖音自己重新排，下一局布局再量新的，不硬拉。
    // 复位也会清掉 DYKiller 的上下移，但它每局布局都会重设，不怕丢。
    // v25：光复位不够——栈还留在展开态的位置（比如 x=871，在屏外），
    // 按钮就看不见了。所以复位的同时请父视图重新布局一次，让抖音
    // 按当前窗口尺寸重新排栈的位置；每个栈最多 1 秒请一次，
    // 避免自己引发布局循环。
    // v31（办法 1 强制重排，更彻底）：只请 setNeedsLayout 不够，
    // 抖音下次布局不一定马上跑，栈还留在旧位置，按钮就看不见。
    // 复位后下一轮主队列直接调 superview 的 layoutIfNeeded，逼抖音
    // 立刻按当前窗口尺寸重排一次；每个栈最多 1 秒逼一次，防循环。
    if (fabs(dx) > 150 || fabs(dy) > 300) {
        view.transform = CGAffineTransformIdentity;
        NSDate *last = objc_getAssociatedObject(view, &kDKDuoStackRelayoutKey);
        if (!last || [[NSDate date] timeIntervalSinceDate:last] > 1.0) {
            objc_setAssociatedObject(view, &kDKDuoStackRelayoutKey, [NSDate date], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [view.superview setNeedsLayout];
            [view setNeedsLayout];
            UIView *parent = view.superview;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (parent && parent.window) [parent layoutIfNeeded];
            });
        }
        return;
    }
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

// v21：删掉了侧栏点按转发（DKDuoTapDouyinTab 及找控制器的辅助函数）。
// 点按走了两次切标签——我的钩子转一次，%orig 再走 DYKiller 自己的代理
//（DKGlassTabBarProxy）转一次，两次切换撞上播放器启动，就是切标签回首页
// 偶尔没声音、停第一帧的原因。用户早说过侧栏点按本来就是好的，DYKiller
// 的代理自己会转，我的转发是多余的。现在 _UITabButton 的钩子只走 %orig。
// DKDuoDouyinTabButtons 保留：图标修复和诊断还在用它。

#pragma mark - 侧栏：SwiftUI 托盘检测

// 系统侧栏根本不是 UITabBar（诊断已证实），而是一个 SwiftUI 托盘。
// 找到的侧栏托盘（_UITabBarItemPlatterView），没找到是 nil。
// 注意：_UITabBarItemPlatterView 是 Swift 类，类名带 UIKit. 前缀，
// 所以按后缀匹配，不能用 isEqualToString。
static UIView *gDKDuoSideBar = nil;
// v29：图标缓存。图标一旦取到就不再遍历界面去取（切标签时 8 个按钮
// 每次布局都要取一次图，界面遍历占主线程；原版 DYKiller 不卡、
// 我的版本卡，根子就在这里）。下标 0-3 对应 首页/朋友/消息/我。
static UIImage *gDKDuoIconCache[4] = { nil, nil, nil, nil };
// v29：同步节流。切标签时多个布局回调会连续触发同步，每次都扫几遍
// 界面占主线程，视频恢复不过来。0.3 秒内只同步一次；玻璃栏的隐藏由
// 轻量再藏（DKDuoRehideGlassBar）兜底，不依赖这里。
static NSTimeInterval gDKDuoSyncLastTime = 0;
// v23：轻量“再藏一次”用的缓存，由完整同步 DKDuoSyncGlassBar 维护，
// 再藏函数自己不遍历整棵树。
static UITabBar *gDKDuoGlassBar = nil;
static BOOL gDKDuoCommentOpen = NO;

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

// v24：加号不动。用户说“不用隐藏，加号我可以用别的来隐藏”——
// 加号（gPlusKey）留给用户用别的办法处理，我的代码不再藏它、
// 也不移它（v21 的移位和 v22/v23 的隐藏都去掉）。只修别的：
// 底栏轻量再藏、图标读玻璃栏自己的图、夹回修正过大时复位。
// 诊断里仍会报加号的 frame/hidden，只读不写。

// 托盘在就藏玻璃栏，托盘不在就恢复。只改真的变了的状态，避免反复赋值。
// 调用点：AWENormalModeTabBar 的 layoutSubviews、托盘自己的 layoutSubviews
// 和 didMoveToWindow、玻璃栏自己的 didMoveToWindow，以及启动后 1 秒、
// 3 秒各一次的补同步。v29 起不再从播放页 VC 的 viewDidLayoutSubviews
// 调（那会在切标签、刷视频时跑，全量同步占主线程就是卡顿的根子）。
// v19 把 0.5 秒定时器去掉了（它每半秒扫三遍界面占主线程，
// 切标签时撞上视频播放，v18 没声音、停第一帧就是它闹的；
// 而且底栏也没藏掉，定时器没起到作用）。
// 也绝不在 _UITabButton 的 layoutSubviews 里藏（v15 的教训：那会只藏
// 不恢复，标签栏整个消失）。
static void DKDuoSyncGlassBar(void) {
    // v29：节流，0.3 秒内只跑一次（见上面 gDKDuoSyncLastTime）。
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - gDKDuoSyncLastTime < 0.3) return;
    gDKDuoSyncLastTime = now;
    UIView *sideBarPlatter = DKDuoFindSideBarPlatterWithHidden(YES);
    UITabBar *glassBar = nil;
    for (UIWindow *w in UIApplication.sharedApplication.windows) {
        if (!w || w.hidden || w.alpha < 0.01) continue;
        glassBar = DKDuoFindGlassBar(w);
        if (glassBar) break;
    }
    BOOL commentOpen = DKDuoIsCommentPanelOpen();
    gDKDuoCommentOpen = commentOpen;
    if (glassBar) gDKDuoGlassBar = glassBar;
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
    } else {
        gDKDuoSideBar = nil;
        if (glassBar && glassBar.hidden) glassBar.hidden = NO;
    }
}

// v23：轻量“再藏一次”——只改显隐，不遍历、不修图标。
// 完整同步藏掉底栏后，DYKiller 自己的布局有时会在后面又把它恢复显示，
// 两边来回改，切标签时正撞上播放器启动。玻璃栏自己的 layoutSubviews
// 跑在 DYKiller 布局后面，在这里再藏一次就是“最后说话”，把拉锯停掉。
// 只在值真的变了时才写，是空操作就不碰，避免自己引发布局循环。
// v25：不再依赖缓存——钩子里的 self 就是玻璃栏本身，直接藏它；
// 托盘先读缓存，缓存空就用 self.window 现找一次（只找托盘，
// 不扫整棵树、不修图标），找到也写进缓存。这样玻璃栏第一次布局
// 就能藏掉，不用等切一次标签。
static void DKDuoRehideGlassBar(UITabBar *glassBar) {
    if (!glassBar) return;
    UIView *platter = gDKDuoSideBar;
    if (!platter && glassBar.window) {
        platter = DKDuoFindSideBarPlatterWithHidden(YES);
        if (platter) gDKDuoSideBar = platter;
    }
    if (!platter) return;
    if (!glassBar.hidden) glassBar.hidden = YES;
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
    // v29：缓存命中直接返回，不再遍历界面。
    if (index < 4 && gDKDuoIconCache[index]) return gDKDuoIconCache[index];
    // v28：改回用“原来的图标”——抖音真按钮上的 DKTabIconOverlay（DYKiller
    // 自己的图标）优先。v23 之后首选玻璃栏 items 的图（30x18），虽然诊断说
    // 有图、按钮里也设上了，但展开时侧栏屏幕上不显示（托盘按标签项的图/字
    // 画，不用按钮里的 imageView）。v21 折叠时用 DKTabIconOverlay 的图能
    // 显示。图一律转成 AlwaysOriginal 再返回，避免模板图被托盘 tint 盖掉。
    // 干净重装冷缓存时 DKTabIconOverlay 可能没图，再退到玻璃栏 items。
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
                if (img) {
                    UIImage *out = [img imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
                    if (index < 4) gDKDuoIconCache[index] = out;
                    return out;
                }
            }
        }
    }
    // 其次：玻璃栏自己的 items 里的图（首页/朋友/消息 30x18、我 15x18）。
    UITabBar *glassBar = gDKDuoGlassBar;
    if (!glassBar) {
        for (UIWindow *w in UIApplication.sharedApplication.windows) {
            if (!w || w.hidden || w.alpha < 0.01) continue;
            glassBar = DKDuoFindGlassBar(w);
            if (glassBar) break;
        }
    }
    if (glassBar && index < (NSUInteger)glassBar.items.count) {
        id item = glassBar.items[index];
        UIImage *image = [item valueForKey:@"image"];
        if (!image) image = [item valueForKey:@"selectedImage"];
        if (image) {
            UIImage *out = [image imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
            if (index < 4) gDKDuoIconCache[index] = out;
            return out;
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
            if (image) {
                UIImage *out = [image imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
                if (index < 4) gDKDuoIconCache[index] = out;
                return out;
            }
        }
    }
    return nil;
}

static void DKDuoFixSideBarButtonIcon(UIView *button, NSInteger index) {
    if (!button) return;
    NSMutableArray<UIView *> *imageViews = [NSMutableArray array];
    DKDuoCollectClass(button, @"UIImageView", imageViews);
    // v29：先看有没有没图的 imageView，没有就不取图（取图要遍历界面）。
    // 图本身有缓存（见 DKDuoTabIconForIndex），取一次之后就不贵了。
    BOOL needsIcon = NO;
    for (UIView *iv in imageViews) {
        if (![(UIImageView *)iv image]) { needsIcon = YES; break; }
    }
    UIImage *icon = (needsIcon && index >= 0) ? DKDuoTabIconForIndex((NSUInteger)index) : nil;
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
    // 标题容器必须藏起来，只留图标。v26 之前这里把它点亮（alpha=1.0），
    // 以为标题是空字串不会出字，结果侧栏显示的是“首页/朋友/消息/我”
    // 几个字而不是图标——标题本身不是空的，点亮它就会出字。字太丑，
    // 用户要图标，所以这里改成藏起来。
    NSMutableArray<UIView *> *wrappers = [NSMutableArray array];
    DKDuoCollectClassSuffix(button, @"TitleWrapperView", wrappers);
    for (UIView *w in wrappers) {
        if (!w.hidden) w.hidden = YES;
        if (w.alpha != 0.0) w.alpha = 0.0;
    }
}

// 侧栏按钮点按：v21 只走 %orig，不再自己转发。
// DYKiller 自己的代理（DKGlassTabBarProxy）本来就会把点按转给抖音，
// 之前我的钩子又转了一次，等于一次点按切了两次标签，撞上播放器启动，
// 切标签回首页偶尔没声音、停第一帧。用户早说过侧栏点按本来就是好的。
%hook _UITabButton
- (void)sendActionsForControlEvents:(UIControlEvents)controlEvents {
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

// 刷视频时新的互动栈是后加上去的，VC 不重新布局、栈自己的
// layoutSubviews 也可能不跑（复用的 cell 不重新排），按钮就一直看不见
// （v26 诊断：折叠窗口里还有 x=871/x=589 的栈在屏外）。
// 所以再钩 feed 表自己的 layoutSubviews：表滚动换 cell 时会布局，
// 顺手把当前那页的右侧栈强制显示 + 夹回可见区。节流 0.3 秒，
// 只修中心那格的右侧栈，不扫全表，避免滚动卡顿。
// v31（办法 3 只在露出来时修）：表每次布局都修栈，会在切标签、
// 刷视频时反复跑，撞上播放器启动。改成只在中心那格的栈换了
// （新视频露出来）或者同一格超过 1 秒没修时才修，同一格反复布局
// 不再重复修，少打扰播放器。
static const char kDKDuoLastFixedStackKey = 0;
static NSTimeInterval gDKDuoFeedFixLastTime = 0;
static void DKDuoFixCurrentFeedStack(UIView *tableView) {
    if (!tableView || !tableView.window) return;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSMutableArray<UIView *> *stacks = [NSMutableArray array];
    DKDuoCollectClass(tableView, @"AWEElementStackView", stacks);
    for (UIView *stack in stacks) {
        if (!DKDuoIsRightStack(stack)) continue;
        if (!DKDuoStackCellIsCurrent(stack)) continue;
        UIView *lastStack = objc_getAssociatedObject(tableView, &kDKDuoLastFixedStackKey);
        if (lastStack == stack && now - gDKDuoFeedFixLastTime < 1.0) continue;
        objc_setAssociatedObject(tableView, &kDKDuoLastFixedStackKey, stack, OBJC_ASSOCIATION_ASSIGN);
        gDKDuoFeedFixLastTime = now;
        DKDuoFixStack(stack);
    }
}

%hook AWEFeedTableView
- (void)layoutSubviews {
    %orig;
    DKDuoFixCurrentFeedStack(self);
}
%end

%hook AWEPlayInteractionViewController
- (void)viewDidLayoutSubviews {
    %orig;
    UIView *root = self.view;
    if (!root || !root.window) return;
    // v29：这里不再跑全量同步。播放页布局在切标签、刷视频时都会跑，
    // 全量同步要扫几遍界面占主线程，原版 DYKiller 不卡、我的版本卡，
    // 根子就是这个。玻璃栏显隐由底栏/托盘的布局回调 + 轻量再藏负责。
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
// v22：再加 didMoveToWindow——托盘创建时 frame 已定，不一定走
// layoutSubviews，进窗口那一刻才是启动时一定会跑的点。
// 注意：%hook 必须在顶层，不能写进函数里（v18 构建 #17 就是栽在这：
// hook 被误插进了诊断函数体，编译器报 %hook does not make sense inside a block）。
%hook _UITabBarItemPlatterView
- (void)layoutSubviews {
    %orig;
    DKDuoSyncGlassBar();
}
- (void)didMoveToWindow {
    %orig;
    DKDuoSyncGlassBar();
}
%end

// v23：恢复 layoutSubviews，但只做轻量再藏（DKDuoRehideGlassBar），
// 不跑完整同步——完整同步藏掉后 DYKiller 的布局有时又恢复显示，
// 这里是跟在它后面的“最后说话”。只对玻璃栏本身生效（delegate 是
// DKGlassTabBarProxy 的那个），抖音自己的 AWEFakeTabBar /
// AWENormalModeTabBar 不动。
%hook UITabBar
- (void)didMoveToWindow {
    %orig;
    id delegate = self.delegate;
    if (delegate && [NSStringFromClass(((NSObject *)delegate).class) isEqualToString:@"DKGlassTabBarProxy"]) {
        DKDuoSyncGlassBar();
    }
}
- (void)layoutSubviews {
    %orig;
    id delegate = self.delegate;
    if (delegate && [NSStringFromClass(((NSObject *)delegate).class) isEqualToString:@"DKGlassTabBarProxy"]) {
        DKDuoRehideGlassBar(self);
    }
}
%end

#pragma mark - 诊断报告

// 供调试探针（DKTabBarProbe）调用：只读采集 Duo 侧栏适配的运行时状态，
// 让用户在扳手里直接看到，不用盲猜。
// 必须写 extern "C"：探针用 dlsym(RTLD_DEFAULT, "DKDuoAvoidanceStatus")
// 查未修饰的名字；.xm 按 C++ 编译，不写 extern "C" 会生成修饰名
// __Z20DKDuoAvoidanceStatusv，dlsym 查不到，探针就报“未安装”
// （v26 就是这么误报的——代码明明在跑，诊断却显示无数据）。
extern "C" NSString *DKDuoAvoidanceStatus(void) {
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

// v22：启动后一次性补两次同步（1 秒、3 秒各一次），只跑这两下，
// 不是重复定时器（v19 去掉的定时器不加回来）。
// 启动时托盘出现不一定走 layoutSubviews，底栏/播放页的布局又可能
// 跑在托盘出现之前，同步全错过了，刚进抖音底栏才一直留着。
%ctor {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        DKDuoSyncGlassBar();
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        DKDuoSyncGlassBar();
    });
}

