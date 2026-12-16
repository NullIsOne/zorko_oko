#!/bin/bash
# Build phase «Embed Zorko Camera» таргета ZorkoOko.
# Своё расширение камеры встраивается только в сборке с ZORKO_OUTPUT = extension
# (Config/Local.xcconfig, схема «ZorkoOko + Zorko Camera»): его подпись требует capability
# System Extension, которой нет у бесплатного Personal Team. По умолчанию (ZORKO_OUTPUT = obs)
# приложение выводит кадры в OBS Virtual Camera и ничего не встраивает.
set -euo pipefail

if [ "${ZORKO_OUTPUT:-obs}" != "extension" ]; then
  echo "ZORKO_OUTPUT=${ZORKO_OUTPUT:-obs}: расширение не встраиваем"
  exit 0
fi

EXT="$BUILT_PRODUCTS_DIR/io.github.nullisone.zorkooko.camera.systemextension"
DEST="$TARGET_BUILD_DIR/$WRAPPER_NAME/Contents/Library/SystemExtensions"
if [ ! -d "$EXT" ]; then
  echo "error: нет $EXT — собирайте схемой «ZorkoOko + Zorko Camera»" >&2
  exit 1
fi
mkdir -p "$DEST"
rm -rf "$DEST/$(basename "$EXT")"
ditto "$EXT" "$DEST/$(basename "$EXT")"
