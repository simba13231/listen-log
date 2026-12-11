#!/data/data/com.termux/files/usr/bin/bash
#
# listen log - records what the phone hears, turns the speech into text
# with the free OVH Whisper API, and sends the text to Telegram.
#
#   ./listen.sh              start (runs until stopped)
#   ./listen.sh --test 60    record 60 s, transcribe, print every step
#   ./listen.sh --stop       stop
#   ./listen.sh --status     show status
#
set -u

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
CONFIG_FILE="$SCRIPT_DIR/config.sh"
if [ ! -f "$CONFIG_FILE" ]; then
  echo "Cannot find $CONFIG_FILE" >&2
  exit 1
fi
# shellcheck source=config.sh
. "$CONFIG_FILE"

QUEUE_DIR="$DATA_DIR/queue"
TMP_DIR="$DATA_DIR/tmp"
FAILED_DIR="$DATA_DIR/failed"
STATE_DIR="$DATA_DIR/state"
TG_QUEUE_DIR="$DATA_DIR/tgqueue"
LOG_FILE="$DATA_DIR/listen.log"
LOG_MAX_BYTES=1048576
PID_FILE="$STATE_DIR/listen.pid"
STOP_FLAG="$STATE_DIR/stop"

TRANSCRIPT=""
API_HTTP=0
OVH_HTTP=0
GROQ_HTTP=0
TG_HTTP=0

PROVIDER=${PROVIDER:-ovh}
MODE=${MODE:-instant}
KEEP_AUDIO=${KEEP_AUDIO:-0}
ALLOW_CELLULAR=${ALLOW_CELLULAR:-0}
AUDIO_MAX_AGE_HOURS=${AUDIO_MAX_AGE_HOURS:-24}
WIFI_WAIT_LOGGED=""

# ---------------------------------------------------------------- helpers

die() { echo "ERROR: $*" >&2; exit 1; }

log() {
  mkdir -p "$STATE_DIR"
  if [ -f "$LOG_FILE" ]; then
    local size
    size=$(wc -c < "$LOG_FILE" 2>/dev/null || echo 0)
    if [ "$size" -gt "$LOG_MAX_BYTES" ]; then
      mv -f "$LOG_FILE" "$LOG_FILE.1" 2>/dev/null || true
    fi
  fi
  printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$LOG_FILE"
}

# Print to the terminal and write the same line to the log.
say() {
  printf '%s\n' "$*"
  log "$*"
}

set_last_error() {
  mkdir -p "$STATE_DIR"
  printf '%s %s\n' "$(date '+%F %T')" "$*" > "$STATE_DIR/last_error"
}

# Run a command with a time limit when timeout exists. Termux:API commands
# can wait forever when the app or the permission is missing.
tmo() {
  local secs=$1
  shift
  if command -v timeout >/dev/null 2>&1; then
    timeout "$secs" "$@"
  else
    "$@"
  fi
}

count_file() { printf '%s/%s.%s' "$STATE_DIR" "$1" "$2"; }

# Size of a file in bytes, 0 when it does not exist. No error output.
file_size() {
  local n
  n=$(stat -c %s -- "$1" 2>/dev/null)
  case "$n" in '' | *[!0-9]*) echo 0 ;; *) echo "$n" ;; esac
}

get_count() {
  local f
  f=$(count_file "$1" "$2")
  if [ -f "$f" ]; then cat "$f" 2>/dev/null; else echo 0; fi
}

set_count() {
  printf '%s\n' "$3" > "$(count_file "$1" "$2")"
}

add_count() {
  local n
  n=$(get_count "$1" "$2")
  set_count "$1" "$2" "$((n + $3))"
}

