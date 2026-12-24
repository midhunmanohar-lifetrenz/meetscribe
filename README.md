# MeetScribe

A small macOS menu-bar app that records your meetings (Google Meet, Zoom, Teams, Slack
huddles, ...) **without a bot joining the call**, turns them into a conversation
transcript **on your Mac**, and lets **Claude** prepare the minutes (MOM) and other
documents from them.

- **Meeting audio**: what your Mac plays, captured with a Core Audio process tap
  (macOS 14.4+). The other people hear nothing different and no audio driver is installed.
- **Your microphone**: a separate track, so the transcript knows which lines are yours.
- **Conversation transcript** (macOS 26+): Apple's on-device speech recognition, no
  cloud service.
- **Claude connector**: Claude (the desktop app or Claude Code) reads the meetings you
  send it and saves the MOM back with the recording.

Done: Phase 1 (record and save) and Phase 2 (transcripts, Claude connector, clearing
recordings). Next: calendar automation (Phase 4) and polish.

**Help is built in:** click **?** at the top right of the panel (or open
`meetscribe://help`) for the guide with screenshots and four short training videos,
inside MeetScribe and offline. Settings > Claude > *How it works…* opens the Claude part.

**Docs:** [Tutorial](docs/tutorial/Tutorial.md) ([PDF](docs/tutorial/MeetScribe-Tutorial.pdf)),
[training videos](docs/videos/) (four narrated videos, under a minute each), and
[test cases](docs/testing/TestCases.md) ([Excel](docs/testing/MeetScribe-Test-Cases.xlsx)).

## Use it

1. Click the waveform icon in the menu bar.
2. Optionally type a meeting title and, in **With**, the other participants' names
   (e.g. `Vandha`), check the **Spoken language** (for English mixed with Malayalam,
   Hindi, Tamil and other Indian languages: *Mixed Indian languages*), then
   **Start Recording**.
   - **All Mac audio** (default) records everything the Mac plays.
   - **Meeting apps** records only browsers and meeting apps (Chrome and the Google Meet
     app, Safari, Edge, Zoom, Teams, Slack, Webex...), so music and alert sounds stay
     out. FaceTime calls need **All Mac audio** to be safe.
3. While recording, the menu bar shows a timer and the panel shows live levels for
   *Meeting audio* and *Microphone*. If the meeting audio meter stays flat while people
   are talking, press the **Reconnect** arrow next to it (a warning also appears after a
   long silence).
4. **Pause** / **Resume** for a break or a part that should not be recorded. While paused
   nothing is written (capture keeps running, so resuming is instant), the timer stands
   still and the menu bar shows a pause sign. The saved tracks skip the paused parts and
   stay aligned with each other, so the transcript's times match the recording;
   `session.json` lists the pauses (seconds from the start).
5. **Stop & Save** (also while paused). Saving and transcribing happen in the
   background, so you can start the next meeting right away.

Each recording in **Recent recordings** has:

| Button | What it does |
|---|---|
| ▶ | Plays `meeting.m4a` (both sides mixed) |
| Speech bubble | Opens the transcript (filled when ready, orange when the last re-run failed and the previous transcript was kept; a ring while transcribing) |
| ✨ Send to Claude | Shares this meeting with the Claude connector, copies a request for the MOM and, when the Claude app has loaded MeetScribe, opens a new Claude chat with the request typed in (purple once shared). A message under the row always says what happened or what is missing |
| ⋯ | Show in Finder, Open Transcript, documents Claude saved (e.g. `MOM - Weekly sync.md`), **Participant Names…**, **Transcribe Again** / **Transcribe Again In** another language, Stop Sharing with Claude, **Move to Trash…** |

The panel lists the six newest recordings (plus older ones whose save failed). **Show
all N recordings…** lists every recording, with a search by title, participant or date
(`2026-12-03`). When the panel would be taller than the screen, its middle scrolls;
Quit and Launch at login stay visible.

**Clear…** at the top of the list moves every recording folder to the Trash after you
confirm, including folders with a damaged `session.json` (folders that are not
recordings, such as one you made for archiving, are left alone). Recordings that are being
recorded, saved or transcribed (here or by another copy of MeetScribe) are kept, and the
message counts what was moved, kept and could not be moved. The Trash can restore them
until it is emptied.

