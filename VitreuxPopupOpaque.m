// VitreuxPopupOpaque — 电源弹窗背景定向实心恢复（最终优化版）。
//
// 隔离闸：只处理 rootVC = CSQuickWindowRootVC 的弹窗 window；锁屏另一 window 的
//         手电/相机按钮与底部电池长条完全不碰。
// 修复对象：弹窗树内裸 UIVisualEffectView（effect == nil）本体，alpha / opacity 低于 1
//           拉回 1.0；命中即返回，不递归其子层；不填纯色、不改背景色 / 圆角 / 材质。
// 触发：    didMoveToWindow 挂载瞬间即时纠正；兜底为三拍有限 dispatch_after 重试，不挂常驻轮询。
// 生效闸：  仅 quickActionEffects 开启时介入；关闭态本体本就实心，不处理。
// 非 ARC，纯 ObjC runtime，不链 Substrate；thin arm64e。

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include <CoreFoundation/CoreFoundation.h>

// 目标弹窗 rootVC 类指针。首次用到时解析并缓存；类若在进程启动后才加载，解析前为 NULL，
// 后续调用会继续重试，直到拿到指针，热路径走指针比较，避免沿继承链反复分配
// NSStringFromClass 做字符串比较。
static Class g_popupRootClass = NULL;
static CFAbsoluteTime g_popupClassRetryAt = 0;

static Class PopupRootClass(void) {
    if (!g_popupRootClass) {
        // 类未加载时节流重试，不在每次 didMoveToWindow 做字符串查找
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (now < g_popupClassRetryAt) return NULL;
        g_popupClassRetryAt = now + 0.5;
        g_popupRootClass = objc_getClass("CSQuickWindowRootVC");
    }
    return g_popupRootClass;
}

// 偏好值短时缓存：didMoveToWindow 这类高频回调不每帧重读 CFPreferences；
// 开关切换后最多 0.5s 生效。
static BOOL gEffectsCached = NO;
static CFAbsoluteTime gEffectsAt = 0;
static BOOL EffectsOn(void) {
    @try {
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (now - gEffectsAt < 0.5) return gEffectsCached;
        CFPropertyListRef v = CFPreferencesCopyAppValue(CFSTR("quickActionEffects"),
                                                       CFSTR("com.mtac.vitreux"));
        gEffectsCached = NO;
        if (v && CFGetTypeID(v) == CFBooleanGetTypeID()) {
            gEffectsCached = CFBooleanGetValue((CFBooleanRef)v);
        }
        if (v) CFRelease(v);
        gEffectsAt = now;
        return gEffectsCached;
    } @catch (id) { gEffectsAt = CFAbsoluteTimeGetCurrent(); return NO; } // 异常也负缓存 0.5s
}

static BOOL IsPopupRoot(UIViewController *rvc) {
    Class target = PopupRootClass();
    if (!rvc || !target) return NO;
    @try {
        Class c = [rvc class];
        while (c) {
            if (c == target) return YES;
            c = class_getSuperclass(c);
        }
    } @catch (id) {}
    return NO;
}

// 只恢复裸 UIVisualEffectView 本体；命中即返回，不递归其子层。
static void FixPopupTree(UIView *v) {
    if (!v) return;
    @try {
        if ([v isKindOfClass:[UIVisualEffectView class]]) {
            UIVisualEffectView *ev = (UIVisualEffectView *)v;
            if (ev.effect == nil && (ev.alpha < 1.0f || ev.layer.opacity < 1.0f)) {
                ev.alpha = 1.0f;
                ev.layer.opacity = 1.0f;
            }
            return;
        }
        for (UIView *s in v.subviews) FixPopupTree(s);
    } @catch (id) {}
}

static void ScanPopups(void);
static BOOL MarkPopupWindow(UIWindow *w);

static NSArray<UIWindow *> *AllWindows(void) {
    NSMutableArray *a = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    @try {
        for (id scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene respondsToSelector:@selector(windows)]) {
                for (UIWindow *w in [scene performSelector:@selector(windows)]) {
                    if (w && ![seen containsObject:w]) { [seen addObject:w]; [a addObject:w]; }
                }
            }
        }
        for (UIWindow *w in [UIApplication sharedApplication].windows) {
            if (w && ![seen containsObject:w]) { [seen addObject:w]; [a addObject:w]; }
        }
    } @catch (id) {}
    return a;
}

// 一次性兜底扫描：didMoveToWindow 事件 hook 已在弹窗进层级时即时纠正；此处仅覆盖
// 弹窗根控制器晚加载，三拍有限重试，不挂常驻轮询。
static void ScanPopups(void) {
    if (!EffectsOn()) return;
    @try {
        for (UIWindow *w in AllWindows()) {
            if (w && MarkPopupWindow(w)) FixPopupTree(w);
        }
    } @catch (id) {}
}

static IMP g_o_didMove = NULL;
static BOOL g_installed = NO;
static const void *kPopupRootVCKey = &kPopupRootVCKey;

// 已确认的弹窗 window 在其上关联 rootVC 指针：后续每个子视图挂载只处理新挂载子树，
// 不再对整个弹窗 window 全树重扫（旧版弹窗构建期 O(n^2)）。rootVC 变化则重新判定。
static BOOL MarkPopupWindow(UIWindow *w) {
    UIViewController *rvc = w.rootViewController;
    if (objc_getAssociatedObject(w, kPopupRootVCKey) == (id)rvc && rvc) return YES;
    if (!IsPopupRoot(rvc)) {
        objc_setAssociatedObject(w, kPopupRootVCKey, nil, OBJC_ASSOCIATION_ASSIGN);
        return NO;
    }
    objc_setAssociatedObject(w, kPopupRootVCKey, rvc, OBJC_ASSOCIATION_ASSIGN);
    return YES;
}

static void H_didMove(id self, SEL _cmd) {
    // 先跑原实现再纠正 alpha，避免原实现随后改回
    if (g_o_didMove) ((void (*)(id, SEL))g_o_didMove)(self, _cmd);
    @try {
        // 生效闸与兜底扫描保持一致：关闭态本体本就实心，挂载瞬间也不介入。
        if (!EffectsOn()) return;
        UIWindow *w = [self window];
        if (!w) return;
        BOOL known = objc_getAssociatedObject(w, kPopupRootVCKey) == (id)w.rootViewController &&
                     w.rootViewController != nil;
        if (!MarkPopupWindow(w)) return;
        // 首次确认弹窗 window 全树扫一次；之后只扫新挂载的子树
        FixPopupTree(known ? (UIView *)self : (UIView *)w);
    } @catch (id) {}
}

__attribute__((constructor)) static void PopupOpaqueInit(void) {
    @try {
        dispatch_async(dispatch_get_main_queue(), ^{
            @try {
                if (!g_installed) { // 防重复注入时 g_o_didMove 指向自身无限递归
                    Class viewCls = objc_getClass("UIView");
                    Method m = class_getInstanceMethod(viewCls, @selector(didMoveToWindow));
                    if (m) {
                        g_o_didMove = method_getImplementation(m);
                        class_replaceMethod(viewCls, @selector(didMoveToWindow),
                                            (IMP)H_didMove, method_getTypeEncoding(m));
                        g_installed = YES;
                    }
                }
                ScanPopups();
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{ ScanPopups(); });
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.6 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{ ScanPopups(); });
            } @catch (id) {}
        });
    } @catch (id) {}
}
