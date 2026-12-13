#!/bin/bash
# macOS / GitHub Actions 版：用 Xcode 自带 clang + ld64 编 arm64e dylib。
# Xcode 的 arm64e 是 Apple 自己的 ABI v2 实现，不需要 ABI 打标/链格式转换/ObjC authify。
set -euo pipefail
ARCH="${ARCH:-arm64e}"
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/src"
OUT="$HERE/dist"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
CLANG="$(xcrun --sdk iphoneos -f clang)"
LDID="${LDID:-$(command -v ldid || echo /usr/local/bin/ldid)}"
mkdir -p "$OUT"

SRCS=(darksword.m offsets.m utils.m persistence.m SKKernelcache.m SKStorage.m SKLog.m
      pe/sbx.m pe/vfs.m pe/apfs.m
      TaskRop/thread.m TaskRop/vm.m TaskRop/pac.m TaskRop/exc.m
      TaskRop/findcachedataoff.m TaskRop/RemoteCall.m
      dsw/DSWPanel.m dsw/DSWEntry.m dsw/DSWFileShim.m)

TMP=$(mktemp -d); OBJS=()
for s in "${SRCS[@]}"; do
  o="$TMP/$(echo "$s" | tr '/.' '__').o"
  "$CLANG" -target "$ARCH-apple-ios15.0" -isysroot "$SDK" -miphoneos-version-min=15.0 \
    -fobjc-arc -fmodules -O2 -Wno-everything \
    -I"$SRC" -I"$SRC/headers" -I"$SRC/xpc" -I"$SRC/pe" -I"$SRC/TaskRop" -I"$SRC/dsw" \
    -c "$SRC/$s" -o "$o"
  OBJS+=("$o")
done

"$CLANG" -target "$ARCH-apple-ios15.0" -isysroot "$SDK" -miphoneos-version-min=15.0 \
  -dynamiclib -install_name @executable_path/Frameworks/DarkSword.dylib \
  "${OBJS[@]}" -framework Foundation -framework UIKit \
  -L"$SRC/lib" -lxpf -lgrabkernel2 -lz \
  -Wl,-rpath,@executable_path/Frameworks \
  -o "$OUT/DarkSword-$ARCH.dylib"

[ -x "$LDID" ] && "$LDID" -S "$OUT/DarkSword-$ARCH.dylib" || echo "ldid not found, skipping signature"

rm -rf "$TMP"
file "$OUT/DarkSword-$ARCH.dylib"
ls -la "$OUT/DarkSword-$ARCH.dylib"
