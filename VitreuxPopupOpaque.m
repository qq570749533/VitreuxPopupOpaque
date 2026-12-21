// VitreuxPopupOpaque — 电源弹窗背景定向实心恢复（最终优化版）。
//
// 隔离闸：只处理 rootVC = CSQuickWindowRootVC 的弹窗 window；锁屏另一 window 的
//         手电/相机按钮与底部电池长条完全不碰。
// 修复对象：弹窗树内裸 UIVisualEffectView（effect == nil）本体，alpha / opacity 低于 1
//           拉回 1.0；命中即返回，不递归其子层；不填纯色、不改背景色 / 圆角 / 材质。
// 触发：    didMoveToWindow 挂载瞬间即时纠正；兜底定时器仅在弹窗存在时运行，弹窗消失即停。
// 生效闸：  仅 quickActionEffects 开启时介入；关闭态本体本就实心，不处理。
// 非 ARC，纯 ObjC runtime，不链 Substrate；thin arm64e。

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include <CoreFoundation/CoreFoundation.h>

// 目标弹窗 rootVC 类指针。首次用到时解析并缓存；类若在进程启动后才加载，解析前为 NULL，
// 后续调用会继续重试，直到拿到指针，热路径走指针比较，避免沿继承链反复分配
// NSStringFromClass 做字符串比较。
static Class g_popupRootClass = NULL;

static Class PopupRootClass(void) {
    if (!g_popupRootClass) g_popupRootClass = objc_getClass("CSQuickWindowRootVC");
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
    } @catch (id) { return NO; }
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

static NSTimer *g_timer = nil;

static void StopTimer(void) {
    if (g_timer) { [g_timer invalidate]; g_timer = nil; }
}

static void EnsureTimer(void) {
    if (g_timer) return;
    g_timer = [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(NSTimer *t) {
        ScanPopups();
    }];
}

static void ScanPopups(void) {
    if (!EffectsOn()) { StopTimer(); return; }
    @try {
        BOOL found = NO;
        for (UIWindow *w in AllWindows()) {
            if (w && IsPopupRoot(w.rootViewController)) {
                FixPopupTree(w);
                found = YES;
            }
        }
        if (found) EnsureTimer(); else StopTimer();
    } @catch (id) { StopTimer(); }
}

static IMP g_o_didMove = NULL;

static void H_didMove(id self, SEL _cmd) {
    @try {
        // 生效闸与定时器扫描保持一致：关闭态本体本就实心，挂载瞬间也不介入。
        if (EffectsOn()) {
            UIWindow *w = [self window];
            if (w && IsPopupRoot(w.rootViewController)) {
                FixPopupTree(w);
                EnsureTimer();
            }
        }
    } @catch (id) {}
    if (g_o_didMove) ((void (*)(id, SEL))g_o_didMove)(self, _cmd);
}

__attribute__((constructor)) static void PopupOpaqueInit(void) {
    @try {
        dispatch_async(dispatch_get_main_queue(), ^{
            @try {
                Class viewCls = objc_getClass("UIView");
                Method m = class_getInstanceMethod(viewCls, @selector(didMoveToWindow));
                if (m) {
                    g_o_didMove = method_getImplementation(m);
                    class_replaceMethod(viewCls, @selector(didMoveToWindow),
                                        (IMP)H_didMove, method_getTypeEncoding(m));
                }
                ScanPopups();
            } @catch (id) { StopTimer(); }
        });
    } @catch (id) {}
}
