# listen log

An always-on voice recorder for Android, built from plain bash scripts for Termux.
It records what the phone hears in 60-second chunks, skips the silent chunks,
turns the speech into text with the **free OVH Whisper API**, and sends each
line to your Telegram bot as soon as it is ready. A short summary follows at
23:00.

No PC. No root. No paid service. **No account and no key for transcription.**

Audio leaves the phone only to OVH, and only over Wi-Fi by default. Text
leaves the phone only to Telegram. Everything else stays in `~/listen` on the
phone.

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

Speak for 60 seconds. It takes about a minute.

The test prints every step, so a failure is easy to see:

1. The commands it found, and the recorder state.
2. The recording file path, and whether the recorder started.
3. The file size after recording.
4. The audio length, format, sample rate and channels.
5. The mean loudness, the peak loudness, and the silence part.
6. The Wi-Fi check and the model name.
7. The exact HTTP status and the first 300 characters of the reply.
8. The text, or the reason it is empty.

The test deletes its audio and does not add the text to your day file. It does
not send anything to Telegram.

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
  mode:            instant (each line sent now)
  chunk length:    60s
  wifi:            on Wi-Fi
  audio:           deleted after transcription (KEEP_AUDIO=0)
  chunks today:    120 recorded, 12 skipped as silence
  transcribed:     118 chunks
  requests today:  120 (no daily cap)
  audio today:     1h 58m today (no daily cap)
  next upload:     ready (limit: 2 requests a minute)
  queue:           2 chunk(s), 0.9 MB
  telegram:        0 text(s) waiting, last sent 2026-12-11 22:58
  rejected:        0 chunk(s), audio deleted
  summary:         not sent yet (set for 23:00)
  last error:      none
  log file:        /data/data/com.termux/files/home/listen/listen.log
