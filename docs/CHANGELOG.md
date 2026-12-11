# Changes

## 11 Dec 2026 — microphone start more robust

- Case: after a recording the next one showed "The microphone could not be started ('stop' 1937010544)" and only the meeting audio was recorded. The log showed the error at the start of that recording, with no leftover capture device from MeetScribe: macOS's audio service (Core Audio) was not responding.
- The microphone now gets four tries (0.8 s apart) before MeetScribe gives up, the message names the likely cause, and failures when releasing an audio device are logged. Help > Troubleshooting has the fix (`sudo killall coreaudiod`, or restart the Mac).

## 10 Dec 2026 — speaker labels fixed, log file

- Fixed: speaker separation never worked in the installed app (the first-run copy of the models did not create its folder, then the hash list was misread), so every meeting-side line stayed "Others". Both are fixed and tested (a test now checks all 25 bundled model files). On a real 52-minute recording it finds 4 voices in 24 s.
- Short phrases the voice model finds no speech for now join the nearest voice within 4 s: "Others" lines in that recording went from 63 to 11.
- New: a log file at `~/Library/Logs/MeetScribe/MeetScribe.log` (about 1 MB plus one older file; no transcript text) and a "Show log file" button in settings. Transcription and speaker-separation steps are logged with timings.

## 9 Dec 2026 — smaller app

- Release builds use `-Osize` and strip local symbols: the app went from 92 MB to 77 MB (the program from 49 MB to 35 MB; the DMG from 66 MB to a smaller, LZMA-compressed image). Crash reports stay readable through the dSYM.
- Apple Silicon only (M1 or newer): the Intel code is gone, the app is now 59 MB (the program 17 MB). Intel Macs can no longer run it. Reason: only four Intel Mac models run macOS 26, macOS 27 needs Apple Silicon, and Apple's speech engine and FluidAudio are not confirmed on Intel.
- Not changed: the 21 MB speaker models (shrinking them risks accuracy) and the Help videos (already about 0.4 Mbit/s).

## 9 Dec 2026 (later): Accuracy, measured

- **New benchmark** `scripts/testing/accuracy-bench.sh`: the same spoken script (synthetic voices, no microphone, nothing played aloud) goes through the on-device recogniser in several variants and the word error rate is printed. Synthetic voices are cleaner than real people, so compare rows with each other, not with real life.
- **What it showed (4 voices, 123 words):** the saved 64 kbps AAC costs nothing measurable against lossless or 128 kbps (10.4 % / 11.4 % / 11.2 %), so the recording format stays. Quiet microphones (down to -46 dB) were transcribed as well as loud ones, so no level correction was added. Passing names or lab terms as recogniser hints changed nothing, and a custom vocabulary for the *Dictation* engine also changed nothing while that engine was far worse (27.6 %), so neither was adopted. Most remaining errors are names and rare words (*Vandha* heard as *Vanta*, *Midhun* as *Midhu*), which the recogniser cannot be taught on this Mac; a better engine or a model download would be needed. A voice can also vary a lot from run to run (one voice swung from 13 % to 52 %), so a single run proves little.
- **Echo removal no longer deletes real agreement.** When you and the other side both say "okay that is fine" within half a second, the words matched and the line was dropped as echo. Runs of up to four words made only of function and agreement words (*okay, fine, yes, thanks, sure, right…*) are now kept; a real echo of a sentence with content words is still removed.
- **Claude fixes names for you:** the request and the connector prompt now tell Claude to correct clearly misspelt names and terms from the participant list, the speaker names and the meeting title, and to mark anything else *[unclear]*.

## 9 Dec 2026: Claude gets a full brief: MOM and meeting summary

- **The request sent to Claude now asks for two documents, in English:** the **minutes of meeting** (date, time, duration, attendees, purpose, discussion by topic, decisions, action items as an *Action | Owner | Due date* table, open questions and risks, next meeting) and a **meeting summary** (5 to 8 lines, then 3 to 5 key takeaways). Claude is told to use only what was said, mark unclear names or terms *[unclear]*, give an owner or date only when one was said, and keep patient data out unless essential.
- Both are headed *Minutes of Meeting: <title>* / *Meeting Summary: <title>* and saved as **MOM - <title>** and **Summary - <title>** (*… 2* if taken; plain *MOM* / *Summary* when untitled). A plain "Summary", "Meeting summary" or "Summary 2" from Claude is saved under the meeting's name too. The connector's prompt (*meeting_minutes*) gives Claude the same brief, and recording rows show **MOM ✓ Summary ✓**.
- Fixes from an independent code review: a recording's first transcript always uses the language chosen at Start (also from the speech-bubble button, *Transcribe Now* and `meetscribe://transcribe`); a `+` in a meeting title no longer turns into a space in the Claude link; long titles keep the *2* of a second version; a title such as *2026* is no longer saved twice; an older *MOM.md* is replaced, not duplicated; audio captured just after Pause is no longer kept; the row says *Paused* while paused.

