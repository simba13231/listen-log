# listen log - settings.
# Edit this file, then restart listen log (./listen.sh --stop && ./listen.sh).

# Length of one recording chunk, in seconds. 600 = 10 minutes.
CHUNK_SECONDS=600

# Silence detection.
# Audio quieter than SILENCE_THRESHOLD_DB counts as silence.
# A silence must last at least SILENCE_MIN_SECONDS to count.
# A chunk is skipped when the silence part is at least SILENCE_RATIO of it.
SILENCE_THRESHOLD_DB=-40
SILENCE_MIN_SECONDS=2
SILENCE_RATIO=0.90

# 1 = keep the audio file after a good transcription.
# 0 = delete the audio file after a good transcription.
KEEP_AUDIO=0

# Time of the daily Telegram message, 24-hour HH:MM, phone local time.
DIGEST_TIME="23:00"

# Telegram chat to send the daily text to.
TG_CHAT_ID="8328131204"

# Groq free tier limits (from 2026-12-14): about 100 requests and
# 2 hours of audio a day. Recording pauses when the audio budget is used,
# because more audio could not be transcribed for free.
MAX_REQUESTS_PER_DAY=100
MAX_AUDIO_SECONDS_PER_DAY=7200

# Groq speech-to-text API.
GROQ_URL="https://api.groq.com/openai/v1/audio/transcriptions"
GROQ_MODEL="whisper-large-v3-turbo"

# Telegram API.
TG_API="https://api.telegram.org"

# Groq rejects files over 25 MB. Bigger files are compressed first.
MAX_UPLOAD_BYTES=25000000

# Key files. They stay on the phone.
GROQ_KEY_FILE="$HOME/.groq_key"
TG_TOKEN_FILE="$HOME/.tg_token"

# Where listen log keeps its data.
DATA_DIR="$HOME/listen"
