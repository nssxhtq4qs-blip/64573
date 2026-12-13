//
//  DSWFileShim.h —— 把 Facet 的文件访问从它自己的漏洞链上摘下来
//
//  Facet 的所有写入都先过 hotd0g shim：
//      hd_connect → XPC 连 com.apple.siri.VoiceShortcuts.xpc
//      hd_grant_path → bookmark / sandbox extension
//      hd_write_file → 才真正 open/write
//  前两步就是它原来的"漏洞链"。这里在 **Mach/XPC 这一层**把它们劫持：
//  连服务返回一个哑连接、发送消息直接返回 {ok:true}，于是 shim 认为授权成功，
//  后面的 open/write 由已经逃逸过沙盒的本进程直接完成。
//
#ifndef DSW_FILESHIM_H
#define DSW_FILESHIM_H

/// 启用旁路（沙盒逃逸成功后调用）。返回成功打补丁的符号数。
int  dsw_file_shim_enable(void);
/// 是否已启用
int  dsw_file_shim_active(void);

#endif