queue_count() {
  local n=0 f
  for f in "$QUEUE_DIR"/*.meta; do
    [ -e "$f" ] && n=$((n + 1))
  done
  echo "$n"
}

line_count() {
  if [ -f "$1" ]; then awk 'END {print NR}' "$1" 2>/dev/null; else echo 0; fi
}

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
  awk -v b="${1:-0}" 'BEGIN {
    if (b >= 1000000000) printf "%.1f GB", b / 1000000000
    else if (b >= 1000000) printf "%.1f MB", b / 1000000
    else printf "%.0f KB", b / 1000
  }'
}

gt() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a > b) }'; }

provider_name() {
  case "$PROVIDER" in
    groq) echo "Groq" ;;
    *) echo "OVH" ;;
  esac
}

provider_max_seconds() {
  case "$PROVIDER" in
    groq) echo "${GROQ_MAX_SECONDS:-600}" ;;
    *) echo "${OVH_MAX_SECONDS:-60}" ;;
  esac
}

mime_type() {
  case "$1" in
    *.mp3) echo audio/mpeg ;;
    *.ogg) echo audio/ogg ;;
    *.wav) echo audio/wav ;;
    *.flac) echo audio/flac ;;
    *.m4a | *.mp4 | *.aac) echo audio/mp4 ;;
    *) echo application/octet-stream ;;
  esac
}

# Length of an audio file in seconds, as a decimal number. Empty on failure.
probe_seconds() {
  local d
  d=$(tmo 30 ffprobe -v error -show_entries format=duration \
    -of default=nw=1:nk=1 "$1" 2>/dev/null | head -n 1)
  case "$d" in
    '' | *[!0-9.]*) return 1 ;;
  esac
  printf '%s\n' "$d"
}

check_deps() {
  local missing=0 c
  for c in curl jq ffmpeg ffprobe; do
    if ! command -v "$c" >/dev/null 2>&1; then
      echo "Missing: $c   ->   pkg install ffmpeg jq curl" >&2
      missing=1
    fi
  done
  if ! command -v termux-microphone-record >/dev/null 2>&1; then
    echo "Missing: termux-microphone-record" >&2
    echo "  -> pkg install termux-api, and install the Termux:API app from F-Droid" >&2
    missing=1
  fi
  if ! command -v termux-wifi-connectioninfo >/dev/null 2>&1; then
    echo "Note: termux-wifi-connectioninfo is missing." >&2
    echo "  -> run: pkg install termux-api" >&2
  fi
  [ "$missing" -eq 0 ] || exit 1
}

# Sets GROQ_KEY when the key file exists and is not empty.
have_groq_key() {
  GROQ_KEY=""
  [ -r "$GROQ_KEY_FILE" ] || return 1
  GROQ_KEY=$(tr -d ' \r\n' < "$GROQ_KEY_FILE" 2>/dev/null)
  [ -n "${GROQ_KEY:-}" ]
}

load_groq_key() {
  have_groq_key || die "No Groq key at $GROQ_KEY_FILE. Set PROVIDER=\"ovh\" (no key needed), or run ./keys.sh and paste a Groq key."
}

load_tg_token() {
  [ -r "$TG_TOKEN_FILE" ] || die "No Telegram bot token at $TG_TOKEN_FILE. Run ./keys.sh"
  TG_TOKEN=$(tr -d ' \r\n' < "$TG_TOKEN_FILE")
  [ -n "$TG_TOKEN" ] || die "The Telegram token file is empty. Run ./keys.sh"
}

# recording, idle or unknown. Never hangs.
mic_state() {
  local out
  out=$(tmo 5 termux-microphone-record -i 2>/dev/null | tr -d ' \n')
  case "$out" in
    *'"isRecording":true'*) echo "recording" ;;
    *'"isRecording":false'*) echo "idle" ;;
    *) echo "unknown" ;;
  esac
}

# Sleep that wakes up soon after --stop, so a stop never waits for a long sleep.
sleep_cancellable() {
  local secs=$1 i=0
  while [ "$i" -lt "$secs" ]; do
    [ -f "$STOP_FLAG" ] && return 0
    sleep 1
    i=$((i + 1))
  done
  return 0
}

pid_is_ours() {
  local pid=$1
  [ -n "$pid" ] || return 1
  kill -0 "$pid" 2>/dev/null || return 1
  tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null | grep -q 'listen\.sh'
}

# ---------------------------------------------------------------- recording

# Plain lines that say what to install or turn on for the common failures.
diagnose_mic() {
  local msg=${1:-} kind=${2:-start} low
  low=$(printf '%s' "$msg" | tr 'A-Z' 'a-z')

  echo
  echo "What to do:"
  case "$kind" in
    empty)
      echo "  - The recorder started but wrote no audio. Close other apps that use the microphone (a call, a voice note), then run the test again."
      ;;
    format)
      echo "  - ffmpeg cannot read the recording. Run: pkg install ffmpeg"
      echo "  - If that does not fix it, the recorder format is not supported. Keep ~/listen/listen.log and send it to me."
      ;;
  esac
  case "$low" in
    *termux-api* | *"not installed"* | *"no app"* | *"cannot connect"* | *"unable to bind"* | *"service"*)
      echo "  - Install or update the Termux:API app from F-Droid: https://f-droid.org/packages/com.termux.api/"
      echo "  - Then run: pkg install termux-api"
      ;;
  esac
  case "$low" in
    *"unknown option"* | *usage:* | *"invalid option"* | *unrecognized*)
      echo "  - Your Termux:API app is old. Update it from F-Droid, then run the test again."
      ;;
  esac
  case "$low" in
    *permission* | *denied* | *securityexception* | *record_audio* | *"not allowed"*)
      echo "  - Allow the microphone: Settings > Apps > Termux:API > Permissions > Microphone > Allow"
      ;;
  esac
  echo "  - Run the test again after the fix: ./listen.sh --test 60"
  echo "  - Full log: $LOG_FILE"
  log "microphone advice printed for: $kind $low"
}

# record_chunk <file> <seconds>
record_chunk() {
  local out=$1 secs=$2 started rc i now size state msg
  rm -f "$out"
  REC_MSG=""

  echo "Recorder: $(command -v termux-microphone-record 2>/dev/null || echo none)"
  echo "Recording to: $out"
  echo "Command: termux-microphone-record -f $out -l $((secs * 1000)) -e aac -b 64 -c 1 -r 44100"

  msg=$(tmo 20 termux-microphone-record -f "$out" -l "$((secs * 1000))" \
    -e aac -b 64 -c 1 -r 44100 2>&1)
  rc=$?
  msg=$(printf '%s' "$msg" | tr '\n' ' ')
  echo "Recorder exit: $rc"
  echo "Recorder said: ${msg:-(nothing)}"

  if [ "$rc" -ne 0 ] || ! printf '%s' "$msg" | grep -qi "Recording started"; then
    # Old Termux:API builds do not accept the format flags. Try the default.
    echo "Starting the recorder again with default settings..."
    msg=$(tmo 20 termux-microphone-record -f "$out" -l "$((secs * 1000))" 2>&1)
    rc=$?
    msg=$(printf '%s' "$msg" | tr '\n' ' ')
    echo "Recorder exit: $rc"
    echo "Recorder said: ${msg:-(nothing)}"
  fi

  REC_MSG=$msg
  if [ "$rc" -ne 0 ] || ! printf '%s' "$msg" | grep -qi "Recording started"; then
    log "mic start failed: $msg"
    set_last_error "mic start failed: $msg"
    diagnose_mic "$msg" start
    return 1
  fi

  started=$(date +%s)
  i=0
  while [ "$i" -lt "$secs" ]; do
    [ -f "$STOP_FLAG" ] && break
    sleep 1
    i=$((i + 1))
    if [ $((i % 15)) -eq 0 ]; then
      size=$(file_size "$out")
      printf '  recording %ss/%ss, file %s bytes\n' "$i" "$secs" "$size"
    fi
    if [ "$i" -eq 10 ]; then
      state=$(mic_state)
      size=$(file_size "$out")
      if [ "$state" = "idle" ] && [ "$size" -eq 0 ]; then
        echo "  the recorder stopped after 10s and wrote no audio"
        break
      fi
    fi
  done
  tmo 10 termux-microphone-record -q >/dev/null 2>&1

  # Wait until the recorder has finished writing the file.
  size=0
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    sleep 1
    [ -f "$out" ] || continue
    now=$(file_size "$out")
    if [ "$now" -gt 0 ] && [ "$now" -eq "$size" ]; then break; fi
    size=$now
  done

  REC_FILE_SIZE=$(file_size "$out")
  echo "Recorded file: $out ($REC_FILE_SIZE bytes) in $(($(date +%s) - started))s"
  if [ "$REC_FILE_SIZE" -eq 0 ]; then
    log "no audio was written to $out"
    set_last_error "no audio was written (microphone busy or blocked)"
    diagnose_mic "$REC_MSG" empty
    return 1
  fi
  return 0
}

# analyse_audio <file> -> A_DURATION, A_SILENT, A_RATIO, A_MEAN_DB, A_MAX_DB,
# A_CODEC, A_RATE, A_CHANNELS, A_BYTES
analyse_audio() {
  local file=$1 info out n
  A_DURATION=0
  A_SILENT=0
  A_RATIO=0
  A_MEAN_DB="?"
  A_MAX_DB="?"
  A_CODEC="?"
  A_RATE="?"
  A_CHANNELS="?"
  A_BYTES=0

  A_DURATION=$(probe_seconds "$file") || return 1
  if ! gt "$A_DURATION" 0; then return 1; fi

  info=$(tmo 30 ffprobe -v error -select_streams a:0 \
    -show_entries stream=codec_name,sample_rate,channels \
    -of default=nw=1:nk=1 "$file" 2>/dev/null)
  n=$(printf '%s\n' "$info" | awk 'END { print NR }')
  [ "${n:-0}" -ge 3 ] || return 1
  A_CODEC=$(printf '%s\n' "$info" | sed -n '1p')
  A_RATE=$(printf '%s\n' "$info" | sed -n '2p')
  A_CHANNELS=$(printf '%s\n' "$info" | sed -n '3p')
  A_BYTES=$(file_size "$file")

  out=$(tmo 120 ffmpeg -hide_banner -nostats -i "$file" \
    -af "silencedetect=noise=${SILENCE_THRESHOLD_DB}dB:d=${SILENCE_MIN_SECONDS},volumedetect" \
    -f null - 2>&1)

  A_SILENT=$(printf '%s\n' "$out" | awk '
    /silence_duration:/ {
      for (i = 1; i <= NF; i++) if ($i == "silence_duration:") s += $(i + 1)
    }
    END { printf "%.1f", s + 0 }')
  A_RATIO=$(awk -v s="$A_SILENT" -v d="$A_DURATION" \
    'BEGIN { printf "%.2f", (d > 0) ? s / d : 0 }')
  A_MEAN_DB=$(printf '%s\n' "$out" | awk '/mean_volume:/ { print $(NF - 1); exit }')
  A_MAX_DB=$(printf '%s\n' "$out" | awk '/max_volume:/ { print $(NF - 1); exit }')
  [ -n "$A_MEAN_DB" ] || A_MEAN_DB="?"
  [ -n "$A_MAX_DB" ] || A_MAX_DB="?"
  case "$A_MEAN_DB" in
    '?') return 1 ;;
  esac
  return 0
}

# True when the chunk is at least SILENCE_RATIO silent.
is_mostly_silent() {
  awk -v r="$A_RATIO" -v t="$SILENCE_RATIO" 'BEGIN { exit !(r >= t) }'
}

# ---------------------------------------------------------------- network

wifi_info() {
  tmo 10 termux-wifi-connectioninfo 2>/dev/null
}

# True when uploads may start now. With ALLOW_CELLULAR=0 the phone must be
# on Wi-Fi. When the check cannot tell, it returns false and waits.
on_wifi() {
  local info
  [ "${ALLOW_CELLULAR:-0}" = "1" ] && return 0

  info=$(wifi_info)
  if printf '%s' "$info" | tr -d ' \n' | grep -q '"supplicant_state":"COMPLETED"'; then
    return 0
  fi

  # Fallback for Android versions that hide the Wi-Fi state: look at the
  # default route. Only a Wi-Fi interface counts.
  if [ -r /proc/net/route ] &&
    awk '$2 == "00000000" && $1 ~ /^(wlan|wifi|swlan|p2p)/ { f = 1 } END { exit !f }' \
      /proc/net/route; then
    return 0
  fi

  return 1
}

# True when the upload may go now. Logs one line per wait period.
check_upload_allowed() {
  if [ "${ALLOW_CELLULAR:-0}" = "1" ]; then
    return 0
  fi
  if on_wifi; then
    rm -f "$STATE_DIR/wifi_wait_since"
    WIFI_WAIT_LOGGED=""
    return 0
  fi
  if [ -z "${WIFI_WAIT_LOGGED:-}" ]; then
    say "Waiting for Wi-Fi: uploads use Wi-Fi only (ALLOW_CELLULAR=0)"
    WIFI_WAIT_LOGGED=1
  fi
  [ -f "$STATE_DIR/wifi_wait_since" ] || date +%s > "$STATE_DIR/wifi_wait_since"
  return 1
}

# ---------------------------------------------------------------- queue

# enqueue_chunk <file> <start_epoch>
enqueue_chunk() {
  local file=$1 start=$2 name day hhmm secs
  day=$(date -d "@$start" +%F)
  hhmm=$(date -d "@$start" +%H:%M)
  secs=${A_DURATION%.*}
  [ -n "$secs" ] || secs=0
  name="$start-$RANDOM"

  mkdir -p "$QUEUE_DIR"
  mv -f "$file" "$QUEUE_DIR/$name.m4a" || return 1
  printf '%s|%s|%s\n' "$day" "$hhmm" "$secs" > "$QUEUE_DIR/$name.meta"
  add_count "$(date +%F)" audio_seconds "$secs"
  add_count "$day" recorded 1
  return 0
}

queue_bytes() {
  local total=0 f size
  for f in "$QUEUE_DIR"/*.m4a; do
    [ -e "$f" ] || continue
    size=$(file_size "$f")
    total=$((total + size))
  done
  echo "$total"
}

queue_seconds() {
  local total=0 f s
  for f in "$QUEUE_DIR"/*.meta; do
    [ -e "$f" ] || continue
    IFS='|' read -r _ _ s < "$f"
    case "${s:-}" in '' | *[!0-9]*) s=0 ;; esac
    total=$((total + s))
  done
  echo "$total"
}

queue_oldest() {
  local f
  for f in "$QUEUE_DIR"/*.meta; do
    if [ -e "$f" ]; then printf '%s\n' "$f"; return 0; fi
  done
  return 1
}

# Delete the oldest audio while the queue is above its size limits.
check_queue_limits() {
  local bytes secs max_bytes max_secs f cut=0
  max_bytes=${QUEUE_MAX_BYTES:-2000000000}
  max_secs=${QUEUE_MAX_SECONDS:-172800}
  [ "$max_bytes" -gt 0 ] || max_bytes=2000000000
  [ "$max_secs" -gt 0 ] || max_secs=172800

  while :; do
    bytes=$(queue_bytes)
    secs=$(queue_seconds)
    if [ "$bytes" -le "$max_bytes" ] && [ "$secs" -le "$max_secs" ]; then
      return 0
    fi
    f=$(queue_oldest) || return 0
    log "queue full (${bytes} bytes, ${secs}s): deleted oldest audio $(basename "${f%.meta}")"
    set_last_error "queue was full; deleted the oldest chunk"
    rm -f "${f%.meta}.m4a" "$f"
    cut=$((cut + 1))
    [ "$cut" -ge 5000 ] && return 0
  done
}

# Cut a long chunk into pieces the provider accepts. Each piece becomes its
# own queue entry with the same day and time, so nothing is lost.
# split_chunk <name> <day> <hhmm> <duration>
split_chunk() {
  local name=$1 day=$2 hhmm=$3 dur=$4 len part=0 start=0 out made=0 secs
  len=$(provider_max_seconds)
  len=$((len - 1))
  [ "$len" -ge 5 ] || len=5

  while awk -v s="$start" -v d="$dur" 'BEGIN { exit !(s < d - 0.5) }'; do
    part=$((part + 1))
    out=$(printf '%s-part%02d.m4a' "$name" "$part")
    ffmpeg -y -hide_banner -loglevel error -ss "$start" -i "$name.m4a" \
      -t "$len" -vn -ac 1 -ar 44100 -c:a aac -b:a 64k "$out" 2>>"$LOG_FILE"
    if [ -s "$out" ]; then
      made=$((made + 1))
      secs=$(probe_seconds "$out")
      secs=${secs%.*}
      [ -n "$secs" ] || secs=0
      printf '%s|%s|%s\n' "$day" "$hhmm" "$secs" > "${out%.m4a}.meta"
    else
      rm -f "$out"
    fi
    start=$((start + len))
  done

  if [ "$made" -gt 0 ]; then
    rm -f "$name.m4a" "$name.meta"
    log "queue: split $(basename "$name") into $made part(s) under ${len}s"
  else
    log "queue: cannot split $(basename "$name"), kept for retry"
    set_last_error "cannot split $(basename "$name")"
  fi
}

# Make a copy of the audio that is no longer than max_seconds.
# Prints the path to upload. Returns 1 when it cannot shorten the audio.
# prepare_upload <audio> <max_seconds>
prepare_upload() {
  local audio=$1 max=$2 dur target out
  dur=$(probe_seconds "$audio") || return 1
  if ! gt "$dur" "$max"; then
    printf '%s\n' "$audio"
    return 0
  fi

  target=$(awk -v m="$max" 'BEGIN { printf "%.1f", m - 0.5 }')
  out="$TMP_DIR/upload-$(basename "$audio")"
  ffmpeg -y -hide_banner -loglevel error -i "$audio" -t "$target" \
    -vn -ac 1 -ar 44100 -c:a aac -b:a 64k "$out" 2>>"$LOG_FILE"
  if [ ! -s "$out" ]; then
    rm -f "$out"
    return 1
  fi
  printf '%s\n' "$out"
  return 0
}

# ---------------------------------------------------------------- transcribe

parse_text() {
  local resp=$1
  TRANSCRIPT=$(jq -r '.text // empty' "$resp" 2>/dev/null)
  if [ -z "$TRANSCRIPT" ] && ! jq -e . "$resp" >/dev/null 2>&1; then
    return 1
  fi
  return 0
}

# Seconds to wait from a Retry-After header, 0 when the header is missing.
retry_after_seconds() {
  local h="$STATE_DIR/last_headers"
  [ -f "$h" ] || { echo 0; return 0; }
  tr 'A-Z' 'a-z' < "$h" 2>/dev/null | awk '
    /^retry-after:/ {
      v = $2
      gsub("\r", "", v)
      if (v ~ /^[0-9]+$/) { print v; exit }
    }' | head -n 1
}

# True when the 31 s pacing window has passed and no 429 wait is active.
wait_for_ovh_slot() {
  local now next
  now=$(date +%s)
  next=$(cat "$STATE_DIR/ovh_next_at" 2>/dev/null || echo 0)
  case "$next" in '' | *[!0-9]*) next=0 ;; esac
  [ "$now" -ge "$next" ]
}

# mark_ovh_request <seconds>: block OVH requests for this long.
mark_ovh_request() {
  local secs=${1:-31}
  [ "$secs" -gt 0 ] || secs=31
  printf '%s\n' "$(($(date +%s) + secs))" > "$STATE_DIR/ovh_next_at"
}

mark_ovh_down() {
  [ -f "$STATE_DIR/ovh_down_since" ] || date +%s > "$STATE_DIR/ovh_down_since"
}

clear_ovh_down() {
  rm -f "$STATE_DIR/ovh_down_since"
}

ovh_down_seconds() {
  local since now
  since=$(cat "$STATE_DIR/ovh_down_since" 2>/dev/null || echo 0)
  case "$since" in '' | *[!0-9]*) since=0 ;; esac
  now=$(date +%s)
  [ "$since" -gt 0 ] || { echo 0; return 0; }
  echo $((now - since))
}

show_reply() {
  local body="$STATE_DIR/last_response.json"
  say "HTTP status: ${API_HTTP:-none}"
  if [ -s "$body" ]; then
    say "Reply (first 300 characters): $(head -c 300 "$body" 2>/dev/null | tr '\n\r\t' '   ')"
  else
    say "Reply: (empty)"
  fi
}

# one OVH request
# 0 ok, 2 network or server problem, 4 refused, 5 maybe the model name,
# 6 blocked, 7 rate limited
transcribe_ovh_model() {
  local file=$1 model=$2 type rc size
  type=$(mime_type "$file")
  size=$(file_size "$file")

  rm -f "$STATE_DIR/last_headers" "$STATE_DIR/last_response.json"
  say "Upload: $file ($size bytes, $type) to OVH model $model"
  OVH_HTTP=$(curl -sS --max-time 180 -D "$STATE_DIR/last_headers" \
    -o "$STATE_DIR/last_response.json" -w '%{http_code}' \
    -F "file=@${file};type=${type}" \
    -F "model=${model}" \
    -F "response_format=json" \
    "$OVH_URL" 2>>"$LOG_FILE")
  rc=$?
  API_HTTP=$OVH_HTTP
  add_count "$(date +%F)" requests 1

  if [ "$rc" -ne 0 ]; then
    OVH_HTTP=0
    API_HTTP=0
    say "OVH: no HTTP reply (curl exit $rc)"
    return 2
  fi

  mark_ovh_request "${OVH_MIN_INTERVAL_SECONDS:-31}"
  show_reply

  case "$OVH_HTTP" in
    200)
      parse_text "$STATE_DIR/last_response.json" || return 2
      return 0
      ;;
    400 | 404 | 422) return 5 ;;
    401 | 403) return 6 ;;
    429) return 7 ;;
    5??) return 2 ;;
    *) return 4 ;;
  esac
}

transcribe_groq() {
  local file=$1 type rc size
  type=$(mime_type "$file")
  size=$(file_size "$file")

  rm -f "$STATE_DIR/last_response.json"
  say "Upload: $file ($size bytes, $type) to Groq model $GROQ_MODEL"
  GROQ_HTTP=$(curl -sS --max-time 300 -o "$STATE_DIR/last_response.json" \
    -w '%{http_code}' \
    -H "Authorization: Bearer $GROQ_KEY" \
    -F "file=@${file};type=${type}" \
    -F "model=${GROQ_MODEL}" \
    -F "response_format=json" \
    "$GROQ_URL" 2>>"$LOG_FILE")
  rc=$?
  API_HTTP=$GROQ_HTTP
  add_count "$(date +%F)" requests 1

  if [ "$rc" -ne 0 ]; then
    GROQ_HTTP=0
    API_HTTP=0
    say "Groq: no HTTP reply (curl exit $rc)"
    return 2
  fi

  show_reply

  case "$GROQ_HTTP" in
    200)
      parse_text "$STATE_DIR/last_response.json" || return 2
      return 0
      ;;
    429 | 5?? | 000) return 2 ;;
    401 | 403) return 3 ;;
    *) return 4 ;;
  esac
}

groq_backup_ok() {
  local dur
  have_groq_key || return 1
  dur=$(probe_seconds "$1") || return 1
  ! gt "$dur" "${GROQ_MAX_SECONDS:-600}"
}

transcribe_groq_backup() {
  log "queue: using the Groq backup for $(basename "$1")"
  transcribe_groq "$1"
}

transcribe_ovh() {
  local file=$1 rc wait down
  transcribe_ovh_model "$file" "$OVH_MODEL"
  rc=$?

  if [ "$rc" -eq 5 ]; then
    log "queue: OVH rejected model ${OVH_MODEL} (HTTP ${OVH_HTTP}), trying ${OVH_MODEL_FALLBACK}"
    transcribe_ovh_model "$file" "$OVH_MODEL_FALLBACK"
    rc=$?
    if [ "$rc" -eq 5 ]; then
      set_last_error "OVH rejected both model names (HTTP ${OVH_HTTP})"
      log "queue: OVH rejected both model names, chunk kept in queue"
      return 4
    fi
  fi

  case "$rc" in
    0)
      clear_ovh_down
      return 0
      ;;
    4) return 4 ;;
    6)
      mark_ovh_down
      set_last_error "OVH blocked the request (HTTP ${OVH_HTTP}), audio kept in queue"
      return 2
      ;;
    7)
      wait=$(retry_after_seconds)
      case "$wait" in '' | *[!0-9]*) wait=0 ;; esac
      [ "$wait" -gt 0 ] || wait=${OVH_429_WAIT:-60}
      if [ "$wait" -gt "${OVH_MAX_WAIT_SECONDS:-3600}" ]; then
        log "queue: OVH sent Retry-After ${wait}s, capping the wait at ${OVH_MAX_WAIT_SECONDS:-3600}s"
        wait=${OVH_MAX_WAIT_SECONDS:-3600}
      fi
      mark_ovh_request "$wait"
      set_last_error "OVH rate limit (HTTP 429), next try in ${wait}s"
      log "queue: OVH 429, waiting ${wait}s before the next request"
      if groq_backup_ok "$file"; then
        transcribe_groq_backup "$file"
        return $?
      fi
      return 2
      ;;
    *)
      mark_ovh_down
      down=$(ovh_down_seconds)
      if [ "$down" -ge "$(( ${OVH_DOWN_MINUTES:-3} * 60 ))" ] && groq_backup_ok "$file"; then
        transcribe_groq_backup "$file"
        return $?
      fi
      set_last_error "OVH is not reachable (HTTP ${OVH_HTTP:-none}), audio kept in queue"
      return 2
      ;;
  esac
}

# transcribe_file <file>
# 0 = text ok (may be empty), 2 = retry later, 3 = key problem,
# 4 = the service refused this file
transcribe_file() {
  local file=$1
  TRANSCRIPT=""

  if [ "$PROVIDER" = "groq" ]; then
    if ! have_groq_key; then
      set_last_error "no Groq key at $GROQ_KEY_FILE"
      return 3
    fi
    transcribe_groq "$file"
    return $?
  fi

  transcribe_ovh "$file"
}

# ---------------------------------------------------------------- telegram

send_telegram() {
  local text=$1
  TG_HTTP=$(curl -sS --max-time 60 -o "$STATE_DIR/tg_response.json" \
    -w '%{http_code}' -X POST "${TG_API}/bot${TG_TOKEN}/sendMessage" \
    --data-urlencode "chat_id=${TG_CHAT_ID}" \
    --data-urlencode "text=${text}" 2>>"$LOG_FILE")
  [ "$TG_HTTP" = "200" ] || return 1
  jq -e '.ok == true' "$STATE_DIR/tg_response.json" >/dev/null 2>&1 || return 1
  date '+%F %T' > "$STATE_DIR/tg_last_ok"
  return 0
}

# Put one message in the send queue. Long text is split under 3800
# characters, so Telegram never rejects it as too long.
tg_enqueue() {
  local text=$1 seq newseq
  mkdir -p "$TG_QUEUE_DIR" || return 1
  seq=$(cat "$STATE_DIR/tg_seq" 2>/dev/null || echo 0)
  case "$seq" in '' | *[!0-9]*) seq=0 ;; esac

  newseq=$(printf '%s\n' "$text" | awk -v max=3800 -v dir="$TG_QUEUE_DIR" -v seq="$seq" '
    function out(s,   f) {
      n++
      f = sprintf("%s/%010d.txt", dir, seq + n)
      printf "%s", s > f
      close(f)
    }
    {
      line = $0
      while (length(line) > max) {
        out(substr(line, 1, max))
        line = substr(line, max + 1)
      }
      out(line)
    }
    END { print seq + n }')
  case "$newseq" in '' | *[!0-9]*) return 1 ;; esac
  printf '%s\n' "$newseq" > "$STATE_DIR/tg_seq" || return 1
  return 0
}

# Send every queued message in order. A message that is sent is removed
# from the queue, so it is never sent twice.
tg_flush() {
  local f seq last text
  [ -d "$TG_QUEUE_DIR" ] || return 0
  last=$(cat "$STATE_DIR/tg_sent" 2>/dev/null || echo 0)
  case "$last" in '' | *[!0-9]*) last=0 ;; esac

  for f in "$TG_QUEUE_DIR"/*.txt; do
    [ -e "$f" ] || return 0
    seq=$(basename "$f" .txt)
    case "$seq" in '' | *[!0-9]*) rm -f "$f"; continue ;; esac
    seq=$((10#$seq))
    if [ "$seq" -le "$last" ]; then
      rm -f "$f"
      continue
    fi
    text=$(cat "$f")
    if ! send_telegram "$text"; then
      set_last_error "Telegram send failed (HTTP ${TG_HTTP:-none}), text kept in $TG_QUEUE_DIR"
      say "Telegram: send failed (HTTP ${TG_HTTP:-none}), text kept and will retry"
      return 1
    fi
    # Remove the file first, then save the marker. A crash between the two
    # sends nothing twice.
    rm -f "$f"
    printf '%s\n' "$seq" > "$STATE_DIR/tg_sent.tmp"
    mv -f "$STATE_DIR/tg_sent.tmp" "$STATE_DIR/tg_sent"
    last=$seq
    say "Telegram: sent message $seq: $(printf '%s' "$text" | head -n 1 | cut -c1-80)"
    sleep 1
  done
  return 0
}

# Make sure a missing counter never reuses an existing queue number.
init_tg_seq() {
  local f n max=0
  [ -f "$STATE_DIR/tg_seq" ] && return 0
  for f in "$TG_QUEUE_DIR"/*.txt; do
    [ -e "$f" ] || continue
    n=$(basename "$f" .txt)
    case "$n" in '' | *[!0-9]*) continue ;; esac
    n=$((10#$n))
    [ "$n" -gt "$max" ] && max=$n
  done
  printf '%s\n' "$max" > "$STATE_DIR/tg_seq"
}

# ---------------------------------------------------------------- digest

covered_lines() {
  local f="$STATE_DIR/digest-$1.lines"
  if [ -f "$f" ]; then cat "$f" 2>/dev/null; else echo 0; fi
}

mark_digest_done() {
  date '+%F %H:%M' > "$STATE_DIR/digest-$1.done"
}

# Split the new lines of a day file into pieces under 3800 characters.
# build_pieces <day> <dir> <covered_lines>
build_pieces() {
  local day=$1 dir=$2 covered=$3 file="$DATA_DIR/$1.txt"
  rm -rf "$dir"
  mkdir -p "$dir"
  [ -f "$file" ] || return 0
  tail -n "+$((covered + 1))" "$file" | awk -v max=3800 -v dir="$dir" '
    function flush() {
      if (buf != "") {
        f = sprintf("%s/%04d.txt", dir, ++n)
        printf "%s", buf > f
        close(f)
        buf = ""
      }
    }
    {
      line = $0
      while (length(line) > max) {
        flush()
        f = sprintf("%s/%04d.txt", dir, ++n)
        printf "%s", substr(line, 1, max) > f
        close(f)
        line = substr(line, max + 1)
      }
      if (buf == "") buf = line
      else if (length(buf) + 1 + length(line) <= max) buf = buf "\n" line
      else { flush(); buf = line }
    }
    END { flush() }
  '
}

# Send the part of a day file that Telegram has not received yet.
send_digest_day() {
  local day=$1 file="$DATA_DIR/$1.txt" dir="$STATE_DIR/pieces-$1"
  local covered total piecefile piece

  if [ ! -f "$file" ]; then
    mark_digest_done "$day"
    printf '0\n' > "$STATE_DIR/digest-$day.lines"
    return 0
  fi

  covered=$(covered_lines "$day")
  total=$(line_count "$file")
  if [ "$covered" -ge "$total" ]; then
    rm -rf "$dir"
    return 0
  fi

  if [ ! -d "$dir" ]; then
    build_pieces "$day" "$dir" "$covered"
    printf '%s\n' "$total" > "$dir/.total"
  fi
  total=$(cat "$dir/.total" 2>/dev/null || echo "$total")

  for piecefile in "$dir"/*.txt; do
    [ -e "$piecefile" ] || break
    piece=$(cat "$piecefile")
    if ! send_telegram "$piece"; then
      set_last_error "Telegram send failed (HTTP ${TG_HTTP:-none}), will retry"
      log "digest: Telegram send failed (HTTP ${TG_HTTP:-none}), will retry"
      return 1
    fi
    rm -f "$piecefile"
  done

  printf '%s\n' "$total" > "$STATE_DIR/digest-$day.lines"
  rm -rf "$dir"
  log "digest: sent $day text to Telegram ($total line(s) so far)"
  return 0
}

# Instant mode: one short summary at 23:00. The full text already went out
# line by line, so it is not sent again.
send_summary() {
  local day=$1 file="$DATA_DIR/$1.txt" lines first last text
  lines=$(line_count "$file")
  first="-"
  last="-"
  if [ "$lines" -gt 0 ]; then
    first=$(head -n 1 "$file" 2>/dev/null | cut -c1-5)
    last=$(tail -n 1 "$file" 2>/dev/null | cut -c1-5)
  fi
  text="listen log summary $day
$lines line(s) of speech.
first $first, last $last."

  if send_telegram "$text"; then
    say "Digest: sent the $day summary to Telegram"
    return 0
  fi
  set_last_error "Telegram summary failed (HTTP ${TG_HTTP:-none}), will retry"
  say "Digest: summary send failed (HTTP ${TG_HTTP:-none}), will retry"
  return 1
}

# Send today's text once the digest time has passed.
check_digest() {
  local today target done_file
  today=$(date +%F)
  target=$(date -d "$today $DIGEST_TIME" +%s 2>/dev/null) || return 0
  [ "$(date +%s)" -ge "$target" ] || return 0

  done_file="$STATE_DIR/digest-$today.done"
  [ -f "$done_file" ] && return 0

  if [ "$MODE" = "instant" ]; then
    if send_summary "$today"; then
      mark_digest_done "$today"
    fi
    return 0
  fi

  if send_digest_day "$today"; then
    mark_digest_done "$today"
  fi
}

# Daily mode: catch up on yesterday.
check_previous_day() {
  local y
  [ "$MODE" = "daily" ] || return 0
  y=$(date -d yesterday +%F)
  [ -f "$DATA_DIR/$y.txt" ] || return 0
  if [ ! -f "$STATE_DIR/digest-$y.done" ] ||
    [ "$(covered_lines "$y")" -lt "$(line_count "$DATA_DIR/$y.txt")" ]; then
    if send_digest_day "$y"; then
      mark_digest_done "$y"
    fi
  fi
}

# ---------------------------------------------------------------- cleanup

# Remove old audio that is no longer needed: temp files, kept audio and
# rejected files. Queue audio is never touched here, because it may not
# have been transcribed yet.
cleanup_old_audio() {
  local hours f total=0 n=0 size
  hours=${AUDIO_MAX_AGE_HOURS:-24}
  case "$hours" in '' | *[!0-9]*) hours=24 ;; esac

  for f in "$TMP_DIR"/*.m4a "$TMP_DIR"/*.mp3 "$FAILED_DIR"/*.m4a "$DATA_DIR"/audio/*/*.m4a; do
    [ -f "$f" ] || continue
    if [ -n "$(find "$f" -mmin +$((hours * 60)) 2>/dev/null)" ]; then
      size=$(file_size "$f")
      rm -f "$f"
      total=$((total + size))
      n=$((n + 1))
    fi
  done
  say "Audio cleanup: removed $n old file(s) older than ${hours}h, freed $(human_bytes "$total")"
}

