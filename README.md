# listen log

An always-on voice recorder for Android, built from plain bash scripts for Termux.
It records what the phone hears in 10-minute chunks, skips the silent chunks,
turns the speech into text with the free Groq Whisper API, and sends the day's
text to your Telegram bot at 23:00.

No PC. No root. No paid service.

Audio leaves the phone only to Groq. Text leaves the phone only to Telegram.
Everything else stays in `~/listen` on the phone.

---

## What you need

- Your Samsung S24 FE. Android 8 or newer is enough.
- **Termux** from F-Droid: <https://f-droid.org/packages/com.termux/>
- **Termux:API** from F-Droid: <https://f-droid.org/packages/com.termux.api/>
- **Termux:Boot** from F-Droid: <https://f-droid.org/packages/com.termux.boot/>
- A free Groq account.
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

## 5. Get a free Groq key

1. In the phone browser, open <https://console.groq.com>.
2. Tap **Sign up**. Use Google or an email address. It is free.
3. After you log in, open **API Keys** in the left menu.
4. Tap **Create API Key**. Name it `listen-log`.
5. Copy the key. It starts with `gsk_`. Groq shows it only once.

The free tier gives about **100 transcription requests** and **2 hours of
audio** per day (from 2026-12-14). One 10-minute chunk is one request. So the
free tier fits 12 full chunks a day. listen log stops recording when that audio
budget is full, and starts again at midnight. See
[Free quota](#free-quota).

## 6. Get a Telegram bot token

1. In Telegram, search for **@BotFather** and open it.
2. Send `/newbot`.
3. Give the bot a name, for example `My listen log`.
4. Give it a username that ends in `bot`, for example `simba_listen_bot`.
5. BotFather sends a token that looks like `123456789:AAH...`. Copy it.
6. Open your new bot and send it `/start`. A bot cannot message you before
   you message it once.

The chat id is already set to `8328131204` in `config.sh`. To send the text to
another chat, change `TG_CHAT_ID` in `config.sh`.

## 7. Save the two keys

```bash
./keys.sh
```

Paste the Groq key at the first question, press Enter.
Paste the Telegram token at the second question, press Enter.

The script writes two files on the phone:

- `~/.groq_key`
- `~/.tg_token`

Both get permission `600`, so only Termux can read them. The keys are never in
the code and never in the git repo. You can replace a key at any time by
running `./keys.sh` again.

## 8. Test it

```bash
./listen.sh --test 60
```

Speak for 60 seconds. Termux prints the audio length, the silence part, and the
text that Groq heard. It takes about a minute.

The test deletes its audio and does not add the text to your day file.

If the test fails, see [Problems](#problems).

## 9. Start it

```bash
./listen.sh
```

It runs until you stop it. It records chunk after chunk.

Keep Termux alive: press the **Home** button, do not swipe Termux away from the
recent apps list. A notification says Termux holds a wake lock. That is normal
and it keeps Android from sleeping the recorder.

## 10. Start it automatically at boot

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
./listen.sh --status     # is it alive, how much is left today, last error
./listen.sh --stop       # stop recording and release the wake lock
./listen.sh              # start again
```

Example status:

```
listen log status

  state:           running (pid 12345)
  running for:     2h 05m
  microphone:      recording now
  chunks today:    7 recorded, 12 skipped as silence
  transcribed:     6 chunks
  requests left:   94 of 100 today
  audio left:      58m of 2h 00m today
  queue:           1 chunk(s) waiting to transcribe
  digest:          not sent yet (set for 23:00)
  last error:      none
  log file:        /data/data/com.termux/files/home/listen/listen.log
```

## What it does

1. Records one chunk with `termux-microphone-record`, 10 minutes by default.
   The audio is a mono AAC `.m4a` file at 64 kbit/s.
2. Runs `ffmpeg` silence detection on the chunk. If at least 90% of it is
   quieter than -40 dB, the chunk is deleted and counted as skipped. This
   saves your free quota.
3. Moves a chunk with speech into `~/listen/queue/` and asks Groq to
   transcribe it with `whisper-large-v3-turbo`.
4. Adds one line to `~/listen/2026-12-11.txt`: the time the chunk started, then
   the text.
5. Deletes the audio after a good transcription. Set `KEEP_AUDIO=1` in
   `config.sh` to keep the audio in `~/listen/audio/<day>/` instead.
6. At 23:00, sends the day file to Telegram in pieces under 4000 characters, in
   order. Text recorded after 23:00 goes out as a short extra message after
   midnight.
7. Repeats until you stop it.

Every step is inside a loop with a trap and a queue. One failed chunk or one
network error never stops the loop.

### HTTP 429 and the queue

Groq answers `429 Too Many Requests` when a limit is reached. listen log does
not throw the audio away. The chunk stays in `~/listen/queue/` and is tried
again after the next chunk, and again later. Only a good transcription removes
it. A file Groq refuses for a hard reason (for example HTTP 400) goes to
`~/listen/failed/` with its small `.meta` file, so you can look at it later.

### Free quota

Groq's free tier from 2026-12-14: about 100 requests and 2 hours of audio per
day. listen log counts both:

- It sends at most `MAX_REQUESTS_PER_DAY` requests.
- It records at most `MAX_AUDIO_SECONDS_PER_DAY` seconds of speech per day.
  When that is reached, recording pauses and starts again at midnight.

A 10-minute chunk is 600 seconds, so 2 hours of audio is 12 full chunks. Silence
skipping means most days use less than that. If you want to record more and
accept a queue, raise `MAX_AUDIO_SECONDS_PER_DAY` in `config.sh`.

### Files

```
~/listen/
  2026-12-11.txt     the day text, one line per chunk
  listen.log         log, rotated to listen.log.1 at 1 MB
  listen.log.1       the previous log
  queue/             chunks waiting for Groq
  failed/            chunks Groq refused, with their .meta file
  tmp/               the chunk being recorded
  state/             counters, pid file, digest state
  audio/             only when KEEP_AUDIO=1
```

The audio file is about 4.8 MB per 10 minutes. A full queue of 100 chunks is
about 480 MB. The phone needs that much free space only if it is offline or out
of quota for a long time.

## Settings

Edit `config.sh`, then restart: `./listen.sh --stop && ./listen.sh`.

| Setting | Default | Meaning |
| --- | --- | --- |
| `CHUNK_SECONDS` | `600` | Length of one chunk in seconds. |
| `SILENCE_THRESHOLD_DB` | `-40` | Quieter than this counts as silence. |
| `SILENCE_MIN_SECONDS` | `2` | Shortest silence that counts. |
| `SILENCE_RATIO` | `0.90` | Skip the chunk if this part is silence. |
| `KEEP_AUDIO` | `0` | `1` keeps audio after transcription. |
| `DIGEST_TIME` | `23:00` | Daily Telegram time, phone local time. |
| `TG_CHAT_ID` | `8328131204` | Where the daily text goes. |
| `MAX_REQUESTS_PER_DAY` | `100` | Groq request budget. |
| `MAX_AUDIO_SECONDS_PER_DAY` | `7200` | Groq audio budget, 2 hours. |

If the room is quiet and chunks are still skipped, lower
`SILENCE_THRESHOLD_DB` to `-45`. If chunks with speech get skipped, raise it to
`-35`.

## Battery, data and storage

Rough estimates for a phone like yours, with the screen off. Check your own
phone's battery screen after a day to see the real number:

- **Battery:** about **3 to 8% per hour** while it records. The microphone and
  the AAC encoder run the whole time. Your phone, your apps and your signal
  change this. Charge it during the day, or stop it at night.
- **Data:** about **4.8 MB per 10 minutes** of speech sent to Groq. One hour of
  speech is about 29 MB. A full free day (2 hours) is about 58 MB. Silence
  skipping cuts this a lot. Telegram text is a few KB per day.
- **Storage:** audio is deleted right after a good transcription, so usually
  only the current chunk is on disk. A long offline period can fill the queue
  (about 480 MB for 100 chunks). Day text files are tiny.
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

**`Groq rejected the key (HTTP 401)`**
The key is wrong or deleted. Make a new key at
<https://console.groq.com/keys> and run `./keys.sh` again.

**`Groq HTTP 429`**
Normal. The free limit was reached. The audio is safe in the queue. Check
`./listen.sh --status` for the requests left today.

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

- Audio goes to Groq's API only. Groq's free tier may use the audio to improve
  its service; read their terms if that matters to you.
- Text goes to your own Telegram bot.
- No other server sees anything.
- The phone records other people too. Check your local law before you record
  people who did not agree.
