#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach/vm_map.h>
#include <string.h>
#include <dlfcn.h>
#include <dispatch/dispatch.h>
// 不引 xpc/xpc.h：本工程 -I 里的那份是兼容垫片（只有类型定义没有原型），
// 这里直接按签名声明用到的几个 C 入口即可。
// 全部通过 dlsym 拿真实入口，避免和 -I 里的 xpc 兼容垫片头声明冲突
static void *(*p_xpc_connection_create)(const char *, dispatch_queue_t);
static void *(*p_xpc_dictionary_create)(const void *, const void *, size_t);
static void  (*p_xpc_dict_set_bool)(void *, const char *, _Bool);
static void  (*p_xpc_dict_set_string)(void *, const char *, const char *);
static void  (*p_xpc_dict_set_uint64)(void *, const char *, uint64_t);
static void dsw_resolve_xpc(void) {
    if (p_xpc_connection_create) return;
    p_xpc_connection_create   = dlsym(RTLD_DEFAULT, "xpc_connection_create");
    p_xpc_dictionary_create   = dlsym(RTLD_DEFAULT, "xpc_dictionary_create");
    p_xpc_dict_set_bool       = dlsym(RTLD_DEFAULT, "xpc_dictionary_set_bool");
    p_xpc_dict_set_string     = dlsym(RTLD_DEFAULT, "xpc_dictionary_set_string");
    p_xpc_dict_set_uint64     = dlsym(RTLD_DEFAULT, "xpc_dictionary_set_uint64");
}
#include "DSWFileShim.h"

static volatile int gBypass = 0;
static volatile int gHooked = 0;

static void shimlog(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSLog(@"[dsw-shim] %@", s);
    extern void dsw_panel_log(NSString *line);   // DSWPanel 提供
    dsw_panel_log([@"[shim] " stringByAppendingString:s]);
}

// ── 真函数地址 ───────────────────────────────────────────────────────────────
static void *real_create_mach_service = NULL;
static void *(*orig_send_sync)(void *, void *) = NULL;
static int64_t (*orig_ext_consume)(const char *) = NULL;

// ── 劫持实现 ─────────────────────────────────────────────────────────────────
static void *dsw_create_mach_service(const char *name, dispatch_queue_t q, uint64_t flags) {
    if (gBypass) {
        shimlog(@"拦截 xpc_connection_create_mach_service(%s)", name ?: "?");
        static void *dummy = NULL;
        if (!dummy && p_xpc_connection_create) dummy = p_xpc_connection_create(NULL, NULL);
        return dummy;
    }
    typedef void *(*fn_t)(const char *, dispatch_queue_t, uint64_t);
    return ((fn_t)real_create_mach_service)(name, q, flags);
}

static void *dsw_send_sync(void *conn, void *msg) {
    if (gBypass) {
        // 伪装成功回复：shim 只看 ok（其余字段给安全默认值）
        dsw_resolve_xpc();
        void *r = p_xpc_dictionary_create ? p_xpc_dictionary_create(NULL, NULL, 0) : NULL;
        if (r) {
            p_xpc_dict_set_bool(r, "ok", 1);
            p_xpc_dict_set_string(r, "stage", "done");
            p_xpc_dict_set_string(r, "detail", "");
            p_xpc_dict_set_string(r, "path", "/");
            p_xpc_dict_set_uint64(r, "errnoValue", 0);
            p_xpc_dict_set_uint64(r, "flags", 0);
            p_xpc_dict_set_bool(r, "locked", 0);
        }
        shimlog(@"拦截 xpc send_with_reply_sync → 返回 ok");
        return r;
    }
    return orig_send_sync(conn, msg);
}

// sandbox_extension_consume 返回正数即视为拿到授权；逃逸后本来也不需要它
static int64_t dsw_ext_consume(const char *token) {
    if (gBypass) { shimlog(@"拦截 sandbox_extension_consume → 假装成功"); return 1; }
    return orig_ext_consume ? orig_ext_consume(token) : -1;
}