# ---------------------------------------------------------------- queue work

# Write a small text file that says why a chunk was rejected for good.
write_reason() {
  local name=$1 day=$2 hhmm=$3 reason=$4
  mkdir -p "$FAILED_DIR"
  printf '%s day=%s time=%s reason=%s\n' "$(date '+%F %T')" "$day" "$hhmm" "$reason" \
    > "$FAILED_DIR/$(basename "$name").reason"
}

process_queue() {
  local meta name audio day hhmm secs upload size rc today max_seconds dur text
  today=$(date +%F)
  check_queue_limits

  for meta in "$QUEUE_DIR"/*.meta; do
    [ -e "$meta" ] || return 0
    name=${meta%.meta}
    audio="$name.m4a"
    if [ ! -f "$audio" ]; then
      log "queue: audio missing for $(basename "$meta"), removing the entry"
      rm -f "$meta"
      continue
    fi

    IFS='|' read -r day hhmm secs < "$meta"

    if [ "${MAX_REQUESTS_PER_DAY:-0}" -gt 0 ] &&
      [ "$(get_count "$today" requests)" -ge "$MAX_REQUESTS_PER_DAY" ]; then
      log "queue: daily request budget reached, $(queue_count) chunk(s) wait for tomorrow"
      return 0
    fi

    max_seconds=$(provider_max_seconds)
    dur=$(probe_seconds "$audio")
    if [ -z "$dur" ]; then
      log "queue: cannot read $(basename "$audio"), kept for retry"
      set_last_error "cannot read $(basename "$audio")"
      return 0
    fi

    # Chunks from an older version (or a longer setting) are cut into pieces.
    if gt "$dur" "$((max_seconds + 5))"; then
      split_chunk "$name" "$day" "$hhmm" "$dur"
      return 0
    fi

    upload=$(prepare_upload "$audio" "$max_seconds") || {
      log "queue: cannot shorten $(basename "$audio") to ${max_seconds}s, kept for retry"
      set_last_error "cannot shorten $(basename "$audio")"
      return 0
    }

    size=$(file_size "$upload")
    if [ "$size" -gt "$MAX_UPLOAD_BYTES" ]; then
      ffmpeg -y -hide_banner -loglevel error -i "$upload" -vn -ac 1 -ar 16000 \
        -b:a 32k "$TMP_DIR/upload.mp3" 2>>"$LOG_FILE"
      [ -s "$TMP_DIR/upload.mp3" ] && upload="$TMP_DIR/upload.mp3"
      if [ "$(file_size "$upload")" -gt "$MAX_UPLOAD_BYTES" ]; then
        say "queue: $(basename "$audio") is still too big, audio deleted"
        set_last_error "$(basename "$audio") is bigger than $((MAX_UPLOAD_BYTES / 1000000)) MB"
        write_reason "$name" "$day" "$hhmm" "too big for the upload limit"
        rm -f "$TMP_DIR/upload.mp3"
        if [ "${KEEP_AUDIO:-0}" = "1" ]; then
          mkdir -p "$FAILED_DIR"
          mv -f "$audio" "$FAILED_DIR/" 2>/dev/null
        else
          rm -f "$audio"
        fi
        rm -f "$meta"
        continue
      fi
    fi

    # Wi-Fi only: keep the chunk in the queue until the phone is on Wi-Fi.
    if ! check_upload_allowed; then
      [ "$upload" != "$audio" ] && rm -f "$upload"
      rm -f "$TMP_DIR/upload.mp3"
      return 0
    fi

    # One OVH request every 31 s. Leave the rest for the next loop.
    if [ "$PROVIDER" = "ovh" ] && ! wait_for_ovh_slot; then
      [ "$upload" != "$audio" ] && rm -f "$upload"
      rm -f "$TMP_DIR/upload.mp3"
      return 0
    fi

    transcribe_file "$upload"
    rc=$?

    if [ "$upload" != "$audio" ]; then rm -f "$upload"; fi
    rm -f "$TMP_DIR/upload.mp3"

    case "$rc" in
      0)
        text=$(printf '%s' "$TRANSCRIPT" | tr '\n\r\t' '   ' |
          sed 's/  */ /g; s/^ *//; s/ *$//')
        if [ -n "$text" ]; then
          printf '%s %s\n' "$hhmm" "$text" >> "$DATA_DIR/$day.txt"
          add_count "$day" transcribed 1
          say "Text [$hhmm]: $text"
          if [ "$MODE" = "instant" ]; then
            if ! tg_enqueue "$hhmm $text"; then
              set_last_error "cannot save the text to the Telegram queue, audio kept"
              say "Cannot save the text for Telegram; audio kept for retry"
              return 0
            fi
          fi
        else
          say "queue: $(provider_name) heard no speech in $(basename "$audio"), no line added"
        fi
        # The text is in the day file. Take the chunk out of the queue before
        # the send, so a restart cannot transcribe and send it again.
        if [ "${KEEP_AUDIO:-0}" = "1" ]; then
          mkdir -p "$DATA_DIR/audio/$day"
          mv -f "$audio" "$DATA_DIR/audio/$day/" 2>/dev/null
        else
          rm -f "$audio"
        fi
        rm -f "$meta"
        if [ -n "$text" ] && [ "$MODE" = "instant" ]; then
          tg_flush || true
        fi
        ;;
      2)
        set_last_error "$(provider_name) HTTP ${API_HTTP:-none}: audio kept in queue, will retry"
        say "queue: HTTP ${API_HTTP:-none} for $(basename "$audio"), kept for retry"
        return 0
        ;;
      3)
        set_last_error "Groq rejected the key (HTTP ${GROQ_HTTP}): check $GROQ_KEY_FILE"
        say "queue: key problem HTTP ${GROQ_HTTP}, stopped sending"
        return 0
        ;;
      *)
        set_last_error "$(provider_name) refused $(basename "$audio") (HTTP ${API_HTTP}), audio deleted"
        say "queue: HTTP ${API_HTTP} for $(basename "$audio"), rejected for good; audio deleted"
        write_reason "$name" "$day" "$hhmm" "$(provider_name) HTTP ${API_HTTP}"
        if [ "${KEEP_AUDIO:-0}" = "1" ]; then
          mkdir -p "$FAILED_DIR"
          mv -f "$audio" "$FAILED_DIR/" 2>/dev/null
        else
          rm -f "$audio"
        fi
        rm -f "$meta"
        ;;
    esac
  done
  return 0
}

