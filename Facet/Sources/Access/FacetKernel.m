//
//  FacetKernel.m —— darksword 链 + 沙盒逃逸 + 保活 + 内核面板
//
#import "FacetKernel.h"
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <unistd.h>
#include <sys/stat.h>

extern int  ds_run(void);
extern bool ds_is_ready(void);
extern bool ds_is_sandbox_escaped(void);
extern uint64_t ds_get_our_proc(void);
extern void ds_set_log_callback(void (*cb)(const char *));
extern void offsets_init(void);
extern bool dlkcache(void);
extern uint64_t taskbyproc(uint64_t);
extern uint32_t off_task_itk_space;

static BOOL gPrepared = NO;
static BOOL gEscaped  = NO;
static AVAudioPlayer *gSilence = nil;
static UIBackgroundTaskIdentifier gBGTask = UIBackgroundTaskInvalid;

#pragma mark - 日志

static void fk_log(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSLog(@"[facet-dsw] %@", s);
}

static void fk_chain_log(const char *m) {
    if (m) fk_log(@"(ds) %s", m);
}

#pragma mark - 内核缓存

BOOL FacetKernelHasKernelcache(void) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *kc = docs ? [docs stringByAppendingPathComponent:@"kernelcache"] : nil;
    return kc && [[NSFileManager defaultManager] fileExistsAtPath:kc];
}

BOOL FacetKernelFetchKernelcache(void) {
    if (FacetKernelHasKernelcache()) return YES;
    fk_log(@"开始下载内核缓存…");
    BOOL ok = dlkcache();
    fk_log(ok ? @"内核缓存已就绪" : @"内核缓存下载失败");
    return ok;
}

#pragma mark - 跑链

BOOL FacetKernelReady(void) { return gPrepared && ds_is_ready() && gEscaped; }

BOOL FacetKernelPrepare(void) {
    if (FacetKernelReady()) return YES;

    // 没有内核缓存就不跑：偏移全 0 会让内核读空地址，直接 panic
    if (!FacetKernelHasKernelcache()) {
        fk_log(@"没有内核缓存，拒绝运行利用链（会 panic）。先下载内核缓存。");
        return NO;
    }

    ds_set_log_callback(fk_chain_log);
    fk_log(@"初始化偏移…");
    offsets_init();
    fk_log(@"运行 darksword 链…");
    int r = ds_run();
    if (r != 0) { fk_log(@"利用失败（ds_run=%d）", r); return NO; }

    // 链内部已完成 Step 3 沙盒逃逸 / Step 4 VFS / Step 5 偏移解析，
    // 这里只检查，绝不重复调用 sbx_escape / vfs_init（第二次会崩）。
    gEscaped = ds_is_sandbox_escaped();
    fk_log(@"内核读写就绪，沙盒逃逸 = %@", gEscaped ? @"已完成" : @"未完成");
    if (!gEscaped) { fk_log(@"逃逸未成功，文件访问会失败"); return NO; }

    gPrepared = YES;
    FacetKernelKeepAliveStart();
    return YES;
}

#pragma mark - 保活（修「滑后台重启」）

