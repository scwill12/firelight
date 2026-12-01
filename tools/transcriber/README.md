# Firelight transcriber

## Bottom line

- A small Docker service for the Unraid box. It downloads a book's audio from
  Audiobookshelf, transcribes it with Whisper, and serves word-level timings in
  book time. The phone does all the matching against the ebook; this service
  only transcribes.
- **Use sampled mode (`PUT /jobs/{id}?mode=sampled`) as the default for a large
  library.** It transcribes about 15% of a typical book (twenty-second windows
  every 2.5 minutes, plus either side of each chapter break). That is the share
  the phone checks against the ebook. Full transcripts take roughly seven times
  as long.
- On an i7-10700 with the default `small` model and 4 threads, a 10-hour book
  takes about 13–32 minutes sampled and 1.5–3.5 hours in full `[estimated]`.
  400 such books take about 4–9 days of continuous running sampled, and 25–58
  days in full `[estimated]`.
- The default backend sends nothing off the server. `BACKEND=groq` sends the
  book's audio to Groq. That is the owner's choice to make, and it is off by
  default.

## What it does

`PUT /jobs/{itemId}` queues a library item. A single background worker takes
jobs one at a time in the order they were queued. For each job it reads the
item from Audiobookshelf, fetches the audio, and runs faster-whisper with
`word_timestamps`, `vad_filter`, `condition_on_previous_text=False` (Whisper
loops and drifts over hours of audio otherwise) and `beam_size=BEAM_SIZE`. It
then adds each track's `startOffset` to every word, so all times are book time.
Finished transcripts, job states and partial work are stored under `DATA_DIR`,
so a restart loses nothing that was finished. A job that was running when the
service stopped is queued again and resumes from its last finished track or
window.

Full mode downloads one track at a time to `DATA_DIR/tmp`, transcribes it and
deletes it, so disk use never exceeds one track. Sampled mode does not
download whole tracks. ffmpeg reads each window straight from Audiobookshelf
with HTTP Range requests. Only if that fails for a track is the track
downloaded once, cut, and deleted.

## The contract

Every endpoint except `GET /health` requires `Authorization: Bearer <API_TOKEN>`,
compared in constant time; anything else gets 401. `itemId` must match
`^[A-Za-z0-9_-]{1,64}$`, else 400. Errors are `{"error": "message"}`.

| Request | Response |
| --- | --- |
| `GET /health` | 200 `{"ok":true,"model":"small","device":"cpu","backend":"local","version":1}` |
| `PUT /jobs/{itemId}[?mode=full\|sampled]` | 202 with the status object. Repeating it while queued, running or done changes nothing, with one exception: `full` replaces a `sampled` job. A failed job is queued again and resumes. An unknown `mode` gets 400. |
| `GET /jobs/{itemId}` | 200 status object, or 404 `{"state":"unknown"}` |
| `DELETE /jobs/{itemId}` | 204. Removes the job and its transcript; a running job is cancelled at its next check. |
| `GET /transcripts/{itemId}` | 200 transcript when the job is `done`, else 404. Gzipped when the request sends `Accept-Encoding: gzip`, as `URLSession` does. |

Status object:

```json
{"state":"running","mode":"sampled","progress":0.42,"error":null,"durationMs":36000000,"model":"small"}
```

`state` is `queued`, `running`, `done` or `failed`. In full mode, `progress` is
seconds transcribed divided by total seconds; in sampled mode it is windows
done divided by windows planned. `durationMs` stays null until the item has
been read from Audiobookshelf.

Transcript (compact JSON, with no whitespace):

```json
{"version":1,"itemId":"li_8f2","model":"small","mode":"full","durationMs":36000000,"language":"en","words":[["Call",61200],["me",61480]]}
```

Each word is `[text, startMs]`. `startMs` is book time in whole milliseconds,
and the text is Whisper's, trimmed, with empty words skipped. A sampled
transcript also carries `"windows":[[startMs,lengthMs],...]`, listing the
windows actually transcribed. `language` is `und` when it could not be
determined.

### The window plan

`transcriber/window_plan.py` must produce the same windows as the phone's
`AlignmentVerifier.plan`: 20 s clips every 150 s, one at the very end, one 6 s
into each chapter, and one ending 1.5 s before each chapter starts. Any start
closer than 20 s to the previous kept start is dropped. Chapter starts come
from the item's `media.chapters[].start`, converted to milliseconds and rounded
down. The expected lists in `tests/test_pure_logic.py` are the output of the
Swift function run on the same inputs. If either side changes, regenerate them
from Swift. A window is cut from the track that holds its start, trimmed at
that track's end, and skipped if the trim leaves less than 3 s.

## Setting it up on Unraid