# ---------------------------------------------------------------- test

run_test() {
  local secs=${1:-60} out start rc today max_seconds wait
  case "$secs" in
    '' | *[!0-9]*) die "--test needs seconds, for example: ./listen.sh --test 60" ;;
  esac
  [ "$secs" -ge 5 ] || die "--test needs at least 5 seconds"

  check_deps
  case "$PROVIDER" in
    ovh | groq) : ;;
    *) die "PROVIDER must be ovh or groq in config.sh" ;;
  esac
  case "$MODE" in
    instant | daily) : ;;
    *) die "MODE must be instant or daily in config.sh" ;;
  esac
  if [ "$PROVIDER" = "groq" ]; then
    load_groq_key
  fi
  mkdir -p "$DATA_DIR" "$TMP_DIR" "$STATE_DIR" "$QUEUE_DIR" "$FAILED_DIR" "$TG_QUEUE_DIR"

  max_seconds=$(provider_max_seconds)
  if [ "$secs" -gt "$max_seconds" ]; then
    echo "A chunk may be only ${max_seconds} seconds. Recording ${max_seconds} seconds."
    secs=$max_seconds
  fi

  echo
  echo "listen log test - every step is printed below"
  echo
  echo "[1/8] Commands"
  echo "  curl: $(command -v curl 2>/dev/null || echo missing)"
  echo "  jq: $(command -v jq 2>/dev/null || echo missing)"
  echo "  ffmpeg: $(command -v ffmpeg 2>/dev/null || echo missing)"
  echo "  ffprobe: $(command -v ffprobe 2>/dev/null || echo missing)"
  echo "  termux-microphone-record: $(command -v termux-microphone-record 2>/dev/null || echo missing)"
  echo "  Termux:API state: $(mic_state)"

  out="$TMP_DIR/test-$(date +%Y%m%d-%H%M%S).m4a"
  echo
  echo "[2/8] Recording file"
  echo "  path: $out"

  start=$(date +%s)
  echo
  echo "[3/8] Recording ${secs} seconds... speak now."
  if ! record_chunk "$out" "$secs"; then
    echo
    echo "TEST STOPPED: the recorder did not start or wrote no file."
    rm -f "$out"
    echo "The steps above say which part failed."
    exit 1
  fi
  echo "  recorded in $(($(date +%s) - start)) seconds"

  echo
  echo "[4/8] Reading the file with ffmpeg"
  if ! analyse_audio "$out"; then
    echo "  ffmpeg cannot read this file."
    echo "  path: $out"
    echo "  size: $(file_size "$out") bytes"
    diagnose_mic "" format
    rm -f "$out"
    exit 1
  fi
  printf '  length: %ss\n' "$A_DURATION"
  printf '  format: %s, %s Hz, %s channel(s), %s bytes\n' \
    "$A_CODEC" "$A_RATE" "$A_CHANNELS" "$A_BYTES"

  echo
  echo "[5/8] Loudness and silence"
  printf '  mean loudness: %s dB\n' "$A_MEAN_DB"
  printf '  peak loudness: %s dB\n' "$A_MAX_DB"
  printf '  silence (below %s dB for %ss): %ss of %ss (%s%%)\n' \
    "$SILENCE_THRESHOLD_DB" "$SILENCE_MIN_SECONDS" "$A_SILENT" "$A_DURATION" \
    "$(awk -v r="$A_RATIO" 'BEGIN { printf "%.0f", r * 100 }')"
  if awk -v m="$A_MEAN_DB" 'BEGIN { exit !(m < -60) }'; then
    echo "  The phone heard almost nothing. Check the microphone and the room."
  fi
  if [ "$A_RATIO" != "0" ] && is_mostly_silent; then
    echo "  Normal mode would skip this chunk as silence. Transcribing anyway."
  fi

  echo
  echo "[6/8] Upload check"
  if [ "$PROVIDER" = "ovh" ]; then
    echo "  provider: OVH (free, no key)"
    echo "  model: $OVH_MODEL (fallback $OVH_MODEL_FALLBACK)"
  else
    echo "  provider: Groq"
    echo "  model: $GROQ_MODEL"
  fi
  if [ "${ALLOW_CELLULAR:-0}" = "1" ]; then
    echo "  network: mobile data is allowed (ALLOW_CELLULAR=1)"
  else
    echo "  network: Wi-Fi only (ALLOW_CELLULAR=0)"
  fi
  if ! check_upload_allowed; then
    echo "  Not on Wi-Fi. Nothing was uploaded."
    echo "  Connect the phone to Wi-Fi and run the test again,"
    echo "  or set ALLOW_CELLULAR=1 in config.sh to allow mobile data."
    rm -f "$out"
    echo "Test audio deleted."
    exit 0
  fi
  if [ "$PROVIDER" = "ovh" ] && ! wait_for_ovh_slot; then
    wait=$(($(cat "$STATE_DIR/ovh_next_at" 2>/dev/null || echo 0) - $(date +%s)))
    [ "$wait" -gt 0 ] && [ "$wait" -le 60 ] || wait=31
    echo "  Waiting ${wait}s for the OVH rate limit (2 requests a minute)..."
    sleep "$wait"
  fi

  echo
  echo "[7/8] Upload and reply"
  transcribe_file "$out"
  rc=$?
  today=$(date +%F)

  echo
  echo "[8/8] Result"
  case "$rc" in
    0)
      if [ -n "$TRANSCRIPT" ]; then
        printf '\n--- text ---\n%s\n------------\n' "$TRANSCRIPT"
      else
        echo "No text."
        echo "Reason: the service returned an empty transcript."
        echo "The audio has no speech that Whisper could recognise."
        echo "Mean loudness was ${A_MEAN_DB} dB, with ${A_SILENT}s of silence."
      fi
      ;;
    2)
      echo "No text."
      echo "Reason: the network or the service failed. The audio was not transcribed."
      ;;
    3)
      echo "No text."
      echo "Reason: Groq rejected the key (HTTP ${GROQ_HTTP}). Check $GROQ_KEY_FILE with ./keys.sh"
      ;;
    *)
      echo "No text."
      echo "Reason: the service refused this file (HTTP ${API_HTTP})."
      ;;
  esac

  rm -f "$out"
  echo
  echo "Test audio deleted. This test did not send anything to Telegram"
  echo "and did not add a line to your day file."
  if [ "${MAX_REQUESTS_PER_DAY:-0}" -gt 0 ]; then
    echo "Requests left today: $((MAX_REQUESTS_PER_DAY - $(get_count "$today" requests))) of $MAX_REQUESTS_PER_DAY"
  else
    echo "Requests today: $(get_count "$today" requests) (no daily cap)"
  fi
  [ "$rc" -eq 0 ] || exit 1
  return 0
}

