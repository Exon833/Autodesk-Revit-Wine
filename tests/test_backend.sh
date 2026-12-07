#!/usr/bin/env bash
# Tests the Revit backend scripts without touching Wine: option parsing, product
# detection on a fake prefix, and unpacking of the real installer.
set -u
HERE="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
B="$HERE/../backend"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0
check() { if "$@"; then echo "ok   ${*: -1}"; else echo "FAIL ${*: -1}"; fail=1; fi; }

check grep -q 'Revit' "$B/install.sh"
check grep -q 'HOME/.autodesk' "$B/install.sh"
check grep -q 'dotnetdesktop8' "$B/install.sh"
check test -x "$B/install.sh"
check test -x "$B/revit.sh"
check test -x "$B/urlhandler.sh"
check test ! -e "$B/acad.sh"
# --help must work without a prefix and mention the options the GUI passes.
"$B/install.sh" --help >"$T/help.txt" 2>&1; check grep -q -- '--prefix' "$T/help.txt"
check grep -q -- '--clean-cache' "$T/help.txt"
# Installer caches are deleted by default (known limitation 5); --keep-cache keeps them, and the GUI passes it when unticked.
check grep -q -- '--keep-cache' "$T/help.txt"
check grep -q -- '--keep-cache) CLEAN=0' "$B/install.sh"
check grep -q 'if (!state.cleanCacheAfterwards) arguments.push_back("--keep-cache");' "$HERE/../src/Installer/backend_process.cpp"
check grep -q -- '--no-desktop' "$T/help.txt"
# Prebuilt shims ship with the backend so the AppImage target needs no gcc.
check test -f "$B/installshim.so"
check test -f "$B/gosvcfix.so"
check test "$(head -c2 "$B/appkeyfix/mpr.dll")" = MZ
# The launcher copy must keep the prebuilt .so files.
check bash -c "! grep -q -- \"--exclude='\\*.so'\" '$B/install.sh'"
# Regression: the Go-service shim must handle ASLR-relocated images (CER 7.2+, Go 1.27),
# the msiexec retry must short-path property values with spaces, and the ODIS helper watchdog exists.
check grep -q '/proc/self/maps' "$B/gosvcfix.c"
check test "$B/gosvcfix.so" -nt "$B/gosvcfix.c"
check grep -q 'winepath -s' "$B/install.sh"
check grep -q 'deadlocked ODIS helper' "$B/install.sh"
# Windows PowerShell 5.1 for Autodesk's PowerShell-hosting post-install actions.
check test -f "$B/tools/wmfextract.cs"
check grep -q 'powershell51-installed' "$B/install.sh"
# msdelta.dll comes from one 10.7 MB range of Windows 7 SP1 x64, not from `winetricks msdelta` (1.4 GB).
check bash -c "! grep -q '^VERBS=.*msdelta' '$B/install.sh'"
check grep -q 'WINEDLLOVERRIDES="msdelta=n" run wine' "$B/install.sh"
ms_range="$(grep -o -- '-r [0-9]*-[0-9]*' "$B/install.sh" | head -1)"; ms_first="${ms_range#-r }"; ms_first="${ms_first%-*}"
ms_sha="$(sed -n 's/^ *ms_sha=//p' "$B/install.sh")"
SP1="${XDG_CACHE_HOME:-$HOME/.cache}/winetricks/win7sp1/windows6.1-KB976932-X64.exe"
if [ -n "$ms_first" ] && [ -f "$SP1" ]; then
    # The pinned range of a locally cached SP1 package must be a cabinet holding the pinned msdelta.dll.
    tail -c +$((ms_first + 1)) "$SP1" | head -c $((${ms_range##*-} - ms_first + 1)) >"$T/stack.cab"
    cabextract -q -d "$T/stack" -F 'amd64_microsoft-windows-servicingstack_*/msdelta.dll' "$T/stack.cab" 2>/dev/null
    check test "$(cat "$T"/stack/amd64_*/msdelta.dll 2>/dev/null | sha256sum | cut -d' ' -f1)" = "$ms_sha"
else
    check test -n "$ms_first" -a ${#ms_sha} -eq 64
    echo "skip msdelta range check (no cached Windows 7 SP1 package)"
fi
check grep -q 'ps_sha=f383c34aa65332662a17d95409a2ddedadceda74427e35d05024cd0a6a2fa647' "$B/install.sh"
# odislog.py must follow an attempt across ODIS's 10 MB log rotation (Install.log -> Install.log.1).
mkdir -p "$T/odis"
printf 'old attempt line\n' >"$T/odis/Install.log.2"; touch -d '2020-01-01' "$T/odis/Install.log.2"
printf 'before offset\nx {"command":"INSTALL_COMPLETE","request":{"Bundle":{"Identity":{"DisplayName":"Autodesk Revit 2027"}}}}\n' >"$T/odis/Install.log.1"
printf 'y {"command":"EXIT_NOTIFY"}\n' >"$T/odis/Install.log"
check test "$(python3 -I "$B/odislog.py" state "$T/odis/Install.log" "14:$(( $(date +%s) - 60 ))")" = exited
check test "$(python3 -I "$B/odislog.py" state "$T/odis/Install.log" 0)" = running
check test "$(python3 -I "$B/odislog.py" state "$T/odis/Install.log" "0:$(( $(date +%s) + 60 ))")" = running
check grep -q 'stat -c %s "$ILOG" 2>/dev/null || echo 0):$(date +%s)' "$B/install.sh"
# WebView2 must render without SwiftShader (it needs Vulkan; blank pages otherwise).
check grep -q 'disable-direct-composition --disable-software-rasterizer' "$B/revit.sh"
check grep -q 'disable-direct-composition --disable-software-rasterizer' "$B/urlhandler.sh"
# .rvt/.rfa open with Revit: a valid MIME definition, registered in step 5, named in the menu entry.
check python3 -I -c "import xml.etree.ElementTree as e; t = e.parse('$B/revit-mime.xml'); assert any(g.get('pattern') == '*.rvt' for g in t.iter('{http://www.freedesktop.org/standards/shared-mime-info}glob'))" "$B/revit-mime.xml"
check grep -q 'xdg-mime install --novendor "$L/revit-mime.xml"' "$B/install.sh"
check grep -q '^MimeType=application/x-autodesk-revit;' "$B/install.sh"
# Bundled Wine (winebuild/build.sh): the scripts find it and run on it; a built runtime runs and is stamped.
check bash -n "$B/winebuild/build.sh"
check grep -q 'riched20-tom.patch' "$B/winebuild/build.sh"
check grep -q 'named-pipe-disconnect.patch' "$B/winebuild/build.sh"
check grep -q 'for candidate in "$HERE/../wine" "$HERE/../build/portable/wine-runtime" "$HERE/../build/wine-runtime"; do' "$B/install.sh"
# Limitation 14: Wine's prefix update registers 32-bit mscoree; without OnlyUseLatestCLR in the 32-bit
# view (winetricks misses it) the .NET shim blocks it with a dialog. No more skipping the update.
check grep -q '^export COMPlus_OnlyUseLatestCLR=1' "$B/install.sh"
check grep -qxF '[HKEY_LOCAL_MACHINE\Software\Wow6432Node\Microsoft\.NETFramework]' "$B/install.sh"
check bash -c "! grep -q '.update-timestamp' '$B/install.sh'"
check grep -q 'export PATH="$WINEPREFIX/wine/bin:$PATH"' "$B/revit.sh"
check grep -q 'export PATH="$WINEPREFIX/wine/bin:$PATH"' "$B/urlhandler.sh"
if [ -x "$B/../build/wine-runtime/bin/wine" ]; then
    check test -s "$B/../build/wine-runtime/.revit-wine-build"
    check bash -c "'$B/../build/wine-runtime/bin/wine' --version | grep -q Staging"
else
    echo "skip bundled Wine run check (build/wine-runtime not built)"
fi
# Sheet text placement (known limitation 10): RichEdit records text from the top of its cell; the patch is in
# the bundled Wine's build, and install.sh removes the native RichEdit copies and overrides of older installer versions.
check grep -q 'SetTextAlign(c->hDC, TA_TOP | TA_LEFT)' "$B/richeditfix/riched20-cell-top.patch"
check grep -q 'richeditfix/riched20-cell-top.patch' "$B/winebuild/build.sh"
check grep -q '"riched20"=-' "$B/install.sh"
check grep -q 'cp "$WINEPREFIX/wine/lib/wine/x86_64-windows/$dll.dll" "$SYSTEM32/$dll.dll.new"' "$B/install.sh"
# Printing and PDF export (known limitation 3): the text object model walk ends at the story end and knows
# character format stretches (PDF export hung, then had no text); printed text turns and narrows with its
# transformation and its font width. Both patches are in the bundled Wine's build.
check grep -q 'case tomCharFormat:' "$B/richeditfix/riched20-tom.patch"
check grep -q 'range_start == story_length' "$B/richeditfix/riched20-tom.patch"
check grep -q 'set_text_graphics_mode' "$B/winebuild/printed-text-shape.patch"
check grep -q 'get_width_scale' "$B/winebuild/printed-text-shape.patch"
check grep -q 'printed-text-shape.patch' "$B/winebuild/build.sh"
check bash -n "$HERE/revit_checks/run_revit_checks.sh"
# Windows logins without winbind (known limitation 13): the Wine build applies the token fix and builds
# Samba's ntlm_auth; in a fake prefix the wrapper completes an NTLM login with Wine's arguments.
check grep -q 'token-restricted-sids.patch' "$B/winebuild/build.sh"
check grep -q 'token-groups-and-privileges.patch' "$B/winebuild/build.sh"
check grep -q 'service-sid-lookup.patch' "$B/winebuild/build.sh"
# Project Browser flicker: WebView2 presents software frames with Present1 and dirty rectangles.
check grep -q 'present1-dirty-rects.patch' "$B/winebuild/build.sh"
check grep -q 'd3d11_swapchain_copy_presented_frame' "$B/winebuild/present1-dirty-rects.patch"
# Model Browser flicker: a hidden host left the web page drawing over the window, and Vulkan/GL child windows
# drew over windows stacked above them.
check grep -q '"$script_folder/child-window-drawing.patch"' "$B/winebuild/build.sh"
check grep -q 'is_visible( ancestor ) || is_minimized( ancestor )' "$B/winebuild/child-window-drawing.patch"
check grep -q 'get_windows_above_region' "$B/winebuild/child-window-drawing.patch"
check grep -q 'test_hidden_ancestor_visible_region' "$B/winebuild/child-window-drawing.patch"
# Cloud models (CLD:// paths): shdocvw's IEParseDisplayNameWithBCW is implemented, with shell32 tests.
check grep -q '"$script_folder/shell-url-parsing.patch"' "$B/winebuild/build.sh"
check grep -q 'guid_item->guid = CLSID_Internet' "$B/winebuild/shell-url-parsing.patch"
check grep -q 'URLs are parsed into a child of the Internet folder' "$B/winebuild/shell-url-parsing.patch"
# Sheets are drawn without MSAA: vkBasalt's SMAA smooths Revit's canvas (built into the runtime, enabled by revit.sh).
check bash -n "$B/graphicsbuild/build.sh"
check grep -qF '"$backend_folder/graphicsbuild/build.sh" "$staging_install.runtime"' "$B/winebuild/build.sh"
check grep -q 'meson ninja-build glslang-tools spirv-headers' "$B/portablebuild/build.sh"
check grep -qx 'effects = smaa' "$B/graphicsbuild/revit-smaa.conf"
check grep -qx 'toggleKey = Scroll_Lock' "$B/graphicsbuild/revit-smaa.conf"
check bash -c 'P="$(mktemp -d)"; trap "rm -rf \"$P\"" EXIT; WINEPREFIX="$P"; unset XDG_DATA_DIRS VKBASALT_CONFIG_FILE
    block="$(sed -n "/^vkbasalt_folder=/,/^fi$/p" "$1")"; eval "$block"; [ -z "${ENABLE_VKBASALT:-}" ] || exit 1
    mkdir -p "$P/wine/vkbasalt/vulkan/implicit_layer.d"; touch "$P/wine/vkbasalt/vulkan/implicit_layer.d/vkBasalt.json"; eval "$block"
    [ "$XDG_DATA_DIRS" = "$P/wine/vkbasalt:/usr/local/share:/usr/share" ] && [ "$ENABLE_VKBASALT" = 1 ] &&
        [ "$VKBASALT_CONFIG_FILE" = "$P/wine/vkbasalt/revit-smaa.conf" ]' _ "$B/revit.sh"
check grep -q 'wineserverfix/process-vm-thread-id.patch' "$B/winebuild/build.sh"
check grep -q 'get_ptrace_pid( thread ), &local' "$B/wineserverfix/process-vm-thread-id.patch"
check grep -q 'sambabuild/build.sh' "$B/winebuild/build.sh"
check bash -n "$B/sambabuild/build.sh"
check sh -n "$B/sambabuild/ntlm_auth.sh"
runtime="$B/../build/wine-runtime"
if [ -x "$runtime/samba/bin/ntlm_auth" ]; then
    mkdir -p "$T/ntlm/wine/bin"; : >"$T/ntlm/system.reg"
    cp "$B/sambabuild/ntlm_auth.sh" "$T/ntlm/wine/bin/ntlm_auth"; ln -s "$runtime/samba" "$T/ntlm/wine/samba"
    check python3 -I "$HERE/ntlm_login_check.py" "$T/ntlm/wine/bin/ntlm_auth" >/dev/null
    check test "$(stat -c %a "$T/ntlm/.revit-ntlm-password")" = 600
    check bash -c "! LD_LIBRARY_PATH='$runtime/samba/lib' ldd '$runtime/samba/bin/ntlm_auth' | grep -qE 'libicu|not found'"
else
    echo "skip bundled ntlm_auth login check (Samba not built into build/wine-runtime)"
fi
# Shipped gnutls (cryptobuild): the three scripts source host-fallback.sh, which uses lib/host-fallback
# only when the host's ldconfig does not know libgnutls.so.30; the shipped copy needs only the C library.
check bash -n "$B/cryptobuild/build.sh"
check grep -q 'cryptobuild/build.sh' "$B/sambabuild/build.sh"
for script in install.sh revit.sh urlhandler.sh; do check grep -q '. "$WINEPREFIX/wine/host-fallback.sh"' "$B/$script"; done
mkdir -p "$T/fallback/wine/lib/host-fallback" "$T/fallback/without" "$T/fallback/with"
printf '#!/bin/sh\necho "\tlibc.so.6 (libc6,x86-64) => /usr/lib/libc.so.6"\n' >"$T/fallback/without/ldconfig"
printf '#!/bin/sh\necho "\tlibgnutls.so.30 (libc6,x86-64) => /usr/lib/libgnutls.so.30"\n' >"$T/fallback/with/ldconfig"
chmod +x "$T"/fallback/*/ldconfig
fallback_path() { env -u LD_LIBRARY_PATH PATH="$T/fallback/$1:$PATH" WINEPREFIX="$T/fallback" bash -c ". '$B/cryptobuild/host-fallback.sh'; echo \"\${LD_LIBRARY_PATH:-}\""; }
check test "$(fallback_path without)" = "$T/fallback/wine/lib/host-fallback"
check test -z "$(fallback_path with)"
if [ -f "$runtime/lib/host-fallback/libgnutls.so.30" ]; then
    check bash -c "! LD_LIBRARY_PATH='$runtime/lib/host-fallback' ldd '$runtime/lib/host-fallback/libgnutls.so.30' | grep -vE 'host-fallback|libc\.so|ld-linux|linux-vdso'"
else
    echo "skip shipped gnutls check (cryptobuild not run into build/wine-runtime)"
fi
# Portable build (known limitation 15): everything shipped is built again inside an Ubuntu 22.04 sandbox
# into build/portable; nothing there may need a newer C or C++ library than Ubuntu 22.04 has.
check bash -n "$B/portablebuild/build.sh"
check grep -q 'newest_allowed_versions=(GLIBC_2.35 GLIBCXX_3.4.30)' "$B/portablebuild/build.sh"
check grep -q 'x86_64-w64-mingw32-strip --strip-debug' "$B/winebuild/build.sh"
if [ -x "$B/../build/portable/wine-runtime/bin/wine" ]; then
    check "$B/portablebuild/build.sh" check
else
    echo "skip portable build check (backend/portablebuild/build.sh not run)"
fi
# The bundled Wine is required; the host's Wine is never used. The fallback's files (byte-patched wineserver,
# prebuilt RichEdit DLLs) and every reference to them are gone.
check bash -c "! ls '$B'/wineserverfix/*.py '$B'/richeditfix/*.dll '$B'/richeditfix/build.sh 2>/dev/null | grep -q ."
check bash -c "! grep -rIqE 'patch_wineserver|richeditfix/build\.sh|richeditfix/[a-z0-9\$]*\.dll|command -v wine' '$B' '$HERE/../src' '$HERE/../build-appimage.sh' '$HERE/../Makefile' '$HERE/../README.md'"
# install.sh in a copy of backend/ with no runtime next to it stops before doing anything and says how to get one;
# a runtime that cannot start here (older C library) is refused with the loader's message.
N="$T/no-runtime"; mkdir -p "$N"; cp -r "$B" "$N/backend"
"$N/backend/install.sh" --prefix "$N/prefix" >"$N/missing.out" 2>&1
check test $? -eq 1
check grep -q 'ERROR: the Wine that ships with this installer is missing .*The AppImage contains it; in the source tree build it with backend/portablebuild/build.sh' "$N/missing.out"
mkdir -p "$N/wine/bin"; printf '#!/bin/sh\necho "wine: version GLIBC_2.43 not found" >&2\nexit 1\n' >"$N/wine/bin/wine"; chmod +x "$N/wine/bin/wine"
"$N/backend/install.sh" --prefix "$N/prefix" >"$N/too-old.out" 2>&1
check test $? -eq 1
check grep -q 'does not start (wine: version GLIBC_2.43 not found): .*glibc 2.35 or newer' "$N/too-old.out"
check test ! -e "$N/prefix/system.reg" -a ! -e "$N/prefix/wine"
# Exit watchdog (known limitation 12): a fake Revit that records [Jrn.CloseRevitMainFrame] and then
# hangs must be ended by revit.sh after the grace period, and the launch log must say so.
W="$T/watchdog"
journal_folder="$W/drive_c/users/$(id -un)/AppData/Local/Autodesk/Revit/Autodesk Revit 2027/Journals"
mkdir -p "$W/launcher/appkeyfix" "$W/drive_c/Program Files/Autodesk/Revit 2027" "$journal_folder"
: >"$W/system.reg"; : >"$W/drive_c/Program Files/Autodesk/Revit 2027/Revit.exe"
cp -p "$B/revit.sh" "$B/urlhandler.sh" "$B/gosvcfix.c" "$B/gosvcfix.so" "$W/launcher/"; cp -p "$B/appkeyfix/mpr.dll" "$W/launcher/appkeyfix/"
# A prefix without the bundled Wine (PREFIX/wine) is refused by both launchers, although the host has a Wine.
for launcher in revit.sh urlhandler.sh; do
    "$W/launcher/$launcher" adskidmgr://test </dev/null >/dev/null 2>"$W/$launcher.err"
    check test $? -eq 1
    check grep -q "$launcher: $W/wine/bin/wine is missing (the Wine that ships with the installer); run install.sh again." "$W/$launcher.err"
done
# The fake bundled Wine: wine records the journal line and hangs under Revit.exe's name (real Wine shows
# the Windows program in /proc/PID/cmdline, which revit.sh checks before ending it); wineserver records how it was called.
mkdir -p "$W/wine/bin"
printf '#!/bin/bash\nsleep 1\nprintf "%s" >"%s/journal.0001.txt"\nexec -a "C:\\\\Program Files\\\\Autodesk\\\\Revit 2027\\\\Revit.exe" sleep 300\n' "' [Jrn.CloseRevitMainFrame] 1" "$journal_folder" >"$W/wine/bin/wine"
printf '#!/bin/sh\necho "$@" >>"%s/wineserver-calls"\n' "$W" >"$W/wine/bin/wineserver"
chmod +x "$W/wine/bin/wine" "$W/wine/bin/wineserver"
# A session of this prefix without gosvcfix.so (fake services.exe) is restarted although a Revit runs in
# ANOTHER prefix (fake Revit.exe): before, any Revit.exe of the user made revit.sh give up with exit code 1.
WINEPREFIX="$W" bash -c 'exec -a "C:\\windows\\system32\\services.exe" sleep 60' & fake_services_pid=$!
WINEPREFIX="$T/another-prefix" bash -c 'exec -a "C:\\Program Files\\Autodesk\\Revit 2027\\Revit.exe" sleep 60' & fake_revit_pid=$!
sleep 1
watchdog_start=$(date +%s)
REVIT_EXIT_GRACE_SECONDS=2 timeout 60 "$W/launcher/revit.sh" </dev/null 2>"$W/revit.err"
watchdog_exit=$?
kill "$fake_services_pid" "$fake_revit_pid" 2>/dev/null
check grep -q 'restarting Wine session' "$W/revit.err"
# The session is ended and started again with the prefix's own wineserver, not one from PATH.
check test "$(tr '\n' ' ' <"$W/wineserver-calls")" = "-k -p 5 "
check grep -q '"$expected_server" -p 5' "$B/revit.sh"
check test "$watchdog_exit" -eq 137
check test $(( $(date +%s) - watchdog_start )) -lt 30
check grep -q 'after its window closed .*ending it' "$W/install-logs/revit-launch.log"
# The licensing service check starts a new session with gosvcfix loaded (a session without it leaves the service stopped).
check bash -c "grep -B1 -q 'export LD_PRELOAD=\"\$L/gosvcfix.so\"' '$B/install.sh' && grep -B1 'export LD_PRELOAD=\"\$L/gosvcfix.so\"' '$B/install.sh' | grep -q 'wineserver -k'"
# Adding a runtime to an installed prefix: winetricks waits in "wineserver -w" while Autodesk's services keep
# the session alive. With fake processes of a fake prefix, the watcher ends the session when only background
# services remain, and leaves it alone while an installer still runs.
WT="$T/winetricks-wait"; mkdir -p "$WT/bin"
printf '#!/bin/sh\necho "$@" >>"%s/wineserver-calls"\n' "$WT" >"$WT/bin/wineserver"; chmod +x "$WT/bin/wineserver"
fake_prefix_process() { (export WINEPREFIX="$WT"; exec -a "$1" sleep 60) & }
fake_prefix_process 'wineserver -w'; fake_prefix_process 'C:\windows\system32\services.exe'
fake_prefix_process 'C:\Program Files\Autodesk\AdODIS\V1\Setup\AdskAccessServiceHost.exe'
session_endings() {   # runs the watcher for 8 s; prints how often it ended the session
    rm -f "$WT/wineserver-calls"
    WINEPREFIX="$WT" PATH="$WT/bin:$PATH" timeout 8 bash -c "source <(sed -n '/^prefix_pids()/,/^}/p; /^end_sessions_winetricks_waits_on()/,/^}/p' '$B/install.sh'); end_sessions_winetricks_waits_on" 2>/dev/null
    cat "$WT/wineserver-calls" 2>/dev/null | grep -c -- '-k' || true
}
check test "$(session_endings)" -ge 1
fake_prefix_process 'C:\windows\system32\msiexec.exe'
check test "$(session_endings)" -eq 0
kill $(jobs -p) 2>/dev/null
check grep -q 'run_winetricks win10' "$B/install.sh"
# Virtual desktop for checks that need a screen: the command runs on its own display with the asked size
# and its failure is reported (skipped where mutter is not installed).
if command -v mutter >/dev/null && command -v dbus-run-session >/dev/null && command -v xdotool >/dev/null; then
    check test "$("$HERE/virtual_desktop.sh" 1280x720 xdotool getdisplaygeometry 2>/dev/null)" = "1280 720"
    check bash -c "! '$HERE/virtual_desktop.sh' false 2>/dev/null"
else
    echo "skip virtual desktop check (needs mutter, dbus-run-session and xdotool)"
fi
# Smooth lines for all views: revitini.py adds the Revit.ini keys only where missing and keeps UTF-16.
printf '[Graphics]\r\nAntialiasingOptions=1\r\n[Misc]\r\nX=1' | iconv -f UTF-8 -t UTF-16 >"$T/Revit.ini"
check test "$(python3 -I "$B/tools/revitini.py" "$T/Revit.ini" Graphics Antialiasing=1 AntialiasingOptions=0)" = Antialiasing
check test "$(iconv -f UTF-16 -t UTF-8 "$T/Revit.ini" | tr -d '\r' | paste -sd' ')" = "[Graphics] Antialiasing=1 AntialiasingOptions=1 [Misc] X=1"
check test "$(python3 -I "$B/tools/revitini.py" "$T/new-Revit.ini" Graphics Antialiasing=1)" = Antialiasing
check grep -q 'revitini.py" "$revit_ini" Graphics Antialiasing=1 AntialiasingOptions=0' "$B/install.sh"
check grep -q 'Roaming/Autodesk/Revit/Autodesk $PRODUCT/Revit.ini' "$B/install.sh"   # the folder is "Autodesk Revit 2027"
# Vulkan driver detection under pipefail: a driver in one folder is found although the other folder is
# missing (ls fails), and an AMD GPU with only another vendor's driver is not accepted.
vulkan_check() {   # DRIVER_FILE -> exit status of vulkan_driver_for_gpu with an AMD GPU and that driver file
    bash -c "set -uo pipefail; cat() { echo 0x1002; }; ls() { echo '$1'; return 2; }
             source <(sed -n '/^vulkan_driver_for_gpu()/,/^}/p' '$B/install.sh'); vulkan_driver_for_gpu"
}
check vulkan_check radeon_icd.json
check bash -c "! $(declare -f vulkan_check); B='$B'; ! vulkan_check nvidia_icd.json"
# Product detection: a fake prefix with Revit installed.
mkdir -p "$T/prefix/drive_c/Program Files/Autodesk/Revit 2027"; : >"$T/prefix/drive_c/Program Files/Autodesk/Revit 2027/Revit.exe"
check bash -c "WINEPREFIX='$T/prefix'; source <(sed -n '/^revit_dir()/,/^}/p' '$B/install.sh'); [ \"\$(revit_dir)\" = '$T/prefix/drive_c/Program Files/Autodesk/Revit 2027' ]"
# The real installer unpacks to Setup.exe + ODIS.
EXE="$(ls "$HERE"/../../Autodesk_Revit_2027*_setup_webinstall.exe 2>/dev/null | head -1)"
if [ -n "$EXE" ]; then
    bsdtar -xf "$EXE" -C "$T" Setup.exe ODIS/bootstrap.json 2>/dev/null
    check test -f "$T/Setup.exe"
    check grep -q 'RVT_2027' "$T/ODIS/bootstrap.json"
else
    echo "skip installer unpack (no Revit exe found)"
fi
exit $fail