Which microphone: the one your meeting app (Chrome/Meet, Zoom, Teams...) is already
using, otherwise the system default. Virtual "share computer sound" devices are never
picked. MeetScribe never changes the microphone's settings. Muting yourself in the
meeting app does **not** mute MeetScribe's microphone track.

Devices can change mid-meeting (AirPods connecting, headset unplugged, a different
output selected). The recording follows; if a device disappears, the panel says so and
MeetScribe keeps retrying until it is back. Any gap is kept as silence, so both tracks
stay in sync with the clock, and `session.json` notes how long a device was missing.

If a save does not complete (for example the disk filled up), the recording shows
*Not fully saved* with a **Retry** button; the raw audio is kept until a save succeeds.

Only one copy of MeetScribe runs at a time: opening a second copy hands any
`meetscribe://` command to the running one and quits.

The first time you record, macOS asks for two permissions (System Audio Recording,
then Microphone). It is best to allow them once from the panel's **Allow…** buttons
before your first real meeting:

| Permission | Where to change it later |
|---|---|
| Microphone | System Settings > Privacy & Security > Microphone |
| System Audio Recording | System Settings > Privacy & Security > Screen & System Audio Recording (System Audio Recording Only) |

Without System Audio Recording, recording does not start (the panel says why). Without
the microphone, only the meeting audio is recorded. After switching a permission on in
System Settings, quit and reopen MeetScribe. Transcription needs no extra permission.

## Transcripts

When **Settings > Transcribe after each meeting** is on (the default), MeetScribe
transcribes both tracks on the Mac after every Stop & Save (Apple Speech, macOS 26+; a
one-hour meeting takes about a minute) and writes a conversation:

```
**[00:26] Midhun:** Can we close the lab module today?
**[00:31] Vandha:** QA needs one more day for the barcode labels.
```

- Your microphone is labelled with **your name** (Settings); the meeting audio is the
  participant's name in a 1-to-1 call (the **With** field), otherwise **Others**.
- On speakers (no headphones) the microphone also hears the other side. Words on your
  track count as that echo only as a run of words that are also in the meeting audio at
  practically the same moment (within half a second), arriving with a steady delay as a
  real echo does; a run of two needs a word that is not a short function word. Those are
  left out (a misheard word inside such a run too), a line that was only echo is dropped,
  and the footer says in how many lines this happened. Words that coincide by chance when
  you talk over each other, and your reply just before or after, are kept.
- **Spoken language** (Start card) = **Settings > Transcript language**: English (India)
  by default; also English (US/UK), *Mixed Indian languages*, and Malayalam, Hindi,
  Tamil, Telugu, Kannada, Marathi, Bengali and Gujarati where this Mac's recogniser
  supports them. Languages not yet on the Mac download once from Apple. Each recording
  keeps the language chosen when it started (`language` in `session.json`) for its first
  transcript. **Transcribe Again In** (⋯ menu) redoes one meeting in another language.
  The recogniser only hears the language it is given: a meeting in Malayalam and English
  transcribed as English gets wrong English words for the Malayalam parts.
- **Settings > Names and terms to recognise** (e.g. `Lifetrenz, LIS, Vandha`) help the
  recogniser. They also fix one kind of near miss: a name heard without (or with an
  extra) "h" ("Vanda" -> "Vandha", "Midun" -> "Midhun"), for single-word names of 5+
  letters, only a capitalised word in a name position (mid-sentence, or followed by a
  comma), never a common word and never when two names fit. Any other difference may be
  a different person ("Deepak" is not "Deepa", "Arun" is not "Arjun"), so it is left as
  heard. Your name and the participants count as names too. The meeting's title and its
  words are also given to the recogniser as hints (not used to rewrite names).
- If transcribing again fails (say, in a language this Mac does not support), the
  previous transcript is kept and stays readable by you and Claude.
- Recordings made before Phase 2 can be transcribed with the speech-bubble button.
- Machine transcripts misspell some names and terms ("maiden" for "Midhun");
  Claude reads them in context.