# ---------------------------------------------------------------- stop

do_stop() {
  local pid
  pid=""
  [ -f "$PID_FILE" ] && pid=$(cat "$PID_FILE" 2>/dev/null)

  if pid_is_ours "$pid"; then
    touch "$STOP_FLAG"
    kill -TERM "$pid" 2>/dev/null
    for _ in $(seq 1 20); do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.5
    done
    if kill -0 "$pid" 2>/dev/null; then kill -KILL "$pid" 2>/dev/null; fi
    echo "Stopped listen log (pid $pid)."
  else
    echo "listen log is not running."
  fi

  termux-microphone-record -q >/dev/null 2>&1
  termux-wake-unlock >/dev/null 2>&1
  rm -f "$PID_FILE" "$STOP_FLAG"
}

# ---------------------------------------------------------------- main

on_exit() {
  trap - EXIT INT TERM HUP
  log "stopping (pid $$)"
  termux-microphone-record -q >/dev/null 2>&1
  termux-wake-unlock >/dev/null 2>&1
  if [ -f "$PID_FILE" ] && [ "$(cat "$PID_FILE" 2>/dev/null)" = "$$" ]; then
    rm -f "$PID_FILE"
  fi
}

usage() {
  cat <<'EOF'
listen log - record, transcribe and send what your phone hears.

  ./listen.sh              start recording (runs until you stop it)
  ./listen.sh --test 60    record 60 seconds, transcribe, print every step
  ./listen.sh --stop       stop the recorder
  ./listen.sh --status     show the status
  ./listen.sh --help       show this help

Settings: config.sh (PROVIDER=ovh is free and needs no key)
          MODE=instant sends each line at once; MODE=daily sends at 23:00
          ALLOW_CELLULAR=0 uploads on Wi-Fi only
Keys:     ~/.tg_token, and ~/.groq_key only for the optional Groq backup
EOF
}

