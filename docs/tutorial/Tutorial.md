# MeetScribe tutorial

MeetScribe records your meetings on your Mac (Google Meet in Chrome or Safari, Zoom, Teams, any app), writes a conversation transcript on the Mac, and lets Claude turn it into minutes of meeting (MOM) and a meeting summary. No bot joins your call and nothing leaves your Mac unless you send a meeting to Claude.

This guide takes about ten minutes. The screenshots show made-up meetings. The same guide, with short training videos, is built into MeetScribe: click **?** at the top right of the panel.

**Contents.** 1. Install and first start · 2. Record a meeting · 3. The transcript · 4. Minutes with Claude · 5. Managing recordings · 6. Settings · 7. Automation · 8. Privacy · 9. Troubleshooting

---

## 1. Install and first start

1. Install with `scripts/build.sh --install` (or copy **MeetScribe.app** to Applications) and open it. MeetScribe lives in the menu bar: there is no Dock icon.
2. Click the waveform icon in the menu bar to open the panel. The **?** at its top right opens this guide and the training videos inside MeetScribe.

![The menu bar icon: ready, recording with the running time, paused, saving](images/19-menu-bar-icons.png)

On the first start the panel lists two permissions. Click **Allow…** next to each and confirm in the macOS prompt:

- **System audio**: hears the other people in the meeting (whatever your Mac plays).
- **Microphone**: records your own voice.

![First start: grant System audio and Microphone](images/01-first-launch.png)

macOS asks only once. If you clicked Don't Allow, the button changes to **Open Settings**: switch MeetScribe on there, then quit and reopen MeetScribe.

> Tip: tick **Launch at login** at the bottom of the panel so MeetScribe is always ready.

## 2. Record a meeting

1. Join your call as usual (Meet in the browser, the Zoom or Teams app).
2. In the panel, type a **title** (optional) and, under **With**, the other person's name (optional, e.g. *Vandha*). In a 1-to-1 call that name replaces "Others" in the transcript, and names help the transcriber spell them. The title also names the documents Claude writes (*MOM - Lab release sync* and *Summary - Lab release sync*).
3. Check the **Spoken language**: the language people will speak in this meeting. For a meeting that mixes English with Malayalam, Hindi, Tamil or another Indian language, try **Mixed Indian languages**. The choice stays for the next meetings (it is the same setting as Settings > Transcript language).
4. Click **Start Recording**.

![Ready to record, with a title, the other participant and the spoken language](images/02-ready-to-record.png)

**Capture**: *All Mac audio* (recommended) records everything the Mac plays; *Meeting apps* records only browsers and meeting apps, so music and alert sounds stay out. Untick **Also record my microphone** if you only want the other side.

While recording, the menu bar shows a red dot and the time. The panel shows two level meters: **Meeting audio** (the others) and **Microphone** (you).

![Recording: timer, level meters, Pause and Stop & Save](images/03-recording.png)

If the meeting audio stays silent while people are talking, MeetScribe says so and offers **Reconnect** (the ↻ next to the meter does the same at any time). Recording continues; nothing is lost.

![Silent meeting audio: Reconnect](images/04-recording-silent-meeting-audio.png)

5. Click **Stop & Save** when the meeting ends (also while paused, see below). Saving runs in the background, so you can start the next meeting straight away.

Good to know:

- Headphones give the cleanest transcript. On laptop speakers your microphone also hears the others; MeetScribe removes that echo from your lines.
- Switching to AirPods or another microphone mid-call is fine: recording continues.
- If the Mac goes to sleep, the recording is stopped and saved. After a crash or power cut, the recording is recovered the next time MeetScribe starts (marked *Recovered*).
- A forgotten recording stops by itself after 4 hours, or when the disk is almost full.

### Pause and resume

Click **Pause** for a break, or for a part of the meeting that should not be recorded. While paused, nothing is recorded: the timer stands still, and the menu bar shows a pause sign. Click **Resume** to continue in the same recording. The saved recording and its transcript simply leave the paused part out, so the times in the transcript match what you hear when you play the recording.

![Paused: nothing is recorded until Resume](images/22-recording-paused.png)

## 3. The transcript

After saving, MeetScribe transcribes the meeting on your Mac (Settings > **Transcribe after each meeting**). The row shows the progress; the header says what is going on.

![Saving one recording while another is transcribed and a third waits](images/05-saving-and-transcribing.png)

The first time you use a language, macOS downloads its speech model once (a few minutes); the row shows *Downloading speech model N%*.

![First use of a language: the model downloads once](images/06-downloading-speech-model.png)

When the transcript is ready, the speech-bubble icon in the row turns solid. Click it to open the transcript (in TextEdit):

![A transcript: who said what, when](images/20-transcript.png)

