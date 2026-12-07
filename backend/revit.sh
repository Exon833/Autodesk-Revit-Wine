#!/usr/bin/env bash
# Launch Revit (newest installed version) from the Wine prefix this launcher
# folder belongs to (install.sh puts it in PREFIX/launcher; otherwise
# $WINEPREFIX, else ~/.autodesk).
#
#   PREFIX/launcher/revit.sh [project.rvt ...]
#
# gosvcfix.so must be preloaded into the whole Wine session (wineserver and
# services.exe inherit it), otherwise Autodesk's Go-based services (licensing,
# CER) can't start under Wine and Revit can't license itself. See gosvcfix.c.
HERE="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
if [ -f "$HERE/../system.reg" ]; then export WINEPREFIX="$(dirname "$HERE")"
else export WINEPREFIX="${WINEPREFIX:-$HOME/.autodesk}"; fi
export WINEDEBUG="${WINEDEBUG:--all}"
# The Wine that install.sh copied into the prefix (winebuild/build.sh); the host's Wine lacks its fixes.
[ -x "$WINEPREFIX/wine/bin/wine" ] ||
    { echo "revit.sh: $WINEPREFIX/wine/bin/wine is missing (the Wine that ships with the installer); run install.sh again." >&2; exit 1; }
export PATH="$WINEPREFIX/wine/bin:$PATH"
[ -f "$WINEPREFIX/wine/host-fallback.sh" ] && . "$WINEPREFIX/wine/host-fallback.sh"   # shipped gnutls if the host lacks it

[ "$HERE/gosvcfix.so" -nt "$HERE/gosvcfix.c" ] ||
    gcc -O2 -shared -fPIC -o "$HERE/gosvcfix.so" "$HERE/gosvcfix.c" -ldl || exit 1
export LD_PRELOAD="$HERE/gosvcfix.so${LD_PRELOAD:+ $LD_PRELOAD}"

# If this prefix's Wine session is already running without the shim (started by
# a plain `wine` command), the licensing service won't work. Restart it then,
# unless other programs are still running in it.
# PIDs of this prefix's processes whose command line matches the regex $1 (as in install.sh). Other
# prefixes do not count: a Revit or an install running elsewhere must not block or restart this session.
prefix_pids() {
    local p
    for p in $(pgrep -u "$(id -u)" -f "$1"); do
        tr '\0' '\n' <"/proc/$p/environ" 2>/dev/null | grep -qxF "WINEPREFIX=$WINEPREFIX" && echo "$p"
    done
}
svc=$(prefix_pids 'C:\\windows\\system32\\services.exe' | head -1)
if [ -n "$svc" ] && ! grep -q gosvcfix.so "/proc/$svc/maps" 2>/dev/null; then
    if [ -n "$(prefix_pids '(^|\\)Revit\.exe')" ]; then
        echo "revit.sh: Wine session for $WINEPREFIX runs without gosvcfix.so; close Revit and retry." >&2
        exit 1
    fi
    echo "revit.sh: restarting Wine session for $WINEPREFIX with gosvcfix.so" >&2
    wineserver -k
fi

# The session must run on the bundled Wine's own wineserver, which has the named-pipe fix (SQL Server
# LocalDB, without which projects using Steel Connections hang while opening). Wine connects to the
# server already running for the prefix: restart a session on another server, and start the right one first.
expected_server="$WINEPREFIX/wine/bin/wineserver"
server=$(prefix_pids wineserver | head -1)
if [ -n "$server" ] && [ "$(readlink "/proc/$server/exe")" != "$(readlink -f "$expected_server")" ]; then
    if [ -n "$(prefix_pids '(^|\\)Revit\.exe')" ]; then
        echo "revit.sh: Wine session for $WINEPREFIX runs on another wineserver; close Revit and retry." >&2
        exit 1
    fi
    wineserver -k
    server=""
fi
[ -n "$server" ] || "$expected_server" -p 5

# WebView2 (Start tab, privacy and licensing pages): its GPU process crashes
# under Wine, and Chromium otherwise presents through DirectComposition or a
# layered child window, which Wine doesn't composite, so pages stay black.
# Render in software, in-process, without DComp. --disable-software-rasterizer: Chromium's
# SwiftShader fallback runs on Vulkan, which fails under Wine when the host has no Vulkan
# driver for its GPU; every page then stays blank. Without it Chromium draws on the CPU.
export WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS="${WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS:---in-process-gpu --disable-gpu --disable-gpu-compositing --disable-direct-composition --disable-software-rasterizer}"

# Smooth the drawing canvas with SMAA (vkBasalt, graphicsbuild/build.sh): Revit draws sheets and 2D
# annotation without multisampling, so their text and thin lines stay jagged with anti-aliasing on.
# DISABLE_VKBASALT=1 leaves it out, VKBASALT_CONFIG_FILE replaces the settings; Scroll Lock switches it while
# the view redraws (vkBasalt looks at the key only when a frame is shown, e.g. hold it and move the mouse over the view).
vkbasalt_folder="$WINEPREFIX/wine/vkbasalt"
if [ -f "$vkbasalt_folder/vulkan/implicit_layer.d/vkBasalt.json" ]; then
    export XDG_DATA_DIRS="$vkbasalt_folder:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}" ENABLE_VKBASALT=1
    export VKBASALT_CONFIG_FILE="${VKBASALT_CONFIG_FILE:-$vkbasalt_folder/revit-smaa.conf}"