// ── GOT 补丁 ─────────────────────────────────────────────────────────────────
// 链式修复的二进制没有经典 bind 表，fishhook 那种做法无效；但运行期 GOT 槽里
// 已经是被 dyld 解析好的真实函数地址，所以"按值匹配再改写"最稳。
// arm64e 上导入的函数指针在 __AUTH_CONST/__auth_got 里是带签名的，写回时必须
// 用同样的 key/address-diversity 重新签名。
#include <ptrauth.h>

static int dsw_patch_slot(void *slot, void *repl) {
    void *cur = *(void **)slot;
    void *stripped = ptrauth_strip(cur, ptrauth_key_asia);
    uintptr_t addr = (uintptr_t)slot;
    vm_address_t page = (vm_address_t)(addr & ~(vm_page_size - 1));
    kern_return_t kr = vm_protect(mach_task_self(), page, vm_page_size, false,
                                  VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (kr != KERN_SUCCESS) return 0;
    *(void **)slot = ptrauth_sign_unauthenticated(repl, ptrauth_key_asia, addr);
    if (stripped == 0) return 0;   // 空槽也要写（有的符号首次使用才绑定）
    return 1;
}

static int dsw_hook_symbol(const char *name, void *repl, void **outOrig) {
    void *real = dlsym(RTLD_DEFAULT, name);
    if (!real) { shimlog(@"找不到符号 %s", name); return 0; }
    if (outOrig) *outOrig = real;

    int patched = 0;
    uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const struct mach_header_64 *mh = (const struct mach_header_64 *)_dyld_get_image_header(i);
        if (!mh || mh->magic != MH_MAGIC_64) continue;
        intptr_t slide = _dyld_get_image_vmaddr_slide(i);
        const struct load_command *lc = (const void *)(mh + 1);
        for (uint32_t c = 0; c < mh->ncmds; c++) {
            if (lc->cmd != LC_SEGMENT_64) { lc = (const void *)((const char *)lc + lc->cmdsize); continue; }
            const struct segment_command_64 *seg = (const void *)lc;
            const struct section_64 *sec = (const void *)(seg + 1);
            for (uint32_t s = 0; s < seg->nsects; s++, sec++) {
                const char *sectname = sec->sectname;
                int isPtr = strncmp(sectname, "__got", 5) == 0 ||
                            strncmp(sectname, "__auth_got", 10) == 0 ||
                            strncmp(sectname, "__la_symbol_ptr", 15) == 0 ||
                            strncmp(sectname, "__auth_ptr", 10) == 0;
                if (!isPtr || sec->size < 8) continue;
                void **slots = (void **)((uintptr_t)((const char *)mh + sec->offset) + slide);
                size_t cnt = sec->size / sizeof(void *);
                for (size_t k = 0; k < cnt; k++) {
                    void *cur = slots[k];
                    if (!cur) continue;
                    void *stripped = ptrauth_strip(cur, ptrauth_key_asia);
                    if (stripped != real) continue;
                    patched += dsw_patch_slot(&slots[k], repl);
                }
            }
            lc = (const void *)((const char *)lc + lc->cmdsize);
        }
    }
    shimlog(@"hook %-40s → 补丁 %d 处", name, patched);
    return patched;
}

extern void dsw_xpc_proxy_enable(void);
extern int  dsw_hd_hook_enable(void);

int dsw_file_shim_enable(void) {
    if (gHooked) { gBypass = 1; return gHooked; }
    dsw_resolve_xpc();
    dsw_xpc_proxy_enable();   // ObjC 层：假代理 + bookmark 兜底
    int hd = dsw_hd_hook_enable();   // 代码层：整体接管 hd_*（彻底不走它的链）
    shimlog(@"hotd0g 入口接管 %d 处", hd);
    void *o = NULL;
    gHooked += dsw_hook_symbol("xpc_connection_create_mach_service", (void *)dsw_create_mach_service, &real_create_mach_service);
    gHooked += dsw_hook_symbol("xpc_connection_send_message_with_reply_sync", (void *)dsw_send_sync, (void **)&orig_send_sync);
    gHooked += dsw_hook_symbol("sandbox_extension_consume", (void *)dsw_ext_consume, (void **)&orig_ext_consume);
    gBypass = 1;
    shimlog(@"旁路已启用（共 %d 处补丁）", gHooked);
    return gHooked;
}

int dsw_file_shim_active(void) { return gBypass; }
