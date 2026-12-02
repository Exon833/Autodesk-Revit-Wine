#!/usr/bin/env bash
# install.sh: installs Autodesk Revit (2027, ODIS installer) into a Wine prefix,
# starting from nothing.
#
#   ./install.sh [options] INSTALLER [-- extra Setup.exe arguments]
#
#   INSTALLER       Autodesk's installer as downloaded: the web installer
#                   (e.g. Autodesk_Revit_2027_4_ML_setup_webinstall.exe),
#                   an offline installer .exe (7-Zip self-extractor), or a
#                   folder containing an unpacked installer (Setup.exe + ODIS/).
#                   May be left out to repair an existing install.
#   --prefix DIR    Wine prefix to create or use (default: $WINEPREFIX, else
#                   ~/.autodesk). The path must not contain spaces or colons.
#   --no-desktop    don't add the menu entry and the Autodesk sign-in link handler
#   --no-verify     don't check that the installer is code-signed by Autodesk
#   --reinstall     run Autodesk's installer even if Revit is already installed
#   --keep-cache    keep the installer's download and package caches inside the
#                   prefix (about 27 GB); by default they are deleted after a
#                   successful install (--clean-cache, the old name, is accepted)
#
# Needs: the Wine shipped with this installer (in the AppImage; in the source tree built by
# portablebuild/build.sh or winebuild/build.sh), winetricks, python3, bsdtar
# (libarchive), cabextract, curl, internet access, ~60 GB free disk. Takes 20-60 minutes.
# gcc is only needed when the prebuilt shims (*.so) are missing or outdated.
# Safe to re-run: finished steps are skipped, so it also repairs an install.
# Everything is logged to PREFIX/install-logs/.
#
# Steps:
#   1. 64-bit prefix; winetricks dotnet48 dotnetdesktop8 vcrun2022 vcrun2010
#      corefonts d3dcompiler_47 msxml6 win10, and dxvk when the GPU has a Vulkan
#      driver; Windows PowerShell 5.1; WPF software rendering; font aliases
#   2. copy this folder to PREFIX/launcher and build the Wine workaround shims
#   3. unpack the installer and check its Autodesk signature
#   4. run Autodesk's installer unattended with the workarounds (README.md),
#      retrying, and installing failed MSI packages with msiexec if needed
#   5. check the licensing service, put the mpr.dll fix next to Revit.exe, make sure
#      the bundled Wine's own RichEdit is the one loaded, add the desktop integration
#
# Licensing is left to Autodesk: Revit asks for an Autodesk sign-in (trial or
# subscription) on first start. Start it with PREFIX/launcher/revit.sh.

set -uo pipefail
HERE="$(cd "$(dirname "$(readlink -f "$0")")" && pwd -P)"

usage() { sed -n '2,/^$/{s/^# \{0,1\}//;p}' "$0"; exit "${1:-0}"; }

PREFIX="${WINEPREFIX:-$HOME/.autodesk}"
DESKTOP=1 VERIFY=1 REINSTALL=0 CLEAN=1 SRC="" SETUP_ARGS=()
while [ $# -gt 0 ]; do
    case "$1" in
        --prefix) [ $# -ge 2 ] || usage 2; PREFIX="$2"; shift 2 ;;
        --prefix=*) PREFIX="${1#*=}"; shift ;;
        --no-desktop) DESKTOP=0; shift ;;
        --no-verify) VERIFY=0; shift ;;
        --reinstall) REINSTALL=1; shift ;;
        --clean-cache) CLEAN=1; shift ;;
        --keep-cache) CLEAN=0; shift ;;
        -h|--help) usage 0 ;;
        --) shift; SETUP_ARGS=("$@"); break ;;
        -*) echo "install.sh: unknown option $1" >&2; usage 2 ;;
        *) [ -z "$SRC" ] || usage 2; SRC="$1"; shift ;;
    esac
done
if [ -n "$SRC" ]; then
    [ -e "$SRC" ] || { echo "install.sh: $SRC not found" >&2; exit 2; }
    SRC="$(readlink -f "$SRC")"
fi

mkdir -p "$PREFIX" && PREFIX="$(cd "$PREFIX" && pwd -P)" || exit 1
case "$PREFIX" in
    *[[:space:]:]*) echo "install.sh: the prefix path must not contain spaces or colons" \
                         "(they can't be expressed in LD_PRELOAD): $PREFIX" >&2; exit 2 ;;
esac
export WINEPREFIX="$PREFIX"
export WINEDEBUG="${WINEDEBUG:--all}"
unset WINEARCH WINEDLLOVERRIDES WINEPATH LD_PRELOAD

LOGDIR="$WINEPREFIX/install-logs"
mkdir -p "$LOGDIR"
LOG="$LOGDIR/install-$(date +%Y%m%d-%H%M%S).log"
say()  { printf '%s\n' "$*" | tee -a "$LOG"; }
step() { say ""; say "==> $*"; }
warn() { say "WARNING: $*"; }
die()  { say "ERROR: $*"; say "Full log: $LOG"; exit 1; }
run()  { printf '+ %s\n' "$*" >>"$LOG"; "$@" </dev/null >>"$LOG" 2>&1; }

