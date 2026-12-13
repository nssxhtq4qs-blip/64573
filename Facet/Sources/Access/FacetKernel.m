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
extern bool ds_pause_krw(void);
extern bool ds_resume_krw(void);
extern int  sbx_escape(uint64_t self_proc);

static BOOL gPrepared = NO;
static BOOL gEscaped  = NO;
static AVAudioPlayer *gSilence = nil;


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

    // 和 AppDump 的 Exploit.m 完全同序：ds_run() 只给内核读写，
    // 沙盒逃逸必须由调用方做，而且只做一次（重复做会崩）。
    uint64_t ourProc = ds_get_our_proc();
    if (!ourProc) { fk_log(@"取不到 our_proc"); return NO; }
    fk_log(@"沙盒逃逸（sbx_escape 0x%llx）…", ourProc);
    int escRC = sbx_escape(ourProc);
    fk_log(@"sbx_escape 返回 %d，escaped=%d", escRC, (int)ds_is_sandbox_escaped());

    int fd = open("/var", O_RDONLY);
    if (fd >= 0) { close(fd); gEscaped = YES; fk_log(@"/var 可访问 —— 沙盒已逃逸"); }
    else { fk_log(@"/var 仍不可访问（errno=%d）", errno); gEscaped = ds_is_sandbox_escaped(); }
    if (!gEscaped) { fk_log(@"逃逸未成功，文件访问会失败"); return NO; }

    // 故意不调用 vfs_init()：Facet 的文件读写已经改成纯 POSIX，
    // 不需要 blade 的 VFS 内核补丁；那层补丁要改内核结构，是 panic 的常见来源。
    fk_log(@"跳过 vfs_init（本改造不需要内核 VFS 补丁）");

    gPrepared = YES;
    FacetKernelKeepAliveStart();
    FacetKernelInstallLifecycle();
    return YES;
}

#pragma mark - 保活（修「滑后台重启」）

// 链在内核里钉了一个 socket/对象；进程被挂起或被系统回收时，网络栈会去拆它，
// 表现就是退到后台后 SpringBoard/设备重启。用音频会话 + 后台任务把进程钉住。
// 与 AppDump 的 SKKeepAlive 完全同一套做法：**只有音频会话**，不用
// beginBackgroundTask —— 后台任务到期时如果没调 endBackgroundTask:，
// 系统会直接强杀进程；链还活着时被强杀就会把内核里钉住的 socket 一起拆，
// 表现正是"滑到后台设备就重启"。
static NSString *fk_wav_path(void) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return docs.length ? [docs stringByAppendingPathComponent:@"dsw-silent.wav"] : nil;
}

static BOOL fk_write_wav(NSString *path) {
    const uint32_t samplerate = 44100, datasize = samplerate * 2;   // 1 s 16bit mono
    NSMutableData *d = [NSMutableData dataWithCapacity:44 + datasize];
    uint32_t u32; uint16_t u16;
    [d appendData:[@"RIFF" dataUsingEncoding:NSASCIIStringEncoding]];
    u32 = 36 + datasize; [d appendBytes:&u32 length:4];
    [d appendData:[@"WAVE" dataUsingEncoding:NSASCIIStringEncoding]];
    [d appendData:[@"fmt " dataUsingEncoding:NSASCIIStringEncoding]];
    u32 = 16; [d appendBytes:&u32 length:4];
    u16 = 1;  [d appendBytes:&u16 length:2];
    u16 = 1;  [d appendBytes:&u16 length:2];
    u32 = samplerate; [d appendBytes:&u32 length:4];
    u32 = samplerate * 2; [d appendBytes:&u32 length:4];
    u16 = 2;  [d appendBytes:&u16 length:2];
    u16 = 16; [d appendBytes:&u16 length:2];
    [d appendData:[@"data" dataUsingEncoding:NSASCIIStringEncoding]];
    u32 = datasize; [d appendBytes:&u32 length:4];
    [d appendData:[NSMutableData dataWithLength:datasize]];
    return [d writeToFile:path atomically:YES];
}

void FacetKernelKeepAliveStart(void) {
    if (gSilence) return;
    NSString *wav = fk_wav_path();
    if (!wav) return;
    if (![[NSFileManager defaultManager] fileExistsAtPath:wav]) fk_write_wav(wav);

    NSError *e = nil;
    AVAudioSession *session = [AVAudioSession sharedInstance];
    [session setCategory:AVAudioSessionCategoryPlayback
                    mode:AVAudioSessionModeDefault
                 options:AVAudioSessionCategoryOptionMixWithOthers
                   error:&e];
    if (e) { fk_log(@"音频会话设置失败: %@", e.localizedDescription); e = nil; }
    [session setActive:YES error:&e];
    if (e) { fk_log(@"音频会话激活失败: %@", e.localizedDescription); e = nil; }

    gSilence = [[AVAudioPlayer alloc] initWithContentsOfURL:[NSURL fileURLWithPath:wav] error:&e];
    if (!gSilence) { fk_log(@"静音文件装载失败: %@", e.localizedDescription); return; }
    gSilence.numberOfLoops = -1;
    gSilence.volume = 0.0;
    [gSilence prepareToPlay];
    if (![gSilence play]) fk_log(@"静音播放启动失败");
    else fk_log(@"保活已开启（音频会话，循环静音）");
}

void FacetKernelKeepAliveStop(void) {
    [gSilence stop]; gSilence = nil;
    [[AVAudioSession sharedInstance] setActive:NO withOptions:0 error:NULL];

    fk_log(@"保活已关闭");
}

#pragma mark - 前后台：暂停/恢复内核状态（修「滑后台重启」）

void FacetKernelInstallLifecycle(void) {
    static BOOL installed = NO;
    if (installed) return;
    installed = YES;
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil
                usingBlock:^(__unused NSNotification *n) {
        BOOL ok = ds_pause_krw();
        fk_log(@"进后台：已将 icmp6filt 写回原值 → %@（内核状态已复原）", ok ? @"成功" : @"跳过");
    }];
    [nc addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:nil
                usingBlock:^(__unused NSNotification *n) {
        BOOL ok = ds_resume_krw();
        fk_log(@"回前台：恢复 KRW → %@", ok ? @"成功" : @"跳过");
    }];
    fk_log(@"前后台钩子已安装（进后台暂停内核状态）");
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
