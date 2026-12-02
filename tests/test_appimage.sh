#!/usr/bin/env bash
# Smoke-tests the built AppImage: it runs, reports its version, finds its
# bundled backend and performs the host check.
set -u
HERE="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
P="$HERE/.."
fail=0
check() { if "$@"; then echo "ok   ${*: -1}"; else echo "FAIL ${*: -1}"; fail=1; fi; }
# Optional argument: the AppImage to test (e.g. build/portable/Revit_Wine_Installer-x86_64.AppImage);
# the check output and the self-test picture are written next to it.
IMG="$(readlink -f "${1:-$(ls "$P"/build/Revit_Wine_Installer*.AppImage 2>/dev/null | head -1)}")"
OUT="$(dirname "$IMG")"
check test -x "$IMG"
check "$IMG" --version
"$IMG" --check >"$OUT/appimage-check.txt" 2>&1; rc=$?
cat "$OUT/appimage-check.txt"
check test $rc -eq 0
check grep -q 'backend:.*usr/share/revit-wine-installer/backend' "$OUT/appimage-check.txt"
check timeout 20 "$IMG" --self-test "$OUT/appimage-selftest.ppm"
check test -s "$OUT/appimage-selftest.ppm"
exit $fail
