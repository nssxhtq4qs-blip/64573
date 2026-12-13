//
//  DSWEntry.m —— dylib 入口
//
//  注意：构造函数里**不能**碰 UIApplication / UIWindow / UIWindowScene。
//  这个函数在 dyld 初始化阶段运行，那时 UIApplication 还没建好，一旦访问就会
//  在 Thread 0 崩掉，表现就是"注入后闪退、连 Facet 的界面都看不到"。
//  这里只做两件绝对安全的事：注册通知、起一个主队列异步任务等 App 起来。
//
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "DSWPanel.h"

static void dsw_present(void) {
    @try {
        [[DSWPanel shared] showIfNeeded];
    } @catch (NSException *e) {
        NSLog(@"[dsw] panel failed: %@", e.reason);
    }
}

static void dsw_retry(int attempt) {
    if (attempt > 10) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        @try {
            if ([[DSWPanel shared] showIfNeeded] == NO) dsw_retry(attempt + 1);
        } @catch (NSException *e) {
            NSLog(@"[dsw] present threw: %@", e.reason);
        }
    });
}

__attribute__((constructor)) static void dsw_init(void) {
    NSLog(@"[dsw] loaded into %@", NSProcessInfo.processInfo.processName);
    // 只注册通知：这条不需要 UIApplication 实例
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(__unused NSNotification *n) {
        dsw_present();
    }];
    // 兜底：有的注入环境不会发这个通知，主队列上轮询等场景就绪
    dsw_retry(0);

    // 进后台就停止更新 UI（只留 NSLog），避免切后台时因为 UIKit 误用被系统杀掉
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidEnterBackgroundNotification
                                                      object:nil queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(__unused NSNotification *n) {
        extern void dsw_set_background(BOOL);
        dsw_set_background(YES);
    }];
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationWillEnterForegroundNotification
                                                      object:nil queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(__unused NSNotification *n) {
        extern void dsw_set_background(BOOL);
        dsw_set_background(NO);
    }];
}