main() {
  local start stamp out rec_secs used left paused_logged=0 old max_seconds

  check_deps
  case "$PROVIDER" in
    ovh | groq) : ;;
    *) die "PROVIDER must be ovh or groq in config.sh" ;;
  esac
  case "$MODE" in
    instant | daily) : ;;
    *) die "MODE must be instant or daily in config.sh" ;;
  esac
  if [ "$PROVIDER" = "groq" ]; then
    load_groq_key
  fi
  load_tg_token
  mkdir -p "$DATA_DIR" "$QUEUE_DIR" "$TMP_DIR" "$FAILED_DIR" "$STATE_DIR" "$TG_QUEUE_DIR"
  rm -f "$TMP_DIR"/upload-*
  init_tg_seq

  old=""
  [ -f "$PID_FILE" ] && old=$(cat "$PID_FILE" 2>/dev/null)
  if pid_is_ours "$old"; then
    echo "listen log is already running (pid $old). Use ./listen.sh --status"
    exit 0
  fi

  rm -f "$STOP_FLAG"
  printf '%s\n' "$$" > "$PID_FILE"
  date +%s > "$STATE_DIR/started_at"
  trap on_exit EXIT
  trap 'on_exit; exit 0' INT TERM HUP

  termux-wake-lock >/dev/null 2>&1
  log "started (pid $$, provider ${PROVIDER}, ${CHUNK_SECONDS}s chunks, mode ${MODE}, digest ${DIGEST_TIME}, cellular ${ALLOW_CELLULAR})"
  cleanup_old_audio

  # Remove count files older than two weeks.
  find "$STATE_DIR" -maxdepth 1 -type f -mtime +14 -delete 2>/dev/null

  while [ ! -f "$STOP_FLAG" ]; do
    tg_flush || true
    check_previous_day
    process_queue
    check_digest

    used=$(get_count "$(date +%F)" audio_seconds)
    if [ "${MAX_AUDIO_SECONDS_PER_DAY:-0}" -gt 0 ] &&
      [ "$used" -ge "$MAX_AUDIO_SECONDS_PER_DAY" ]; then
      if [ "$paused_logged" -eq 0 ]; then
        log "daily audio budget reached (${used}s of ${MAX_AUDIO_SECONDS_PER_DAY}s), recording paused until midnight"
        paused_logged=1
      fi
      sleep_cancellable 60
      continue
    fi
    paused_logged=0

    start=$(date +%s)
    stamp=$(date -d "@$start" +%Y%m%d-%H%M%S)
    out="$TMP_DIR/chunk-$stamp.m4a"
    max_seconds=$(provider_max_seconds)
    rec_secs=$CHUNK_SECONDS
    if [ "$rec_secs" -gt "$max_seconds" ]; then rec_secs=$max_seconds; fi
    if [ "${MAX_AUDIO_SECONDS_PER_DAY:-0}" -gt 0 ]; then
      left=$((MAX_AUDIO_SECONDS_PER_DAY - used))
      if [ "$rec_secs" -gt "$left" ] && [ "$left" -ge 30 ]; then
        rec_secs=$left
      fi
    fi

    if ! record_chunk "$out" "$rec_secs"; then
      sleep_cancellable 30
      continue
    fi

    if ! analyse_audio "$out"; then
      log "cannot read $out, sending it to $(provider_name) anyway"
    fi

    if [ "$A_RATIO" != "0" ] && is_mostly_silent; then
      add_count "$(date +%F)" skipped 1
      say "Skipped ${A_DURATION}s chunk: $(awk -v r="$A_RATIO" 'BEGIN { printf "%.0f", r * 100 }')% silence, mean ${A_MEAN_DB} dB"
      rm -f "$out"
    else
      if enqueue_chunk "$out" "$start"; then
        log "recorded ${A_DURATION}s chunk: ${A_RATIO} silence, mean ${A_MEAN_DB} dB"
      else
        log "cannot move the chunk into the queue, deleting it"
        rm -f "$out"
      fi
    fi

    process_queue
    tg_flush || true
    check_digest
  done

  log "stop flag found, leaving the loop"
}

case "${1:-}" in
  --test) run_test "${2:-60}" ;;
  --stop) do_stop ;;
  --status) exec bash "$SCRIPT_DIR/status.sh" ;;
  --help | -h) usage ;;
  "") main ;;
  *)
    usage
    exit 2
    ;;
esac
