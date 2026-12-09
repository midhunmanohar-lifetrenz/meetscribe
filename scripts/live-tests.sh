#!/usr/bin/env bash
# Live checks against the running MeetScribe (the installed app, or a dev build).
#
#   scripts/live-tests.sh               checks that need no microphone: transcripts of
#                                       a synthetic two-voice meeting, echo removal,
#                                       names, crash recovery, links, the Claude
#                                       connector, privacy, screenshots
#   scripts/live-tests.sh --recording   also records short meetings (needs Microphone
#                                       and System Audio Recording already allowed)
#
# Both modes quit and restart MeetScribe, so run them only when you are not recording.
# Safety rules: the script refuses to start while anything is being recorded or saved,
# re-checks before every quit/stop/toggle/kill, builds links only from ids it created,
# and at the end moves to the Trash only the folders it created itself (never one that
# is still recording). Nothing is played aloud: the test meeting is synthesised into
# files with the system voices.
#
# Results: build.noindex/live-results.json for this run, merged into
# docs/testing/live-results.json (read by scripts/make_test_docs.py).
set -uo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
RECORDINGS="$HOME/Library/Application Support/MeetScribe/Recordings"
TOOLS="$ROOT/build.noindex/tools"
RESULTS="$ROOT/build.noindex/live-results.json"
DOC_RESULTS="$ROOT/docs/testing/live-results.json"
CREATED="$(mktemp -t meetscribe-live-created)"
WITH_RECORDING=0
[ "${1:-}" = "--recording" ] && WITH_RECORDING=1
mkdir -p "$TOOLS"

# ---------------------------------------------------------------- helpers
fail_setup() { echo "live-tests: $1" >&2; exit 1; }
swiftc -O -o "$TOOLS/make-test-meeting" scripts/testing/make-test-meeting.swift || fail_setup "could not build make-test-meeting"
swiftc -O -o "$TOOLS/trash" scripts/testing/trash.swift || fail_setup "could not build the trash helper"

echo "{}" > "$RESULTS.tmp"
record() {  # record <check> <PASS|FAIL> <detail>
  python3 - "$RESULTS.tmp" "$1" "$2" "$3" <<'EOF'
import json, sys, datetime
path, check, status, detail = sys.argv[1:5]
data = json.load(open(path))
data[check] = {"status": status, "detail": detail, "date": datetime.datetime.now().strftime("%Y-%m-%d %H:%M")}
json.dump(data, open(path, "w"), indent=1)
EOF
  printf '%-38s %s  %s\n' "$1" "$2" "$3"
}