1. **Get the image onto the server.** Copy this directory to
   `/mnt/user/appdata/firelight-transcriber/src`. Then, in the Unraid terminal,
   run `cd /mnt/user/appdata/firelight-transcriber/src && docker build -t firelight-transcriber:1 .`.
   An image built on an Apple-silicon Mac is arm64 and will not run on Unraid
   unless it was built with `docker buildx build --platform linux/amd64`.
2. **Make the two secrets.** For `API_TOKEN`, run `openssl rand -hex 32`; this
   is the value Firelight sends. For `ABS_TOKEN`, use an API key or a user's
   token from Audiobookshelf's settings. The account only needs read access to
   the libraries you want transcribed.
3. **Add the container.** Go to Docker > Add Container and fill in:
   - Repository `firelight-transcriber:1`; Network type `bridge`.
   - Port: container `8787`, host `8787`.
   - Path: container `/data`, host `/mnt/user/appdata/firelight-transcriber/data`.
     This holds transcripts, job state and the downloaded model (about 0.5 GB
     for `small`).
   - Variables: `ABS_URL` (for example `http://192.168.1.10:13378`, including
     any sub-path), `ABS_TOKEN`, `API_TOKEN`. Optionally add `MODEL`,
     `CPU_THREADS` and the others in the table below.
4. **Start it and check it.** `curl http://<unraid-ip>:8787/health` should
   return `"ok":true`. Unraid also shows the health state, from the image's own
   `HEALTHCHECK`. The first job downloads the model from Hugging Face; after
   that it is cached in `/data/models`.

`docker-compose.yml` does the same for a compose setup, reading the secrets
from a git-ignored `.env` beside it.

**Pointing Firelight at it:** Firelight needs two values, the service's base
URL (`http://<unraid-ip>:8787`) and `API_TOKEN`. The service speaks plain HTTP,
so keep it on the LAN. To reach it from outside the house, put it behind the
same TLS reverse proxy as Audiobookshelf rather than forwarding the port.

## Configuration

| Variable | Default | Meaning |
| --- | --- | --- |
| `ABS_URL` | required | Audiobookshelf base URL, sub-path included |
| `ABS_TOKEN` | required | Audiobookshelf API token; sent only as a header |
| `API_TOKEN` | required | What clients must send; the service will not start without it |
| `BACKEND` | `local` | `local` (faster-whisper on this machine) or `groq` |
| `MODEL` | `small` | faster-whisper model: `tiny`, `base`, `small`, `medium`, or the `.en` versions |
| `CPU_THREADS` | `4` | Threads for CTranslate2; leaves the rest of the CPU for the server |
| `DEVICE` | `auto` | `auto`, `cpu` or `cuda` |
| `COMPUTE_TYPE` | `int8` on CPU, `float16` on CUDA | CTranslate2 precision |
| `BEAM_SIZE` | `1` | 1 is fastest; 5 is Whisper's usual setting |
| `LANGUAGE` | detect | ISO code such as `en`. If unset, the first track's detected language is reused for the rest. |
| `GROQ_API_KEY` | required for `groq` | Never logged or written to disk |
| `GROQ_MODEL` | `whisper-large-v3-turbo` | Groq model name |
| `DATA_DIR` | `/data` | Jobs, transcripts, partial work, models |
| `PORT` | `8787` | Listening port |

## Speed on this hardware

Measured on an Apple M4 laptop, not on the server: CPU, int8, 4 threads,
beam 1, 39.1 s of spoken English, median of three runs. A real-time factor
(RTF) of 0.1 means one hour of audio takes six minutes. `[verified]`

| Model | RTF on M4 |
| --- | --- |
| `tiny.en` | 0.026 |
| `base.en` | 0.036 |
| `small.en` | 0.101 |
| `small` | 0.161 |

faster-whisper's README gives `small` int8 as 1477 MB of RAM. The smaller
models need less; their memory was not measured.

For the target server, an i7-10700 (8 cores, 48 GiB, no GPU) at `CPU_THREADS=4`, the
estimated RTF is 0.15–0.35 for `small`, 0.05–0.12 for `base` and 0.03–0.07 for
`tiny` `[estimated]`. The basis is faster-whisper's own published run of
`small` int8 on an i7-12700K with 8 threads and beam 5 (RTF 0.13), adjusted
for an older CPU, half the threads and beam 1. Memory is not a constraint at
48 GiB. Sampled windows carry a fixed cost per clip (an HTTP seek and a model
pass), so sampled mode runs somewhat slower per second of audio than these
figures suggest.

`scripts/estimate_workload.py` turns those figures into library totals using
the real window plan. For a 10-hour book with 30 chapters `[assumption]`, it
plans 270 windows, 15.0% of the audio:

| Model | Per book, sampled | Per book, full | 400 books, sampled | 400 books, full |
| --- | --- | --- | --- | --- |
| `small` | 13–32 min | 1.5–3.5 h | 3.7–8.8 days | 25–58 days |
| `base` | 4–11 min | 0.5–1.2 h | 1.2–3.0 days | 8–20 days |
| `tiny` | 3–6 min | 0.3–0.7 h | 0.8–1.8 days | 5–12 days |