fi

# Convert Linux paths of projects to Windows paths.
args=()
for a in "$@"; do
    if [ -e "$a" ]; then args+=("$(winepath -w "$a")"); else args+=("$a"); fi
done

# Newest installed Revit (e.g. "Revit 2027").
ver=$(ls -d "$WINEPREFIX/drive_c/Program Files/Autodesk/Revit 20"* 2>/dev/null | sort | tail -1)
[ -f "$ver/Revit.exe" ] || { echo "revit.sh: no Revit found in $WINEPREFIX" >&2; exit 1; }

# Revit.exe imports MPR.dll; a proxy mpr.dll in its folder fixes Wine's
# MapUrlToZone for Revit's res:/// icon URIs (without it: no ribbon and ~30
# "Failed to get status bar item" assertions). See appkeyfix/appkeyfix.c.
cmp -s "$HERE/appkeyfix/mpr.dll" "$ver/mpr.dll" || cp "$HERE/appkeyfix/mpr.dll" "$ver/mpr.dll"

# Revit deadlocks on exit under Wine: an exiting thread runs TextEngine.dll's DllMain(THREAD_DETACH)
# under the loader lock, TextEngine frees Direct2D resources there, and DXVK's device teardown waits
# for DXVK's own threads, which need the loader lock to exit. By then the window is closed and the
# documents are saved or discarded, so once the journal records [Jrn.CloseRevitMainFrame] Revit gets
# 30 s (REVIT_EXIT_GRACE_SECONDS) to exit by itself, then this ends the Revit.exe process.
# shortcut: a watchdog, not a fix in TextEngine or DXVK; drop it when Revit exits by itself.
exit_grace_seconds="${REVIT_EXIT_GRACE_SECONDS:-30}"
journals="$WINEPREFIX/drive_c/users/$(id -un)/AppData/Local/Autodesk/Revit/Autodesk $(basename "$ver")/Journals"
# Journal playback (revit.sh path/to/script.txt): Revit writes the new journal next to the played-back
# script, not into Journals, so the watchdog also looks in the folders of .txt arguments.
journal_dirs=("$journals")
for a in "$@"; do
    case "${a,,}" in *.txt) [ -f "$a" ] && journal_dirs+=("$(dirname "$(readlink -f "$a")")") ;; esac
done
launch_log="$WINEPREFIX/install-logs/revit-launch.log"
mkdir -p "$(dirname "$launch_log")"
log() {   # to the launch log; also to the terminal when there is one (the GUI already sends stderr to the log)
    echo "$(date '+%F %T') revit.sh: $*" >>"$launch_log"
    [ -t 2 ] && echo "revit.sh: $*" >&2
    return 0
}
started_marker="$(mktemp)"
log "starting $(basename "$ver") ${args[*]}"
wine "C:\\Program Files\\Autodesk\\$(basename "$ver")\\Revit.exe" "${args[@]}" &
revit_pid=$!
# Guard the vendor exit watchdog against PID reuse before sending a signal.
process_start() {
    local procstat rest
    local -a fields
    IFS= read -r procstat 2>/dev/null <"/proc/$1/stat" || return 1   # 2> first: it must silence the < of an exited PID
    rest=${procstat##*) }
    read -r -a fields <<<"$rest"
    printf '%s\n' "${fields[19]:-}"
}
revit_start=$(process_start "$revit_pid")
same_revit() {
    [[ -n $revit_start && $(process_start "$revit_pid") == "$revit_start" ]] || return 1
    tr '\0' '\n' <"/proc/$revit_pid/environ" 2>/dev/null |
        grep -qxF "WINEPREFIX=$WINEPREFIX" || return 1
    tr '\0' ' ' <"/proc/$revit_pid/cmdline" 2>/dev/null | grep -qF 'Revit.exe'
}
while kill -0 "$revit_pid" 2>/dev/null; do
    sleep 5
    journal="$(find "${journal_dirs[@]}" -maxdepth 1 -name 'journal.*.txt' -newer "$started_marker" -printf '%T@ %p\n' 2>/dev/null |
        sort -n | tail -1 | cut -d' ' -f2-)"
    [ -n "$journal" ] && grep -aq 'Jrn.CloseRevitMainFrame' "$journal" || continue
    for _ in $(seq "$exit_grace_seconds"); do sleep 1; kill -0 "$revit_pid" 2>/dev/null || break; done
    if same_revit; then
        log "Revit still running $exit_grace_seconds s after its window closed (exit deadlock, known limitation 12); ending it"
        kill -9 "$revit_pid"
    fi
done
rm -f "$started_marker"
wait "$revit_pid"
exit_code=$?
log "Revit ended (exit code $exit_code)"
exit "$exit_code"
