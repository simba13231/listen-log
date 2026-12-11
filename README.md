# listen log

An always-on voice recorder for Android, built from plain bash scripts for Termux.
It records what the phone hears in 60-second chunks, skips the silent chunks,
turns the speech into text with the **free OVH Whisper API**, and sends the
day's text to your Telegram bot at 23:00.

No PC. No root. No paid service. **No account and no key for transcription.**

Audio leaves the phone only to OVH. Text leaves the phone only to Telegram.
Everything else stays in `~/listen` on the phone.

---

## What you need

- Your Samsung S24 FE. Android 8 or newer is enough.
- **Termux** from F-Droid: <https://f-droid.org/packages/com.termux/>
- **Termux:API** from F-Droid: <https://f-droid.org/packages/com.termux.api/>
- **Termux:Boot** from F-Droid: <https://f-droid.org/packages/com.termux.boot/>
- Telegram on the phone.

**Use the F-Droid versions of all three apps.** The Play Store build of Termux
does not work with the F-Droid add-ons. If you installed Termux from the Play
Store, remove it first.

---

## 1. Install the apps

1. Install Termux, Termux:API and Termux:Boot from the F-Droid links above.
2. Open **Termux:API** once. Tap nothing inside it. It has no screen.
3. Open **Termux:Boot** once. This lets it start scripts after a reboot.

## 2. Install the packages

Open Termux and type these lines one at a time. Tap Enter after each line.
Type `y` and Enter if it asks.

```bash
pkg update
pkg install termux-api ffmpeg jq curl git
```

`pkg update` can take a few minutes on the first run. That is normal.

## 3. Allow the microphone

The first recording asks for microphone permission. Tap **Allow**.

If you tapped "Deny" before, fix it here:
**Settings → Apps → Termux:API → Permissions → Microphone → Allow**.

## 4. Get this repo

```bash
git clone https://github.com/simba13231/listen-log.git ~/listen-log
cd ~/listen-log
chmod +x listen.sh status.sh keys.sh install.sh
```

If `git clone` says "command not found", run step 2 again.

## 5. Get a Telegram bot token

1. In Telegram, search for **@BotFather** and open it.
2. Send `/newbot`.
3. Give the bot a name, for example `My listen log`.
4. Give it a username that ends in `bot`, for example `simba_listen_bot`.
5. BotFather sends a token that looks like `123456789:AAH...`. Copy it.
6. Open your new bot and send it `/start`. A bot cannot message you before
   you message it once.

The chat id is already set to `8328131204` in `config.sh`. To send the text to
another chat, change `TG_CHAT_ID` in `config.sh`.

## 6. Save the Telegram token

```bash
./keys.sh
```

Paste the Telegram token at the first question, press Enter.
The second question asks for a Groq key. **Press Enter to skip it.** OVH needs
no key, so you do not need a Groq account.

The script writes `~/.tg_token` with permission `600`, so only Termux can read
it. The token is never in the code and never in the git repo.

## 7. Test it

```bash
./listen.sh --test 60
```

Speak for 60 seconds. Termux prints the audio length, the silence part, and the
text that OVH heard. It takes about a minute.

The test deletes its audio and does not add the text to your day file.

