#!/data/data/com.termux/files/usr/bin/bash
#
# listen log - show what the recorder is doing.
#
set -u

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$SCRIPT_DIR/config.sh"

QUEUE_DIR="$DATA_DIR/queue"
STATE_DIR="$DATA_DIR/state"
PID_FILE="$STATE_DIR/listen.pid"
LOG_FILE="$DATA_DIR/listen.log"

day=$(date +%F)
pid=""
[ -f "$PID_FILE" ] && pid=$(cat "$PID_FILE" 2>/dev/null)

running=no
if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null &&
  tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null | grep -q 'listen\.sh'; then
  running=yes
fi

get_count() {
  local f="$STATE_DIR/$day.$1"
  if [ -f "$f" ]; then cat "$f" 2>/dev/null; else echo 0; fi
}

queue=0
for f in "$QUEUE_DIR"/*.meta; do
  [ -e "$f" ] && queue=$((queue + 1))
done

human_time() {
  local s=$1
  if [ "$s" -ge 3600 ]; then
    printf '%dh %02dm' $((s / 3600)) $(((s % 3600) / 60))
  elif [ "$s" -ge 60 ]; then
    printf '%dm' $((s / 60))
  else
    printf '%ds' "$s"
  fi
}

used=$(get_count requests)
left=$((MAX_REQUESTS_PER_DAY - used))
[ "$left" -lt 0 ] && left=0
audio_used=$(get_count audio_seconds)
audio_left=$((MAX_AUDIO_SECONDS_PER_DAY - audio_used))
[ "$audio_left" -lt 0 ] && audio_left=0

echo "listen log status"
echo

if [ "$running" = "yes" ]; then
  started=$(cat "$STATE_DIR/started_at" 2>/dev/null || echo "")
  case "$started" in
    '' | *[!0-9]*) uptime="unknown" ;;
    *) uptime=$(human_time $(($(date +%s) - started))) ;;
  esac
  printf '  %-16s %s\n' "state:" "running (pid $pid)"
  printf '  %-16s %s\n' "running for:" "$uptime"
else
  printf '  %-16s %s\n' "state:" "not running"
fi

if [ "$running" = "yes" ] && termux-microphone-record -i 2>/dev/null |
  tr -d ' \n' | grep -q '"isRecording":true'; then
  printf '  %-16s %s\n' "microphone:" "recording now"
else
  printf '  %-16s %s\n' "microphone:" "idle"
fi

if [ "$audio_used" -ge "$MAX_AUDIO_SECONDS_PER_DAY" ]; then
  printf '  %-16s %s\n' "recording:" "paused until midnight (audio budget full)"
fi

printf '  %-16s %s\n' "chunks today:" \
  "$(get_count recorded) recorded, $(get_count skipped) skipped as silence"
printf '  %-16s %s\n' "transcribed:" "$(get_count transcribed) chunks"
printf '  %-16s %s\n' "requests left:" "$left of $MAX_REQUESTS_PER_DAY today"
printf '  %-16s %s\n' "audio left:" \
  "$(human_time "$audio_left") of $(human_time "$MAX_AUDIO_SECONDS_PER_DAY") today"
printf '  %-16s %s\n' "queue:" "$queue chunk(s) waiting to transcribe"

done_file="$STATE_DIR/digest-$day.done"
if [ -f "$done_file" ]; then
  printf '  %-16s %s\n' "digest:" "sent $(cat "$done_file" 2>/dev/null)"
else
  printf '  %-16s %s\n' "digest:" "not sent yet (set for $DIGEST_TIME)"
fi

if [ -f "$STATE_DIR/last_error" ]; then
  printf '  %-16s %s\n' "last error:" "$(cat "$STATE_DIR/last_error" 2>/dev/null)"
else
  printf '  %-16s %s\n' "last error:" "none"
fi

printf '  %-16s %s\n' "log file:" "$LOG_FILE"
