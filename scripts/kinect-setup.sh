#!/bin/bash
# Zorko Oko — Kinect support: checks and installs what a Mac needs to use a Kinect for Xbox 360.
#
#   scripts/kinect-setup.sh            same as --check
#   scripts/kinect-setup.sh --check    diagnostics only, changes nothing
#   scripts/kinect-setup.sh --install  installs what is missing (libfreenect, audio firmware)
#   add --json for machine-readable output (one JSON object, used by the app later)
#   add --no-test to skip the live camera test
#
# Safe to run again: nothing is downloaded or installed twice.

set -u

MODE=check
JSON=0
LIVE_TEST=1
for arg in "$@"; do
  case "$arg" in
    --check) MODE=check ;;
    --install) MODE=install ;;
    --json) JSON=1 ;;
    --no-test) LIVE_TEST=0 ;;
    -h|--help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

LIBFREENECT_TAG=v0.7.5
FW_DIR="$HOME/.libfreenect"
FW_FILE="$FW_DIR/audios.bin"
# audios.bin extracted by libfreenect's fwfetcher.py from the Xbox 360 system update.
FW_SHA256=3c7eaea16a4eb0c4b8afe3a82c01fb33c78fb6376e3dbd4fe34da6a0a7dfb3d8

RESULTS=()   # lines: id|status|message|hint   status: ok, warn, fail
FAILED=0

add() { # id status message [hint]
  RESULTS+=("$1|$2|$3|${4:-}")
  [ "$2" = fail ] && FAILED=1
  if [ "$JSON" = 0 ]; then
    case "$2" in ok) mark="✅" ;; warn) mark="⚠️ " ;; *) mark="❌" ;; esac
    printf '%s %-10s %s\n' "$mark" "$1" "$3"
    [ -n "${4:-}" ] && printf '              → %s\n' "$4"
  fi
  return 0
}

json_escape() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'; }

print_json() {
  printf '{"mode":"%s","ok":%s,"checks":[' "$MODE" "$([ "$FAILED" = 0 ] && echo true || echo false)"
  local first=1 line id status msg hint
  for line in "${RESULTS[@]}"; do
    IFS='|' read -r id status msg hint <<< "$line"
    [ $first = 1 ] || printf ','
    first=0
    printf '{"id":"%s","status":"%s","message":"%s","hint":"%s"}' \
      "$id" "$status" "$(json_escape "$msg")" "$(json_escape "$hint")"
  done
  printf ']}\n'
}

# 1. Mac
ARCH=$(uname -m)
MACOS=$(sw_vers -productVersion)
if [ "$ARCH" = arm64 ]; then
  add mac ok "Apple Silicon, macOS $MACOS"
else
  add mac warn "Intel Mac ($ARCH), macOS $MACOS" "Zorko Oko is tested on Apple Silicon only"
fi

# 2. Homebrew
BREW=$(command -v brew || true)
[ -z "$BREW" ] && [ -x /opt/homebrew/bin/brew ] && BREW=/opt/homebrew/bin/brew
if [ -n "$BREW" ]; then
  add homebrew ok "$($BREW --version 2>/dev/null | head -1)"
else
  add homebrew fail "Homebrew not found" "Install it from https://brew.sh, then run this script again"
fi

# 3. libfreenect
FREENECT_BIN=""
if [ -n "$BREW" ]; then
  if ! $BREW list --versions libfreenect >/dev/null 2>&1 && [ "$MODE" = install ]; then
    HOMEBREW_NO_AUTO_UPDATE=1 $BREW install libfreenect >/dev/null 2>&1
  fi
  VER=$($BREW list --versions libfreenect 2>/dev/null)
  if [ -n "$VER" ]; then
    FREENECT_BIN="$($BREW --prefix libfreenect)/bin"
    add libfreenect ok "$VER"
  else
    add libfreenect fail "libfreenect is not installed" "Run: scripts/kinect-setup.sh --install"
  fi
fi

# 4. Kinect on USB
USB=$(ioreg -p IOUSB -l -w0 2>/dev/null)
has_pid() { printf '%s' "$USB" | grep -q "\"idProduct\" = $1\$"; }
# Vendor 0x045e (1118). Camera 0x02ae (686), K4W camera 0x02bf (703),
# audio 0x02ad (685), motor 0x02b0 (688), 1473/K4W hub 0x02c2 (706).
KINECT=""
if printf '%s' "$USB" | grep -q '"idVendor" = 1118'; then
  if has_pid 703; then KINECT="Kinect for Windows"
  elif has_pid 686 && has_pid 688; then KINECT="Kinect for Xbox 360 (1414)"
  elif has_pid 686; then KINECT="Kinect for Xbox 360 (1473)"
  fi
fi
if [ -n "$KINECT" ]; then
  if has_pid 685; then
    add kinect ok "$KINECT: camera and audio found"
  else
    add kinect warn "$KINECT: camera found, audio part missing" "Reconnect the Kinect power adapter"
  fi