# Unix <-> Windows paths for this prefix, without starting Wine.
winpath() {
    local p; p="$(readlink -f "$1")"
    case "$p" in
        "$WINEPREFIX/drive_c/"*) p="C:/${p#"$WINEPREFIX/drive_c/"}" ;;
        *) p="Z:$p" ;;
    esac
    printf '%s' "${p//\//\\}"
}
unixpath() {
    local p="$1"
    case "$p" in
        [Cc]:\\*) p="${p:3}"; printf '%s' "$WINEPREFIX/drive_c/${p//\\//}" ;;
        [Zz]:\\*) p="${p:2}"; printf '%s' "${p//\\//}" ;;
        *) return 1 ;;
    esac
}
# Runs a Wine program and prints its output. Wine's output goes to a file, not
# a pipe: a Wine session started by the command would keep a pipe open forever.
wine_output() {
    local t rc; t="$(mktemp)"
    "$@" </dev/null >"$t" 2>>"$LOG"; rc=$?
    tr -d '\r' <"$t"; rm -f "$t"
    return $rc
}
# PIDs of this prefix's processes whose command line matches the regex $1.
prefix_pids() {
    local p
    for p in $(pgrep -u "$(id -u)" -f "$1"); do
        # (2>/dev/null first: a process that has just exited must not print "No such process")
        tr '\0' '\n' 2>/dev/null <"/proc/$p/environ" | grep -qxF "WINEPREFIX=$WINEPREFIX" && echo "$p"
    done
}
# winetricks ends its work with "wineserver -w", which waits until every program of the prefix has exited.
# Once Autodesk's services are installed they start with each session and never exit, so adding a
# runtime to an installed prefix would wait forever. While winetricks runs, this ends a session in which
# only background services remain behind a waiting "wineserver -w".
end_sessions_winetricks_waits_on() {
    local background='\\(services|winedevice|plugplay|svchost|rpcss|explorer|conhost|lsass|sqlwriter)\.exe|Autodesk|FlexNet|Macrovision'
    local p busy
    while sleep 5; do
        [ -n "$(prefix_pids 'wineserver -w')" ] || continue
        busy=$(for p in $(prefix_pids '\.exe'); do tr '\0' ' ' 2>/dev/null <"/proc/$p/cmdline"; echo; done |
               grep -vcE "$background|^\$")
        [ "$busy" = 0 ] && wineserver -k
    done
}
# winetricks -q VERB..., with the watcher above.
run_winetricks() {
    local watcher status
    end_sessions_winetricks_waits_on & watcher=$!
    WINEDLLOVERRIDES="winemenubuilder.exe=d" run winetricks -q "$@"; status=$?
    kill "$watcher" 2>/dev/null; wait "$watcher" 2>/dev/null
    return $status
}
# Newest installed Revit folder (e.g. ".../Autodesk/Revit 2027").
revit_dir() {
    local d
    d="$(ls -d "$WINEPREFIX/drive_c/Program Files/Autodesk/Revit 20"*/ 2>/dev/null | sort | tail -1)"
    d="${d%/}"
    [ -f "$d/Revit.exe" ] && printf '%s' "$d"
}
human() { awk -v b="$1" 'BEGIN { split("B KB MB GB TB", u); i = 1; while (b >= 1024 && i < 5) { b /= 1024; i++ } printf "%.1f %s", b, u[i] }'; }

say "Revit for Wine installer, $(date)"
say "Prefix: $WINEPREFIX"
say "Log:    $LOG"
[ -n "$SRC" ] && say "Installer: $SRC"

# ------------------------------------------------------ bundled Wine --------
# The installer ships its own Wine (winebuild/build.sh: wine-staging plus this project's fixes), next
# to this folder (AppImage: ../wine, source tree: ../build/portable/wine-runtime or ../build/wine-runtime).
# It is copied into PREFIX/wine and put first in PATH, so wineboot, winetricks and Autodesk's installer
# run on it, and revit.sh uses it afterwards. It is required: the host's Wine lacks the fixes Revit needs.
bundled_wine=""
bundled_wine_problem="is missing (looked for ../wine, ../build/portable/wine-runtime and ../build/wine-runtime next to $HERE)"
for candidate in "$HERE/../wine" "$HERE/../build/portable/wine-runtime" "$HERE/../build/wine-runtime"; do
    [ -x "$candidate/bin/wine" ] || continue
    # It must start here: a system with an older C library than the build's cannot run it.
    if wine_start_output="$("$candidate/bin/wine" --version 2>&1)"; then
        bundled_wine="$(cd "$candidate" && pwd -P)"; break
    fi
    bundled_wine_problem="in $candidate does not start (${wine_start_output%%$'\n'*}): this system's C library is most likely older than the one it was built with (the portable build needs glibc 2.35 or newer)"
done
[ -n "$bundled_wine" ] ||
    die "the Wine that ships with this installer $bundled_wine_problem. The AppImage contains it; in the source tree build it with backend/portablebuild/build.sh, or with backend/winebuild/build.sh on a current distribution."
if [ "$bundled_wine" != "$WINEPREFIX/wine" ]; then
    if ! cmp -s "$bundled_wine/.revit-wine-build" "$WINEPREFIX/wine/.revit-wine-build" 2>/dev/null; then
        say "Copying the bundled Wine ($(cat "$bundled_wine/.revit-wine-build" 2>/dev/null)) to $WINEPREFIX/wine"
        # Ends this prefix's session before its Wine is replaced: -k signals the owner of the prefix's
        # server lock, whichever Wine's server that is (also the host's, from an older installer version).
        "$bundled_wine/bin/wineserver" -k 2>/dev/null
        rm -rf "$WINEPREFIX/wine.new" && cp -a "$bundled_wine" "$WINEPREFIX/wine.new" &&
            rm -rf "$WINEPREFIX/wine" && mv "$WINEPREFIX/wine.new" "$WINEPREFIX/wine" ||
            die "copying the bundled Wine to $WINEPREFIX/wine failed"
    fi
fi
# A changed Wine updates the prefix on its next start; that registers the 32-bit native mscoree.dll
# (.NET 4.8), whose shim then waits on a "This application could not be started" dialog unless
# OnlyUseLatestCLR is set for 32-bit programs. winetricks sets it only in the 64-bit view (its
# Wow6432Node path lacks "Microsoft\"); the registry settings below add it, this covers the update
# that the first Wine command of this run starts before they are imported.
export COMPlus_OnlyUseLatestCLR=1
export PATH="$WINEPREFIX/wine/bin:$PATH"
[ -f "$WINEPREFIX/wine/host-fallback.sh" ] && . "$WINEPREFIX/wine/host-fallback.sh"   # shipped gnutls if the host lacks it

# ---------------------------------------------------------------- checks ----
missing=()
for t in winetricks python3 bsdtar cabextract curl sha256sum pgrep cmp du stat tar; do
    command -v "$t" >/dev/null || missing+=("$t")