## 7 Dec 2026: Pause, spoken language, minutes named after the meeting

- **Pause / Resume** while recording (also `meetscribe://pause`, `resume`, `pause-toggle`). While paused nothing is written, the timer stands still and the menu bar shows a pause sign. Capture keeps running, so Resume is instant and cannot fail. Both tracks follow one pause timeline, so the saved recording skips the paused parts and the two sides stay aligned; the transcript's times match the recording. `session.json` lists the pauses. Stop & Save works while paused. A long break no longer triggers "no sound for N s" right after Resume.
- **Spoken language on the Start card**, the same setting as Settings > Transcript language. *Mixed Indian languages* is offered right after English, and Telugu, Kannada, Marathi, Bengali and Gujarati are listed when this Mac's recogniser supports them (a language downloads once, on first use). Each recording keeps the language chosen when it started for its first transcript.
- **The meeting's title helps the recogniser:** its words ("Site Config KFC" → *KFC*, *Config*) are passed as hints, next to your names and terms.
- **Claude gets the meeting's name.** The request typed into the new Claude chat (and copied to the clipboard) names the meeting by title, time and id, and asks for minutes headed *Minutes of Meeting: <title>* and saved as **MOM - <title>** (*MOM - <title> 2* if taken; plain *MOM* when untitled). The connector's prompt and instructions say the same, and a plain "MOM", "Minutes" or "MOM 2" from Claude is saved under the meeting's name. Participants' names and the transcript are still never in the link.
- **Why a transcript can miss even the English:** the recogniser hears only the language it is given. A meeting mixing Malayalam and English transcribed as English (India) gets wrong English words for the Malayalam parts and garbles the English around them; laptop speakers add overlapping voices on the microphone track. The guide's new section *When the transcript does not match what was said* explains what to do. The timing itself was checked and is correct.
- Docs: tutorial, Help, PDF, screenshots (light and dark, new *Paused* state), all four videos (new Pause slide; language and MOM naming), README and test cases updated.

## 7 Dec 2026: Help in Dark Mode

- **Help follows the system appearance**, switching live. In Dark Mode the page was dark text on the dark window; it now has light and dark colour sets, and in Dark Mode it shows dark screenshots of the panel. The tutorial PDF stays light.
- **Info messages:** most stay until dismissed, because they usually arrive while the panel is closed (why a recording stopped, a recovery). Only direct feedback to your own click hides after 20 s, and the countdown pauses while the Mac sleeps. Messages are capped at 4 lines (the full text shows on hover). `meetscribe://dismiss` hides the banner.
- **Fixes from an independent visual and code check:**
  - Help shows screenshots at their real size; the Settings ones are cropped to the Settings card.
  - Help opens at any section (`?section=claude`, `privacy`, any heading).
  - Help pauses its videos while MeetScribe records, so they are never recorded into a meeting.
  - Closing Help stops a playing video.
  - Opening Settings on a full panel scrolls it into view.
  - Each recording's status has its own line, with a visible progress ring.
  - Warning text uses a darker orange in Light Mode.
  - Video titles no longer sit under the play button.

## 7 Dec 2026: panel size and design

- **Fixed:** inside the menu bar the panel's middle collapsed to a sliver (about 90 pt), so the controls could not be read or used. It now takes its content's measured height, scrolling only when taller than the screen; header and Quit always stay visible.
- **Redesign:**
  - The panel is wider (400 pt) with text a step larger throughout.
  - New recording, Recordings and Settings sit on rounded cards that stay distinct on the dark glass menu.
  - The screenshots, tutorial, Help and videos show the new design.

## 7 Dec 2026: help in the app, natural narration

- **Help in the app:** a **?** button at the top right of the panel opens a MeetScribe Help window with the whole guide, its screenshots and the four training videos, playable in place and offline. Settings > Claude > *How it works…* opens the Claude section; `meetscribe://help?section=…` opens any section.
- **Videos re-voiced:** narration by Apple's natural Siri voice Riya (Indian English, female, matching the narrator of the Lifetrenz Trainer video) instead of the robotic system voice. The Trainer video's own background music plays under it at the same balance (about 10 dB below the voice). Each video has a poster image.

## 7 Dec 2026: fixes from the independent review

A 12-agent review of the overnight changes (6 areas, each finding checked by an adversarial verifier) confirmed 21 issues and rated 11 plausible; all are fixed.

