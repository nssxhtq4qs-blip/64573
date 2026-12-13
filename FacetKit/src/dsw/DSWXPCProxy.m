//
//  DSWXPCProxy.m —— 在 ObjC 层接住 Facet 的 hotd0g shim
//
//  它真正走的不是裸 xpc_*，而是：
//      gConn = [[NSXPCConnection alloc] initWithMachServiceName:@"com.apple.siri.VoiceShortcuts.xpc" …]
//      gProxy = [gConn remoteObjectProxyWithErrorHandler:…]
//      [gProxy resolveBookmarkData:bookmark completion:^(FPSandboxingURLWrapper *w, NSData *b, NSError *e)]
//  以及建 bookmark 的
//      [NSURL bookmarkDataWithOptions:includingResourceValuesForKeys:relativeToURL:error:]
//
//  两处都在 ObjC 层，直接 swizzle 最干净：
//   1) remoteObjectProxy… 返回我们自己的假代理（同步回一个 scope 非空的 wrapper）
//   2) bookmark 创建失败时换成本 App 的 Documents 目录重试（它只从 bookmark 里取
//      fpid/domain 两个字符串，daemon 那边本来就被我们绕过了）
//
#import <Foundation/Foundation.h>
#import <objc/runtime.h>

static volatile int gBypass = 0;
static const char *kLogPrefix = "[dsw-xpc]";

extern void dsw_panel_log(NSString *line);
static void xlog(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSLog(@"%s %@", kLogPrefix, s);
    extern void dsw_panel_log(NSString *line);
    dsw_panel_log([NSString stringWithFormat:@"[xpc] %@", s]);
}

// ── 假 wrapper：shim 只用 KVC 取 scope / url ────────────────────────────────
@interface DSWFakeWrapper : NSObject
@property (nonatomic, strong) NSData *scope;
@property (nonatomic, strong) NSURL *url;
@end
@implementation DSWFakeWrapper
@end

// ── 假代理：实现 shim 用到的两个方法 ────────────────────────────────────────
@interface DSWFakeProxy : NSObject
@end
@implementation DSWFakeProxy
- (void)getVoiceShortcutsWithCompletion:(void (^)(NSArray *shortcuts, NSError *error))completion {
    xlog(@"假代理 getVoiceShortcuts → 空列表");
    if (completion) completion(@[], nil);
}
- (void)resolveBookmarkData:(NSData *)data
                 completion:(void (^)(id wrapper, NSData *bookmark, NSError *error))completion {
    DSWFakeWrapper *w = [DSWFakeWrapper new];
    w.scope = [@"dsw-fake-scope-token" dataUsingEncoding:NSUTF8StringEncoding];
    w.url = [NSURL fileURLWithPath:@"/"];
    xlog(@"假代理 resolveBookmarkData → scope=%lu bytes url=/", (unsigned long)w.scope.length);
    if (completion) completion(w, data, nil);
}
@end

static DSWFakeProxy *gFakeProxy = nil;

// ── swizzle 1: remoteObjectProxyWithErrorHandler: ───────────────────────────
static id (*orig_remoteProxy)(id, SEL, id);
static id dsw_remoteProxy(id self, SEL _cmd, id handler) {
    if (gBypass) {
        if (!gFakeProxy) gFakeProxy = [DSWFakeProxy new];
        xlog(@"接管 remoteObjectProxyWithErrorHandler → 假代理");
        return gFakeProxy;
    }
    return orig_remoteProxy(self, _cmd, handler);
}

// ── swizzle 2: NSURL bookmark 创建失败则换一个必然存在的目录 ─────────────────
static NSData *(*orig_bookmark)(id, SEL, NSUInteger, id, id, NSError **);
static NSData *dsw_bookmark(id self, SEL _cmd, NSUInteger opts, id keys, id rel, NSError **err) {
    NSData *out = orig_bookmark(self, _cmd, opts, keys, rel, err);
    if (out.length || !gBypass) return out;
    // 原路径建不出 bookmark（例如 iCloud Drive 目录不存在）：换成必然存在的目录
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,
                                                          NSUserDomainMask, YES).firstObject;
    if (!docs.length) docs = NSTemporaryDirectory();
    NSURL *fallback = [NSURL fileURLWithPath:docs];
    NSError *e2 = nil;
    NSData *retry = orig_bookmark(fallback, _cmd, opts, keys, rel, &e2);
    xlog(@"bookmark 失败(原路径) → 用 %@ 重试: %@", docs, retry.length ? @"成功" : @"仍然失败");
    if (!retry.length && err) *err = e2;
    return retry;
}

static void swizzle(Class cls, SEL sel, void *repl, void **origOut) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) { xlog(@"找不到方法 %@", NSStringFromSelector(sel)); return; }
    if (origOut) *origOut = (void *)method_getImplementation(m);
    method_setImplementation(m, (IMP)repl);
    xlog(@"swizzle %@::%@", NSStringFromClass(cls), NSStringFromSelector(sel));
}

void dsw_xpc_proxy_enable(void) {
    if (gBypass) return;
    gBypass = 1;
    swizzle(NSClassFromString(@"NSXPCConnection"),
            NSSelectorFromString(@"remoteObjectProxyWithErrorHandler:"),
            (void *)dsw_remoteProxy, (void **)&orig_remoteProxy);
    swizzle([NSURL class],
            NSSelectorFromString(@"bookmarkDataWithOptions:includingResourceValuesForKeys:relativeToURL:error:"),
            (void *)dsw_bookmark, (void **)&orig_bookmark);
    xlog(@"hotd0g 旁路启用");
}
