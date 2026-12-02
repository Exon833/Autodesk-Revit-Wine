#!/usr/bin/env bash
# Runs a command on a virtual desktop: a headless GNOME compositor (mutter) with one virtual monitor and
# its own X display, drawn by the GPU. For checks that need a screen when the real one is off, locked or
# in use, e.g.  tests/virtual_desktop.sh tests/revit_checks/run_revit_checks.sh ~/.autodesk
#
#   virtual_desktop.sh [WIDTHxHEIGHT] COMMAND [ARGUMENT...]      default size: 2560x1440
#
# The command sees DISPLAY and WAYLAND_DISPLAY of the virtual desktop; the desktop ends with the command and
# returns its exit status as success or failure. Nothing appears on the real screen. Needs mutter and
# dbus-run-session (a private session bus keeps it apart from a running GNOME session).
set -u
monitor_size=2560x1440
case "${1:-}" in [0-9]*x[0-9]*) monitor_size="$1"; shift ;; esac
[ $# -gt 0 ] || { sed -n '2,9p' "$0" >&2; exit 2; }
for needed_program in mutter dbus-run-session; do
    command -v "$needed_program" >/dev/null || { echo "virtual_desktop.sh: $needed_program is missing" >&2; exit 2; }
done
# (the compositor writes a few startup lines to the error output as well)
exec dbus-run-session -- mutter --headless --virtual-monitor "$monitor_size" --wayland-display "virtual-desktop-$$" -- "$@"