- **Names:** correction now only adds or removes a missing "h" (Vanda → Vandha). Other one-letter differences were rewriting different people (Deepak → Deepa, Arun → Arjun).
- **Echo:** removal needs timing evidence (a steady delay, as a real echo has). Cross-talk no longer deletes your words, and a reply just before the echo is kept.
- **Re-runs:** a re-run that loses one track keeps the complete transcript instead of replacing it.
- **Panel:** the middle scrolls when the panel is taller than the screen (Settings open on a 13-inch Mac cut off Quit). In "Show all", a row's confirmation, names editor and notices are no longer clipped.
- **Clear…** only touches folders that are recordings, and its confirmation shows the real count.
- **Claude:**
  - Status also comes from the connector processes Claude is running, so a Claude that already loaded MeetScribe is not reported as "waiting for restart".
  - Reconnect no longer re-registers (or asks for a restart) when nothing changed.
  - ✨ checks Claude's status off the main thread.
  - The `claude` command is found when it is set up in ~/.zshrc (nvm, fnm, asdf, mise, pnpm), and "not found" is not cached.
- **Connector:**
  - Replacing a document keeps every older version.
  - A list or search that matches nothing no longer claims nothing is shared.
  - "latest" with Share all prefers a meeting shared after the newest recording.
  - Unfinished jobs are reported as interrupted when MeetScribe is not running.
- **Links:** a start link that arrives during a recording no longer leaks its names into the next recording. Transcribe links and ✨ say clearly that transcripts need macOS 26.
- **Saving:** save-failure messages are kept apart from the recording's warnings and are cleared by a successful Retry.
- **Live tests:** the script only touches folders it created, refuses to run during a recording, re-checks before every quit, stop or kill, and validates every id it builds a link from.
- **Test docs:** results come from the files the scripts write, each case shows its own test date, and rendered screens no longer count as a pass.
- 130 unit tests.

## 3 Dec 2026: Phase 2 fixes, tests and docs

**"Clicking Claude did nothing", fixed**

- The ✨ button could be disabled while looking enabled: row icons were drawn in a fixed colour, so a disabled button looked clickable and silently ignored clicks. Disabled icons now look dimmed, and ✨ is always clickable: it either works or says what is missing under the row (transcribe first, connect, restart Claude, start a new Claude Code session, paste into Claude Code).
- ✨ is enabled whenever a transcript exists (it was disabled while a transcript was being redone, or after a failed re-run).
- The decision is made from fresh status, per client: the Claude app and Claude Code each track when they last loaded MeetScribe, so "restart Claude" appears only when needed.
- Connect to Claude reports what was actually registered and what to restart. It finds `claude` through the login shell, common install places and the copy inside the Claude app; if it is missing, Settings offers Copy Command.

**Transcripts**

- Echo removal works word by word and tolerates the recogniser mishearing the echo ("bar code labels" heard as "bar record labels"). It keeps words that only coincide by chance and replies after the echo. Found by the new synthetic-meeting live test.
- A failed re-run keeps the previous transcript, its language and Claude's access to it; the row says "Re-transcription failed, previous kept".
- First use of a language shows "Downloading speech model N%"; the language list refreshes afterwards.
- Changing participant names during a transcription redoes the transcript after that run.
- One unreadable track no longer loses the whole transcript.
- `meetscribe://transcribe` picks the newest recording (queued if still saving), says what it did, and redoes an existing transcript only with `force=1` or a `language`.

**Claude connector**

- `get_transcript` starts with the meeting's title, time and `meeting_id`. "latest" is the meeting shared most recently; a repeated title makes Claude ask which one; a meeting without a transcript says why.
- `save_document` accepts only a `meeting_id`, asks before replacing (keeps `<name> (previous).md`) and is marked as potentially destructive.
- No file paths are returned; a huge `limit` can no longer crash the connector.

**App**

- Show all recordings, with search by title, participant or date.
- Clear… also clears damaged folders and reports in-use and failed items separately.
- Saving no longer undoes Stop Sharing or name changes made meanwhile.
- Retry is blocked while a recording is transcribed; a success message clears an older error.
- Settings: Stop Sharing All and a count of shared meetings; "Also record my microphone" is a checkbox.
- `meetscribe://start` accepts `&with=<names>`.

**Testing and docs**

- 120 unit tests (new: Claude decisions, library rules, Clear, saving merge, connector edge cases, echo regression).
- `scripts/live-tests.sh`: live checks on the running app with a synthetic two-voice meeting (no microphone needed); `--recording` adds the recording checks.
- `--render-screenshots` renders every panel state from made-up data.
- Tutorial (Markdown, HTML, PDF), four narrated training videos, 88 test cases (Markdown and Excel) with results.