If the test fails, see [Problems](#problems).

## 8. Start it

```bash
./listen.sh
```

It runs until you stop it. It records chunk after chunk.

Keep Termux alive: press the **Home** button, do not swipe Termux away from the
recent apps list. A notification says Termux holds a wake lock. That is normal
and it keeps Android from sleeping the recorder.

## 9. Start it automatically at boot

```bash
./install.sh
```

This makes the folders and copies the boot script to
`~/.termux/boot/start-listen.sh`.

Reboot the phone once, then check:

```bash
./listen.sh --status
```

If it says "not running" after a reboot, see [Problems](#problems).

---

## Daily use

```bash
cd ~/listen-log
./listen.sh --status     # is it alive, what is in the queue, last error
./listen.sh --stop       # stop recording and release the wake lock
./listen.sh              # start again
```

Example status:

```
listen log status

  state:           running (pid 12345)
  running for:     2h 05m
  microphone:      recording now
  provider:        ovh (whisper-large-v3, free, no key)
  chunk length:    60s
  chunks today:    120 recorded, 12 skipped as silence
  transcribed:     118 chunks
  requests today:  120 (no daily cap)
  audio today:     1h 58m today (no daily cap)
  next upload:     ready (limit: 2 requests a minute)
  queue:           2 chunk(s), 0.9 MB
  digest:          not sent yet (set for 23:00)
  last error:      none
  log file:        /data/data/com.termux/files/home/listen/listen.log
```

## What it does

1. Records one chunk with `termux-microphone-record`, 60 seconds by default.
   The audio is a mono AAC `.m4a` file at 64 kbit/s, about 480 KB.
2. Runs `ffmpeg` silence detection on the chunk. If at least 90% of it is
   quieter than -40 dB, the chunk is deleted and counted as skipped. This
   saves data and queue space.
3. Moves a chunk with speech into `~/listen/queue/` and asks OVH to transcribe
   it with `whisper-large-v3`.
4. Adds one line to `~/listen/2026-12-11.txt`: the time the chunk started, then
   the text. An empty transcript adds no line.
5. Deletes the audio after a good transcription. Set `KEEP_AUDIO=1` in
   `config.sh` to keep the audio in `~/listen/audio/<day>/` instead.
6. At 23:00, sends the day file to Telegram in pieces under 4000 characters, in
   order. Text recorded after 23:00 goes out as a short extra message after
   midnight.
7. Repeats until you stop it.

Every step is inside a loop with a trap and a queue. One failed chunk or one
network error never stops the loop.

### OVH is free and needs no key

OVH AI Endpoints serves Whisper for free without an account. You do not need a
key, a card or a sign-up. The script sends no `Authorization` header.

The anonymous limits are:

- **60 seconds of audio per request.** So one chunk is 60 seconds. Audio from
  an older version, or a longer chunk, is cut into 60-second pieces before
  upload. A chunk that is only a little too long is trimmed instead.
- **10 MB per request.** A 60-second chunk is about 480 KB, far under this.
- **2 requests a minute, per IP and per model.** listen log sends at most one
  request every 31 seconds, so a burst cannot trip this limit.

Two requests a minute is 2 minutes of audio a minute. That is about the same
speed as talking. When more speech is waiting, it sits in the queue and goes
out in order, one chunk every 31 seconds at most. A normal 60-second chunk is
transcribed within a minute or two of being recorded.

If OVH answers `429 Too Many Requests`, the script reads the `Retry-After`
header, or waits 60 seconds, then carries on. The audio stays in the queue.
A very long `Retry-After` is capped at 1 hour, so a mistake in the header
cannot stop transcription for days.

If OVH rejects the model name `whisper-large-v3`, the script tries
`whisper-large-v3-turbo` once, then stops with a clear error in the log. The
chunk stays in the queue.

### The queue and its size guard

Audio never goes away because a request failed. Only a good transcription
deletes a chunk from the queue.

The queue has a guard: when it grows past **2 GB** or **48 hours of audio**,
whichever comes first, the oldest audio is deleted and the deletion is logged.
48 hours is reached first (about 1.4 GB at 64 kbit/s). This only happens when
the phone is offline for a long time, not in normal use.

### Optional Groq backup

OVH needs no key, but you can add a second service for bad days:

1. Make a free key at <https://console.groq.com/keys>.
2. Run `./keys.sh` and paste it at the Groq question.

Then, if OVH is rate limited (HTTP 429), or OVH fails for more than 3 minutes,
a chunk that fits Groq's 10-minute limit is sent to Groq instead. Without a
key, the chunk simply stays in the queue for OVH. Either way, no chunk is lost.

Groq is only a backup. The daily free limit on Groq is small, so do not set
`PROVIDER="groq"` unless you know you have the quota.

### Daily limits

`MAX_REQUESTS_PER_DAY` and `MAX_AUDIO_SECONDS_PER_DAY` are **0** by default,
which means **no daily limit**. OVH has no daily cap, so recording never pauses
for a quota. Set either value to a number if you want a cap. When a cap is
reached, recording pauses until midnight.

### Files

```
~/listen/
  2026-12-11.txt     the day text, one line per chunk
  listen.log         log, rotated to listen.log.1 at 1 MB
  listen.log.1       the previous log
  queue/             chunks waiting for OVH
  failed/            chunks OVH refused, with their .meta file
  tmp/               the chunk being recorded
  state/             counters, pid file, digest state
  audio/             only when KEEP_AUDIO=1
```

A 60-second chunk is about 480 KB. A full day of 10 hours of speech is about
288 MB. A full queue is capped at 48 hours, about 1.4 GB.

## Settings

Edit `config.sh`, then restart: `./listen.sh --stop && ./listen.sh`.

| Setting | Default | Meaning |
| --- | --- | --- |
| `PROVIDER` | `ovh` | `ovh` (free, no key) or `groq` (needs a key). |
| `CHUNK_SECONDS` | `60` | Length of one chunk in seconds. OVH allows 60. |
| `SILENCE_THRESHOLD_DB` | `-40` | Quieter than this counts as silence. |
| `SILENCE_MIN_SECONDS` | `2` | Shortest silence that counts. |
| `SILENCE_RATIO` | `0.90` | Skip the chunk if this part is silence. |
| `KEEP_AUDIO` | `0` | `1` keeps audio after transcription. |
| `DIGEST_TIME` | `23:00` | Daily Telegram time, phone local time. |
| `TG_CHAT_ID` | `8328131204` | Where the daily text goes. |
| `OVH_MAX_SECONDS` | `60` | Hard anonymous audio limit per request. |
| `OVH_MIN_INTERVAL_SECONDS` | `31` | At most one OVH request in this time. |
| `OVH_429_WAIT` | `60` | Wait after 429 when there is no Retry-After. |
| `OVH_MAX_WAIT_SECONDS` | `3600` | Longest wait taken from Retry-After. |
| `OVH_DOWN_MINUTES` | `3` | OVH failure time before the Groq backup. |
| `MAX_REQUESTS_PER_DAY` | `0` | `0` = no daily request cap. |
| `MAX_AUDIO_SECONDS_PER_DAY` | `0` | `0` = no daily audio cap. |
| `QUEUE_MAX_BYTES` | `2000000000` | Queue size guard, about 2 GB. |
| `QUEUE_MAX_SECONDS` | `172800` | Queue audio guard, 48 hours. |

If the room is quiet and chunks are still skipped, lower
`SILENCE_THRESHOLD_DB` to `-45`. If chunks with speech get skipped, raise it to
`-35`.

## Battery, data and storage

Rough estimates for a phone like yours, with the screen off. Check your own
phone's battery screen after a day to see the real number:

- **Battery:** about **3 to 8% per hour** while it records. The microphone and
  the AAC encoder run the whole time. Your phone, your apps and your signal
  change this. Charge it during the day, or stop it at night.
- **Data:** about **480 KB per minute** of speech sent to OVH. One hour of
  speech is about 29 MB. Ten hours is about 288 MB. Silence skipping cuts this
  a lot. Telegram text is a few KB per day.
- **Storage:** audio is deleted right after a good transcription, so usually
  only the current chunk is on disk. A long offline period can fill the queue
  (capped at about 1.4 GB). Day text files are tiny.
- **CPU:** `ffmpeg` checks each chunk for a few seconds. That is small.

The wake lock keeps the CPU awake while the screen is off. Android shows a
notification for it. Without the wake lock, Samsung's battery saver stops the
recorder.

## Problems

**`Missing: termux-microphone-record`**
You did not install the Termux:API app, or you did not open it once. Install it
from F-Droid, then run `pkg install termux-api` again.

**Recording start error / no audio**
Android blocked the microphone. Go to **Settings → Apps → Termux:API →
Permissions → Microphone → Allow**.

**`OVH rate limit (HTTP 429)`**
Normal when the queue is busy. The audio is safe in the queue and goes out
again after the wait. Check `./listen.sh --status` for the next upload time.
Do not start two copies of the script on the same phone.

**`OVH rejected both model names`**
OVH changed its model list. Look at
<https://www.ovhcloud.com/en/public-cloud/ai-endpoints/catalog/> and set
`OVH_MODEL` in `config.sh` to the current Whisper model name. The audio waits
in the queue until you do.

**`Groq rejected the key (HTTP 401)`**
Only used with the optional backup. Make a new key at
<https://console.groq.com/keys> and run `./keys.sh` again, or leave the key
out.

**The test prints "no speech"**
Speak louder or closer to the phone. The phone's microphone is at the bottom
edge.

**It stops when the screen goes off**
Turn off battery optimization for Termux:
**Settings → Battery → Background usage limits → Never sleeping apps → add
Termux**. Also add Termux:API and Termux:Boot. On One UI the path can differ
slightly; look for "Unrestricted" in the Termux app battery settings.

**It does not start after a reboot**
1. Install Termux:Boot from F-Droid and open it once.
2. Run `./install.sh` again.
3. Check that `~/.termux/boot/start-listen.sh` exists.
4. Look at `~/listen/boot.log` for an error.
5. Set Termux to Unrestricted battery use.

**"already running" but status says not running**
The pid file is old. Delete it and start again:

```bash
rm -f ~/listen/state/listen.pid
./listen.sh
```

**I want to see the raw log**

```bash
tail -n 50 ~/listen/listen.log
```

## How to turn it off completely

Stop the recorder:

```bash
cd ~/listen-log
./listen.sh --stop
```

Stop it from starting at boot:

```bash
rm -f ~/.termux/boot/start-listen.sh
```

Remove all data (day text files, queue, log):

```bash
rm -rf ~/listen
```

## Privacy

- Audio goes to OVH's AI Endpoints API. Read their terms if that matters to
  you.
- If you save a Groq key, audio can also go to Groq when OVH fails.
- Text goes to your own Telegram bot.
- No other server sees anything.
- The phone records other people too. Check your local law before you record
  people who did not agree.