```

## What it does

1. Records one chunk with `termux-microphone-record`, 60 seconds by default.
   The audio is a mono AAC `.m4a` file at 64 kbit/s, about 480 KB.
2. Runs `ffmpeg` silence detection on the chunk. If at least 90% of it is
   quieter than -40 dB, the chunk is deleted and counted as skipped. This
   saves data and queue space.
3. Moves a chunk with speech into `~/listen/queue/`.
4. Before each upload, checks the network. With `ALLOW_CELLULAR=0`, which is
   the default, it uploads only when the phone is on Wi-Fi. On mobile data the
   chunk stays in the queue and the log says it is waiting for Wi-Fi. Recording
   continues; recording itself uses no mobile data.
5. Asks OVH to transcribe the chunk with `whisper-large-v3`.
6. Adds one line to `~/listen/2026-12-11.txt`: the time the chunk started, then
   the text. An empty transcript adds no line.
7. With `MODE=instant`, sends that one line to Telegram at once, in order,
   with the time in front. If Telegram fails, the line waits in
   `~/listen/tgqueue/` and is retried. A line is never sent twice.
8. Deletes the audio as soon as the text is saved. With
   `KEEP_AUDIO=1` the audio is moved to `~/listen/audio/<day>/` instead.
9. At 23:00, sends a short summary: the number of lines and the first and last
   time. The text itself already went out during the day.
10. Repeats until you stop it.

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

### Sending the text to Telegram

`MODE=instant` is the default. Each transcript goes to Telegram at once, in
order, with the chunk time in front. A 60-second chunk normally arrives a few
seconds after it ends.

If Telegram is slow or offline, the line goes into `~/listen/tgqueue/` and the
loop retries it. Each message has a number. A message is removed from the
queue after Telegram accepts it, and the last accepted number is saved, so a
retry never sends a line twice. Lines go out in order.

At 23:00 a short summary follows: the number of lines and the first and last
time. The full text is not sent again. With `MODE=daily` the whole day's text
goes out at 23:00 instead, as before.

### Wi-Fi only

`ALLOW_CELLULAR=0` is the default. Before every upload, listen log checks the
network with `termux-wifi-connectioninfo`. If that cannot answer, it checks the
default route in `/proc/net/route` and accepts only a Wi-Fi interface such as
`wlan0`.

When neither check shows Wi-Fi, no upload starts. The chunk stays in the
queue and the log says `Waiting for Wi-Fi`. Recording continues normally. When
Wi-Fi comes back, the queue drains in order.

If the check cannot tell, it waits instead of using mobile data. To allow
uploads over mobile data, set `ALLOW_CELLULAR=1`.

On Android 13 and newer, `termux-wifi-connectioninfo` may need the **Location**
permission for Termux:API. Without it the command returns an error, and the
route check is used. The route check needs no permission and works on Android
14 and 15 without root.

### Audio and storage

Audio is deleted as soon as the text is saved. The text is in the day file and,
in instant mode, in the Telegram queue, so the audio is not needed again. Set
`KEEP_AUDIO=1` to keep it in `~/listen/audio/<day>/` instead.

A chunk that OVH rejects for good is also deleted, after the reason is written
to `~/listen/failed/<name>.reason`. No audio is kept for a rejected chunk when
`KEEP_AUDIO=0`.

Audio that has not been transcribed is never deleted by the cleanup. Only the
queue size guard can remove the oldest waiting chunk, and only when the queue
passes 2 GB or 48 hours.

On start, listen log deletes leftover audio older than `AUDIO_MAX_AGE_HOURS`
(24 by default) in `tmp/`, `failed/` and the kept-audio folder, then prints one
line with the freed space.

### The queue and its size guard

Audio never goes away because a request failed. A good transcription, or a
chunk the service rejects for good, removes it from the queue.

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
  tgqueue/           text waiting for Telegram (numbered, in order)
  failed/            .reason files for chunks refused for good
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
| `MODE` | `instant` | `instant` sends each line now; `daily` sends at 23:00. |
| `KEEP_AUDIO` | `0` | `1` keeps audio after transcription. |
| `ALLOW_CELLULAR` | `0` | `1` allows uploads over mobile data. |
| `AUDIO_MAX_AGE_HOURS` | `24` | Old leftover audio is deleted at start. |
| `DIGEST_TIME` | `23:00` | Daily summary time, phone local time. |
| `TG_CHAT_ID` | `8328131204` | Where the text goes. |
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

**The test prints no text**

The test now prints every step. Look at the last step number:

- It stops at step 1: a command is missing. Install it with
  `pkg install termux-api ffmpeg jq curl`.
- It stops at step 3, or says the recorder wrote no file: the microphone is
  blocked or another app holds it. See the next two entries.
- It stops at step 4: ffmpeg cannot read the file. Run `pkg install ffmpeg`.
  If it still fails, keep `~/listen/listen.log` and send it to me.
- It stops at step 6 on mobile data: connect to Wi-Fi, or set
  `ALLOW_CELLULAR=1`.
- Step 7 shows the HTTP status and the reply. A status other than 200 is the
  cause.
- Step 8 says the transcript is empty. Speak louder or closer to the phone.
  The microphone is at the bottom edge.

Run `tail -n 50 ~/listen/listen.log` for the same steps with time stamps.

**`Missing: termux-microphone-record`**
You did not install the Termux:API app, or you did not open it once. Install it
from F-Droid, then run `pkg install termux-api` again.

**The recorder says "unknown option" or prints its usage**
Your Termux:API app is old. Update it from F-Droid. The script then tries the
simple record form without format flags.

**Recording start error / no audio**
Android blocked the microphone. Go to **Settings → Apps → Termux:API →
Permissions → Microphone → Allow**. Close calls and voice notes that hold the
microphone, then run the test again.

**`NOT on Wi-Fi - uploads wait` in the status**
The phone is on mobile data. Recording continues and nothing is lost. Connect
to Wi-Fi to upload. On Android 13 and newer, allow **Location** for Termux:API
if you want the direct Wi-Fi check; the route check works without it.

**Telegram sends nothing**
Check `./listen.sh --status`: the `telegram:` line shows how many lines wait.
The `last error:` line shows the HTTP status. Re-run `./keys.sh` if the token
is wrong, and send `/start` to your bot once.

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

- Audio goes to OVH's AI Endpoints API, and only over Wi-Fi by default. Read
  their terms if that matters to you.
- Audio is deleted after transcription. No copy stays on the phone unless you
  set `KEEP_AUDIO=1`.
- If you save a Groq key, audio can also go to Groq when OVH fails.
- Text goes to your own Telegram bot.
- No other server sees anything.
- The phone records other people too. Check your local law before you record
  people who did not agree.
