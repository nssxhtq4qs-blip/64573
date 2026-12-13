//
//  FacetKernel.h —— 用 darksword 取代 Facet 原本的 hotd0g 漏洞链
//
//  原来 Facet 的每个工具都先过 hotd0g：连 com.apple.siri.VoiceShortcuts.xpc、
//  造 bookmark、拿 sandbox extension，然后才 open/write。那套依赖设备上存在
//  iCloud Drive 目录等外部条件，而且本身就是漏洞利用。
//
//  这里改成：darksword 拿内核读写 → 链内完成沙盒逃逸 → 之后所有文件操作直接
//  POSIX 读写。hotd0g 的 XPC/bookmark 一条都不会执行。
//
#ifndef FACET_KERNEL_H
#define FACET_KERNEL_H

#import <Foundation/Foundation.h>

/// 内核读写 + 沙盒逃逸是否就绪
BOOL FacetKernelReady(void);

/// 跑一次链（内部有内核缓存门禁：没有 kernelcache 直接拒绝，不会 panic）。
/// 阻塞；在后台队列调用。返回 YES 表示逃逸成功。
BOOL FacetKernelPrepare(void);

/// 内核缓存状态
BOOL FacetKernelHasKernelcache(void);
/// 下载内核缓存（阻塞，后台队列）
BOOL FacetKernelFetchKernelcache(void);

/// 保活：防止退到后台被挂起/被杀（链的 socket 被拆会重启 SpringBoard）
void FacetKernelKeepAliveStart(void);
void FacetKernelKeepAliveStop(void);

/// 安装前后台钩子：进后台把 icmp6filt 写回、回前台恢复（防后台 panic）
void FacetKernelInstallLifecycle(void);

/// 弹出内核面板（首次进入时调用；未就绪则要求先跑链）
void FacetKernelShowPanelIfNeeded(void);

/// 直接文件访问（沙盒已逃逸后用）
NSData * _Nullable FacetKernelReadFile(NSString *path, int *outErrno);
BOOL FacetKernelWriteFile(NSString *path, NSData *data, int *outErrno);
BOOL FacetKernelFileFlags(NSString *path, uint32_t *outFlags, BOOL *outLocked);
BOOL FacetKernelSetFileLocked(NSString *path, BOOL locked, int *outErrno);

#endif /* FACET_KERNEL_H */