## Claude

**Connect once:** Settings > Claude > **Connect to Claude**. This registers the
MeetScribe connector (an MCP server inside MeetScribe.app) with:

- the **Claude desktop app**: an entry in
  `~/Library/Application Support/Claude/claude_desktop_config.json` (the previous file is
  kept as `claude_desktop_config.json.meetscribe-backup`). **Quit and reopen Claude once**:
  it reads its connectors only when it starts. Until then Settings says *waiting for
  Claude to restart*; afterwards *in use (loaded HH:MM)*. MeetScribe knows from the
  connector's heartbeat file and from the connector processes Claude is running.
- **Claude Code**: `claude mcp add -s user meetscribe -- /Applications/MeetScribe.app/Contents/MacOS/meetscribe-mcp`
  (MeetScribe finds `claude` through your login shell, the usual install places, or the
  copy inside the Claude app; it never edits `~/.claude.json` itself). **Start a new
  Claude Code session**: sessions that were already open don't see MeetScribe. If the
  `claude` command is not found, Settings offers **Copy Command** to add it by hand.

**Then, per meeting:** press ✨ **Send to Claude**. When the Claude app has loaded
MeetScribe, a new Claude chat opens with the request typed in; press Return. The request
names the meeting (title, time and meeting id, never the participants or the transcript)
and asks for two documents in English: the minutes of meeting (attendees, purpose, discussion
by topic, decisions, action items with owner and due date, open questions, next meeting),
headed *Minutes of Meeting: <title>* and saved as `MOM - <title>`, and a meeting summary
(5 to 8 lines and 3 to 5 key takeaways), headed *Meeting Summary: <title>* and saved as
`Summary - <title>` (`… 2` if taken; plain `MOM` / `Summary` for an untitled meeting). Claude
must use only what was said and mark unclear names or terms `[unclear]`. The
same request is on the clipboard for Claude Code or if the chat box stays empty. Even when
Claude saves a plain "MOM" (or "Minutes", "MOM 2", "Summary"), the connector stores it under the
meeting's name. Or just ask, for example:

> Prepare the MOM and summary for my latest MeetScribe meeting and save them.
> What did Vandha say about the barcode printer this week?
> Draft a follow-up email to the attendees with the action items.

The connector offers Claude these tools: `list_meetings`, `get_transcript` (its first
line names the meeting and its `meeting_id`), `search_transcripts`, `get_meeting` and
`save_document`. "latest" means the meeting you shared most recently (with *Share all*
on: the newest recording, unless another meeting was shared after it); a title that
matches more than one meeting makes Claude ask which one, and a search that matches
nothing says so. `save_document` takes only a `meeting_id`, writes only into that
meeting's `documents/` folder, and replaces a document only with `overwrite` (Claude is
told to ask you first), keeping every replaced version (`<name> (previous).md`,
`<name> (previous 2).md`, …). If MeetScribe is not running, a meeting still waiting to be
saved or transcribed is reported as interrupted, with a hint to open MeetScribe. In the Claude
desktop app the **Minutes and summary of a meeting** prompt (+ menu > MeetScribe) asks for
the same two documents: the standard MOM (attendees, agenda, discussion, decisions, an
action-items table, open questions, next meeting) and the meeting summary. Claude's other
skills can turn the result into a Word file, a Google Doc, an email draft or a BRD.

**Privacy:** Claude only sees meetings you send with ✨ (unless you turn on *Share all
meetings with Claude*), and only when you ask it something. For those meetings it can
read the title, times, length, participant names, capture details, warnings, the
transcript and the documents list; never audio or file paths. An unshared meeting is
never named (Claude may only hear that a newer, unshared recording exists). ⋯ > Stop
Sharing with Claude hides one meeting again; Settings > Stop Sharing All hides all of
them. Audio never leaves the Mac.

## Where recordings go

`~/Library/Application Support/MeetScribe/Recordings/<date time title>/`
(use **Open Folder** in the panel):