done
[ ${#missing[@]} -eq 0 ] ||
    die "missing programs: ${missing[*]} (e.g. Arch: pacman -S winetricks python libarchive cabextract curl; Debian/Ubuntu: apt install winetricks libarchive-tools cabextract curl python3)"
say "Wine: $(wine --version 2>/dev/null)"
python3 -c 'import sys; sys.exit(sys.version_info < (3, 6))' || die "python3 >= 3.6 needed"

free_kb="$(df -Pk "$WINEPREFIX" | awk 'NR == 2 { print $4 }')"
[ "${free_kb:-0}" -ge $((60 * 1024 * 1024)) ] ||
    warn "only $(human $((free_kb * 1024))) free on $WINEPREFIX; a full install needs about 60 GB (50 GB prefix, of which 27 GB are caches)"

if [ -n "$(prefix_pids '(^|\\)Revit\.exe')" ]; then
    die "Revit is running in this prefix; close it and run install.sh again"
fi
# Every step starts its own Wine session (some need the shims loaded into it).
wineserver -k 2>/dev/null

# ------------------------------------------------------ 1. Wine prefix ------
step "1/5 Wine prefix and runtimes"
if [ ! -f "$WINEPREFIX/system.reg" ]; then
    say "Creating a 64-bit prefix"
    # No Wine Mono/Gecko (.NET Framework comes from winetricks; Revit brings
    # WebView2), no winemenubuilder (see the registry settings below).
    WINEARCH=win64 WINEDLLOVERRIDES="mscoree,mshtml=;winemenubuilder.exe=d" run wineboot -i ||
        die "wineboot failed"
    run wineserver -w
fi
grep -q '^#arch=win64' "$WINEPREFIX/system.reg" || die "$WINEPREFIX is not a 64-bit Wine prefix"

WUSER="$(id -un)"
[ -d "$WINEPREFIX/drive_c/users/$WUSER" ] ||
    WUSER="$(ls "$WINEPREFIX/drive_c/users" | grep -vxE 'Public|crossover' | head -1)"
LOCALAPPDATA="$WINEPREFIX/drive_c/users/$WUSER/AppData/Local"
[ -d "$LOCALAPPDATA" ] || die "no user profile found in $WINEPREFIX/drive_c/users"

# Registry settings (see README.md):
#  - winemenubuilder off: Wine would otherwise add Linux menu entries and MIME
#    associations for every Windows program and file type Revit registers.
#  - WPF in software: Revit's WPF UI renders black/garbled with Wine's D3D9.
#  - Font aliases: Revit's ribbon creates FontFamily("Microsoft Sans Serif")
#    and doesn't load without it; Segoe UI is its UI font. Wine's Tahoma is the
#    usual metric-compatible stand-in.
#  - WebView2 keeps Wine's own Direct3D when DXVK is installed (below): DXVK has
#    no CreateSwapChainForComposition, so the Project Browser, Autodesk Assistant
#    and licensing pages would stay blank.
#  - OnlyUseLatestCLR for 32-bit programs, as winetricks sets it for 64-bit ones:
#    Wine's prefix update otherwise hangs on a .NET dialog (see bundled Wine above).
cat >"$WINEPREFIX/drive_c/windows/temp/revit-wine.reg" <<'EOF'
REGEDIT4

[HKEY_LOCAL_MACHINE\Software\Wow6432Node\Microsoft\.NETFramework]
"OnlyUseLatestCLR"=dword:00000001

[HKEY_CURRENT_USER\Software\Wine\DllOverrides]
"winemenubuilder.exe"=""

[HKEY_CURRENT_USER\Software\Microsoft\Avalon.Graphics]
"DisableHWAcceleration"=dword:00000001

[HKEY_CURRENT_USER\Software\Wine\Fonts\Replacements]
"Microsoft Sans Serif"="Tahoma"
"Segoe UI"="Tahoma"
"Segoe UI Semibold"="Tahoma"
"Segoe UI Light"="Tahoma"

[HKEY_CURRENT_USER\Software\Wine\AppDefaults\msedgewebview2.exe\DllOverrides]
"dxgi"="builtin"
"d3d11"="builtin"
"d3d10core"="builtin"
"d3d9"="builtin"
EOF
# Every new Wine session starts `winemenubuilder -a -r`, which would register
# Wine's default associations (.chm, .reg, .vbs, ...) on the Linux desktop; the
# session that imports the setting above still needs the override.
WINEDLLOVERRIDES="winemenubuilder.exe=d" run wine regedit /S 'C:\windows\temp\revit-wine.reg' ||
    die "importing registry settings failed"
rm -f "$WINEPREFIX/drive_c/windows/temp/revit-wine.reg"

# Revit 2025+ runs on .NET 8 (WPF), besides the .NET Framework 4.8 parts.
VERBS=(dotnet48 dotnetdesktop8 vcrun2022 vcrun2010 corefonts d3dcompiler_47 msxml6)

# DXVK (Direct3D 11 on Vulkan) draws Revit's views and 3D; with Wine's own
# Direct3D (on OpenGL) every view stays white. It needs a Vulkan driver for the
# GPU, so each GPU's PCI vendor is compared with the installed Vulkan drivers.
vulkan_driver_for_gpu() {
    local vendor driver_pattern
    for vendor in $(cat /sys/class/drm/card*/device/vendor 2>/dev/null | sort -u); do
        case "$vendor" in
            0x1002) driver_pattern='radeon_icd|amd_icd' ;;
            0x8086) driver_pattern='intel_icd|intel_hasvk_icd' ;;
            0x10de) driver_pattern='nvidia_icd|nouveau_icd' ;;
            *) continue ;;
        esac
        # (ls fails when one of the folders is missing; under pipefail that must not hide a match)
        { ls /usr/share/vulkan/icd.d /etc/vulkan/icd.d 2>/dev/null || true; } | grep -qE "$driver_pattern" && return 0
    done
    return 1
}
if vulkan_driver_for_gpu; then
    VERBS+=(dxvk)
else
    warn "no Vulkan driver for this computer's GPU: Revit's views will stay white (install vulkan-radeon, vulkan-intel or nvidia-utils, then run install.sh again)"
fi
todo=()
for v in "${VERBS[@]}"; do
    grep -qx "$v" "$WINEPREFIX/winetricks.log" 2>/dev/null || todo+=("$v")
