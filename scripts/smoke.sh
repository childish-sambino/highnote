#!/bin/zsh
# Builds the app and launches it in the background twice, checking its log each time.
#
# 1. A plain launch must not open the microphone: Highnote listens only during a take.
# 2. A launch with `-listenAtLaunch YES` opens the microphone once, keeps it open, and the pitch detector reads it.
#
# Neither run sends Music an Apple Event or saves a session trace, and `open -g` leaves Highnote in the
# background. The second run needs the microphone permission already granted.
set -euo pipefail
cd "$(dirname "$0")/.."

./build-app.sh > /dev/null

binary="$PWD/.build/Highnote.app/Contents/MacOS/Highnote"
predicate='process == "Highnote" AND (subsystem == "io.github.childish-sambino.highnote" OR eventMessage CONTAINS "setPlayState Started")'

# Launches the app with the given extra arguments, then sets `log` to what it logged and `alive` to whether the
# process was still running after the wait.
run() {
    local file=$(mktemp)
    /usr/bin/log stream --level debug --style compact --predicate "$predicate" > "$file" 2>&1 &
    local stream=$!
    sleep 1
    open -g .build/Highnote.app --args -sessionTraces NO "$@"
    sleep 6
    alive=0
    pgrep -f "$binary" > /dev/null && alive=1
    osascript -e 'tell application id "io.github.childish-sambino.highnote" to quit'
    sleep 1
    kill $stream 2> /dev/null || true
    log=$(<"$file")
    rm -f "$file"
    # The next launch must not find this one still shutting down.
    local waited=0
    while pgrep -f "$binary" > /dev/null && (( waited < 50 )); do
        sleep 0.1
        waited=$(( waited + 1 ))
    done
}

failed=0

run
starts=$(print -r -- "$log" | rg -c 'setPlayState Started +Input' || true)
if [[ $alive != 1 ]]; then
    echo "FAIL: a plain launch didn't stay running"
    failed=1
fi
if [[ "${starts:-0}" != 0 ]]; then
    echo "FAIL: a plain launch opened the microphone ${starts:-0} times, expected 0"
    failed=1
fi
[[ $failed == 0 ]] && echo "ok: a plain launch stayed running and left the microphone closed"

run -listenAtLaunch YES
starts=$(print -r -- "$log" | rg -c 'setPlayState Started +Input' || true)
last=$(print -r -- "$log" | rg 'detector [0-9]+ windows' | tail -1 || true)
windows=$(print -r -- "$last" | sed -E 's/.*detector ([0-9]+) windows.*/\1/')

listenFailed=0
if [[ "${starts:-0}" != 1 ]]; then
    echo "FAIL: the microphone opened ${starts:-0} times, expected 1"
    listenFailed=1
fi
if [[ -z "$last" || "${windows:-0}" -lt 100 ]]; then
    echo "FAIL: the detector read ${windows:-0} windows in the last second, expected about 187"
    listenFailed=1
fi
if [[ "$last" != *"Microphone running"* ]]; then
    echo "FAIL: the microphone isn't running: ${last:-no status line}"
    listenFailed=1
fi
[[ $listenFailed == 0 ]] && echo "ok: microphone opened once, $windows windows in the last second"
exit $(( failed || listenFailed ))
