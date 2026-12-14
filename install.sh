#!/bin/sh
# Installs or updates Kirkworks Studio and Recorder on a Mac that has no checkout (ADR 33). Published beside the build
# (tools/publish-app.sh). One paste in Terminal; the same file then runs itself daily and at login to keep both current:
#   curl -fsSL https://raw.githubusercontent.com/captjkirk/kirkworks-studio-app/main/install.sh | sh
# Downloading with curl leaves no quarantine mark, so macOS does not ask "Open Anyway". APP_BASE overrides the source
# (a folder or URL, for trying it); APP_HOME overrides where it installs (default $HOME); NO_LAUNCHD=1 skips the login jobs, NO_DEPS=1 skips Homebrew and the model.
set -e
base="${APP_BASE:-https://raw.githubusercontent.com/captjkirk/kirkworks-studio-app/main}"
H="${APP_HOME:-$HOME}"; apps="$H/Applications"; data="$H/.local/share/kirkworks"; state="$H/.local/state/kirkworks-app-built"
[ "$(uname -m)" = arm64 ] || { echo "These apps are built for Apple chips; this Mac is $(uname -m)."; exit 1; }
[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 26 ] || { echo "These apps need macOS 26 or newer (this is $(sw_vers -productVersion)). Update macOS first."; exit 1; }
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
# A private build repo needs a read-only access code (a GitHub token for that one repo). It is asked for once, kept in
# this Mac's Keychain, and sent to curl on its standard input so it never shows in a process list.
tok=$(security find-generic-password -s kirkworks-app -w 2>/dev/null || true)
[ -z "$KIRKWORKS_TOKEN" ] || { tok=$KIRKWORKS_TOKEN; security add-generic-password -U -s kirkworks-app -a "$USER" -w "$tok"; }  # the first paste passes it in the environment
fetch() { { [ -n "$tok" ] && printf 'header = "Authorization: token %s"\n' "$tok"; true; } | curl -fsSL -K - -o "$2" "$base/$1"; }
get() { case "$base" in http*) fetch "$1" "$2" ;; *) cp "$base/$1" "$2" ;; esac; }
if ! get build.json "$t/build.json" 2>/dev/null; then
  [ "$1" = --update ] && { echo "Cannot reach the build (offline, or the access code expired); try later."; exit 0; }
  echo "The builds are private. Paste the read-only access code Jared gave you, then press Return:"
  read -r tok < /dev/tty
  security add-generic-password -U -s kirkworks-app -a "$USER" -w "$tok"  # shortcut: visible in ps for an instant; fine on a family Mac
  get build.json "$t/build.json" || { echo "That code did not work."; security delete-generic-password -s kirkworks-app >/dev/null 2>&1; exit 1; }