All of these are `[estimated]`. Run one real book and read its RTF from the
log timestamps before you queue the library. Prefer `base` or `tiny` if the
backlog matters more than accuracy. The phone only needs enough correct words
in each window to find its place, so it tolerates the smaller models' errors
better than a reader of the transcript would.

## The Groq backend

With `BACKEND=groq`, **the book's audio is sent to Groq** for transcription.
That is the server owner's decision. The default, `local`, sends nothing off
the server. Groq's API is OpenAI-compatible: `POST
https://api.groq.com/openai/v1/audio/transcriptions` with `response_format=verbose_json`
and `timestamp_granularities[]=word`.

- Each track (or sampled window) is cut into 10-minute chunks with a 2 s
  overlap on each side and re-encoded as 16 kHz mono Opus at 32 kbit/s (about
  2.4 MB per chunk, against Groq's 25 MB free-tier cap). A word belongs to the
  chunk that owns its start time, so a word cut at one edge is heard whole by
  the other chunk, and nothing is counted twice.
- HTTP 429 and 5xx are retried. The service honours `Retry-After`; without it,
  it backs off exponentially, capped at 60 s, for up to 8 attempts. A
  `Retry-After` over 15 minutes means a quota, not a blip, so the job fails with
  that message and keeps its finished chunks; queue it again later and it
  resumes.
- Cost `[unverified: Groq's pricing page may change]`: at about $0.04 per audio
  hour for `whisper-large-v3-turbo`, 400 ten-hour books cost about $160 in full
  and about $24 sampled. Groq bills each request for at least 10 s. Groq's
  rate limits were not checked; a sampled library is about 108,000 requests.
- `/health` reports `"backend":"groq"`, the Groq model, and `"device":"cpu"`
  (the only local work is cutting audio).

## GPU variant (untested)

The CPU image is the one that was built and tested. For an NVIDIA card,
replace the first lines of the Dockerfile with
`FROM nvidia/cuda:12.4.1-cudnn-runtime-ubuntu22.04`, then install
`python3 python3-pip ffmpeg` with apt and use `pip3`. On Unraid, install the
Nvidia Driver plugin, then add `--runtime=nvidia` under Extra Parameters and
set `NVIDIA_VISIBLE_DEVICES=all`. `DEVICE=auto` picks CUDA when CTranslate2
can see it, and `/health` reports `"device":"cuda"`. CTranslate2 4.x expects
CUDA 12 and cuDNN 9 `[unverified]`.

## Development

```bash
python3.12 -m venv .venv && .venv/bin/pip install -r requirements-dev.txt
.venv/bin/python -m pytest              # no model, no network; ffmpeg tests skip without ffmpeg
TRANSCRIBER_SMOKE=1 .venv/bin/python -m pytest -s tests/test_smoke_whisper.py
```

The smoke test speaks two public-domain passages with macOS `say` and serves
them from a fake Audiobookshelf on localhost. It runs `tiny.en` through the
real client and queue, then checks each word's book time across both tracks.
Its sampled-mode test needs ffmpeg, so run it inside the image. Docker
Desktop on a Mac does not share `/private/tmp`, so copy the files in rather
than mounting them:

```bash
id=$(docker create -e TRANSCRIBER_SMOKE=1 -e TRANSCRIBER_SMOKE_AUDIO_DIR=/audio \
  --entrypoint sh firelight-transcriber:1 -c "pip install -q pytest && python -m pytest -s tests")
docker cp tests $id:/app/tests && docker cp pyproject.toml $id:/app/
docker cp /tmp/transcriber-smoke-audio $id:/audio && docker start -a $id; docker rm $id
```

`av` is pinned to 18.0.0 on purpose. faster-whisper 1.2.1 passes
`metadata_errors` to `av.open`, which PyAV 19 removed, and every decode then
fails with a `TypeError`.

### Audiobookshelf endpoints used

Checked against `advplyr/audiobookshelf` `master` on 2026-12-01:

- `GET /api/items/:id?expanded=1` returns `LibraryItem.toOldJSONExpanded()`.
  For a book, `media.tracks` comes from `Book.getTracklist`: each track is the
  audio file with `index`, `duration`, `ino` and the rest, plus a cumulative
  `startOffset` and `contentUrl = /api/items/{id}/file/{ino}`. `media.chapters`
  is `[{id, start, end, title}]` in seconds. A podcast has `mediaType:
  "podcast"` and no `tracks`, and the job fails with a message saying so.
- `GET /api/items/:id/file/:fileid` serves the file with Express `sendFile`.
  The service sends the token as `Authorization: Bearer`; ABS also accepts
  `?token=`, which this service never uses, so a token never appears in a URL
  or a log. In sampled mode the header is passed to ffmpeg on its command
  line, so it is visible in the container's own process list.