else
  add kinect fail "No Kinect found on USB" "Check the 12 V power adapter and the USB cable"
fi

# 5. Something else holding the Kinect (Chrome opens every USB device)
if [ -n "$KINECT" ]; then
  HOLDERS=$(ioreg -w0 -r -n 'Xbox NUI Camera' 2>/dev/null; ioreg -w0 -r -c IOUSBHostDevice 2>/dev/null | grep -A3 'Xbox Kinect Audio')
  HOLDERS=$(printf '%s\n' "$HOLDERS" | grep 'AppleUSBHostDeviceUserClient' | sed -E 's/^[ |]*\+-o (.*)  <class.*/\1/' | sort -u | tr '\n' ',' | sed 's/,$//')
  if [ -z "$HOLDERS" ]; then
    add usb_busy ok "No other app holds the Kinect"
  elif printf '%s' "$HOLDERS" | grep -q 'Google Chrome'; then
    add usb_busy warn "Google Chrome holds the Kinect open ($HOLDERS)" \
      "Everything works, but capture may need a few retries; close Chrome if the Kinect does not start"
  else
    add usb_busy warn "Held open by: $HOLDERS" "Close these apps if the Kinect does not start"
  fi
fi

# 6. Audio firmware (needed for microphones, and for the tilt motor and LED on 1473 / Kinect for Windows)
fw_ok() { [ -f "$FW_FILE" ] && [ "$(shasum -a 256 "$FW_FILE" | cut -d' ' -f1)" = "$FW_SHA256" ]; }
if ! fw_ok && [ "$MODE" = install ]; then
  TMP=$(mktemp -d)
  if curl -fsSL --max-time 60 -o "$TMP/fwfetcher.py" \
       "https://raw.githubusercontent.com/OpenKinect/libfreenect/$LIBFREENECT_TAG/src/fwfetcher.py" \
     && (cd "$TMP" && python3 -I fwfetcher.py >"$TMP/fwfetcher.log" 2>&1); then
    mkdir -p "$FW_DIR" && cp "$TMP/audios.bin" "$FW_FILE"
  fi
  rm -rf "$TMP"
fi
if fw_ok; then
  add firmware ok "audios.bin in $FW_DIR"
elif [ -f "$FW_FILE" ]; then
  add firmware fail "audios.bin has an unexpected checksum" "Delete $FW_FILE and run --install"
else
  add firmware warn "Audio firmware not downloaded" \
    "Run --install: it downloads the Xbox 360 update from xbox.com and extracts audios.bin"
fi

# 7. Live camera test: a few seconds of frames, with retries (the first start after a crash often fails).
# Uses tools/kgrab, which opens only the camera: freenect-camtest also grabs the audio part,
# and fails when another app (Chrome) holds it.
ROOT=$(cd "$(dirname "$0")/.." && pwd)
KGRAB="$ROOT/tools/kgrab/kgrab"
if [ "$LIVE_TEST" = 1 ] && [ -n "$KINECT" ] && [ -n "$FREENECT_BIN" ]; then
  if [ ! -x "$KGRAB" ] || [ "$ROOT/tools/kgrab/kgrab.c" -nt "$KGRAB" ]; then
    PKG_CONFIG_PATH="$($BREW --prefix libfreenect)/lib/pkgconfig" \
      clang -O2 -o "$KGRAB" "$ROOT/tools/kgrab/kgrab.c" \
      $(PKG_CONFIG_PATH="$($BREW --prefix libfreenect)/lib/pkgconfig" pkg-config --cflags --libs libfreenect 2>/dev/null) \
      >/dev/null 2>&1
  fi
  if [ ! -x "$KGRAB" ]; then
    add camera fail "Could not build tools/kgrab for the camera test" "Install Xcode Command Line Tools: xcode-select --install"
  else
    TMP=$(mktemp -d)
    best_v=0; best_d=0
    for try in 1 2 3 4; do
      "$KGRAB" rgb mm 3 "$TMP" >/dev/null 2>&1
      v=$(sed -n 's/^video=.* frames=\([0-9]*\).*/\1/p' "$TMP/stats.txt" 2>/dev/null); v=${v:-0}
      d=$(sed -n 's/^depth=.* frames=\([0-9]*\).*/\1/p' "$TMP/stats.txt" 2>/dev/null); d=${d:-0}
      [ "$v" -gt "$best_v" ] && best_v=$v
      [ "$d" -gt "$best_d" ] && best_d=$d
      [ "$v" -gt 60 ] && [ "$d" -gt 60 ] && break
    done
    rm -rf "$TMP"
    if [ "$best_v" -gt 60 ] && [ "$best_d" -gt 60 ]; then
      add camera ok "Color and depth frames arrive (attempt $try, $best_v color / $best_d depth in 3 s)"
    else
      add camera fail "Kinect camera does not stream ($best_v color / $best_d depth frames)" \
        "Unplug the Kinect power adapter for 5 seconds and try again"
    fi
  fi
fi

[ "$JSON" = 1 ] && print_json
exit $FAILED