fi
want=$(sed -n 's/.*"commit": *"\([^"]*\)".*/\1/p' "$t/build.json")
[ -n "$want" ] || { echo "No build is published yet."; exit 1; }
[ "$(cat "$state" 2>/dev/null)" = "$want" ] && { echo "Already current ($want)."; exit 0; }
# never cut a call or a recording off to update: the next run tries again
if [ "$1" = --update ] && pgrep -qf "studio record|calls/notes.py"; then echo "A recording is running; update later."; exit 0; fi
get kirkworks.zip "$t/k.zip"; get install.sh "$t/install.sh"
[ "$(shasum -a 256 "$t/k.zip" | cut -d' ' -f1)" = "$(sed -n 's/.*"sha256": *"\([^"]*\)".*/\1/p' "$t/build.json")" ] || { echo "The download is damaged; try again."; exit 1; }
ditto -x -k "$t/k.zip" "$t/pkg"
mkdir -p "$apps" "$data"
rm -rf "$data/repo"; mv "$t/pkg/repo" "$data/repo"; cp "$t/install.sh" "$data/install.sh"
# Studio: stop the old copy, swap in the new, point it at this Mac's engine folder, sign it here (editing the plist voids the old signature)
osascript -e 'tell application id "com.kirkworks.studio.window" to quit' 2>/dev/null || true
rm -rf "$apps/Kirkworks Studio.app"; mv "$t/pkg/Kirkworks Studio.app" "$apps/"
/usr/libexec/PlistBuddy -c "Set :KirkworksRepo $data/repo" "$apps/Kirkworks Studio.app/Contents/Info.plist"
codesign --force --sign - "$apps/Kirkworks Studio.app"
# Recorder: the same, then (re)start it through launchd, which also starts it at every login
osascript -e 'tell application id "com.kirkos.recorder" to quit' 2>/dev/null || true
for _ in $(seq 1 30); do pgrep -qf "MacOS/KirkworksRecorder" || break; sleep 1; done
rm -rf "$apps/Kirkworks Recorder.app"; mv "$t/pkg/Kirkworks Recorder.app" "$apps/"
codesign --force --sign - "$apps/Kirkworks Recorder.app"
mkdir -p "$H/Documents/Kirkworks Calls" "$H/Library/LaunchAgents"  # call pages go here: this Mac has no Kirk OS vault
if [ -z "$NO_LAUNCHD" ]; then
  rec="$H/Library/LaunchAgents/com.kirkos.recorder.plist"; upd="$H/Library/LaunchAgents/com.kirkworks.app-update.plist"
  cat > "$rec" <<P
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>Label</key><string>com.kirkos.recorder</string>
  <key>ProgramArguments</key><array><string>/usr/bin/open</string><string>-W</string><string>$apps/Kirkworks Recorder.app</string><string>--args</string><string>--repo</string><string>$data/repo</string><string>--notes</string><string>$data/repo/calls/notes.py</string></array>
  <key>EnvironmentVariables</key><dict><key>KIRK_VAULT</key><string>$H/Documents/Kirkworks Calls</string></dict>
  <key>RunAtLoad</key><true/><key>KeepAlive</key><true/>
</dict></plist>
P
  cat > "$upd" <<P
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>Label</key><string>com.kirkworks.app-update</string>
  <key>ProgramArguments</key><array><string>/bin/sh</string><string>-c</string><string>L=$H/.local/state/kirkworks-install.log; sh $data/install.sh --update >> \$L 2>&amp;1; /opt/homebrew/bin/python3 $data/repo/tools/report-errors.py >> \$L 2>&amp;1</string></array>
  <key>RunAtLoad</key><true/><key>StartInterval</key><integer>21600</integer>
</dict></plist>
P
  # a load after an update would restart the updater mid-run, so only the first install loads it
  launchctl bootout "gui/$(id -u)/com.kirkos.recorder" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$rec"
  launchctl print "gui/$(id -u)/com.kirkworks.app-update" >/dev/null 2>&1 || launchctl bootstrap "gui/$(id -u)" "$upd"
fi
mkdir -p "$(dirname "$state")"; echo "$want" > "$state"
echo "Installed build $want."
# what the engine needs from the Mac itself (free): Homebrew's tools, then the transcription model. Skipped on a
# background update; Homebrew itself is the one thing left to a person (it asks for the Mac's password).
if [ "$1" != --update ] && [ -z "$NO_DEPS" ]; then
  export PATH=/opt/homebrew/bin:$PATH
  # a non-admin account cannot run brew: an admin account installs the tools once (/opt/homebrew is shared), this skips them
  if [ -x /opt/homebrew/bin/ffmpeg ] && [ -x /opt/homebrew/bin/whisper-cli ] && [ -x /opt/homebrew/bin/python3 ]; then echo "ffmpeg, whisper and python are already installed."
  elif command -v brew >/dev/null; then brew install ffmpeg whisper-cpp python || echo "brew could not install the tools here (not an admin account?). Ask an admin account to run: brew install ffmpeg whisper-cpp python"
  else echo "Homebrew is missing: an admin account must install it from brew.sh, then: brew install ffmpeg whisper-cpp python"; fi
  echo "Checking that error reports reach Jared..."; /opt/homebrew/bin/python3 "$data/repo/tools/report-errors.py" --test || echo "Error reports are not set up yet (the access code needs Issues permission); everything else works."
  m="$H/.local/share/voiceflow/models/ggml-large-v3-turbo.bin"
  [ -f "$m" ] || { echo "Downloading the transcription model (1.5 GB)..."; mkdir -p "$(dirname "$m")"
    curl -fL -C - -o "$m.part" https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo.bin && mv "$m.part" "$m"; }
fi
exit 0