// 链在内核里钉了一个 socket/对象；进程被挂起或被系统回收时，网络栈会去拆它，
// 表现就是退到后台后 SpringBoard/设备重启。用音频会话 + 后台任务把进程钉住。
void FacetKernelKeepAliveStart(void) {
    if (gSilence) return;
    AVAudioSession *session = [AVAudioSession sharedInstance];
    NSError *e = nil;
    [session setCategory:AVAudioSessionCategoryPlayback
             withOptions:AVAudioSessionCategoryOptionMixWithOthers
                   error:&e];
    [session setActive:YES error:&e];
    if (e) fk_log(@"音频会话启用失败: %@", e.localizedDescription);

    // 1 秒静音 wav（44 字节头 + 数据），循环播放
    NSMutableData *wav = [NSMutableData data];
    uint32_t chunk = 8000; // 0.5s @16k mono 16bit? 保留小即可
    uint32_t dataSize = chunk;
    uint32_t riffSize = 36 + dataSize;
    uint16_t fmt = 1, ch = 1, bits = 16; uint32_t rate = 16000, byteRate = 32000; uint16_t align = 2;
    [wav appendBytes:"RIFF" length:4]; [wav appendBytes:&riffSize length:4];
    [wav appendBytes:"WAVEfmt " length:8]; uint32_t fl = 16; [wav appendBytes:&fl length:4];
    [wav appendBytes:&fmt length:2]; [wav appendBytes:&ch length:2];
    [wav appendBytes:&rate length:4]; [wav appendBytes:&byteRate length:4];
    [wav appendBytes:&align length:2]; [wav appendBytes:&bits length:2];
    [wav appendBytes:"data" length:4]; [wav appendBytes:&dataSize length:4];
    [wav appendData:[NSMutableData dataWithLength:dataSize]];

    gSilence = [[AVAudioPlayer alloc] initWithData:wav error:&e];
    gSilence.numberOfLoops = -1;
    gSilence.volume = 0.0;
    if (![gSilence play]) fk_log(@"静音播放启动失败: %@", e.localizedDescription);

    if (gBGTask == UIBackgroundTaskInvalid) {
        gBGTask = [UIApplication.sharedApplication beginBackgroundTaskWithExpirationHandler:^{
            // 到期也不主动结束：宁可让系统来收，也不要提前拆掉内核 socket
        }];
    }
    fk_log(@"保活已开启（音频会话 + 后台任务）");
}

void FacetKernelKeepAliveStop(void) {
    [gSilence stop]; gSilence = nil;
    [[AVAudioSession sharedInstance] setActive:NO withOptions:0 error:NULL];
    if (gBGTask != UIBackgroundTaskInvalid) {
        [UIApplication.sharedApplication endBackgroundTask:gBGTask];
        gBGTask = UIBackgroundTaskInvalid;
    }
    fk_log(@"保活已关闭");
}

#pragma mark - 直接文件访问

NSData *FacetKernelReadFile(NSString *path, int *outErrno) {
    int fd = open(path.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) { if (outErrno) *outErrno = errno; return nil; }
    NSMutableData *buf = [NSMutableData data];
    char tmp[64 * 1024];
    ssize_t n;
    while ((n = read(fd, tmp, sizeof(tmp))) > 0) [buf appendBytes:tmp length:(NSUInteger)n];
    int err = (n < 0) ? errno : 0;
    close(fd);
    if (outErrno) *outErrno = err;
    return n < 0 ? nil : buf;
}

BOOL FacetKernelWriteFile(NSString *path, NSData *data, int *outErrno) {
    int fd = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) { if (outErrno) *outErrno = errno; return NO; }
    const uint8_t *p = data.bytes;
    size_t left = data.length;
    while (left) {
        ssize_t w = write(fd, p, left);
        if (w <= 0) { if (outErrno) *outErrno = errno; close(fd); return NO; }
        p += w; left -= (size_t)w;
    }
    fsync(fd);
    close(fd);
    chmod(path.fileSystemRepresentation, 0644);
    return YES;
}

BOOL FacetKernelFileFlags(NSString *path, uint32_t *outFlags, BOOL *outLocked) {
    struct stat st;
    if (stat(path.fileSystemRepresentation, &st) != 0) return NO;
    if (outFlags) *outFlags = st.st_flags;
    if (outLocked) *outLocked = (st.st_flags & UF_IMMUTABLE) != 0;
    return YES;
}

BOOL FacetKernelSetFileLocked(NSString *path, BOOL locked, int *outErrno) {
    struct stat st;
    if (stat(path.fileSystemRepresentation, &st) != 0) { if (outErrno) *outErrno = errno; return NO; }
    uint32_t f = st.st_flags;
    if (locked) f |= UF_IMMUTABLE; else f &= ~UF_IMMUTABLE;
    if (chflags(path.fileSystemRepresentation, f) != 0) { if (outErrno) *outErrno = errno; return NO; }
    return YES;
}
