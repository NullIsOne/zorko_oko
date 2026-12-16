#!/bin/bash
# Build phase «Embed libfreenect» таргета ZorkoOko.
# Копирует libfreenect и libusb из Homebrew в ZorkoOko.app/Contents/Frameworks, переписывает пути
# на @rpath и подписывает их той же подписью, что и приложение. Так приложение в рантайме
# не зависит от Homebrew (для сборки Homebrew нужен: brew install libfreenect).
set -euo pipefail

BREW_PREFIX="${BREW_PREFIX:-/opt/homebrew}"
FREENECT="$BREW_PREFIX/opt/libfreenect/lib/libfreenect.0.dylib"
USB="$BREW_PREFIX/opt/libusb/lib/libusb-1.0.0.dylib"

APP="$TARGET_BUILD_DIR/$WRAPPER_NAME"
FRAMEWORKS="$APP/Contents/Frameworks"
EXE="$APP/Contents/MacOS/$EXECUTABLE_NAME"

for lib in "$FREENECT" "$USB"; do
  if [ ! -f "$lib" ]; then
    echo "error: нет $lib — поставьте: brew install libfreenect" >&2
    exit 1
  fi
done

mkdir -p "$FRAMEWORKS"
install -m 755 "$(realpath "$FREENECT")" "$FRAMEWORKS/libfreenect.0.dylib"
install -m 755 "$(realpath "$USB")" "$FRAMEWORKS/libusb-1.0.0.dylib"

codesign --remove-signature "$FRAMEWORKS/libfreenect.0.dylib" "$FRAMEWORKS/libusb-1.0.0.dylib" 2>/dev/null || true
install_name_tool -id "@rpath/libfreenect.0.dylib" "$FRAMEWORKS/libfreenect.0.dylib"
install_name_tool -id "@rpath/libusb-1.0.0.dylib" "$FRAMEWORKS/libusb-1.0.0.dylib"

# Ссылки на libusb внутри libfreenect (путь может быть через opt или Cellar).
otool -L "$FRAMEWORKS/libfreenect.0.dylib" | awk '/libusb-1.0/ {print $1}' | while read -r ref; do
  install_name_tool -change "$ref" "@rpath/libusb-1.0.0.dylib" "$FRAMEWORKS/libfreenect.0.dylib"
done
# Ссылки на libfreenect в самом приложении (и в *.debug.dylib, если ENABLE_DEBUG_DYLIB включат).
for bin in "$EXE" "$APP"/Contents/MacOS/*.dylib; do
  [ -f "$bin" ] || continue
  otool -L "$bin" | awk '/libfreenect/ {print $1}' | while read -r ref; do
    install_name_tool -change "$ref" "@rpath/libfreenect.0.dylib" "$bin"
  done
done

IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:--}"
[ -z "$IDENTITY" ] && IDENTITY="-"
for lib in "$FRAMEWORKS/libusb-1.0.0.dylib" "$FRAMEWORKS/libfreenect.0.dylib"; do
  codesign --force --timestamp=none --sign "$IDENTITY" "$lib"
done
