#!/bin/bash
# 编译 darksword 注入 dylib（arm64e / arm64）
set -euo pipefail
ARCH="${ARCH:-arm64e}"
SDK="${SDK:-/opt/theos/sdks/iPhoneOS16.5.sdk}"
CC_BIN="${CC:-/opt/theos/toolchain/linux/iphone/bin/clang-11}"
LDID="${LDID:-/opt/theos/toolchain/linux/iphone/bin/ldid}"
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/src"
OUT="$HERE/dist"
mkdir -p "$OUT"

SRCS=(
  darksword.m offsets.m utils.m persistence.m SKKernelcache.m SKStorage.m SKLog.m
  pe/sbx.m pe/vfs.m pe/apfs.m
  TaskRop/thread.m TaskRop/vm.m TaskRop/pac.m TaskRop/exc.m TaskRop/findcachedataoff.m TaskRop/RemoteCall.m
  dsw/DSWPanel.m dsw/DSWEntry.m
)

TMP=$(mktemp -d); OBJS=()
for s in "${SRCS[@]}"; do
  o="$TMP/$(echo "$s" | tr '/.' '__').o"
  "$CC_BIN" -target "$ARCH-apple-ios15.0" -isysroot "$SDK" -miphoneos-version-min=15.0 \
    -fobjc-arc -fmodules -O2 -Wno-everything \
    -I"$SRC" -I"$SRC/headers" -I"$SRC/xpc" -I"$SRC/pe" -I"$SRC/TaskRop" -I"$SRC/dsw" -I"$SRC/compat" \
    -c "$SRC/$s" -o "$o"
  /usr/bin/env python3 /root/AppDump/stamp_ptrauth_abi.py "$o" >/dev/null || true
  OBJS+=("$o")
done

"$CC_BIN" -target "$ARCH-apple-ios15.0" -isysroot "$SDK" -miphoneos-version-min=15.0 \
  -dynamiclib -install_name @executable_path/Frameworks/DarkSword.dylib \
  "${OBJS[@]}" \
  -framework Foundation -framework UIKit \
  -L"$SRC/lib" -lxpf -lgrabkernel2 -lz \
  -Wl,-rpath,@executable_path/Frameworks -B/opt/theos/toolchain/linux/iphone/bin \
  -o "$OUT/DarkSword-$ARCH.dylib"

/usr/bin/env python3 /root/AppDump/stamp_ptrauth_abi.py "$OUT/DarkSword-$ARCH.dylib" >/dev/null || true
"$LDID" -S "$OUT/DarkSword-$ARCH.dylib" 2>/dev/null || true
rm -rf "$TMP"
file "$OUT/DarkSword-$ARCH.dylib" | cut -c1-120
ls -la "$OUT/DarkSword-$ARCH.dylib"