done
if [ ${#todo[@]} -gt 0 ]; then
    say "winetricks ${todo[*]} (downloads from Microsoft; .NET 4.8 takes ~10 minutes)"
    run_winetricks "${todo[@]}" ||
        die "winetricks failed; fix the cause shown in the log and run install.sh again"
fi
# dotnet48 switches the prefix to older Windows versions while installing.
if [ ${#todo[@]} -gt 0 ] || [ "$(tail -1 "$WINEPREFIX/winetricks.log")" != win10 ]; then
    run_winetricks win10 || die "winetricks win10 failed"
fi
run wineserver -k

# Windows PowerShell 5.1. Autodesk's packages run post-install programs that host
# PowerShell (Revit_DictionaryPermissions.exe: System.Management.Automation 3.0.0.0);
# without it they crash and ODIS rolls the whole bundle back. The assemblies come from
# Microsoft's WMF 5.1 package (delta-compressed: rebuilt by tools/wmfextract.cs with
# Microsoft's msdelta.dll, each file checked against the package's SHA-256 index) and go
# where Windows keeps them: GAC, PSHOME, registry.
PS_MARKER="$WINEPREFIX/.powershell51-installed"
if [ ! -f "$PS_MARKER" ]; then
    say "Windows PowerShell 5.1 (Microsoft WMF 5.1, 65 MB download)"
    ps_cache="${XDG_CACHE_HOME:-$HOME/.cache}/revit-wine-installer/wmf51"
    ps_zip="$ps_cache/Win7AndW2K8R2-KB3191566-x64.zip"
    ps_sha=f383c34aa65332662a17d95409a2ddedadceda74427e35d05024cd0a6a2fa647
    ps_ok() { [ "$(sha256sum "$ps_zip" 2>/dev/null | cut -d' ' -f1)" = "$ps_sha" ]; }
    mkdir -p "$ps_cache"
    ps_ok || run curl -fsSL -o "$ps_zip" 'https://go.microsoft.com/fwlink/?linkid=839523' ||
        die "downloading WMF 5.1 from Microsoft failed"
    ps_ok || die "$ps_zip does not have the expected SHA-256 (damaged download?); delete it and run again"
    # msdelta.dll decodes those deltas (Wine's ApplyDeltaB is unimplemented, and every later
    # Microsoft package ships msdelta.dll itself as a delta). Windows 7 SP1 x64 has it as a full
    # file: its servicing stack is a separate 10.7 MB cabinet at a fixed offset in the 903 MB
    # package, so one HTTP range request fetches just that cabinet. SHA-256 pinned.
    ms_dll="$ps_cache/msdelta.dll"
    ms_sha=9b57d563ad6535adf6a83da33b3391bb80ac3266f5663077cff0cee43700ef47
    ms_ok() { [ "$(sha256sum "$ms_dll" 2>/dev/null | cut -d' ' -f1)" = "$ms_sha" ]; }
    if ! ms_ok; then
        say "msdelta.dll (servicing-stack cabinet of Windows 7 SP1 x64, 10.7 MB download)"
        rm -rf "$ps_cache/servicingstack"; mkdir -p "$ps_cache/servicingstack"
        run curl -fsSL --max-filesize 11000000 -r 936335110-947056143 -o "$ps_cache/servicingstack/stack.cab" \
            'https://catalog.s.download.windowsupdate.com/msdownload/update/software/svpk/2011/02/windows6.1-kb976932-x64_74865ef2562006e51d7f9333b4a8d45b7a749dab.exe' &&
            run cabextract -q -d "$ps_cache/servicingstack" -F 'amd64_microsoft-windows-servicingstack_*/msdelta.dll' \
                "$ps_cache/servicingstack/stack.cab" &&
            mv "$ps_cache"/servicingstack/amd64_*/msdelta.dll "$ms_dll"
        rm -rf "$ps_cache/servicingstack"
        ms_ok || die "fetching msdelta.dll from Microsoft's Windows 7 SP1 package failed (see the log)"
    fi
    WIN="$WINEPREFIX/drive_c/windows"
    ps_tmp="$WIN/temp/wmf51"
    rm -rf "$ps_tmp"; mkdir -p "$ps_tmp/cab" "$ps_tmp/msu" "$ps_tmp/out"
    run bsdtar -xf "$ps_zip" -C "$ps_tmp" Win7AndW2K8R2-KB3191566-x64.msu &&
        run cabextract -q -d "$ps_tmp/msu" -F 'Windows6.1-KB3191566-x64.cab' "$ps_tmp/Win7AndW2K8R2-KB3191566-x64.msu" &&
        run cabextract -q -d "$ps_tmp/cab" "$ps_tmp/msu/Windows6.1-KB3191566-x64.cab" ||
        die "unpacking WMF 5.1 failed"
    cp "$HERE/tools/wmfextract.cs" "$ms_dll" "$ps_tmp/" &&
        run wine 'C:\windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe' /nologo \
            /out:'C:\windows\temp\wmf51\wmfextract.exe' 'C:\windows\temp\wmf51\wmfextract.cs' ||
        die "compiling tools/wmfextract.cs failed"
    WINEDLLOVERRIDES="msdelta=n" run wine 'C:\windows\temp\wmf51\wmfextract.exe' 'C:\windows\temp\wmf51\cab' 'C:\windows\temp\wmf51\out' \
        '^(msil_(system\.management\.automation|microsoft\.powershell\.(commands\.(utility|management)|security|consolehost)|microsoft\.powershel\.\.ommands\.diagnostics|microsoft\.management\.infrastructure|microsoft\.wsman\.(management|runtime))|amd64_microsoft-windows-powershell|amd64_microsoft\.windows\.powershell\.v3\.common)_31bf3856ad364e35_[0-9.]+_none_' ||
        die "rebuilding the PowerShell files from WMF 5.1 failed"
    for a in System.Management.Automation:3.0.0.0 Microsoft.PowerShell.Commands.Utility:3.0.0.0 \
             Microsoft.PowerShell.Commands.Management:3.0.0.0 Microsoft.PowerShell.Security:3.0.0.0 \
             Microsoft.PowerShell.ConsoleHost:3.0.0.0 Microsoft.PowerShell.Commands.Diagnostics:3.0.0.0 \
             Microsoft.WSMan.Management:3.0.0.0 Microsoft.WSMan.Runtime:3.0.0.0 \
             Microsoft.Management.Infrastructure:1.0.0.0; do
        name="${a%%:*}"; lower="$(printf '%s' "$name" | tr 'A-Z' 'a-z')"
        src="$(ls "$ps_tmp/out"/msil_*/"$lower".dll 2>/dev/null | head -1)"
        [ -f "$src" ] || die "WMF 5.1 has no $name.dll"
        gac="$WIN/Microsoft.NET/assembly/GAC_MSIL/$name/v4.0_${a##*:}__31bf3856ad364e35"
        mkdir -p "$gac" && cp "$src" "$gac/$name.dll" || die "installing $name.dll failed"
    done
    PSHOME_DIR="$WIN/system32/WindowsPowerShell/v1.0"
    mkdir -p "$PSHOME_DIR" &&
        cp "$ps_tmp/out"/amd64_microsoft-windows-powershell_31bf*/*.ps1xml \
           "$ps_tmp/out"/amd64_microsoft.windows.powershell.v3.common_31bf*/*.ps1xml "$PSHOME_DIR/" ||
        die "installing the PowerShell type files failed"
    for m in "$ps_tmp/out"/amd64_microsoft.windows.powershell.v3.common_31bf*/*.psd1; do
        n="$(basename "$m" .psd1)"
        mkdir -p "$PSHOME_DIR/Modules/$n" && cp "$m" "$PSHOME_DIR/Modules/$n/" || die "installing module $n failed"
    done
    cat >"$WIN/temp/powershell51.reg" <<'EOF'
REGEDIT4

[HKEY_LOCAL_MACHINE\Software\Microsoft\PowerShell\1\PowerShellEngine]
"ApplicationBase"="C:\\windows\\system32\\WindowsPowerShell\\v1.0"
"PowerShellVersion"="2.0"
"PSCompatibleVersion"="1.0, 2.0"
"RuntimeVersion"="v2.0.50727"

[HKEY_LOCAL_MACHINE\Software\Microsoft\PowerShell\1\ShellIds]
"Path"="C:\\windows\\system32\\WindowsPowerShell\\v1.0\\powershell.exe"

[HKEY_LOCAL_MACHINE\Software\Microsoft\PowerShell\3\PowerShellEngine]
"ApplicationBase"="C:\\windows\\system32\\WindowsPowerShell\\v1.0"
"ConsoleHostAssemblyName"="Microsoft.PowerShell.ConsoleHost, Version=3.0.0.0, Culture=neutral, PublicKeyToken=31bf3856ad364e35, ProcessorArchitecture=msil"
"PowerShellVersion"="5.1.14409.1005"
"PSCompatibleVersion"="1.0, 2.0, 3.0, 4.0, 5.0, 5.1"
"RuntimeVersion"="v4.0.30319"
EOF
    WINEDLLOVERRIDES="winemenubuilder.exe=d" run wine regedit /S 'C:\windows\temp\powershell51.reg' ||
        die "importing the PowerShell registry settings failed"
    run wineserver -k
    rm -rf "$ps_tmp" "$WIN/temp/powershell51.reg"
    date -I >"$PS_MARKER"
fi
say "OK"

# --------------------------------------------- 2. launcher and shims --------
step "2/5 Launcher and Wine workaround shims"
L="$WINEPREFIX/launcher"
if [ "$HERE" != "$(readlink -f "$L" 2>/dev/null)" ]; then
    mkdir -p "$L"
    tar -C "$HERE" --exclude=.git --exclude='*.o' --exclude='*.exe' -cf - . |
        tar -C "$L" -xf - || die "copying the launcher to $L failed"
    say "Copied $HERE to $L"
fi
# A download or a checkout without file modes loses the executable bits; the
# desktop entries run revit.sh and urlhandler.sh directly (a sign-in link handed
# to a non-executable urlhandler.sh is silently dropped).
chmod +x "$L/revit.sh" "$L/urlhandler.sh" "$L/install.sh" "$L/appkeyfix/build.sh" ||
    die "making the launcher scripts in $L executable failed"
# The shims ship prebuilt; gcc rebuilds them only when a .c is newer or a .so is missing.
for s in installshim gosvcfix; do
    if [ ! "$L/$s.so" -nt "$L/$s.c" ]; then
        if command -v gcc >/dev/null; then
            run gcc -O2 -shared -fPIC -o "$L/$s.so" "$L/$s.c" -ldl || die "building $s.so failed"
        elif [ ! -f "$L/$s.so" ]; then
            die "$L/$s.so is missing and gcc is not installed to build it"
        fi
    fi
done
[ "$(head -c2 "$L/appkeyfix/mpr.dll" 2>/dev/null)" = MZ ] ||
    die "$L/appkeyfix/mpr.dll is missing (rebuild it with appkeyfix/build.sh)"
rm -f "$L/wineserver"   # the patched server copy of installer versions that ran on the host's Wine
say "OK"

# --------------------------------------------- 3. installer -----------------
step "3/5 Installer"
INST=""
[ -n "$SRC" ] || say "No installer given"
if [ -n "$SRC" ]; then
    if [ -d "$SRC" ]; then
        unpacked="$SRC"
    else
        name="$(basename "$SRC")"; name="${name%.*}"
        unpacked="$WINEPREFIX/installers/$name"
        if [ ! -f "$unpacked/.unpacked" ] || [ "$SRC" -nt "$unpacked/.unpacked" ]; then
            say "Unpacking $(basename "$SRC")"
            rm -rf "$unpacked"; mkdir -p "$unpacked"
            # Autodesk's installers are 7-Zip self-extractors; libarchive reads them.
            run bsdtar -xf "$SRC" -C "$unpacked" ||
                die "couldn't unpack $SRC; unpack it yourself (e.g. 7z x) and pass the folder"
            touch "$unpacked/.unpacked"
        fi
    fi
    for depth in 1 2 3; do
        s="$(find "$unpacked" -mindepth $depth -maxdepth $depth -name Setup.exe -print -quit 2>/dev/null)"
        [ -n "$s" ] && { INST="$(dirname "$s")"; break; }
    done
    [ -n "$INST" ] || die "no Setup.exe found in $SRC"
    [ -d "$INST/ODIS" ] ||
        die "$INST has no ODIS folder; only Autodesk's ODIS installers (Revit 2022 and later) are supported"
    say "Setup: $INST/Setup.exe"

    if [ $VERIFY = 1 ]; then
        # The signature of the downloaded .exe covers its whole payload; for an
        # unpacked folder only Setup.exe can be checked (ODIS checks every package).
        if [ -d "$SRC" ]; then target="$INST/Setup.exe"; else target="$SRC"; fi
        csc='C:\windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'
        run wine "$csc" /nologo /out:'C:\windows\temp\verifytrust.exe' "$(winpath "$L/tools/verifytrust.cs")" ||
            die "compiling tools/verifytrust.cs failed (use --no-verify to skip the signature check)"
        out="$(wine_output wine 'C:\windows\temp\verifytrust.exe' "$(winpath "$target")" | tail -1)"
        run wineserver -k
        code="${out%%$'\t'*}" signer="${out#*$'\t'}"
        printf 'signature: %s\n' "$out" >>"$LOG"
        case "$signer" in
            *'O="Autodesk, Inc."'*|*'O=Autodesk, Inc.'*) ;;
            *) die "$(basename "$target") is not signed by Autodesk (signer: '${signer:-none}', result $code); use --no-verify to install anyway" ;;
        esac
        case "$code" in
            0x00000000) say "Signed by Autodesk, Inc.: signature valid" ;;
            # Wine ignores RFC 3161 timestamps, so an old installer looks expired.
            0x800B0101) say "Signed by Autodesk, Inc.: signature intact, certificate expired since (normal for older downloads)" ;;
            *) die "$(basename "$target"): Autodesk signature check failed ($code: modified or damaged file?); use --no-verify to install anyway" ;;
        esac
    fi
fi

# --------------------------------------------- 4. Autodesk installer --------
step "4/5 Autodesk installer"
ODISLOGDIR="$LOCALAPPDATA/Autodesk/ODIS"
ILOG="$ODISLOGDIR/Install.log"
SUMMARY="$ODISLOGDIR/Summary.log"
ODIS_TMP="$LOCALAPPDATA/Temp/odis_download_dest"
ODIS_SETUP="$WINEPREFIX/drive_c/Program Files/Autodesk/AdODIS/V1/Setup"
PROGFILES="$WINEPREFIX/drive_c/Program Files"

# Wine's RegLoadAppKeyW is a stub; appkeyfix/mpr.dll, a proxy DLL put next to
# ODIS's install_manager.exe, patches in a working one (appkeyfix/appkeyfix.c).
# ODIS re-extracts its Setup folder while running, so it is put back every second.
place_proxy() {
    local d
    for d in "$ODIS_TMP"/*/Setup "$ODIS_SETUP"; do
        [ -f "$d/install_manager.exe" ] && ! cmp -s "$L/appkeyfix/mpr.dll" "$d/mpr.dll" &&
            cp "$L/appkeyfix/mpr.dll" "$d/mpr.dll"
    done
}
# ...and removed afterwards: ODIS's services (AdskAccessServiceHost, ...) run
# from that folder too and must not load it.
remove_proxy() {
    local d
    for d in "$ODIS_TMP"/*/Setup "$ODIS_SETUP"; do rm -f "$d/mpr.dll"; done
}

# One run of Setup.exe, in a subshell so its environment and the proxy keeper
# don't outlive it. Returns 0 when ODIS finished (successfully or not; the
# caller reads the log), 3 when it stalled, 4 when it stopped unexpectedly.
odis_attempt() (
    # Setup.exe finds its bootstrap DLLs through a .config privatePath, which
    # Wine ignores.
    odis_w="$(winpath "$INST/ODIS")"
    export WINEPATH="$odis_w\\odis.bs.win;$odis_w\\odis.bs.wx"
    # installshim.so: install_manager.exe checks each .adix package as of the
    # package's own signing time (adixtime.py reads its RFC 3161 timestamp), as
    # Windows does for timestamped signatures; and wineserver gets the packages'
    # binary registry hives converted to its text format (regf2wine.py).
    # TIMESHIFT_DATE=YYYY-MM-DD moves install_manager.exe's clock instead.
    export TIMESHIFT_ONLY="install_manager.exe" TIMESHIFT_AUTO="$L/adixtime.py" TIMESHIFT_OFFSET=0
    [ -n "${TIMESHIFT_DATE:-}" ] &&
        TIMESHIFT_OFFSET=$(( $(date -d "$TIMESHIFT_DATE" +%s) - $(date +%s) ))
    export REGF_CONVERTER="$L/regf2wine.py"
    REGF_TMPDIR="$(mktemp -d)"; export REGF_TMPDIR
    # gosvcfix.so: Autodesk's licensing and CER services are Go programs that
    # don't recognise Wine's services.exe as the service manager (gosvcfix.c).
    export LD_PRELOAD="$L/installshim.so $L/gosvcfix.so"
    export WINEDLLOVERRIDES="mpr=n,b;winemenubuilder.exe=d"

    place_proxy
    ( while sleep 1; do place_proxy; done ) & keeper=$!
    trap 'kill $keeper 2>/dev/null; wait $keeper 2>/dev/null; remove_proxy; rm -rf "$REGF_TMPDIR"' EXIT
    trap 'wineserver -k; exit 130' INT TERM HUP

    wineserver -k 2>/dev/null   # the shims must be loaded into wineserver too
    [ -f "$SUMMARY" ] && mv -f "$SUMMARY" "$ODISLOGDIR/Summary.previous.log"
    # byte offset and start time: odislog.py follows the attempt across ODIS's log rotation
    off="$(stat -c %s "$ILOG" 2>/dev/null || echo 0):$(date +%s)"
    echo "$off" >"$OFFSET_FILE"
    printf '+ %s\n' "wine Setup.exe --silent ${SETUP_ARGS[*]}" >>"$LOG"
    (cd "$INST" && exec wine Setup.exe --silent "${SETUP_ARGS[@]}") </dev/null >>"$LOG" 2>&1 &

    # Disk space really used (download files are preallocated): downloads go
    # to C:\Autodesk\WI and the Temp folder, installed files to Program Files.
    used() { du -sk "$@" 2>/dev/null | awk '{ s += $1 } END { print s * 1024 }'; }
    downloads=("$ODIS_TMP" "$WINEPREFIX/drive_c/Autodesk")
    t0=$(date +%s) last_progress=$t0 last_report=$t0 idle=0
    dl0=$(used "${downloads[@]}") pf0=$(used "$PROGFILES")
    sig="$(stat -c %s "$ILOG" 2>/dev/null) $dl0 $pf0"
    while sleep 10; do
        now=$(date +%s)
        st="$(python3 -I "$L/odislog.py" state "$ILOG" "$off")"
        if [ "$st" = exited ] || { [ "$st" = complete ] && [ -z "$(prefix_pids '(^|\\)install_manager\.exe')" ]; }; then
            sleep 10   # let ODIS write its summary
            break
        fi
        if [ $((now - last_report)) -ge 60 ]; then
            dl=$(used "${downloads[@]}") pf=$(used "$PROGFILES")
            new="$(stat -c %s "$ILOG" 2>/dev/null) $dl $pf"
            [ "$new" != "$sig" ] && { sig="$new"; last_progress=$now; }
            say "  $(( (now - t0) / 60 )) min: $(human $(( dl - dl0 ))) downloaded, $(human $(( pf - pf0 ))) installed"
            last_report=$now
        fi
        if [ $((now - last_progress)) -ge 1800 ]; then
            say "  no progress for 30 minutes; stopping this attempt"
            wineserver -k; exit 3
        fi
        # Wine quirk: the AdODIS helper that ODIS starts to roll back an update bundle
        # deadlocks at startup (zero CPU, every thread waiting) and ODIS waits for it
        # forever. A helper that has not used any CPU after two minutes is killed.
        for p in $(prefix_pids 'AdODIS\\V1\\Installer\.exe --manifest'); do
            cpu=$(awk '{ print $14 + $15 }' "/proc/$p/stat" 2>/dev/null)
            age=$(ps -o etimes= -p "$p" 2>/dev/null | tr -d ' ')
            # (a healthy helper burns far more than 1 s of CPU in two minutes; a deadlocked one ~0.2 s)
            if [ "${cpu:-999}" -lt 100 ] && [ "${age:-0}" -ge 120 ]; then
                say "  killing a deadlocked ODIS helper (pid $p, ${cpu} CPU ticks in $age s)"
                kill "$p" 2>/dev/null
            fi
        done
        if [ -z "$(prefix_pids '(^|\\)(Setup|Installer|install_manager)\.exe')" ]; then
            idle=$((idle + 1))
            if [ $idle -ge 18 ]; then
                say "  Autodesk's installer stopped without finishing"
                wineserver -k; exit 4
            fi
        else
            idle=0
        fi
    done
    # ODIS leaves its agent and services running; end the session.
    wineserver -k
    exit 0
)


OFFSET_FILE="$(mktemp)"
trap 'remove_proxy 2>/dev/null; rm -f "$OFFSET_FILE"' EXIT

# Written after a fully successful run of Autodesk's installer.
MARKER="$WINEPREFIX/.revit-installed"

if [ -f "$MARKER" ] && [ -n "$(revit_dir)" ] && [ $REINSTALL = 0 ]; then
    say "$(basename "$(revit_dir)") is already installed (use --reinstall to run Autodesk's installer again)"
elif [ -z "$INST" ]; then
    die "no Revit installed in $WINEPREFIX yet: pass the installer (install.sh --help)"
else
    say "Downloading and installing; this takes 20-60 minutes. Progress every minute."
    ok=0
    for attempt in 1 2 3; do
        [ $attempt -gt 1 ] && say "Attempt $attempt of 3"
        odis_attempt; rc=$?
        [ $rc -eq 130 ] && die "interrupted"
        off="$(cat "$OFFSET_FILE")"
        failed="$(python3 -I "$L/odislog.py" failures "$ILOG" "${off:-0}")"
        st="$(python3 -I "$L/odislog.py" state "$ILOG" "${off:-0}")"
        if [ $rc -eq 0 ] && [ "$st" != running ] && [ -z "$failed" ] && [ -n "$(revit_dir)" ] &&
           ! grep -aq 'Installation Failure' "$SUMMARY" 2>/dev/null; then
            ok=1; break
        fi
        [ -n "$failed" ] || say "  the install did not complete (state: $st, exit $rc)"
        # Packages that failed in ODIS: retry MSIs directly with msiexec and the
        # same properties (with gosvcfix.so, e.g. for the CER service), then let
        # Setup.exe check everything again.
        while IFS=$'\t' read -r -a f; do
            [ ${#f[@]} -ge 3 ] || continue
            say "  failed: ${f[0]} (error ${f[1]})"
            [ "${f[2]}" != - ] || continue
            msi="$(unixpath "${f[2]}")" || continue
            [ -f "$msi" ] || { say "  (${f[2]} is gone)"; continue; }
            # Wine's msiexec wraps an argument containing spaces in quotes, which Wine's
            # MSI parser rejects (1639): pass such path values as 8.3 short names instead.
            props=()
            for prop in "${f[@]:3}"; do
                case "$prop" in
                    *=*[[:space:]]*) short="$(winepath -s "${prop#*=}" 2>/dev/null | tr -d '\r')"
                                     [ -n "$short" ] && prop="${prop%%=*}=$short" ;;
                esac
                props+=("$prop")
            done
            say "  installing $(basename "$msi") with msiexec"
            LD_PRELOAD="$L/gosvcfix.so" run wine msiexec /i "${f[2]}" /qn \
                /l*v "C:\\windows\\temp\\$(basename "$msi" .msi).msi.log" "${props[@]}"
            mrc=$?
            run wineserver -k
            case $mrc in 0|3010) say "  OK" ;; *) say "  msiexec returned $mrc (log: C:\\windows\\temp\\$(basename "$msi" .msi).msi.log)" ;; esac
        done <<<"$failed"
    done
    if [ $ok = 0 ]; then
        [ -f "$SUMMARY" ] && grep -a -A12 'Installation Failure' "$SUMMARY" | tee -a "$LOG"
        die "Autodesk's installer did not succeed after 3 attempts. Its logs: $ODISLOGDIR (Install.log, Summary.log)"
    fi
    say "$(grep -ac '^Install State: INSTALLED' "$SUMMARY") packages installed"
    printf '%s installed %s from %s\n' "$(basename "$(revit_dir)")" "$(date -I)" "$SRC" >"$MARKER"
fi

# --------------------------------------------- 5. finish --------------------
step "5/5 Checks and desktop integration"
remove_proxy
REVIT="$(revit_dir)"
PRODUCT="$(basename "$REVIT")"
# The same proxy mpr.dll fixes Wine's MapUrlToZone for WPF res:/// URIs when the
# program imports MPR.dll (revit.sh keeps it up to date as well); harmless otherwise.
cp "$L/appkeyfix/mpr.dll" "$REVIT/mpr.dll" || die "copying mpr.dll to $REVIT failed"

# Revit's TextEngine.dll lays out text notes and tags through RichEdit's text
# object model, which Wine only stubs (ITextRange::Move by paragraph, default tab
# stop, ITextPara, ...): opening a project crashed with 0xC0000005 in TextEngine.dll.
# The bundled Wine has the fixes built in (richeditfix/*.patch), so its own RichEdit is used. Installer
# versions that ran on the host's Wine left native copies in system32, which Wine prefers even without
# an override, and set overrides: the runtime's own files (they carry Wine's builtin marker, so Wine
# loads its builtin RichEdit again) replace the copies, and the overrides are removed.
SYSTEM32="$WINEPREFIX/drive_c/windows/system32"
for dll in riched20 msftedit; do
    cp "$WINEPREFIX/wine/lib/wine/x86_64-windows/$dll.dll" "$SYSTEM32/$dll.dll.new" &&
        mv -f "$SYSTEM32/$dll.dll.new" "$SYSTEM32/$dll.dll" ||
        die "restoring Wine's own $dll.dll in $SYSTEM32 failed"
done
printf 'REGEDIT4\n\n[HKEY_CURRENT_USER\\Software\\Wine\\DllOverrides]\n"riched20"=-\n"msftedit"=-\n' \
    >"$WINEPREFIX/drive_c/windows/temp/richeditfix.reg"
WINEDLLOVERRIDES="winemenubuilder.exe=d" run wine regedit /S 'C:\windows\temp\richeditfix.reg' ||
    die "removing the RichEdit DLL overrides failed"
rm -f "$WINEPREFIX/drive_c/windows/temp/richeditfix.reg"
say "RichEdit: using the bundled Wine's patched riched20.dll and msftedit.dll"

# Revit smooths lines and edges (multisampling, which works through DXVK) only in views that ask for it,
# unless "Smooth lines with anti-aliasing" is set to "Use for all views" (Revit.ini [Graphics]
# Antialiasing=1, AntialiasingOptions=0). Set in Revit's template for new users and in existing users'
# files, only where the keys are missing, so a choice made in Revit's Options stays.
for revit_ini in "$WINEPREFIX/drive_c/ProgramData/Autodesk/RVT ${PRODUCT##* }/UserDataCache/Revit.ini" \
        "$WINEPREFIX/drive_c/users/"*"/AppData/Roaming/Autodesk/Revit/Autodesk $PRODUCT/Revit.ini"; do
    [ -f "$revit_ini" ] || continue
    python3 -I "$L/tools/revitini.py" "$revit_ini" Graphics Antialiasing=1 AntialiasingOptions=0 >>"$LOG" ||
        warn "could not turn on smooth lines in $revit_ini"
done

# The licensing service must run, or Revit can't start licensed. It is a Go program and only starts in a
# session whose services.exe has gosvcfix loaded, so the session the steps above used is ended first.
wineserver -k 2>/dev/null
export LD_PRELOAD="$L/gosvcfix.so"
lic=""
for _ in $(seq 12); do
    lic="$(wine_output wine sc query AdskLicensingService)"
    case "$lic" in *RUNNING*|*1060*) break ;; esac
    sleep 5
done
case "$lic" in
    *RUNNING*) say "Autodesk licensing service: running" ;;
    *1060*) warn "Autodesk licensing service is not installed; Revit will not be able to license itself" ;;
    *) warn "Autodesk licensing service is not running: $(printf '%s' "$lic" | grep STATE)" ;;
esac
ls -d "$PROGFILES/Autodesk/AdskIdentityManager/"[0-9]* >/dev/null 2>&1 ||
    warn "Autodesk Identity Manager (sign-in) is missing"
wineserver -k
unset LD_PRELOAD

if [ $DESKTOP = 1 ]; then
    apps="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
    mkdir -p "$apps"
    # ~/.autodesk -> revit.desktop, ~/.autodesk-test -> revit-autodesk-test.desktop
    id="$(basename "$WINEPREFIX" | sed 's/^\.*//; s/[^A-Za-z0-9_-]/-/g')"
    [ "$id" = autodesk ] && id=revit
    case "$id" in revit*) ;; *) id="revit-$id" ;; esac
    icon="$(python3 -I "$L/tools/peicon.py" "$REVIT/Revit.exe" "$L/icon" 2>>"$LOG")" || icon=wine
    title="$PRODUCT"; [ "$id" = revit ] || title="$PRODUCT ($id)"
    cat >"$apps/$id.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=$title
GenericName=BIM
Comment=$PRODUCT in the Wine prefix $WINEPREFIX
Exec=$L/revit.sh %f
Icon=$icon
Terminal=false
Categories=Graphics;Engineering;
StartupWMClass=revit.exe
MimeType=application/x-autodesk-revit;application/x-autodesk-revit-family;
EOF
    # Autodesk sign-in finishes in the Linux browser, which hands the result
    # back through adskidmgr:// links; urlhandler.sh passes them into Wine.
    cat >"$apps/$id-signin.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Autodesk Sign-in ($title)
Comment=Passes Autodesk sign-in links to $PRODUCT in the Wine prefix $WINEPREFIX
Exec=$L/urlhandler.sh %u
MimeType=x-scheme-handler/adskidmgr;x-scheme-handler/adsk.idmgr;
NoDisplay=true
Terminal=false
EOF
    # Menu entries and file/URL associations that Wine's winemenubuilder made
    # for this prefix before step 1 turned it off: they start Revit and
    # Autodesk's tools with plain `wine`, without the workarounds.
    n=0
    while IFS= read -r -d '' f; do
        if grep -qF -e "\"WINEPREFIX=$WINEPREFIX\"" -e "WINEPREFIX=\"$WINEPREFIX\"" "$f"; then
            printf 'removing %s\n' "$f" >>"$LOG"; rm -f "$f"; n=$((n + 1))
        fi
    done < <(find "$apps" \( -path "$apps/wine/*" -o -name 'wine-extension-*' -o -name 'wine-protocol-*' \) \
                  -name '*.desktop' -print0 2>/dev/null)
    [ -d "$apps/wine" ] && find "$apps/wine" -mindepth 1 -type d -empty -delete 2>/dev/null
    [ $n -gt 0 ] && say "Removed $n menu entries/associations Wine had created for this prefix"
    command -v update-desktop-database >/dev/null && run update-desktop-database "$apps"
    if command -v xdg-mime >/dev/null; then
        xdg-mime default "$id-signin.desktop" x-scheme-handler/adskidmgr x-scheme-handler/adsk.idmgr 2>>"$LOG"
        # .rvt/.rfa have no MIME type on Linux: add ours (revit-mime.xml) and open them with this Revit.
        xdg-mime install --novendor "$L/revit-mime.xml" 2>>"$LOG" ||
            warn "registering the .rvt/.rfa file types failed (see $LOG)"
        xdg-mime default "$id.desktop" application/x-autodesk-revit application/x-autodesk-revit-family 2>>"$LOG"
    else
        warn "xdg-mime not found: register $apps/$id-signin.desktop as handler of x-scheme-handler/adskidmgr yourself"
    fi
    say "Menu entry: $title; sign-in handler: $id-signin.desktop; opens .rvt and .rfa files"
fi

caches=("$ODIS_TMP" "$WINEPREFIX/drive_c/Autodesk/WI" "$LOCALAPPDATA/Temp/AdAppMgrRollBackBackup")
for d in "$LOCALAPPDATA/Temp/"\{*\}; do
    [ -d "$d/x64" ] && caches+=("$d")   # unpacked packages
done
size=$(du -scb "${caches[@]}" 2>/dev/null | tail -1 | cut -f1)
if [ $CLEAN = 1 ]; then
    rm -rf "${caches[@]}" "$LOCALAPPDATA/Temp/"*.msi
    say "Deleted installer caches ($(human "${size:-0}"))"
elif [ "${size:-0}" -gt $((1024 * 1024 * 1024)) ]; then
    say "Installer caches kept ($(human "$size")); re-run without --keep-cache to delete them"
fi

say ""
say "Done: $PRODUCT is installed in $WINEPREFIX."
say "Start it with:  $L/revit.sh [project.rvt]"
[ $DESKTOP = 1 ] && say "or from the application menu ($title)."
say "On first start, sign in with your Autodesk account (trial or subscription):"
say "the sign-in page opens in your web browser; allow it to open the Autodesk link at the end."
