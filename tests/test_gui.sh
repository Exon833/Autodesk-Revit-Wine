#!/usr/bin/env bash
# Builds the GUI and runs its self-test: open the window on the live display,
# render one frame to a PPM, exit 0. Then checks the frame is not blank.
set -u
HERE="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
P="$HERE/.."
fail=0
check() { if "$@"; then echo "ok   ${*: -1}"; else echo "FAIL ${*: -1}"; fail=1; fi; }
make -C "$P" -s >/dev/null || { echo "FAIL build"; exit 1; }
BIN="$P/build/revit-wine-installer"
check test -x "$BIN"
check "$BIN" --version
"$BIN" --check; echo "(--check exit $?)"
rm -f "$P/build/selftest.ppm"
check timeout 20 "$BIN" --self-test "$P/build/selftest.ppm"
check test -s "$P/build/selftest.ppm"
# Not blank: more than one distinct byte value in the pixel data.
check bash -c "[ \$(tail -c +16 '$P/build/selftest.ppm' | head -c 400000 | od -An -tu1 -w1 | sort -u | wc -l) -gt 8 ]"
# The bundled Wine is required: without it, or with one that cannot start here (older C library), the host
# check fails and says why (a fake AppImage folder holding only a backend, then also a wine that exits with 1).
A="$(mktemp -d)"; mkdir -p "$A/usr/share/revit-wine-installer/backend" "$A/usr/share/revit-wine-installer/wine/bin"
: >"$A/usr/share/revit-wine-installer/backend/install.sh"
check bash -c "APPDIR='$A' '$BIN' --check --prefix '$A/prefix' | grep -q 'MISSING: bundled Wine  (the AppImage contains it'"
printf '#!/bin/sh\nexit 1\n' >"$A/usr/share/revit-wine-installer/wine/bin/wine"; chmod +x "$A/usr/share/revit-wine-installer/wine/bin/wine"
check bash -c "APPDIR='$A' '$BIN' --check --prefix '$A/prefix' | grep -q 'bundled Wine does not start on this system'"
check bash -c "! APPDIR='$A' '$BIN' --check --prefix '$A/prefix' >/dev/null"
rm -rf "$A"
# CLAUDE.md rules 1 and 5: functions are grouped (several per file) in folders split by what they do.
for folder in UI Installer Host Logging; do check test -d "$P/src/$folder"; done
check test "$(find "$P/src" -name '*.cpp' | wc -l)" -le 10
exit $fail
