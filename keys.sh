#!/data/data/com.termux/files/usr/bin/bash
#
# listen log - save the Telegram token, and optionally the Groq and
# Deepgram keys. Press Enter to skip either key.
#
set -u

GROQ_FILE="$HOME/.groq_key"
DEEPGRAM_FILE="$HOME/.deepgram_key"
TG_FILE="$HOME/.tg_token"

echo "This writes key files on your phone:"
echo "  $TG_FILE       (needed to send text to Telegram)"
echo "  $GROQ_FILE     (optional, first try for transcription)"
echo "  $DEEPGRAM_FILE (optional, second try for transcription)"
echo "OVH needs no key and is the last try."
echo "All files get permission 600 (only Termux can read them)."
echo

printf 'Telegram bot token: '
read -r tg
tg=$(printf '%s' "$tg" | tr -d ' \r\n')
if [ -n "$tg" ]; then
  case "$tg" in
    *:*) : ;;
    *) echo "Warning: a bot token usually has a ':' in it. Saving it anyway." ;;
  esac
  (umask 077; printf '%s\n' "$tg" > "$TG_FILE")
  chmod 600 "$TG_FILE"
  echo "Saved $TG_FILE"
elif [ -f "$TG_FILE" ]; then
  echo "Kept the existing $TG_FILE"
else
  echo "No Telegram token. Telegram messages will not work until you run this again."
fi
echo

printf 'Groq API key (optional, press Enter to skip): '
read -r groq
groq=$(printf '%s' "$groq" | tr -d ' \r\n')
if [ -n "$groq" ]; then
  case "$groq" in
    gsk_*) : ;;
    *) echo "Warning: this does not start with gsk_. Saving it anyway." ;;
  esac
  (umask 077; printf '%s\n' "$groq" > "$GROQ_FILE")
  chmod 600 "$GROQ_FILE"
  echo "Saved $GROQ_FILE"
else
  if [ -f "$GROQ_FILE" ]; then
    echo "Kept the existing $GROQ_FILE"
  else
    echo "No Groq key. That is fine: the next service is tried instead."
  fi
fi
echo

printf 'Deepgram API key (optional, press Enter to skip): '
read -r deepgram
deepgram=$(printf '%s' "$deepgram" | tr -d ' \r\n')
if [ -n "$deepgram" ]; then
  (umask 077; printf '%s\n' "$deepgram" > "$DEEPGRAM_FILE")
  chmod 600 "$DEEPGRAM_FILE"
  echo "Saved $DEEPGRAM_FILE"
else
  if [ -f "$DEEPGRAM_FILE" ]; then
    echo "Kept the existing $DEEPGRAM_FILE"
  else
    echo "No Deepgram key. That is fine: OVH is still tried last."
  fi
fi

echo
echo "Done. Next: ./listen.sh --test 60"
