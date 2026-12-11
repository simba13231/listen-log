# shellcheck shell=bash
# shellcheck disable=SC2034
# listen log - settings.
# Edit this file, then restart listen log (./listen.sh --stop && ./listen.sh).

# Where the speech goes to be turned into text.
#   auto     = try Groq, then Deepgram, then OVH (default)
#   groq     = Groq only. Needs ~/.groq_key.
#   deepgram = Deepgram only. Needs ~/.deepgram_key.
#   ovh      = OVH only. Free, no key, but often rate limited.
# All three are free and none of them trains on your audio.
PROVIDER="auto"

# When to send the text to Telegram.
#   instant = send each chunk's text as soon as it is ready (default)
#   daily   = send the whole day's text at DIGEST_TIME
# In both modes a short summary goes out at DIGEST_TIME.
MODE="instant"

# Length of one recording chunk, in seconds. 60 = 1 minute.
# OVH accepts at most 60 seconds of audio per anonymous request, so keep
# this at 60 or less. The script clamps it, and trims or splits longer audio.
CHUNK_SECONDS=60

# Silence detection.
# Audio quieter than SILENCE_THRESHOLD_DB counts as silence.
# A silence must last at least SILENCE_MIN_SECONDS to count.
# A chunk is skipped when the silence part is at least SILENCE_RATIO of it.
SILENCE_THRESHOLD_DB=-40
SILENCE_MIN_SECONDS=2
SILENCE_RATIO=0.90

# 1 = keep the audio file after a good transcription.
# 0 = delete the audio file after the text is saved and sent (default).
KEEP_AUDIO=0

# 1 = upload over mobile data too. 0 = upload only on Wi-Fi (default).
# Recording always works; only uploads wait for Wi-Fi.
ALLOW_CELLULAR=0

# Audio files left in tmp/, failed/ or the kept-audio folder that are older
# than this many hours are deleted when listen log starts. Queue audio is
# never deleted by this cleanup, because it may not be transcribed yet.
AUDIO_MAX_AGE_HOURS=24

# Time of the daily Telegram summary, 24-hour HH:MM, phone local time.
DIGEST_TIME="23:00"

# Telegram chat to send the text to.
TG_CHAT_ID="8328131204"

# OVH AI Endpoints. Anonymous use needs no key. It is the last try only:
# the free anonymous quota is often used up, and OVH then answers 429.
OVH_URL="https://oai.endpoints.kepler.ai.cloud.ovh.net/v1/audio/transcriptions"
OVH_MODEL="whisper-large-v3"
OVH_MODEL_FALLBACK="whisper-large-v3-turbo"
# Hard anonymous limits: 60 s of audio, 10 MB, 2 requests a minute per IP.
OVH_MAX_SECONDS=60
# Send at most one request in this many seconds. 31 s stays under the
# 2-a-minute limit even after a burst.
OVH_MIN_INTERVAL_SECONDS=31
# Wait after HTTP 429 when the reply has no Retry-After header.
OVH_429_WAIT=60
# Longest wait we accept from a Retry-After header. A very large value
# would otherwise stop transcription for days.
OVH_MAX_WAIT_SECONDS=3600
# Groq: first try when ~/.groq_key exists.
GROQ_URL="https://api.groq.com/openai/v1/audio/transcriptions"
GROQ_MODEL="whisper-large-v3-turbo"
# Groq accepts at most 10 minutes of audio per request.
GROQ_MAX_SECONDS=600
# Wait after HTTP 429 when the reply has no Retry-After header.
GROQ_429_WAIT=60

# Deepgram: second try when ~/.deepgram_key exists. The free signup credit
# is large. listen log adds mip_opt_out=true, so Deepgram does not keep or
# train on the audio.
DEEPGRAM_URL="https://api.deepgram.com/v1/listen"
DEEPGRAM_MODEL="nova-3"
DEEPGRAM_MAX_SECONDS=600
DEEPGRAM_429_WAIT=60

# Daily limits. 0 = no limit. OVH has no daily cap, so both are 0.
MAX_REQUESTS_PER_DAY=0
MAX_AUDIO_SECONDS_PER_DAY=0

# Queue guard. When the queue is bigger than either limit, the oldest audio
# is deleted and the deletion is logged. 2 GB is about 4200 minutes of audio
# at 64 kbit/s; 48 hours is 172800 seconds and is reached first.
QUEUE_MAX_BYTES=2000000000
QUEUE_MAX_SECONDS=172800

# Largest upload. OVH anonymous requests accept at most 10 MB.
MAX_UPLOAD_BYTES=10000000

# Telegram API.
TG_API="https://api.telegram.org"

# Key files. They stay on the phone, with permission 600.
GROQ_KEY_FILE="$HOME/.groq_key"
DEEPGRAM_KEY_FILE="$HOME/.deepgram_key"
TG_TOKEN_FILE="$HOME/.tg_token"

# Where listen log keeps its data.
DATA_DIR="$HOME/listen"