app_pid() { pgrep -x MeetScribe | head -1; }
app_path() { ps -o command= -p "$(app_pid)" 2>/dev/null | sed 's|/Contents/MacOS/MeetScribe.*||'; }
json_get() { python3 -c "import json,sys; d=json.load(open(sys.argv[1])); v=d
for k in sys.argv[2].split('.'):
    v = (v or {}).get(k) if isinstance(v, dict) else None
print('' if v is None else (json.dumps(v) if isinstance(v,(list,dict)) else v))" "$1" "$2" 2>/dev/null; }
wait_for() {  # wait_for <seconds> <command...>
  local limit=$1; shift
  for _ in $(seq 1 $((limit * 2))); do "$@" && return 0; sleep 0.5; done
  return 1
}
log_since() { /usr/bin/log show --start "$1" --predicate 'subsystem == "com.lifetrenz.meetscribe"' --style compact 2>/dev/null; }
now() { date "+%Y-%m-%d %H:%M:%S"; }
transcript_ready() { [ -f "$1/transcript.md" ] && [ "$(json_get "$1/session.json" transcript.status)" = "ready" ]; }
# The recogniser's wording varies from run to run ("printer" may come back as "print"),
# so a line counts as present when at least two of its key words are there.
has_two_of() {  # has_two_of <text> <word>...
  local text="$1" found=0 word; shift
  for word in "$@"; do echo "$text" | grep -qiw "$word" && found=$((found + 1)); done
  [ "$found" -ge 2 ]
}
app_stopped() { ! pgrep -x MeetScribe >/dev/null; }
app_started() { pgrep -x MeetScribe >/dev/null; }

# Folders this run created (names under Recordings), one per line.
created() { echo "$1" >> "$CREATED"; }
is_ours() { grep -qxF "$1" "$CREATED"; }
snapshot() { ls "$RECORDINGS" 2>/dev/null | sort; }
new_since() { comm -13 <(echo "$1") <(snapshot); }

# Any recording or save in progress that this run did not start?
foreign_activity() {
  local file name status
  for file in "$RECORDINGS"/*/session.json; do
    [ -f "$file" ] || continue
    name="$(basename "$(dirname "$file")")"
    is_ours "$name" && continue
    status="$(json_get "$file" status)"
    if [ "$status" = "recording" ] || [ "$status" = "finalizing" ]; then echo "$name"; return 0; fi
  done
  return 1
}
guard_idle() {  # call before every quit / stop / toggle / kill
  local busy
  if busy="$(foreign_activity)"; then
    echo "live-tests: \"$busy\" is being recorded or saved; stopping the checks so it is not touched." >&2
    exit 3
  fi
}

cleanup() {
  local name status
  [ -f "$CREATED" ] || return
  while read -r name; do
    [ -n "$name" ] && [ -d "$RECORDINGS/$name" ] || continue
    status="$(json_get "$RECORDINGS/$name/session.json" status)"
    if [ "$status" = "recording" ] || [ "$status" = "finalizing" ]; then
      echo "live-tests: left \"$name\" in place: it is still $status." >&2
      continue
    fi
    "$TOOLS/trash" "$RECORDINGS/$name" || echo "live-tests: could not move \"$name\" to the Trash." >&2
  done < "$CREATED"
  rm -f "$CREATED"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

APP="$(app_path)"
[ -n "$APP" ] || fail_setup "MeetScribe is not running. Start it first."
foreign_activity >/dev/null && fail_setup "MeetScribe is recording or saving. Run the live checks when it is idle."
echo "Testing $APP (pid $(app_pid))"
MCP_TOOL="$APP/Contents/MacOS/meetscribe-mcp"
UUID_RE='^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$'

# A synthetic meeting folder made by this run, or stop: links are built only from its id.
make_meeting() {  # make_meeting <title> [--crashed]  -> prints "<id>|<folder name>"
  local before id name
  before="$(snapshot)"
  id="$("$TOOLS/make-test-meeting" "$RECORDINGS" "$@")" || fail_setup "make-test-meeting failed (is the voice installed?)"
  name="$(new_since "$before" | head -1)"
  [[ "$id" =~ $UUID_RE ]] || fail_setup "make-test-meeting returned no id"
  [[ "$name" == *"ZZ Test"* ]] && [ "$(json_get "$RECORDINGS/$name/session.json" id)" = "$id" ] \
    || fail_setup "the synthetic meeting folder was not found"
  created "$name"
  echo "$id|$name"
}

# ------------------------------------------------- synthetic meeting transcript
SINCE="$(now)"
MEETING="$(make_meeting "ZZ Test synthetic meeting")" || exit 1
ID="${MEETING%%|*}"; DIR="$RECORDINGS/${MEETING#*|}"
open -g "meetscribe://transcribe?id=$ID"
NETWORK=0
for _ in $(seq 1 6); do
  sleep 0.5
  n=$(lsof -i -a -p "$(app_pid)" 2>/dev/null | tail -n +2 | wc -l | tr -d ' ')
  [ "$n" -gt "$NETWORK" ] && NETWORK=$n
done
if wait_for 120 transcript_ready "$DIR"; then
  MD="$DIR/transcript.md"
  ME="$(json_get "$DIR/transcript.json" myName)"
  mine="$(grep "\] $ME:\*\*" "$MD")"
  theirs="$(grep "\] Vandha:\*\*" "$MD")"
  problems=""
  grep -q "^Speakers: $ME (me), Vandha" "$MD" || problems+="speakers line; "
  # Each spoken turn must survive at its time (the recogniser's exact words vary on the
  # synthetic voices; echo removal that ate real speech would remove the whole turn).
  turn_at() { grep -qE "^\*\*\[00:($2)\] $1:\*\*" "$MD"; }
  turn_at Vandha "0[4-6]" || problems+="Vandha's first line missing; "
  turn_at Vandha "3[1-3]" || problems+="Vandha's last line missing; "
  turn_at "$ME" "1[2-5]" || problems+="my question (00:13) missing; "
  turn_at "$ME" "2[4-7]" || problems+="my answer (00:24) missing; "
  has_two_of "$theirs" phlebotomy module yesterday || problems+="Vandha's first line garbled; "
  echo "$mine" | grep -qiE "phlebotomy|collection room|Wednesday|bar ?code|labels" && problems+="echo left under my name; "
  grep -q "microphone line" "$MD" || problems+="no echo note in footer; "
  if [ -z "$problems" ]; then
    record "live: transcribe-synthetic-meeting" PASS "$(grep -c '^\*\*\[' "$MD") turns, speakers $ME/Vandha"
    record "live: echo-removal" PASS "meeting audio heard by the mic removed ($(json_get "$DIR/session.json" transcript.removedEchoLines) lines); own lines kept"
  else
    record "live: transcribe-synthetic-meeting" FAIL "$problems"
    record "live: echo-removal" FAIL "$problems"
    mkdir -p "$ROOT/build.noindex/live-failures"
    cp "$MD" "$ROOT/build.noindex/live-failures/transcript-$(date +%Y%m%d-%H%M%S).md"
  fi
  if grep -q "Thank you, Vandha" "$MD"; then
    record "live: name-correction" PASS "'Vanda' (missing h) corrected to 'Vandha'"
  else
    record "live: name-correction" FAIL "$(grep -i "thank you" "$MD" | head -1)"
  fi
else
  record "live: transcribe-synthetic-meeting" FAIL "no transcript after 120 s"
fi
if [ "$NETWORK" = 0 ]; then
  record "live: no-network" PASS "no network connections while transcribing"
else
  record "live: no-network" FAIL "$NETWORK connection(s) open"
fi

# ----------------------------------------------- transcribe link on existing
SINCE="$(now)"
open -g "meetscribe://transcribe?id=$ID"
sleep 2
if log_since "$SINCE" | grep -q "already has a transcript"; then
  record "live: url-transcribe-existing" PASS "said it already has a transcript; nothing redone"
else
  record "live: url-transcribe-existing" FAIL "no 'already has a transcript' message"
fi
BEFORE="$(json_get "$DIR/session.json" transcript.updatedAt)"
redone() { [ "$(json_get "$DIR/session.json" transcript.updatedAt)" != "$BEFORE" ] && transcript_ready "$DIR"; }
sleep 1
open -g "meetscribe://transcribe?id=$ID&force=1"
if wait_for 90 redone; then
  record "live: url-transcribe-force" PASS "force=1 redid the transcript"
else
  record "live: url-transcribe-force" FAIL "transcript not redone"
fi

# ---------------------------------------------------------- crash recovery
CRASHED="$(make_meeting "ZZ Test crashed meeting" --crashed)" || exit 1
CRASH_DIR="$RECORDINGS/${CRASHED#*|}"
recovered() { [ "$(json_get "$CRASH_DIR/session.json" status)" = recovered ] && [ -f "$CRASH_DIR/system.m4a" ] && [ ! -f "$CRASH_DIR/system.caf" ]; }
guard_idle
open -g "meetscribe://quit"
wait_for 30 app_stopped
open -g "$APP"
wait_for 20 app_started
if wait_for 60 recovered; then
  record "live: crash-recovery" PASS "raw tracks saved at launch, marked Recovered"
  if wait_for 120 transcript_ready "$CRASH_DIR"; then
    record "live: auto-transcribe-recovered" PASS "recovered recording transcribed automatically"
  else
    record "live: auto-transcribe-recovered" FAIL "no transcript after recovery (Transcribe after each meeting off?)"
  fi
else
  record "live: crash-recovery" FAIL "status $(json_get "$CRASH_DIR/session.json" status)"
fi

# --------------------------------------------------------- single instance
open -n -g "$APP"
sleep 6
COUNT=$(pgrep -x MeetScribe | wc -l | tr -d ' ')
if [ "$COUNT" = 1 ]; then
  record "live: single-instance" PASS "second copy handed over and quit"
else
  record "live: single-instance" FAIL "$COUNT copies running"
fi

# ---------------------------------------------------------------- connector
MCP_HOME="$(mktemp -d)"
mkdir -p "$MCP_HOME/Recordings"
cp -R "$DIR" "$MCP_HOME/Recordings/"
COPY="$MCP_HOME/Recordings/$(basename "$DIR")"
python3 - "$COPY/session.json" <<'EOF'
import json, sys, datetime
p = sys.argv[1]; d = json.load(open(p))
d["sharedWithClaude"] = True; d["sharedAt"] = datetime.datetime.utcnow().strftime("%Y-%m-%dT%H:%M:%SZ")
json.dump(d, open(p, "w"), indent=1)
EOF
MCP_OUT="$(printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"live-test","version":"1"}}}' \
  '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
  '{"jsonrpc":"2.0","id":3,"method":"prompts/list"}' \
  '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"get_transcript","arguments":{"meeting_id":"latest"}}}' \
  "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/call\",\"params\":{\"name\":\"save_document\",\"arguments\":{\"meeting_id\":\"$ID\",\"name\":\"MOM\",\"content\":\"# MOM\\n- Release on Friday if the driver arrives by Wednesday.\"}}}" \
  '{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"save_document","arguments":{"meeting_id":"latest","name":"Notes","content":"x"}}}' \
  | MEETSCRIBE_RECORDINGS="$MCP_HOME/Recordings" "$MCP_TOOL")"
python3 - "$MCP_OUT" "$ID" "$COPY" <<'EOF' > "$MCP_HOME/verdict"
import json, sys, os
out, meeting_id, folder = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    replies = {r["id"]: r for r in (json.loads(l) for l in out.splitlines() if l.strip()) if "id" in r}
    problems = []
    tools = {t["name"] for t in replies[2]["result"]["tools"]}
    if tools != {"list_meetings", "get_transcript", "search_transcripts", "get_meeting", "save_document"}: problems.append(f"tools {tools}")
    if replies[3]["result"]["prompts"][0]["name"] != "meeting_minutes": problems.append("prompt")
    text = replies[4]["result"]["content"][0]["text"]
    if not (text.startswith('Meeting "ZZ Test synthetic meeting"') and meeting_id in text): problems.append("transcript header")
    # A plain "MOM" is saved under the meeting's name.
    if replies[5]["result"]["isError"] or not os.path.exists(os.path.join(folder, "documents", "MOM - ZZ Test synthetic meeting.md")): problems.append("save_document (MOM - <title>.md)")
    if not replies[6]["result"]["isError"]: problems.append("save by 'latest' was accepted")
    print("PASS" if not problems else "FAIL " + "; ".join(problems))
    print(replies[1]["result"]["protocolVersion"])
except Exception as error:
    print(f"FAIL no valid reply ({error})")
    print("?")
EOF
VERDICT="$(head -1 "$MCP_HOME/verdict")"
if [ "$VERDICT" = PASS ]; then
  record "live: mcp-handshake" PASS "protocol $(sed -n 2p "$MCP_HOME/verdict"), 5 tools, meeting_minutes prompt"
  record "live: mcp-read-and-save" PASS "transcript header with meeting_id; 'MOM' saved as 'MOM - ZZ Test synthetic meeting.md'; save by 'latest' refused"
else
  record "live: mcp-handshake" FAIL "$VERDICT"
  record "live: mcp-read-and-save" FAIL "$VERDICT"
fi
rm -rf "$MCP_HOME"

# ----------------------------------------------- Claude registration (read-only)
DESKTOP_CONFIG="$HOME/Library/Application Support/Claude/claude_desktop_config.json"
REG="$(python3 - "$DESKTOP_CONFIG" "$HOME/.claude.json" <<'EOF'
import json, sys
out = []
for name, path in (("Claude app", sys.argv[1]), ("Claude Code", sys.argv[2])):
    try:
        cmd = json.load(open(path)).get("mcpServers", {}).get("meetscribe", {}).get("command")
    except Exception:
        cmd = None
    out.append(f"{name}: {cmd or 'not registered'}")
print("; ".join(out))
EOF
)"
if echo "$REG" | grep -q "Claude app: /Applications/MeetScribe.app" && echo "$REG" | grep -q "Claude Code: /Applications/MeetScribe.app"; then
  record "live: claude-registration (read-only)" PASS "$REG"
else
  record "live: claude-registration (read-only)" FAIL "$REG"
fi

# --------------------------------------------------------------------- help
SINCE="$(now)"
open -g "meetscribe://help?section=minutes-with-claude"
sleep 3
if log_since "$SINCE" | grep -q "Help opened at minutes-with-claude" && [ -f "$APP/Contents/Resources/Help/index.html" ] \
   && [ "$(ls "$APP/Contents/Resources/Help/videos/"*.mp4 2>/dev/null | wc -l | tr -d ' ')" -ge 4 ]; then
  record "live: help-opens" PASS "Help window opened at Minutes with Claude; guide and 4 videos bundled"
else
  record "live: help-opens" FAIL "no 'Help opened' log line or help files missing"
fi

# ------------------------------------------------------ pause link when idle
guard_idle  # never send pause to a recording this run did not start
SINCE="$(now)"
open -g "meetscribe://pause"
sleep 2
if log_since "$SINCE" | grep -q "nothing to pause or resume"; then
  record "live: url-pause-idle" PASS "pause link while idle says there is nothing to pause"
else
  record "live: url-pause-idle" FAIL "no 'nothing to pause' message"
fi

# -------------------------------------------------------------- screenshots
SHOTS="$ROOT/build.noindex/screenshots"
rm -rf "$SHOTS"
"$APP/Contents/MacOS/MeetScribe" --render-screenshots "$SHOTS" >/dev/null 2>&1
N=$(ls "$SHOTS"/*.png 2>/dev/null | wc -l | tr -d ' ')
if [ "$N" -ge 22 ]; then
  record "render: all" PASS "$N panel states rendered to build.noindex/screenshots (review them by eye)"
else
  record "render: all" FAIL "$N images"
fi

# ------------------------------------------------------- recording checks
if [ "$WITH_RECORDING" = 1 ]; then
  NEW=""
  # Opens a start/toggle link and waits for the folder it creates (registered as ours).
  start_and_find() {  # start_and_find <link> [<link>...]
    local before link
    before="$(snapshot)"
    for link in "$@"; do open -g "$link"; done
    NEW=""
    for _ in $(seq 1 30); do
      NEW="$(new_since "$before" | head -1)"
      [ -n "$NEW" ] && break
      sleep 0.5
    done
    [ -n "$NEW" ] && created "$NEW"
    [ -n "$NEW" ]
  }
  status_of() { json_get "$RECORDINGS/$1/session.json" status; }
  is_status() { [ "$(status_of "$1")" = "$2" ]; }

  # Start with a title and names, stop, saved files, automatic transcript.
  if start_and_find "meetscribe://start?title=ZZ%20Test%20recording&with=Vandha"; then
    F="$RECORDINGS/$NEW"
    if [ "$(json_get "$F/session.json" participants)" = '["Vandha"]' ] && [ "$(json_get "$F/session.json" title)" = "ZZ Test recording" ]; then
      record "live: start-with-title-and-names" PASS "recording started with participants [Vandha]"
    else
      record "live: start-with-title-and-names" FAIL "title $(json_get "$F/session.json" title), participants $(json_get "$F/session.json" participants)"
    fi
    sleep 6
    guard_idle
    open -g "meetscribe://stop"
    saved_with_files() { is_status "$NEW" ready && [ -f "$F/meeting.m4a" ] && [ -f "$F/mic.m4a" ] && [ ! -f "$F/mic.caf" ]; }
    if wait_for 60 saved_with_files; then
      record "live: stop-and-save" PASS "system/mic/meeting .m4a written, raw files removed"
      record "live: url-start-stop" PASS "start and stop links worked"
      if wait_for 120 transcript_ready "$F"; then
        record "live: auto-transcribe-saved" PASS "transcribed after saving"
      else
        record "live: auto-transcribe-saved" FAIL "no transcript"
      fi
    else
      record "live: stop-and-save" FAIL "status $(status_of "$NEW")"
    fi
  else
    record "live: start-with-title-and-names" FAIL "no recording started (permissions?)"
  fi

  # Pause and resume: the paused part is left out of the saved recording.
  guard_idle
  if start_and_find "meetscribe://start?title=ZZ%20Test%20pause"; then
    P="$RECORDINGS/$NEW"
    sleep 4; open -g "meetscribe://pause"; sleep 6
    open -g "meetscribe://resume"; sleep 4
    guard_idle; open -g "meetscribe://stop"
    if wait_for 60 is_status "$NEW" ready; then
      VERDICT="$(python3 - "$P/session.json" <<'PYEOF'
import json, sys, datetime
d = json.load(open(sys.argv[1]))
def t(s): return datetime.datetime.fromisoformat(s.replace("Z", "+00:00"))
wall = (t(d["endedAt"]) - t(d["startedAt"])).total_seconds()
pauses = d.get("pauses") or []
paused = sum((p["end"] - p["start"]) for p in pauses if p.get("end") is not None)
duration = d.get("duration") or 0
ok = len(pauses) == 1 and 4.5 <= paused <= 8 and abs((wall - duration) - paused) <= 1.5
print(("PASS" if ok else "FAIL") + f" recorded {duration:.1f} s of {wall:.1f} s, paused {paused:.1f} s ({len(pauses)} pause)")
PYEOF
)"
      record "live: pause-resume" "${VERDICT%% *}" "${VERDICT#* }"
    else
      record "live: pause-resume" FAIL "not saved (status $(status_of "$NEW"))"
    fi
  else
    record "live: pause-resume" FAIL "no recording started"
  fi

  # No title.
  if start_and_find "meetscribe://start"; then
    UNTITLED="$NEW"
    sleep 4; guard_idle; open -g "meetscribe://stop"; sleep 3
    [ "$(json_get "$RECORDINGS/$UNTITLED/session.json" title)" = "Meeting" ] \
      && record "live: start-without-title" PASS "called Meeting" \
      || record "live: start-without-title" FAIL "title $(json_get "$RECORDINGS/$UNTITLED/session.json" title)"
  else
    record "live: start-without-title" FAIL "no recording started"
  fi

  # Back to back.
  start_and_find "meetscribe://start?title=ZZ%20Test%20first"; FIRST="$NEW"; sleep 4
  guard_idle; open -g "meetscribe://stop"; sleep 0.3
  start_and_find "meetscribe://start?title=ZZ%20Test%20second"; SECOND="$NEW"; sleep 4
  guard_idle; open -g "meetscribe://stop"
  both_saved() { [ -n "$FIRST" ] && [ -n "$SECOND" ] && is_status "$FIRST" ready && is_status "$SECOND" ready; }
  if wait_for 60 both_saved; then
    record "live: back-to-back" PASS "second started while the first was saving; both saved"
  else
    record "live: back-to-back" FAIL "first: ${FIRST:-none} $( [ -n "$FIRST" ] && status_of "$FIRST"), second: ${SECOND:-none} $( [ -n "$SECOND" ] && status_of "$SECOND")"
  fi

  # Stop while starting.
  guard_idle
  if start_and_find "meetscribe://start?title=ZZ%20Test%20quick" "meetscribe://stop"; then
    sleep 8
    S="$(status_of "$NEW")"
    [ "$S" != "recording" ] && record "live: stop-while-starting" PASS "ended as ${S:-discarded}" || record "live: stop-while-starting" FAIL "still recording"
  else
    # An empty recording is discarded at once: also correct.
    sleep 3
    foreign_activity >/dev/null && record "live: stop-while-starting" FAIL "something is still recording" \
      || record "live: stop-while-starting" PASS "started and stopped at once (nothing kept)"
  fi

  # Duplicate toggle.
  guard_idle
  if start_and_find "meetscribe://toggle" "meetscribe://toggle"; then
    sleep 3
    if is_status "$NEW" recording; then
      record "live: url-duplicate" PASS "second toggle within 1 s ignored"
    else
      record "live: url-duplicate" FAIL "not recording after two quick toggles ($(status_of "$NEW"))"
    fi
    guard_idle; open -g "meetscribe://stop"; sleep 5
  else
    record "live: url-duplicate" FAIL "no recording after two quick toggles"
  fi

  # Quit while recording.
  if start_and_find "meetscribe://start?title=ZZ%20Test%20quit"; then
    QUIT="$NEW"; sleep 5
    guard_idle
    open -g "meetscribe://quit"
    wait_for 60 app_stopped
    S="$(status_of "$QUIT")"
    [ "$S" = "ready" ] && record "live: quit-while-recording" PASS "saved before quitting" || record "live: quit-while-recording" FAIL "status $S"
  else
    record "live: quit-while-recording" FAIL "no recording started"
  fi

  # A link launches the app.
  if app_stopped && start_and_find "meetscribe://start?title=ZZ%20Test%20launch"; then
    record "live: url-launches-app" PASS "app started and began recording"
    sleep 4; guard_idle; open -g "meetscribe://stop"; sleep 5
  else
    record "live: url-launches-app" FAIL "no recording"
    wait_for 5 app_started || open -g "$APP"
  fi

  # Real crash while recording.
  if start_and_find "meetscribe://start?title=ZZ%20Test%20kill"; then
    KILL="$NEW"; sleep 6
    guard_idle
    kill -9 "$(app_pid)"; sleep 2
    open -g "$APP"
    if wait_for 60 is_status "$KILL" recovered; then
      record "live: crash-during-recording" PASS "recovered at the next launch"
    else
      record "live: crash-during-recording" FAIL "status $(status_of "$KILL")"
    fi
  else
    record "live: crash-during-recording" FAIL "no recording started"
  fi

  SINCE="$(now)"
  open -g "meetscribe://open"
  sleep 2
  log_since "$SINCE" | grep -q "URL command: meetscribe://open" && record "live: url-open-folder" PASS "Finder opened the recordings folder" || record "live: url-open-folder" FAIL "not handled"
fi

# -------------------------------------------------------------- results
sleep 3
wait_for 20 app_started >/dev/null || true
# Hide the banners these checks leave behind (e.g. "Recovered ZZ Test crashed meeting").
open -g "meetscribe://dismiss"
mv "$RESULTS.tmp" "$RESULTS"
# Merge into the docs copy: this run's results replace older ones; checks not run this
# time keep their earlier result and date.
python3 - "$RESULTS" "$DOC_RESULTS" <<'EOF'
import json, os, sys
new = json.load(open(sys.argv[1]))
old = json.load(open(sys.argv[2])) if os.path.exists(sys.argv[2]) else {}
old.update(new)
json.dump(old, open(sys.argv[2], "w"), indent=1, sort_keys=True)
EOF
echo "Results: $RESULTS (merged into docs/testing/live-results.json)"
