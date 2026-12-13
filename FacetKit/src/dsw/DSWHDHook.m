//
//  DSWHDHook.m —— 整体接管 Facet 的 hotd0g 入口（hd_*）
//
//  Facet 的每个工具最终都落到这几个 C 函数上：
//      hd_connect / hd_grant_path / hd_read_file / hd_write_file
//      hd_file_flags / hd_set_file_locked / hd_signing_info
//  它们定义在 App 自己身上（不是导入符号），所以既不能用 fishhook，也不能
//  swizzle。这里用函数头 16 字节蹦床替换（arm64/arm64e 通用）：
//        ldr x16, #8
//        br  x16
//        <我们的实现地址>
//  替换之后，hotd0g 的 bookmark / XPC / sandbox extension 那条链一行都不会执行，
//  全部改为直接 POSIX 读写 —— 而进程沙盒此时已经被 darksword 放开。
//
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <mach/mach.h>
#include <libkern/OSCacheControl.h>
#include <dlfcn.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>

static volatile int gHDActive = 0;
static const char *kPfx = "[dsw-hd]";

extern void dsw_panel_log(NSString *line);
static void hlog(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSLog(@"%s %@", kPfx, s);
    dsw_panel_log([NSString stringWithFormat:@"[hd] %@", s]);
}

// ── 结果字典（与 shim 的返回约定一致） ───────────────────────────────────────
static NSDictionary *okDict(void) {
    return @{ @"ok": @YES, @"stage": @"done", @"detail": @"darksword" };
}

// ── 我们的实现（签名与 Hotd0gShim.h 完全一致） ───────────────────────────────
static void hd_set_logger_impl(void *ctx) { (void)ctx; }

static NSDictionary *hd_connect_impl(void) {
    hlog(@"hd_connect → ok（不走 XPC）");
    return okDict();
}

static NSDictionary *hd_grant_path_impl(NSString *path) {
    hlog(@"hd_grant_path(%@) → ok（沙盒已逃逸，无需 extension）", path);
    NSMutableDictionary *d = [okDict() mutableCopy];
    d[@"path"] = path ?: @"/";
    return d;
}

static NSDictionary *hd_read_file_impl(NSString *path) {
    if (!path.length) return @{ @"ok": @NO, @"stage": @"read", @"detail": @"no path" };
    int fd = open(path.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) {
        hlog(@"hd_read_file(%@) 失败 errno=%d", path, errno);
        return @{ @"ok": @NO, @"stage": @"open", @"detail": @(strerror(errno)), @"errnoValue": @(errno) };
    }
    NSMutableData *buf = [NSMutableData data];
    char tmp[64 * 1024];
    ssize_t n;
    while ((n = read(fd, tmp, sizeof(tmp))) > 0) [buf appendBytes:tmp length:(NSUInteger)n];
    close(fd);
    hlog(@"hd_read_file(%@) → %lu bytes", path, (unsigned long)buf.length);
    return @{ @"ok": @YES, @"stage": @"done", @"detail": @"darksword", @"data": buf };
}

static NSDictionary *hd_write_file_impl(NSString *path, NSData *data) {
    if (!path.length) return @{ @"ok": @NO, @"stage": @"write", @"detail": @"no path" };
    int fd = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) {
        hlog(@"hd_write_file(%@) 打不开 errno=%d (%s)", path, errno, strerror(errno));
        return @{ @"ok": @NO, @"stage": @"open", @"detail": @(strerror(errno)), @"errnoValue": @(errno) };
    }
    const uint8_t *p = data.bytes;
    size_t left = data.length;
    while (left) {
        ssize_t w = write(fd, p, left);
        if (w <= 0) { int e = errno; close(fd);
            hlog(@"hd_write_file(%@) 写失败 errno=%d", path, e);
            return @{ @"ok": @NO, @"stage": @"write", @"detail": @(strerror(e)), @"errnoValue": @(e) }; }
        p += w; left -= (size_t)w;
    }
    fsync(fd);
    close(fd);
    chmod(path.fileSystemRepresentation, 0644);
    hlog(@"hd_write_file(%@) → %lu bytes 写入成功", path, (unsigned long)data.length);
    return okDict();
}

static NSDictionary *hd_file_flags_impl(NSString *path) {
    struct stat st;
    if (!path.length || stat(path.fileSystemRepresentation, &st) != 0)
        return @{ @"ok": @NO, @"stage": @"stat", @"detail": @(strerror(errno)) };
    BOOL locked = (st.st_flags & UF_IMMUTABLE) != 0;
    return @{ @"ok": @YES, @"stage": @"done", @"flags": @(st.st_flags), @"locked": @(locked) };
}

