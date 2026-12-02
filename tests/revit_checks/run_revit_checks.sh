#!/usr/bin/env bash
# Checks editing, saving, re-opening, PDF/image export and printing in an installed Revit. Not part of
# `make test`: it needs a prefix with Revit installed and signed in, and takes about five minutes.
# The print check prints to a file (PostScript from Wine's printer driver); nothing reaches a printer.
#
#   tests/revit_checks/run_revit_checks.sh PREFIX [PROJECT.rvt]
#
# Builds the add-in edit_save_print_checks.cs with the prefix's .NET Framework compiler, installs it, starts
# Revit on a sample project through PREFIX/launcher/revit.sh, answers Revit's "Unsigned Add-In" question with
# "Load Once", waits until the add-in has closed Revit, prints the add-in's log and removes the add-in again.
# The project file itself is never changed; the results stay in PREFIX/drive_c/users/Public/revit-check.
# Exit code 0 when every check passed.
set -u
prefix="$(readlink -f "${1:?usage: run_revit_checks.sh PREFIX [PROJECT.rvt]}")"
here="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
timeout_seconds="${REVIT_CHECKS_TIMEOUT_SECONDS:-900}"
revit_folder="$(ls -d "$prefix/drive_c/Program Files/Autodesk/Revit 20"* 2>/dev/null | sort | tail -1)"
[ -f "$revit_folder/Revit.exe" ] || { echo "run_revit_checks.sh: no Revit found in $prefix" >&2; exit 2; }
revit_year="${revit_folder##* }"
project="${2:-$revit_folder/Samples/Pacific Continental Residence Sample.rvt}"
dotnet_folder="$(ls -d "$prefix/drive_c/Program Files/dotnet/shared/Microsoft.NETCore.App/"* | sort -V | tail -1)"
manifest="$prefix/drive_c/Program Files/Autodesk/Revit/Addins/$revit_year/RevitWineChecks.addin"
tools_folder="$prefix/drive_c/users/Public/revit-check-tools"
checks_log="$prefix/drive_c/users/Public/revit-check/edit-save-print.log"
work_folder="$(mktemp -d)"   # build and Revit output; kept for diagnosis
export WINEPREFIX="$prefix" WINEDEBUG="${WINEDEBUG:--all}"
[ -x "$prefix/wine/bin/wine" ] || { echo "run_revit_checks.sh: $prefix/wine/bin/wine is missing; run install.sh on the prefix first" >&2; exit 2; }
export PATH="$prefix/wine/bin:$PATH"

# The .NET Framework 4.8 compiler (C# 5) builds the add-in against .NET 10's core library, which Revit runs on.
compiler='C:\windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'
mkdir -p "$tools_folder" "$(dirname "$manifest")"
wine "$compiler" /nologo /nostdlib /target:library "/out:$(winepath -w "$tools_folder/edit_save_print_checks.dll")" \
    "/r:$(winepath -w "$dotnet_folder/System.Private.CoreLib.dll")" "/r:$(winepath -w "$dotnet_folder/System.Runtime.dll")" \
    "/r:$(winepath -w "$revit_folder/RevitAPI.dll")" "/r:$(winepath -w "$revit_folder/RevitAPIUI.dll")" \
    "$(winepath -w "$here/edit_save_print_checks.cs")" >"$work_folder/build-addin.log" 2>&1 </dev/null &&
wine "$compiler" /nologo "/out:$(winepath -w "$tools_folder/post_window_message.exe")" \
    "$(winepath -w "$here/post_window_message.cs")" >"$work_folder/build-tool.log" 2>&1 </dev/null ||
    { cat "$work_folder"/build-*.log; echo "run_revit_checks.sh: build failed" >&2; exit 2; }

trap 'rm -f "$manifest"' EXIT   # without the manifest Revit no longer loads the add-in
cat >"$manifest" <<MANIFEST
<?xml version="1.0" encoding="utf-8"?>
<RevitAddIns>
  <AddIn Type="Application">
    <Name>Revit Wine installer checks</Name>
    <Assembly>C:\\users\\Public\\revit-check-tools\\edit_save_print_checks.dll</Assembly>
    <AddInId>bf916859-61c4-4197-af71-a5f4aa82001e</AddInId>
    <FullClassName>EditSavePrintChecksApplication</FullClassName>
    <VendorId>RWIN</VendorId>
    <VendorDescription>revit-wine-installer test tool</VendorDescription>
  </AddIn>
</RevitAddIns>
MANIFEST

rm -f "$checks_log"
"$prefix/launcher/revit.sh" "$project" >"$work_folder/revit.log" 2>&1 </dev/null &
launcher_pid=$!
echo "Revit started on $project (output in $work_folder)"
for ((waited = 0; waited < timeout_seconds; waited += 5)); do
    sleep 5
    kill -0 "$launcher_pid" 2>/dev/null || break
    # Until the add-in has written its first line Revit may be asking whether to load it: 1002 = "Load Once".
    [ -f "$checks_log" ] || { (cd "$tools_folder" && timeout 60 wine post_window_message.exe "Unsigned Add-In" 273 1002 \
        >>"$work_folder/prompt.log" 2>&1 </dev/null) && echo "answered the Unsigned Add-In question with Load Once"; }
done
if kill -0 "$launcher_pid" 2>/dev/null; then
    echo "run_revit_checks.sh: Revit still runs after $timeout_seconds s; ending the prefix's Wine session" >&2
    wineserver -k
fi
wait "$launcher_pid"
echo "Revit ended with exit code $?"

[ -f "$checks_log" ] || { echo "FAIL: the add-in wrote no log (not loaded?)"; exit 1; }
tr -d '\r' <"$checks_log"
grep -q '^DONE' "$checks_log" && ! grep -q '^FAIL' "$checks_log"