- Your lines carry your name (Settings > *Your name in transcripts*); the other side carries the participant's name in a 1-to-1 call, otherwise *Others*.
- A new paragraph starts when the speaker changes, after a pause, or every minute of continuous talk. Each paragraph starts with its time in the recording.
- Words your microphone picked up from the speakers are left out of your lines; the footer says in how many lines.
- Names and terms from Settings (e.g. *Lifetrenz, Vandha*) help the transcriber. A name heard without its "h" is fixed (*Vanda* becomes *Vandha*); any other difference may be a different person (*Deepak* is not *Deepa*), so it is left as heard.

To redo a transcript (for example after adding names or in another language), use **…** > **Transcribe Again** or **Transcribe Again In**. If a new run fails, the previous transcript is kept and the row says so:

![A failed re-run keeps the previous transcript](images/18-transcription-failed-previous-kept.png)

### When the transcript does not match what was said

The transcriber hears only the language it was given. A meeting held in Malayalam and English but transcribed as English (India) gets wrong English words for the Malayalam parts, and the English around them suffers too. What helps most:

- **The right language.** Choose it under **Spoken language** before you start. For a meeting already recorded, use **…** > **Transcribe Again In** and pick the language, or **Mixed Indian languages** when people mix English with an Indian language. A language used for the first time downloads its speech model once.
- **Headphones.** On laptop speakers your microphone also hears the others, so voices overlap on your track and both get harder to recognise.
- **Names and terms** in Settings (and the meeting's title, which is passed to the transcriber too) help with names and jargon.

## 4. Minutes with Claude

MeetScribe includes a connector that lets Claude (the Claude app or Claude Code) read the meetings you share and save the minutes next to the recording.

### Connect once

Open **Settings** at the bottom of the panel and click **Connect to Claude**.

![Settings before connecting to Claude](images/16-settings-claude-not-connected.png)

Then **quit and reopen the Claude app once** (Claude reads its connectors only when it starts). In Claude Code, start a new session. Until then, Settings says *waiting for Claude to restart*:

![Connected: Claude must be reopened once](images/17-settings-claude-restart.png)

After the restart, Settings shows *in use* with the time Claude loaded MeetScribe:

![Settings: Claude connected and in use](images/15-settings.png)

### Send a meeting to Claude

Click the **sparkles** button (✨) in a recording's row. MeetScribe shares that meeting with Claude, puts a request for the minutes and a summary on the clipboard and opens a new Claude chat with the request typed in. The request names the meeting (its title, time and id) and asks for two documents in English: the **minutes of meeting** (attendees, purpose, discussion by topic, decisions, action items with owner and due date, open questions, next meeting) and a **meeting summary** (5 to 8 lines and 3 to 5 key takeaways). Both are headed and saved under the meeting's name, and anything unclear in the transcript is marked *[unclear]* rather than guessed. Press **Return** in Claude. If the message box is empty, paste with **⌘V**.

![Sparkles: a new Claude chat was opened](images/07-claude-chat-opened.png)

Claude asks for permission to use the MeetScribe tools, reads the transcript, shows the MOM (headed *Minutes of Meeting: <meeting title>*) and the summary (headed *Meeting Summary: <meeting title>*), and saves them under the meeting's name, for example **MOM - Lab release sync.md** and **Summary - Lab release sync.md** (plain *MOM.md* and *Summary.md* for a meeting without a title). The row then shows **MOM ✓ Summary ✓**, and **…** > **Documents** opens them.

![The minutes Claude saved with the meeting](images/21-minutes.png)

The row always tells you what happened. The other messages you may see:

| Message under the row | What to do |
|---|---|
| ![](images/10b-claude-needs-transcript.png) | No transcript yet: click **Transcribe Now**, then the sparkles again. |
| ![](images/08-claude-not-connected.png) | Click **Connect to Claude** (once), restart Claude, press the sparkles again. |
| ![](images/09-claude-restart-needed.png) | Quit and reopen the Claude app once, then press the sparkles again. |
| ![](images/10-claude-code-paste.png) | Only Claude Code has MeetScribe: paste the request there (⌘V). |

A purple sparkle means the meeting is shared with Claude. You can also simply ask Claude: *"Prepare the MOM and summary for my latest meeting"*. "Latest" means the meeting you shared last (with **Share all meetings** on: your newest recording, unless you shared another meeting after it).

### What Claude can see

Only the meetings you sent with the sparkles button (unless you tick **Share all meetings with Claude** in Settings). **…** > **Stop Sharing with Claude** hides one meeting again; Settings > **Stop Sharing All** hides them all. Claude can read titles, times, participant names and transcripts of shared meetings, and can only write into a meeting's *documents* folder. If a MOM or summary already exists, Claude asks before replacing it, and every replaced version is kept (*MOM - Lab release sync (previous).md*, *… (previous 2).md*, …).

## 5. Managing recordings

Each row shows the title, date, length and status, with buttons for **▶ play**, **transcript**, **✨ Claude** and **… more**:

- **Show in Finder**, **Open Transcript**, **Documents** (MOM, summary and other documents).
- **Participant Names…**: set or fix who the other side was; an existing transcript is redone with the names.

![Editing participant names](images/11-participant-names.png)

- **Transcribe Again** / **Transcribe Again In** a language.
- **Stop Sharing with Claude**.
- **Move to Trash…**: asks first; Finder can put it back.

![Moving one recording to the Trash](images/12-move-to-trash.png)

**Clear…** (above the list) moves every recording that is not in use to the Trash, again after asking (other folders you keep in the recordings folder are left alone):

![Clear all](images/13-clear-all.png)

The panel lists the six newest recordings. **Show all N recordings…** lists every recording with a search box (title, participant or date such as *2026-12-03*):

![All recordings, searched](images/14-all-recordings-search.png)

**Open Folder** shows the recordings in Finder: `~/Library/Application Support/MeetScribe/Recordings`, one folder per meeting with `meeting.m4a` (both sides mixed), `system.m4a` and `mic.m4a` (each side separately), `transcript.md`, `transcript.json` and `documents/`.

## 6. Settings

Click **Settings** at the bottom of the panel:

| Setting | What it does |
|---|---|
| Your name in transcripts | Label for your own lines (default: your first name on this Mac). |
| Transcript language | The language meetings are transcribed in: English (India) by default, also on the Start card as *Spoken language*. *Mixed Indian languages* is for meetings that mix English with Indian languages. Languages not on the Mac yet say *(downloads once)*. |
| Transcribe after each meeting | Make the transcript automatically after saving. |
| Names and terms to recognise | Comma separated: helps the transcriber, and adds a name's missing "h" (Vanda → Vandha). |
| Claude | Connect to Claude, status, Share all meetings, Stop Sharing All. |
| Launch at login | Start MeetScribe when you log in. |

## 7. Automation

MeetScribe answers `meetscribe://` links, from Terminal, Shortcuts, Raycast or a calendar automation:

| Link | Does |
|---|---|
| `meetscribe://start?title=Weekly%20sync&with=Vandha` | Start recording (title and participants optional) |
| `meetscribe://stop` | Stop and save |
| `meetscribe://toggle` | Start or stop |
| `meetscribe://pause` | Pause the recording (nothing is recorded until resume) |
| `meetscribe://resume` | Resume a paused recording |
| `meetscribe://pause-toggle` | Pause or resume |
| `meetscribe://transcribe` | Transcribe the newest recording (`?id=<id or title>`, `&language=en_US`, `&force=1` to redo) |
| `meetscribe://open` | Open the recordings folder |
| `meetscribe://quit` | Save any recording, then quit |

Example: `open "meetscribe://start?title=Lab%20release%20sync&with=Vandha"`

## 8. Privacy

- Recording and transcription happen on your Mac (Apple's on-device speech recognition). MeetScribe itself opens no network connections; macOS downloads a language's speech model once, the first time you use that language.
- Claude sees only the meetings you share. The link that opens a Claude chat carries the request: the meeting's title, time and id, never participants' names or the transcript (Claude reads that through the connector, on your Mac).
- Ask participants before recording, as you would for any recording. Keep patient data out of meetings you share with Claude.

## 9. Troubleshooting

| Problem | Fix |
|---|---|
| "The microphone could not be started ('stop' 1937010544)" | The Mac's audio service (Core Audio) is not responding, so Google Meet cannot use the mic either. MeetScribe tries four times; if it still fails, quit MeetScribe, open Terminal and run `sudo killall coreaudiod` (it asks for your Mac password; sound cuts out for a second), refresh the Meet tab, then record again. If that does not help, restart the Mac. Settings > **Show log file** shows what happened. |
| Meeting audio meter stays flat | Press ↻ / **Reconnect**. Check System Settings > Privacy & Security > Screen & System Audio Recording lists MeetScribe. |
| "The microphone is sending pure silence" | Allow MeetScribe under Privacy & Security > Microphone, then quit and reopen it. |
| Nothing happens in Claude after the sparkles | Read the message under the row. Usually: restart the Claude app once after connecting. Settings > Claude > **How it works…** opens the Claude part of this guide. |
| Claude says it cannot see the meeting | Press the sparkles on that meeting first, or ask with the meeting's title. |
| The transcript does not match what was said | Check the language: **…** > **Transcribe Again In** (for English mixed with Malayalam, Hindi or Tamil, try *Mixed Indian languages*), and choose it under **Spoken language** before the next meeting. Use headphones if you can. See *When the transcript does not match what was said* above. |
| The transcript mixes up names | Add the names in Settings > Names and terms, or **…** > Participant Names…, then Transcribe Again. |
| A break or a private part during a meeting | **Pause**, then **Resume**: the paused part is not recorded and is left out of the transcript. |
| A recording says "Not fully saved" | Click ↻ (Retry) in its row; the raw audio was kept. |
| The panel is taller than the screen | Scroll inside it: the middle part scrolls, Quit and Launch at login stay visible. |
