#!/data/data/com.termux/files/usr/bin/bash
#
# listen log - save the two keys in files only this app can read.
#
set -u

GROQ_FILE="$HOME/.groq_key"
TG_FILE="$HOME/.tg_token"

echo "This writes two files on your phone:"
echo "  $GROQ_FILE"
echo "  $TG_FILE"
echo "Both get permission 600 (only Termux can read them)."
echo

printf 'Groq API key (starts with gsk_): '
read -r groq
groq=$(printf '%s' "$groq" | tr -d ' \r\n')
if [ -z "$groq" ]; then
  echo "No key typed. Nothing changed."
  exit 1
fi
case "$groq" in
  gsk_*) : ;;
  *) echo "Warning: this does not start with gsk_. Saving it anyway." ;;
esac
(umask 077; printf '%s\n' "$groq" > "$GROQ_FILE")
chmod 600 "$GROQ_FILE"
echo "Saved $GROQ_FILE"
echo

printf 'Telegram bot token (leave empty to keep the current file): '
read -r tg
tg=$(printf '%s' "$tg" | tr -d ' \r\n')
if [ -n "$tg" ]; then
  (umask 077; printf '%s\n' "$tg" > "$TG_FILE")
  chmod 600 "$TG_FILE"
  echo "Saved $TG_FILE"
else
  if [ -f "$TG_FILE" ]; then
    echo "Kept the existing $TG_FILE"
  else
    echo "No Telegram token. The daily message will not work until you run this again."
  fi
fi

echo
echo "Done. Next: ./listen.sh --test 60"