| File | What it is |
|---|---|
| `meeting.m4a` | Both tracks mixed, for listening |
| `system.m4a` | Meeting audio only (the other participants) |
| `mic.m4a` | Your microphone only |
| `transcript.md` | The conversation, readable in any text editor |
| `transcript.json` | The same with timings, read by the Claude connector |
| `documents/` | Documents Claude saved, e.g. `MOM - Weekly sync.md` |
| `session.json` | Title, times, devices, participants, transcript status, sharing, warnings |
| `.meetscribe.lock` | Hidden; held while the recording is being made, saved or transcribed |

While recording, the tracks are written as uncompressed `system.caf` / `mic.caf`. If the
app or Mac crashes mid-meeting, the next launch repairs those files and saves the
recording (marked *Recovered*); only the last couple of seconds before the crash, still
in memory, are lost. The `.caf` files are deleted once the `.m4a` files are written and
verified.

Rough disk use: about 0.7 GB per hour while recording (both tracks), about 60 MB per
hour once saved.

Safety stops: recording stops and saves automatically when the Mac goes to sleep,
when less than 300 MB of disk is left, or after 4 hours.

## Automation (URL scheme)

```bash
open "meetscribe://start?title=Weekly%20sync&with=Vandha"   # title and participants optional
open "meetscribe://stop"
open "meetscribe://toggle"
open "meetscribe://pause"        # nothing is recorded until resume
open "meetscribe://resume"       # (also meetscribe://pause-toggle)
open "meetscribe://transcribe"   # the newest recording (queued if still saving);
                                 # ?id=<meeting id or title>, &language=en_US, &force=1 to redo
open "meetscribe://open"         # recordings folder
open "meetscribe://quit"         # saves any recording, then quits
```

Usable from Terminal, Shortcuts, Raycast or Alfred. Phase 4 will use this from the
calendar automation.

## Build

