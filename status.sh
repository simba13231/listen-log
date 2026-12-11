#!/data/data/com.termux/files/usr/bin/bash
#
# listen log - show what the recorder is doing.
#
set -u

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$SCRIPT_DIR/config.sh"

QUEUE_DIR="$DATA_DIR/queue"
TG_QUEUE_DIR="$DATA_DIR/tgqueue"
FAILED_DIR="$DATA_DIR/failed"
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
queue_bytes=0
for f in "$QUEUE_DIR"/*.meta; do
  [ -e "$f" ] && queue=$((queue + 1))
done
for f in "$QUEUE_DIR"/*.m4a; do
  [ -e "$f" ] || continue
  size=$(wc -c < "$f" 2>/dev/null || echo 0)
  queue_bytes=$((queue_bytes + size))
done

pending=0
for f in "$TG_QUEUE_DIR"/*.txt; do
  [ -e "$f" ] && pending=$((pending + 1))
done

failed=0
for f in "$FAILED_DIR"/*.reason; do
  [ -e "$f" ] && failed=$((failed + 1))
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

human_bytes() {
  awk -v b="$1" 'BEGIN {
    if (b >= 1000000000) printf "%.1f GB", b / 1000000000
    else if (b >= 1000000) printf "%.1f MB", b / 1000000
    else printf "%.0f KB", b / 1000
  }'
}

wifi_text() {
  local info=""
  if [ "${ALLOW_CELLULAR:-0}" = "1" ]; then
    echo "mobile data allowed (ALLOW_CELLULAR=1)"
    return 0
  fi
  if command -v termux-wifi-connectioninfo >/dev/null 2>&1; then
    if command -v timeout >/dev/null 2>&1; then
      info=$(timeout 8 termux-wifi-connectioninfo 2>/dev/null)
    else
      info=$(termux-wifi-connectioninfo 2>/dev/null)
    fi
    if printf '%s' "$info" | tr -d ' \n' | grep -q '"supplicant_state":"COMPLETED"'; then
      echo "on Wi-Fi"
      return 0
    fi
  fi
  if [ -r /proc/net/route ] &&
    awk '$2 == "00000000" && $1 ~ /^(wlan|wifi|swlan|p2p)/ { f = 1 } END { exit !f }' \
      /proc/net/route; then
    echo "on Wi-Fi (route check)"
    return 0
  fi
  echo "NOT on Wi-Fi - uploads wait"
}

case "${PROVIDER:-auto}" in
  groq) provider="groq only (${GROQ_MODEL})" ;;
  deepgram) provider="deepgram only (${DEEPGRAM_MODEL})" ;;
  ovh) provider="ovh only (${OVH_MODEL})" ;;
  *) provider="auto: ovh, then deepgram, then groq" ;;
esac

# True inside the quiet hours. The window may cross midnight.
in_quiet_hours() {
  local now start end
  [ "${NIGHT_MODE:-1}" = "1" ] || return 1
  start=$(printf '%s' "${QUIET_START:-22:00}" | tr -d ': ')
  end=$(printf '%s' "${QUIET_END:-07:00}" | tr -d ': ')
  case "$start" in [0-2][0-9][0-5][0-9]) : ;; *) return 1 ;; esac
  case "$end" in [0-2][0-9][0-5][0-9]) : ;; *) return 1 ;; esac
  now=$((10#$(date +%H%M)))
  start=$((10#$start))
  end=$((10#$end))
  if [ "$start" -le "$end" ]; then
    [ "$now" -ge "$start" ] && [ "$now" -lt "$end" ]
  else
    [ "$now" -ge "$start" ] || [ "$now" -lt "$end" ]
  fi
}

night_text() {
  local n w
  if [ "${NIGHT_MODE:-1}" != "1" ]; then
    echo "off (NIGHT_MODE=0)"
    return 0
  fi
  if ! in_quiet_hours; then
    echo "on, quiet hours ${QUIET_START}-${QUIET_END}, not in the window now"
    return 0
  fi
  if [ -f "$STATE_DIR/night_awake" ]; then
    echo "on, quiet hours ${QUIET_START}-${QUIET_END}, speech found: recording normally until ${QUIET_END}"
    return 0
  fi
  n=$(cat "$STATE_DIR/quiet_next_at" 2>/dev/null || echo 0)
  case "$n" in '' | *[!0-9]*) n=0 ;; esac
  w=$((n - $(date +%s)))
  if [ "$n" -eq 0 ]; then
    echo "on, quiet hours ${QUIET_START}-${QUIET_END}, probe due now"
  elif [ "$w" -gt 0 ]; then
    echo "on, quiet hours ${QUIET_START}-${QUIET_END}, next probe in $(human_time "$w")"
  else
    echo "on, quiet hours ${QUIET_START}-${QUIET_END}, probe due now"
  fi
}

key_ok() {
  [ -r "$1" ] || return 1
  [ -n "$(tr -d ' \r\n' < "$1" 2>/dev/null)" ]
}

groq_key=no
key_ok "$GROQ_KEY_FILE" && groq_key=yes
deepgram_key=no
key_ok "$DEEPGRAM_KEY_FILE" && deepgram_key=yes

# Providers that refused their key today are skipped until midnight.
skipped=""
for p in ovh deepgram groq; do
  f="$STATE_DIR/${p}_bad_day"
  if [ -f "$f" ] && [ "$(cat "$f" 2>/dev/null)" = "$day" ]; then
    skipped="$skipped $p"
  fi
done
[ -n "$skipped" ] || skipped=" none"

in_use="none yet today"
if [ -f "$STATE_DIR/provider_last" ]; then
  last_provider=$(sed -n '1p' "$STATE_DIR/provider_last" 2>/dev/null)
  last_time=$(sed -n '2p' "$STATE_DIR/provider_last" 2>/dev/null)
  case "$last_time" in
    "$day"*) in_use="$last_provider (last good at ${last_time#* })" ;;
    *) in_use="none yet today (last good $last_time)" ;;
  esac
fi

case "${MODE:-instant}" in
  daily) mode="daily (whole day at $DIGEST_TIME)" ;;
  *) mode="instant (each line sent now)" ;;
esac

if [ "${KEEP_AUDIO:-0}" = "1" ]; then
  audio_text="kept in ~/listen/audio/<day>/"
else
  audio_text="deleted after transcription (KEEP_AUDIO=0)"
fi

used=$(get_count requests)
audio_used=$(get_count audio_seconds)

if [ "${MAX_REQUESTS_PER_DAY:-0}" -gt 0 ]; then
  left=$((MAX_REQUESTS_PER_DAY - used))
  [ "$left" -lt 0 ] && left=0
  requests_text="$left of $MAX_REQUESTS_PER_DAY today"
else
  requests_text="$used today (no daily cap)"
fi

if [ "${MAX_AUDIO_SECONDS_PER_DAY:-0}" -gt 0 ]; then
  audio_left=$((MAX_AUDIO_SECONDS_PER_DAY - audio_used))
  [ "$audio_left" -lt 0 ] && audio_left=0
  audio_total_text="$(human_time "$audio_left") left of $(human_time "$MAX_AUDIO_SECONDS_PER_DAY") today"
else
  audio_total_text="$(human_time "$audio_used") today (no daily cap)"
fi

# The next upload goes to the first provider that is ready now.
next_wait=""
next_name=""
for p in ovh deepgram groq; do
  case "$p" in
    groq) key_ok "$GROQ_KEY_FILE" || continue ;;
    deepgram) key_ok "$DEEPGRAM_KEY_FILE" || continue ;;
  esac
  f="$STATE_DIR/${p}_bad_day"
  if [ -f "$f" ] && [ "$(cat "$f" 2>/dev/null)" = "$day" ]; then
    continue
  fi
  next_slot=0
  [ -f "$STATE_DIR/${p}_next_at" ] &&
    next_slot=$(cat "$STATE_DIR/${p}_next_at" 2>/dev/null)
  case "$next_slot" in '' | *[!0-9]*) next_slot=0 ;; esac
  wait=$((next_slot - $(date +%s)))
  [ "$wait" -lt 0 ] && wait=0
  if [ -z "$next_name" ] || [ "$wait" -lt "$next_wait" ]; then
    next_wait=$wait
    next_name=$p
  fi
done

if [ -z "$next_name" ]; then
  upload_text="no provider ready (add a key with ./keys.sh)"
elif [ "$next_wait" -gt 0 ]; then
  upload_text="in $(human_time "$next_wait") ($next_name)"
else
  upload_text="ready ($next_name)"
fi

if [ -f "$STATE_DIR/tg_last_ok" ]; then
  last_ok=$(cat "$STATE_DIR/tg_last_ok" 2>/dev/null)
else
  last_ok="never"
fi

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

printf '  %-16s %s\n' "provider:" "$provider"
printf '  %-16s %s\n' "keys:" "groq $groq_key, deepgram $deepgram_key, ovh always"
printf '  %-16s %s\n' "key skipped:" "${skipped# } (bad key today)"
printf '  %-16s %s\n' "in use:" "$in_use"
printf '  %-16s %s\n' "sent today:" \
  "groq $(get_count req_groq), deepgram $(get_count req_deepgram), ovh $(get_count req_ovh)"
printf '  %-16s %s\n' "mode:" "$mode"
printf '  %-16s %s\n' "chunk length:" "${CHUNK_SECONDS}s"
printf '  %-16s %s\n' "night mode:" "$(night_text)"
printf '  %-16s %s\n' "wifi:" "$(wifi_text)"
printf '  %-16s %s\n' "audio:" "$audio_text"

if [ "${MAX_AUDIO_SECONDS_PER_DAY:-0}" -gt 0 ] &&
  [ "$audio_used" -ge "$MAX_AUDIO_SECONDS_PER_DAY" ]; then
  printf '  %-16s %s\n' "recording:" "paused until midnight (audio cap full)"
fi

printf '  %-16s %s\n' "chunks today:" \
  "$(get_count recorded) recorded, $(get_count skipped) skipped as silence"
printf '  %-16s %s\n' "transcribed:" "$(get_count transcribed) chunks"
printf '  %-16s %s\n' "requests today:" "$requests_text"
printf '  %-16s %s\n' "audio today:" "$audio_total_text"
printf '  %-16s %s\n' "next upload:" "$upload_text"
printf '  %-16s %s\n' "queue:" \
  "$queue chunk(s), $(human_bytes "$queue_bytes")"
printf '  %-16s %s\n' "telegram:" \
  "$pending text(s) waiting, last sent $last_ok"
printf '  %-16s %s\n' "rejected:" "$failed chunk(s), audio deleted"

done_file="$STATE_DIR/digest-$day.done"
if [ -f "$done_file" ]; then
  printf '  %-16s %s\n' "summary:" "sent $(cat "$done_file" 2>/dev/null)"
else
  printf '  %-16s %s\n' "summary:" "not sent yet (set for $DIGEST_TIME)"
fi

if [ -f "$STATE_DIR/last_error" ]; then
  printf '  %-16s %s\n' "last error:" "$(cat "$STATE_DIR/last_error" 2>/dev/null)"
else
  printf '  %-16s %s\n' "last error:" "none"
fi

printf '  %-16s %s\n' "log file:" "$LOG_FILE"