static NSDictionary *hd_set_file_locked_impl(NSString *path, BOOL locked) {
    struct stat st;
    if (!path.length || stat(path.fileSystemRepresentation, &st) != 0)
        return @{ @"ok": @NO, @"stage": @"stat", @"detail": @(strerror(errno)) };
    uint32_t flags = st.st_flags;
    if (locked) flags |= UF_IMMUTABLE; else flags &= ~UF_IMMUTABLE;
    if (chflags(path.fileSystemRepresentation, flags) != 0) {
        hlog(@"hd_set_file_locked(%@,%d) chflags 失败 errno=%d", path, locked, errno);
        return @{ @"ok": @NO, @"stage": @"chflags", @"detail": @(strerror(errno)), @"errnoValue": @(errno) };
    }
    hlog(@"hd_set_file_locked(%@) → %@", path, locked ? @"locked" : @"unlocked");
    return @{ @"ok": @YES, @"stage": @"done", @"locked": @(locked) };
}

// ── 符号解析：dlsym 找不到就翻主二进制的 LC_SYMTAB ──────────────────────────
static void *dsw_find_app_symbol(const char *name) {
    void *p = dlsym(RTLD_DEFAULT, name);
    if (p) return p;

    const struct mach_header_64 *mh = (const struct mach_header_64 *)_dyld_get_image_header(0);
    if (!mh) return NULL;
    intptr_t slide = _dyld_get_image_vmaddr_slide(0);
    const struct load_command *lc = (const void *)(mh + 1);
    const struct symtab_command *sym = NULL;
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        if (lc->cmd == LC_SYMTAB) { sym = (const void *)lc; break; }
        lc = (const void *)((const char *)lc + lc->cmdsize);
    }
    if (!sym) return NULL;
    const struct nlist_64 *nl = (const void *)((const char *)mh + sym->symoff);
    const char *str = (const char *)mh + sym->stroff;
    for (uint32_t i = 0; i < sym->nsyms; i++) {
        if (!(nl[i].n_type & N_SECT)) continue;
        if (nl[i].n_un.n_strx >= sym->strsize) continue;
        if (strcmp(str + nl[i].n_un.n_strx, name) != 0) continue;
        return (void *)((uintptr_t)(nl[i].n_value + (uint64_t)slide));
    }
    return NULL;
}

// ── 16 字节蹦床 ─────────────────────────────────────────────────────────────
#if defined(__aarch64__)
static BOOL dsw_patch_function(void *target, void *repl) {
    if (!target || !repl) return NO;
    vm_address_t page = (vm_address_t)((uintptr_t)target & ~(vm_page_size - 1));
    if (vm_protect(mach_task_self(), page, vm_page_size * 2, false,
                   VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) != KERN_SUCCESS) {
        hlog(@"vm_protect 失败（目标在 __TEXT，可能是 KTRR/签名页）");
        return NO;
    }
    uint32_t code[4];
    code[0] = 0x58000050;   // ldr x16, #8
    code[1] = 0xd61f0200;   // br  x16
    memcpy(&code[2], &repl, sizeof(void *));
    memcpy(target, code, sizeof(code));
    sys_icache_invalidate(target, sizeof(code));
    return YES;
}
#else
static BOOL dsw_patch_function(void *target, void *repl) { (void)target; (void)repl; return NO; }
#endif

typedef struct { const char *name; void *repl; void *orig; } hd_entry_t;

int dsw_hd_hook_enable(void) {
    if (gHDActive) return 1;
    hd_entry_t table[] = {
        { "hd_set_logger",        (void *)hd_set_logger_impl,        NULL },
        { "hd_connect",           (void *)hd_connect_impl,           NULL },
        { "hd_grant_path",        (void *)hd_grant_path_impl,        NULL },
        { "hd_read_file",         (void *)hd_read_file_impl,         NULL },
        { "hd_write_file",        (void *)hd_write_file_impl,        NULL },
        { "hd_file_flags",        (void *)hd_file_flags_impl,        NULL },
        { "hd_set_file_locked",   (void *)hd_set_file_locked_impl,   NULL },
    };
    int n = (int)(sizeof(table) / sizeof(table[0])), patched = 0;
    for (int i = 0; i < n; i++) {
        void *addr = dsw_find_app_symbol(table[i].name);
        if (!addr) { hlog(@"找不到 %s（App 里可能被内联/strip）", table[i].name); continue; }
        if (dsw_patch_function(addr, table[i].repl)) {
            patched++;
            hlog(@"接管 %-18s @0x%llx", table[i].name, (unsigned long long)(uintptr_t)addr);
        }
    }
    if (patched) gHDActive = 1;
    hlog(@"hotd0g 入口接管完成：%d/%d", patched, n);
    return patched;
}
