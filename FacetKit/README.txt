FacetKit — darksword 沙盒逃逸注入插件
=====================================

文件
----
DarkSword-arm64e.dylib     注入用（Facet 由 Xcode 编出，是 arm64e 分片）
DarkSword-arm64.dylib      arm64 App 用（备用）
Frameworks/libxpf.dylib        偏移解析（必须和 dylib 一起进 App）
Frameworks/libgrabkernel2.dylib 内核缓存下载（必须）

注入方法（用你自己的注入/签名工具）
------------------------------------
1. 把 DarkSword-arm64e.dylib 注入到 Facet.app 的可执行文件
   （作为 LC_LOAD_DYLIB / @executable_path/Frameworks/DarkSword.dylib）；
2. 把 Frameworks/ 里的两个 dylib 一起放进 Facet.app/Frameworks/；
3. 三个 Mach-O 都要用同一套证书重签（ldid -S 或你的工具默认即可）。

使用流程
--------
1. 打开 Facet ---> 会自动弹出「内核权限（沙盒逃逸）」面板；
2. 面板顶部显示：内核缓存 / 内核读写 / 沙盒逃逸 三个状态；
3. 先点「1. 获取内核缓存」：
   - 自动识别机型 + 版本，从 ipsw.me 下载对应 kernelcache（约 18MB）；
   - 下载并校验通过前，「运行利用链」是灰的、点不动 —— 没有缓存跑链会 panic；
   - 缓存落在 Facet 的 Documents/kernelcache。
4. 再点「2. 运行利用链」：
   - offsets_init() ---> ds_run()（darksword ICMPv6 链，拿到内核读写）；
   - sbx_escape(自身 proc) ---> vfs_init()（沙盒逃逸 + VFS）；
   - 成功后日志出现「全盘沙盒权限已获得」，面板自动隐藏。
5. 之后 Facet 自己的文件读写就不再需要 hotd0g 的 bookmark/XPC 那条路，
   因为进程的 sandbox label 已经被放宽到全盘。

注意
----
- 面板上「运行利用链」在以下情况会拒绝执行：没有内核缓存 / 已经跑过链。
- 崩溃或重启后需要重新点一次（内核状态不会保留）。
- 面板右上「关闭」只隐藏界面，不影响已经建立的内核读写。
- 日志前缀 [dsw]，可用 Xcode/Console 或 Facet 自带日志页查看。
