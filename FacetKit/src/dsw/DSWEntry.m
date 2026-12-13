//
//  DSWEntry.m —— dylib 入口
//
//  注入后：等 App 起来 → 弹出利用面板。面板里按顺序点「获取内核缓存」→
//  「运行利用链」；链路成功、沙盒逃逸完成后面板自动隐藏，App 拿到全盘权限。
//
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "DSWPanel.h"

static void dsw_after_launch(void) {
    // 等窗口/scene 就绪再弹，太早拿不到 UIWindowScene
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [[DSWPanel shared] showIfNeeded];
    });
}

__attribute__((constructor)) static void dsw_init(void) {
    NSLog(@"[dsw] loaded into %@", NSProcessInfo.processInfo.processName);
    if ([UIApplication respondsToSelector:@selector(sharedApplication)] &&
        UIApplication.sharedApplication) {
        dsw_after_launch();
        return;
    }
    // 进程刚起来时 UIApplication 可能还没建好：等它 ready 的通知
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                      object:nil queue:NSOperationQueue.mainQueue
                                                  usingBlock:^(__unused NSNotification *n) {
        dsw_after_launch();
    }];
}
