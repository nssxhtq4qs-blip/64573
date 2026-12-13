//
//  FacetKernelPanel.m —— 「内核权限」面板：下载内核缓存 → 跑链 → 手动关闭
//
#import <UIKit/UIKit.h>
#import "FacetKernel.h"

static UIWindow *gWin = nil;
static UILabel *gStatus = nil;
static UITextView *gLogView = nil;
static UIButton *gFetch = nil, *gRun = nil;
static NSMutableString *gLog = nil;
static BOOL gBusy = NO;

static void plog(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSLog(@"[facet-dsw] %@", s);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gLog) gLog = [NSMutableString string];
        [gLog appendFormat:@"%@\n", s];
        if (gLog.length > 12000) [gLog deleteCharactersInRange:NSMakeRange(0, gLog.length - 12000)];
        gLogView.text = gLog;
        if (gLogView.text.length)
            [gLogView scrollRangeToVisible:NSMakeRange(gLogView.text.length - 1, 1)];
    });
}

@interface FacetKernelVC : UIViewController
@end

@implementation FacetKernelVC

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;

    UILabel *title = [UILabel new];
    title.text = @"内核权限（darksword）";
    title.font = [UIFont boldSystemFontOfSize:19];
    title.translatesAutoresizingMaskIntoConstraints = NO;

    gStatus = [UILabel new];
    gStatus.numberOfLines = 0;
    gStatus.font = [UIFont systemFontOfSize:13];
    gStatus.textColor = UIColor.secondaryLabelColor;
    gStatus.translatesAutoresizingMaskIntoConstraints = NO;

    gFetch = [UIButton buttonWithType:UIButtonTypeSystem];
    [gFetch setTitle:@"1. 获取内核缓存" forState:UIControlStateNormal];
    [gFetch addTarget:self action:@selector(fetchTap) forControlEvents:UIControlEventTouchUpInside];
    gFetch.layer.borderWidth = 1; gFetch.layer.cornerRadius = 10;
    gFetch.layer.borderColor = UIColor.systemGray4Color.CGColor;
    gFetch.translatesAutoresizingMaskIntoConstraints = NO;

    gRun = [UIButton buttonWithType:UIButtonTypeSystem];
    [gRun setTitle:@"2. 运行利用链" forState:UIControlStateNormal];
    [gRun addTarget:self action:@selector(runTap) forControlEvents:UIControlEventTouchUpInside];
    gRun.layer.borderWidth = 1; gRun.layer.cornerRadius = 10;
    gRun.layer.borderColor = UIColor.systemGray4Color.CGColor;
    gRun.translatesAutoresizingMaskIntoConstraints = NO;

    gLogView = [UITextView new];
    gLogView.editable = NO;
    gLogView.font = [UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightRegular];
    gLogView.backgroundColor = UIColor.secondarySystemBackgroundColor;
    gLogView.layer.cornerRadius = 8;
    gLogView.translatesAutoresizingMaskIntoConstraints = NO;

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setTitle:@"关闭" forState:UIControlStateNormal];
    [close addTarget:self action:@selector(closeTap) forControlEvents:UIControlEventTouchUpInside];
    close.translatesAutoresizingMaskIntoConstraints = NO;

    for (UIView *v in @[title, gStatus, gFetch, gRun, gLogView, close]) [self.view addSubview:v];

    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [title.topAnchor constraintEqualToAnchor:g.topAnchor constant:16],
        [title.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:16],
        [gStatus.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:8],
        [gStatus.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:16],
        [gStatus.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-16],
        [gFetch.topAnchor constraintEqualToAnchor:gStatus.bottomAnchor constant:12],
        [gFetch.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:16],
        [gFetch.heightAnchor constraintEqualToConstant:44],
        [gRun.topAnchor constraintEqualToAnchor:gFetch.topAnchor],
        [gRun.leadingAnchor constraintEqualToAnchor:gFetch.trailingAnchor constant:8],
        [gRun.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-16],
        [gRun.widthAnchor constraintEqualToAnchor:gFetch.widthAnchor],
        [gRun.heightAnchor constraintEqualToConstant:44],
        [gLogView.topAnchor constraintEqualToAnchor:gFetch.bottomAnchor constant:12],
        [gLogView.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:16],
        [gLogView.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-16],
        [gLogView.bottomAnchor constraintEqualToAnchor:close.topAnchor constant:-8],
        [close.bottomAnchor constraintEqualToAnchor:g.bottomAnchor constant:-8],
        [close.centerXAnchor constraintEqualToAnchor:g.centerXAnchor],
    ]];
    [self refresh];
}

- (void)refresh {
    BOOL kc = FacetKernelHasKernelcache();
    gStatus.text = [NSString stringWithFormat:@"内核缓存：%@    内核读写：%@",
                    kc ? @"已就绪" : @"未下载", FacetKernelReady() ? @"已建立" : @"未运行"];
    gFetch.enabled = !gBusy && !kc;
    gRun.enabled   = !gBusy && kc && !FacetKernelReady();
    gFetch.alpha = gFetch.enabled ? 1 : 0.4;
    gRun.alpha   = gRun.enabled ? 1 : 0.4;
}

- (void)fetchTap {
    if (gBusy) return;
    gBusy = YES; [self refresh];
    plog(@"[*] 开始下载内核缓存…");
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        BOOL ok = FacetKernelFetchKernelcache();
        dispatch_async(dispatch_get_main_queue(), ^{
            gBusy = NO;
            plog(ok ? @"[*] 内核缓存已就绪" : @"[!] 内核缓存下载失败，利用链不会运行");
            [self refresh];
        });
    });
}

- (void)runTap {
    if (gBusy) return;
    if (!FacetKernelHasKernelcache()) { plog(@"[!] 没有内核缓存，拒绝运行（会 panic）"); return; }
    gBusy = YES; [self refresh];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL ok = FacetKernelPrepare();
        dispatch_async(dispatch_get_main_queue(), ^{
            gBusy = NO;
            plog(ok ? @"[*] 已完成：本 App 现在拥有全盘沙盒权限，可点「关闭」"
                    : @"[!] 失败，日志见上");
            [self refresh];
        });
    });
}

- (void)closeTap {
    [UIView animateWithDuration:0.2 animations:^{ gWin.alpha = 0; } completion:^(BOOL f) {
        gWin.hidden = YES;
        gWin = nil;
    }];
}
@end

void FacetKernelShowPanelIfNeeded(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gWin) return;
        UIWindowScene *scene = nil;
        for (UIScene *s in UIApplication.sharedApplication.connectedScenes)
            if ([s isKindOfClass:UIWindowScene.class]) { scene = (UIWindowScene *)s; break; }
        if (scene) gWin = [[UIWindow alloc] initWithWindowScene:scene];
        else gWin = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
        gWin.windowLevel = UIWindowLevelAlert + 100;
        gWin.rootViewController = [FacetKernelVC new];
        gWin.backgroundColor = UIColor.systemBackgroundColor;
        [gWin makeKeyAndVisible];
        plog(@"[*] darksword 已内置：先下载内核缓存，再运行利用链");
        if (FacetKernelReady()) plog(@"[*] 已就绪（本次会话此前跑过链）");
    });
}
