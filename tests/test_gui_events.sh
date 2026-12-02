#!/usr/bin/env bash
# Drives the real GUI with clicks and keys (tests/gui_event_sender) and checks its debug log:
# "Check host" runs the host check, Ctrl+V pastes into the installer field, Browse... lists a folder and
# Return picks the .exe in it. Needs a display (X11 or XWayland); the window appears for a few seconds.
set -u
HERE="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
P="$HERE/.."
T="$(mktemp -d)"
fail=0
check() { if "$@"; then echo "ok   ${*: -1}"; else echo "FAIL ${*: -1}"; fail=1; fi; }
make -C "$P" -s build/revit-wine-installer build/gui_event_sender >/dev/null || { echo "FAIL build"; exit 1; }
SEND="$P/build/gui_event_sender"

mkdir -p "$T/browse/a-folder" "$T/state"
: >"$T/browse/Autodesk_Revit_test_setup.exe"
XDG_STATE_HOME="$T/state" "$P/build/revit-wine-installer" --prefix "$T/prefix" --installer "$T/browse/none.exe" &
GUI=$!
trap 'kill $GUI 2>/dev/null; wait $GUI 2>/dev/null; rm -rf "$T"' EXIT
LOG=""
for _ in $(seq 50); do LOG="$(ls "$T"/state/revit-wine-installer/gui-*.log 2>/dev/null | head -1)"; [ -n "$LOG" ] && break; sleep 0.1; done
check test -n "$LOG"
count() { grep -c -- "$1" "$LOG"; }
settle() { sleep 0.5; }

# Window 840x620: Check host button at (20,274) 130x36, installer field at (20,94), Browse... at (710,94) 110x34.
before=$(count 'host check:')
"$SEND" $GUI click 85 292; settle
check test "$(count 'host check:')" -gt "$before"

"$SEND" $GUI click 100 111; settle
"$SEND" $GUI key u ctrl; settle
"$SEND" $GUI paste "$T/browse/pasted.exe"; settle
check grep -qF "paste: \"$T/browse/pasted.exe\" into installer field" "$LOG"

"$SEND" $GUI click 765 111; settle
check grep -qF "file browser: $T/browse (1 folders, 1 .exe files)" "$LOG"
"$SEND" $GUI capture "$P/build/file-browser.ppm"
"$SEND" $GUI key Return; settle
check grep -qF "file browser: installer chosen: $T/browse/Autodesk_Revit_test_setup.exe" "$LOG"

# Escape closes the browser without choosing; Backspace goes to the parent folder.
"$SEND" $GUI click 765 111; settle
"$SEND" $GUI key BackSpace; settle
check grep -qF "file browser: $T (" "$LOG"
"$SEND" $GUI key Escape; settle
check test "$(count 'installer chosen')" -eq 1

kill -TERM $GUI; wait $GUI; check test $? -eq 0
exit $fail