Requirements: Xcode 26 or later (macOS 26 SDK) and
[XcodeGen](https://github.com/yonaskolb/XcodeGen). The app itself runs on macOS 14.4+
(transcripts need macOS 26+). The app is built for Apple Silicon (M1 or newer) only;
Intel Macs are not supported.

```bash
scripts/build.sh              # build + sign -> build.noindex/MeetScribe.app
scripts/build.sh --test       # run the unit tests first
scripts/build.sh --open       # build and launch
scripts/build.sh --install    # copy to /Applications and launch
```

The script signs with your **Apple Development** certificate if you have one. macOS
ties the permissions to the signature, so with a certificate you grant them once; with
ad-hoc signing (`SIGN_IDENTITY=-`) macOS asks again after every rebuild.

`MeetScribe.xcodeproj` is generated from `project.yml` (`xcodegen generate`); edit
`project.yml`, not the project.

Logs (use the full path: in zsh, `log` is a shell built-in):

```bash
/usr/bin/log stream --predicate 'subsystem == "com.lifetrenz.meetscribe"' --level debug
```

```bash
/usr/bin/log show --last 1h --predicate 'subsystem == "com.lifetrenz.meetscribe"'
```

Only one copy of the app should be registered for `meetscribe://` links; the build
script unregisters the unsigned copies Xcode leaves in `build.noindex/DerivedData`.
If links open the wrong copy, list them with:

```bash
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -dump | grep -i "path:.*MeetScribe"
```

Testing the connector without Claude: it reads one JSON-RPC message per line on stdin.
`MEETSCRIBE_RECORDINGS=<folder>` points it at another recordings folder and
`MEETSCRIBE_SHARE_ALL=1` shows every meeting (both for testing only).

## Testing

```bash
scripts/build.sh --test                 # 130 unit tests (no permissions needed)
scripts/live-tests.sh                   # live checks on the running app, no microphone
scripts/live-tests.sh --recording       # also records short test meetings
python3 scripts/make_test_docs.py       # refresh docs/testing/ with the latest results
```

The live checks synthesise a two-person meeting with the system voices (into files,
nothing is played aloud), including speaker echo on the microphone track, and check the
transcript, echo removal, name correction, crash recovery, the `meetscribe://` links,
the Claude connector and that MeetScribe opens no network connections. Both modes quit
and restart MeetScribe, so run them when you are not recording: the script refuses to
start while anything is recording or saving, re-checks before each quit, stop or kill,
and afterwards moves to the Trash only the folders it created itself.

Screenshots of every panel state (used by the tutorial and videos) come from the app
itself, with made-up recordings and no access to the real ones:

```bash
/Applications/MeetScribe.app/Contents/MacOS/MeetScribe --render-screenshots <folder>
```

`scripts/docs/` rebuilds the docs:

- `build-help.sh`: the built-in help (`MeetScribe/Help`, bundled in the app) from the
  tutorial and videos; `build.sh` runs it before every build.
- `md2html.py` and `html2pdf.swift`: the tutorial HTML and PDF.
- `scripts/testing/accuracy-bench.sh`: word error rate of the recogniser on synthetic speech, per audio variant (see the changelog for what it showed).
- `make-video.swift`: the training videos from the specs in `docs/videos/`. Run it with
  the swift interpreter (`swift scripts/docs/make-video.swift docs/videos/01-getting-started.json`):
  macOS offers its natural Siri voices only to signed processes. The narrator is Riya
  (Indian English), over `docs/videos/music-bed.m4a`, the background music of the
  Lifetrenz Trainer video (built with `make-music-bed.swift` from its music-only parts).

## Code map

| Folder | Contents |
|---|---|
| `MeetScribe/App` | App entry, `AppModel` (state, start/stop, recovery), `AppModel+Library` (transcription queue, Trash, Claude), `LibraryRules` (tested decisions: transcript state, lists, search, what "transcribe" means), URL and quit handling |
| `MeetScribe/UI` | Menu bar label, panel, `ScreenshotRenderer` (`--render-screenshots`) |
| `MeetScribe/Recording` | `SystemAudioCapture` (process tap + private tap-only aggregate device), `MicrophoneCapture` (HAL input on the meeting's microphone), `HALInputStream` + `CaptureRing` (real-time-safe hand-off from the audio thread), `RingCapture` (writer loop, watchdog, rebuild on device changes), `TrackWriter` (aligned mono PCM), `RecordingSession` |
| `MeetScribe/Processing` | `Finalizer` (AAC encode + mix), `CAFRepair` (crash recovery), `FinalizeJob` (save, then delete raw audio) |
| `MeetScribe/Transcript` | `AppleSpeechTranscriber` (on-device speech), `TranscribeJob`, `ConversationBuilder` (merge, echo removal, names), `TranscriptFormatter` |
| `MeetScribe/Claude` | `ClaudeConfig` (desktop config merge), `ClaudeStatus` (tested: what ✨ does in each situation), `ClaudeRequests` (texts), `ClaudeConnection` (connect, status, finding `claude`) |
| `MeetScribe/Storage` | `session.json` model, recording folders, `FolderLock`, `MeetingLibrary` (what Claude may read, document saving), `RecordingCleaner` (Clear…), `ConnectorHeartbeat` |
| `MCP` | `meetscribe-mcp`, the Claude connector (MCP server over stdio) |
| `MeetScribeTests` | Unit tests (no permissions needed; they never open the mic or tap audio) |
| `scripts` | `build.sh`, `live-tests.sh`, `make_test_docs.py`, `testing/` (synthetic meeting, trash helper), `docs/` (tutorial PDF, videos) |
| `docs` | Tutorial, videos, test cases and results |

## Privacy

Recording other people can require their consent. Tell participants you are recording
and follow your company's policy. MeetScribe never uploads audio. Transcription runs on
the Mac. Claude reads only transcript text, only of meetings you send to it, and only
when you ask; keep patient data out of meetings you share where policy requires it.

## Third-party software and models

- **FluidAudio** (Fluid Inference, Apache License 2.0): speaker separation code,
  <https://github.com/FluidInference/FluidAudio>, pinned to version 0.18.6.
- **Speaker models** (bundled in `MeetScribe/SpeakerModels`, checked against
  `models.sha256` before use): Core ML conversions of the pyannote speaker models by
  Fluid Inference, licensed CC-BY-4.0, <https://huggingface.co/FluidInference>. They run
  on this Mac only; MeetScribe never downloads them.
- **Apple Speech** (macOS 26): on-device transcription, part of macOS.
