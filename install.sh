#!/data/data/com.termux/files/usr/bin/bash
#
# listen log - prepare the folders and the Termux:Boot script.
# Run this once after you clone the repo.
#
set -u

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$SCRIPT_DIR/config.sh"

mkdir -p "$DATA_DIR" "$DATA_DIR/queue" "$DATA_DIR/tmp" "$DATA_DIR/failed" "$DATA_DIR/state" "$DATA_DIR/tgqueue"
chmod +x "$SCRIPT_DIR/listen.sh" "$SCRIPT_DIR/status.sh" "$SCRIPT_DIR/keys.sh" 2>/dev/null

BOOT_DIR="$HOME/.termux/boot"
mkdir -p "$BOOT_DIR"
sed "s|@SCRIPT_DIR@|$SCRIPT_DIR|g" "$SCRIPT_DIR/boot/start-listen.sh" \
  > "$BOOT_DIR/start-listen.sh"
chmod +x "$BOOT_DIR/start-listen.sh"

echo "Data folder:  $DATA_DIR"
echo "Boot script:  $BOOT_DIR/start-listen.sh"
echo "It starts:    $SCRIPT_DIR/listen.sh"
echo

missing=0
for c in curl jq ffmpeg termux-microphone-record; do
  if ! command -v "$c" >/dev/null 2>&1; then
    echo "Missing command: $c"
    missing=1
  fi
done
if [ "$missing" = "1" ]; then
  echo "Run: pkg install termux-api ffmpeg jq curl"
fi

echo "If the boot script does nothing after a reboot:"
echo "  - install the Termux:Boot app from F-Droid"
echo "  - open Termux:Boot once"
echo "  - set Termux to Unrestricted battery use"
