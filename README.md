# Revit 2027 Wine Installer

## As of 03.12.2026 I have 27 days of trial left so if you have a problem that you can recreate and send me, please open an issue ._.

A GUI installer (C++, Xlib + Xft, own window decorations) that installs
Autodesk Revit 2027 from Autodesk's web installer into a Wine prefix
(default `~/.autodesk`), applying the Wine workarounds from
[Exon833/AutoCAD-2027-Wine](https://github.com/Exon833/AutoCAD-2027-Wine)
(GPL-3.0, adapted for Revit in `backend/`; the upstream text is kept as
`backend/README.upstream.md`).

Ready-made AppImage: see [Releases](https://github.com/Exon833/Autodesk-Revit-Wine/releases).

## Progress screenshots

Revit 2027 under Wine on 2026-11-30:
<img width="2560" height="1440" alt="Screenshot From 2026-11-30 01-49-29" src="https://github.com/user-attachments/assets/87e07ee6-4bcf-4a22-b655-462c05768fed" />

Update as of 01.12.2026 - Auth works, flickering fixed.
<img width="2560" height="1440" alt="image" src="https://github.com/user-attachments/assets/00347aaf-83dd-4c07-9e28-71699b64e7ac" />

## Host requirements

| Needed on the machine | Why |
|---|---|
| `wine`: none needed | the installer ships its own Wine (in the AppImage; wine-staging 11.23 with this project's fixes, built by `backend/winebuild/build.sh`, plus Samba 4.25 `ntlm_auth` for Windows logins and gnutls 3.8 with nettle, gmp and libtasn1, used only when the host has no `libgnutls.so.30`), which `install.sh` copies to `PREFIX/wine` and `revit.sh` uses. It is the only Wine used: a Wine installed on the host is ignored, and `install.sh`, `revit.sh`, `urlhandler.sh` and the GUI's host check stop with a message when the bundled one is missing or does not start. From the source tree, build it first (`backend/portablebuild/build.sh`, or `backend/winebuild/build.sh` on a current distribution) |
| glibc 2.35 or newer (Ubuntu 22.04, Debian 12 and newer) | the portable AppImage (`build/portable/`) and the Wine in it are built against it; an AppImage built directly on the build machine needs that machine's C library (see *Portable build*) |
| `winetricks` | .NET Framework 4.8, .NET Desktop 8, VC++ runtimes, fonts |
| `bsdtar` (libarchive), `python3` | unpack the installer, follow ODIS logs, convert registry hives |
| `cabextract`, `curl` | fetch and unpack Microsoft's Windows PowerShell 5.1 package (65 MB) and `msdelta.dll` (10.7 MB range of Windows 7 SP1) |
| X11 or XWayland display | the GUI |
| a Vulkan driver for the GPU (Arch: `vulkan-radeon`, `vulkan-intel` or `nvidia-utils`) | DXVK draws Revit's views and 3D; without it every view stays white |
| about 60 GB free, internet | Autodesk downloads about 10 GB; the finished prefix is about 25 GB once the installer caches (27 GB) are deleted, which is the default (`--keep-cache` or unticking the box keeps them for repairs) |

`gcc` is optional: the LD_PRELOAD shims ship prebuilt in `backend/`.

## Use

    ./build/revit-wine-installer            # or the AppImage
    ./build/revit-wine-installer --install  # start installing at once

1. The installer `.exe` is found automatically (next to the program, the
   current folder, `~/Downloads`, `~/Desktop/Autodesk`). Otherwise press
   **Browse…** (lists folders and `.exe` files), paste its path, or type it.
2. Check the prefix path (no spaces or colons), press **Install**.
3. Watch the log. Five steps: prefix + runtimes, launcher + shims, unpack and
   verify the installer, Autodesk's ODIS installer (the long one, about 15
   minutes on a fast line), checks + desktop integration. A full install took
   20 minutes here with the Microsoft downloads already cached.
4. **Launch Revit** starts `PREFIX/launcher/revit.sh`. First start asks for an
   Autodesk sign-in in your browser (see *Sign-in* in `backend/README.upstream.md`).
   `.rvt` and `.rfa` files then open with Revit from the file manager.

Keyboard: Tab / Shift+Tab move focus, Return or Space activate, Return in a
field starts the install, Ctrl+U clears a field, Ctrl+V or Shift+Insert pastes the
clipboard and a middle click pastes the selected text. In **Browse…**: arrows,
Return or a second click opens, Backspace goes up, Escape closes. Cancel stops the install and
the prefix's Wine session; pressing Install again resumes (done steps are skipped).

Other flags: `--prefix DIR`, `--installer FILE`, `--check` (host check, exit
code), `--self-test IMAGE.ppm` (render one frame and exit), `--version`.

## Logs (debug is always on)

| What | Where |
|---|---|
| GUI | `~/.local/state/revit-wine-installer/gui-<timestamp>.log` |
| Backend | `PREFIX/install-logs/install-<timestamp>.log` |
| Autodesk ODIS | `PREFIX/drive_c/users/$USER/AppData/Local/Autodesk/ODIS/Install.log`, `Summary.log` |
| Revit launch | `PREFIX/install-logs/revit-launch.log` |

## Build

    make                      # build/revit-wine-installer (needs g++, libX11, libXft)
    make test                 # tests/test_backend.sh, tests/test_gui.sh, tests/test_gui_events.sh
                              # (the last one clicks, types and pastes into the real window)
    ./build-appimage.sh       # build/Revit_Wine_Installer-x86_64.AppImage (needs appimagetool)
    tests/test_appimage.sh    # smoke test of the AppImage (optional argument: another AppImage)
    backend/portablebuild/build.sh   # all of the above again inside an Ubuntu 22.04 sandbox -> build/portable
                              # (needs bwrap; the result runs on Ubuntu 22.04, Debian 12 and newer; see below)
    tests/revit_checks/run_revit_checks.sh PREFIX [PROJECT.rvt]   # in an installed, signed-in Revit: create and

`tests/virtual_desktop.sh [WIDTHxHEIGHT] COMMAND...` runs a command on a virtual desktop (headless GNOME compositor with a virtual monitor, GPU drawing, its own X display), for checks that need a screen when the real one is off or in use, e.g. `tests/virtual_desktop.sh tests/revit_checks/run_revit_checks.sh ~/.autodesk`. Simulated X pointer input does not reach programs there; post window messages inside Wine instead.
                              # move a wall, save a copy, re-open it, export PDFs and images, print to a file
                              # (about five minutes; not in `make test`; the project file itself is not changed)

## Layout

| Path | Content |
|---|---|
| `src/UI/` | `window.cpp` (window, event loop), `drawing.cpp` (widgets, frame), `input.cpp` (layout, events, actions), `clipboard.cpp` (paste), `file_browser.cpp` (Browse… overlay) |
| `src/Installer/` | `backend_process.cpp`: starts, reads, cancels `install.sh`; launches Revit |
| `src/Host/` | `host_checks.cpp`: the bundled Wine, required programs, disk space, finding the installer and backend |
| `src/Logging/` | `logging.cpp`: the debug log (always on) and the on-screen log |
| `src/main.cpp`, `src/installer_gui.h` | command line and `main()`; shared state and declarations |
| `backend/` | adapted Exon833 scripts: `install.sh`, `revit.sh`, `urlhandler.sh`, shims, `revit-mime.xml` (.rvt/.rfa types) |
| `assets/` | icon (dotted box outline) and desktop entry |
| `tests/` | test scripts; `gui_event_sender.cpp` sends clicks, keys and pastes to the GUI with XSendEvent |
| `tests/revit_checks/` | checks inside Revit itself: `edit_save_print_checks.cs` (Revit add-in driving the Revit API), `post_window_message.cs` (answers Revit's "Unsigned Add-In" question), `run_revit_checks.sh` (builds both in the prefix, runs Revit on a sample, prints the result) |
| `build-appimage.sh` | AppDir assembly + appimagetool |
| `backend/portablebuild/` | `build.sh`: the build for older distributions (Ubuntu 22.04 sandbox with bubblewrap, no root) |

## Portable build (for distributions older than the build machine)

Programs built directly on the build machine need its C library (here Arch, glibc 2.44: the bundled Wine
asked for GLIBC_2.43, the GUI and shims for GLIBC_2.38) and do not start on Debian 12 or Ubuntu 22.04/24.04.
`backend/portablebuild/build.sh` therefore repeats every build step inside an Ubuntu 22.04 root filesystem
(Canonical's Ubuntu Base archive, checksum pinned, unpacked in `~/.cache/revit-wine-installer/portable-sandbox`,
entered with bubblewrap as the current user; apt installs the compilers and libraries). Inside the sandbox the
repository is read-only and its `build/` is `build/portable`, so `make`, `backend/winebuild/build.sh` and
`build-appimage.sh` run unchanged. The script ends by checking that no built file needs more than GLIBC_2.35 /
GLIBCXX_3.4.30. `build/portable/Revit_Wine_Installer-x86_64.AppImage` is the one to give to other machines.

    backend/portablebuild/build.sh                      # about 20 minutes the first time (3 GB sandbox, 5 GB build folder)
    backend/portablebuild/build.sh run COMMAND...       # run something inside the Ubuntu 22.04 sandbox
    backend/portablebuild/build.sh check                # only the library version check

The Wine features are those of the host build. The Windows side is compiled with mingw-w64 gcc there
(Ubuntu 22.04's clang is too old for Wine's hot-patching support); the host build uses clang.

## Steps taken to build and verify this

1. Surveyed the host (Wine 11.22 Staging, winetricks verbs, X11/Xft headers,
   appimagetool) and unpacked the Revit web installer to confirm the ODIS layout.
2. Cloned Exon833/AutoCAD-2027-Wine; copied it to `backend/`; replaced the
   AutoCAD product detection (`AutoCAD 20*/acad.exe`) with `Revit 20*/Revit.exe`,
   default prefix `~/.autodesk`, added `dotnetdesktop8` to the winetricks verbs,
   kept the prebuilt shims in the launcher copy so no gcc is needed, dropped
   the .dwg/.dxf associations.
3. Wrote the tests first (`tests/`), then the GUI, then ran installs through
   the GUI (`--install`) and fixed each Wine problem that stopped Autodesk's
   installer (table below; six runs in total), then built the AppImage, wiped
   the prefix and reinstalled with the AppImage (last section).

## Wine workarounds added for Revit (on top of the upstream ones)

| Problem seen on the first run | Fix |
|---|---|
| Autodesk CER Service 7.2.5 failed to install (MSI error 1627: service start timeout 1053). The service is built with Go 1.27 and linked with ASLR, so Wine maps it at a random address and the upstream `gosvcfix.so` (which only looks at Go's two fixed image bases) silently never patched it. | `gosvcfix.c` now also walks `/proc/self/maps` and examines each mapped image once. Verified in a scratch prefix: cer.msi installs and the service reports RUNNING. |
| After the failure ODIS rolled back and started an `AdODIS\V1\Installer.exe --manifest` helper that deadlocks at startup (zero CPU, all threads waiting); ODIS waited for it forever. | `install.sh` kills such a helper after two minutes without CPU use (logged). |
| The msiexec retry of a failed package passed `INSTALLDIR=C:\Program Files\Autodesk`; Wine's msiexec wraps arguments with spaces in quotes and Wine's MSI parser rejects that (1639, shown as exit 103). | Property values with spaces are passed as 8.3 short names (`winepath -s`). |
| Killing the GUI left the backend running. | The GUI handles SIGTERM/SIGINT/SIGHUP and cancels the backend and the prefix's Wine session. |
| "Core Package Component for Revit 2027" failed and the whole bundle rolled back: its post-install action `Revit_DictionaryPermissions.exe` hosts Windows PowerShell (`System.Management.Automation` 3.0.0.0), which does not exist under Wine. The action only makes eight spell-check dictionaries writable for everyone. | Step 1 installs Microsoft's Windows PowerShell 5.1 into the prefix, so Autodesk's signed program runs unmodified: WMF 5.1 (`Win7AndW2K8R2-KB3191566-x64.zip`, SHA-256 pinned) is downloaded from Microsoft, its delta-compressed files are rebuilt by `backend/tools/wmfextract.cs` (compiled with the prefix's `csc.exe`, using Microsoft's `msdelta.dll`, fetched as one 10.7 MB range of Windows 7 SP1 x64 because Wine's `ApplyDeltaB` is unimplemented, every file checked against the package's SHA-256 index), and nine assemblies go to the GAC, the type files and module manifests to `system32\WindowsPowerShell\v1.0`, plus the `PowerShellEngine` registry keys. |
| Licensing dialog, Home panels and other WebView2 pages stayed blank (white). Chromium's software renderer SwiftShader runs on Vulkan, and Vulkan fails under Wine when the host has no Vulkan driver for its GPU; Chromium's log showed about 120,000 "Failed to create shared context" errors while the pages themselves loaded and ran. | `revit.sh` and `urlhandler.sh` add `--disable-software-rasterizer`, so Chromium draws on the CPU (`docs/licensing-dialog-under-wine.png`). |
| A finished install was reported as unfinished and retried: Autodesk's `Install.log` rotates at 10 MB, so the byte offset where the attempt started pointed into the wrong file. | `odislog.py` takes the attempt's start time as well and reads the files rotated since then (tested in `tests/test_backend.sh`). |
| Opening a project crashed with "Fatal error 0xC0000005" in `TextEngine.dll`: Revit lays out text notes, tags and title blocks through RichEdit's text object model, which Wine only stubs (paragraph and line moves, default tab stop, `ITextPara`, `GetPoint`, `GetIndex`, ...). | `backend/richeditfix/riched20-tom.patch` (implements those calls, with conformance tests), built into the bundled Wine's `riched20.dll` by `backend/winebuild/build.sh`; `install.sh` step 5 makes sure that RichEdit is the one loaded (it replaces the native copies and removes the DLL overrides that earlier installer versions put into a prefix). |
| Sheet text overlapped, sat too low and lost its last line: Wine kept stale font measurements after `EM_SETZOOM`, applied "exactly"/"at least" line spacing on top of each line and zoomed it twice, and `ITextRange::GetPoint(TA_RIGHT)` returned the left edge of the last character (Revit sizes each text box with it). | Fixed in `riched20-tom.patch` with conformance tests (`test_line_spacing_rules`, GetPoint TA_RIGHT/TA_CENTER). |
| Sheet titles showed only a thin band, the last line of notes was cut and rotated notes sat below their box: Revit records each text block from RichEdit into a metafile and replays the text records itself, placing each run's baseline at the record's reference point plus the font's ascent. Windows' RichEdit records text from the top of its character cell; Wine's recorded it from the baseline, one ascent too low. | `backend/richeditfix/riched20-cell-top.patch`: Wine's RichEdit draws with `TA_TOP` and passes each row's rectangle (identical on screen), with a conformance test (`test_metafile_text_origin`). In the bundled Wine; `install.sh` makes sure Wine's own RichEdit is the one loaded. `docs/cover-sheet-text-2026-12-01.png`. |
| Text and thin lines on sheets stayed jagged with anti-aliasing on: Revit smooths 3D and plan geometry with 8x multisampling but draws sheets and 2D annotation single-sampled. | Revit.ini gets "smooth lines for all views" (`backend/tools/revitini.py`), and the runtime ships vkBasalt (`backend/graphicsbuild/build.sh`), whose SMAA filter `revit.sh` turns on for Revit's drawing canvas only. `DISABLE_VKBASALT=1` leaves it out; Scroll Lock, held while the view redraws, switches it. |
| After opening the Model Browser (the button right of the Revit logo) the whole window flickered: the drawing was painted over the open page, and after closing it the old page flashed over the drawing on every hover or zoom. Wine's server gave a window under a hidden ancestor a full visible region (the browser's drawing window lives in another process and stays visible), and Vulkan/GL child windows painted over windows stacked above them unless they had `WS_CLIPSIBLINGS`. | `backend/winebuild/child-window-drawing.patch`: no visible region under a hidden or minimized ancestor, and presented frames leave out the windows stacked above, as Windows' composition does; with a user32 conformance test. |
| The Project Browser and other web panels flickered under the mouse (the panel jumped by a row and old hover highlights stayed): Edge WebView2 presents software-rendered pages with `IDXGISwapChain1::Present1` and dirty rectangles on a two-buffer flip swap chain, and Wine ignored the dirty rectangles and just rotated the buffers. | `backend/winebuild/present1-dirty-rects.patch`: after such a present the next back buffer holds the presented frame, as on Windows; with a dxgi conformance test. |
| Changing the Wine under an installed prefix hung in Wine's prefix update: registering the 32-bit .NET 4.8 `mscoree.dll` showed a hidden "This application could not be started" dialog, because winetricks sets `OnlyUseLatestCLR` for 64-bit programs only (its 32-bit registry path lacks `Microsoft\`). | `install.sh` sets the value for 32-bit programs too and exports `COMPlus_OnlyUseLatestCLR=1` for the update its first Wine command starts. |
| Revit kept running after its window closed: `TextEngine.dll` frees Direct2D in `DllMain(THREAD_DETACH)` under the loader lock while DXVK's teardown waits for threads that need that lock. | `revit.sh` ends Revit.exe 30 s after the journal records `[Jrn.CloseRevitMainFrame]` (documents are saved or discarded by then) and logs it in `install-logs/revit-launch.log`. With a journal script as argument Revit writes the new journal next to the script, so `revit.sh` also looks there; before ending Revit it checks that the PID still belongs to the same Revit (start time, `WINEPREFIX`, `Revit.exe`). |
| Cloud models (ACC, BIM 360) ended with "Cancelled" right after loading: MFC's `CRecentFileList::Add()` calls `SHCreateItemFromParsingName()` on the `CLD://` path and throws `CInvalidArgException` when it fails, and Wine hands every URL to `shdocvw.IEParseDisplayNameWithBCW`, which was a stub returning `E_FAIL` ([Wine bug 26579](https://bugs.winehq.org/show_bug.cgi?id=26579#c11)). | `backend/winebuild/shell-url-parsing.patch` returns the PIDL Windows 11 returns (a `PT_GUID` item for `CLSID_Internet`, then the URL item, byte for byte as native for five sample URLs); with shell32 `shlfolder` tests. |
| Projects linking Steel Connections models (Snowdon Towers) hung while opening: SQL Server LocalDB never started because Wine's server failed `DisconnectNamedPipe` on a listening pipe and kept it connectable. | `backend/wineserverfix/named-pipe-disconnect.patch` (with a conformance test), built into the bundled Wine's `wineserver` by `backend/winebuild/build.sh`; `revit.sh` makes sure the prefix's session runs on that server (`PREFIX/wine/bin/wineserver`) and restarts a session found on another one. |
| Steel Connections could not log in to its LocalDB database: Windows authentication (NTLM) needs Samba's `ntlm_auth` with winbind set up as root, SqlClient failed first because Wine's `IsTokenRestricted` returned an error, and lsass could not read SQL Server's login message because Wine's server read process memory through the process id, which fails once a process's main thread has exited. | `backend/winebuild/token-restricted-sids.patch` (Wine returns an empty restricted-SID list); `backend/wineserverfix/process-vm-thread-id.patch` (reads through a live thread id); `backend/winebuild/token-groups-and-privileges.patch` (SQL Server identifies the login from it); `backend/winebuild/service-sid-lookup.patch` (`NT SERVICE\SQLWriter`: a new LocalDB instance failed its first start with 15377 without it); `backend/sambabuild/build.sh` builds `ntlm_auth` into the bundled Wine, and its wrapper `ntlm_auth.sh` gives the client and server sides a random per-prefix password (`PREFIX/.revit-ntlm-password`) instead of asking winbind. No root or host Samba needed. `backend/cryptobuild/build.sh` builds the gnutls it links (and Wine falls back to, via `host-fallback.sh`); libbsd and ICU are kept out of the build. |
| Opening a second view (a dialog-hosted view) ended Revit: `DesktopMFC.dll` imports `user32.SetDialogControlDpiChangeBehavior`, which Wine does not export, and Wine's loader binds it to an aborting stub. | The proxy `appkeyfix/mpr.dll` (already next to `Revit.exe`) points that import, and the three other dialog DPI functions, at replacements that keep the default behaviour. |
| Views and 3D stayed white: Wine's own Direct3D 11 (on OpenGL) presents nothing into Revit's view window. | `install.sh` step 1 adds `winetricks dxvk` when a Vulkan driver matches the GPU, and keeps WebView2 (`msedgewebview2.exe`) on Wine's Direct3D, because DXVK lacks `CreateSwapChainForComposition` and the Project Browser and Assistant panels would stay blank. |
| Exporting a sheet to PDF hung Revit (memory grew by about 1 GB a minute), and with that fixed the PDF had lines but almost no text: for vector output `TextEngine.dll` walks each text block by paragraph, line and stretch of identical character formatting with `ITextRange::Expand(unit)` / `Move(unit, 1)`. Wine's RichEdit expanded the insertion point at the story end back to the last paragraph (endless loop) and did not know `tomCharFormat`. | `backend/richeditfix/riched20-tom.patch`: an insertion point at the story end stays there, `Expand` and `Move` know `tomCharFormat` (conformance tests in `richole.c`). Found and checked with `tests/revit_checks/`: the exported sheet has 1690 words in five embedded fonts. |
| Printing through a printer (`PrintManager`, PostScript from Wine's `wineps.drv`) gave a file Ghostscript and CUPS reject (`undefinedresult`), and narrow text styles (dimensions, room names) overlapped: Revit plays text metafiles recorded in `GM_COMPATIBLE` mode through rotating and stretching transformations, where Wine scaled only the text height (a 90 degree turn gave a font of size 0), and `wineps.drv` ignored the font width (`lfWidth`) that Revit's width factor sets. | `backend/winebuild/printed-text-shape.patch`: metafile playback keeps `GM_ADVANCED` for such transformations (gdi32, with a test), the PostScript font matrix is stretched by the requested width. Checked by `tests/revit_checks/` (print to a file) and by rendering the file with Ghostscript. |

Revit 2027 itself is a .NET 10 application: ODIS installs the .NET Desktop
Runtime 10.0.9 and ASP.NET Core 10.0.9 into the prefix itself.

Tried and dropped: replacing the PowerShell action with a do-nothing program.
Autodesk's installer verifies the signature of every action it runs, and this
project leaves that check alone.

## Verification run (wipe and reinstall with the AppImage)

`~/.autodesk` and the two menu entries were deleted, then
`Revit_Wine_Installer-x86_64.AppImage --install` was started next to the
Autodesk web installer. Result on 2026-11-29, 17:21 to 17:41:

| Step | Result |
|---|---|
| AppImage starts, finds its bundled backend and the installer next to it | ok |
| 1/5 fresh 64-bit prefix, winetricks runtimes, Windows PowerShell 5.1 | ok (5 minutes, downloads cached) |
| 2/5 launcher and prebuilt shims copied out of the read-only AppImage | ok |
| 3/5 unpack, Autodesk signature check | ok ("signature valid") |
| 4/5 Autodesk's installer | ok on the first attempt: 121 packages installed, none failed (15 minutes) |
| 5/5 licensing service check, menu entry, sign-in handler | ok ("Autodesk licensing service: running") |
| Start through `~/.autodesk/launcher/revit.sh` | Revit.exe runs, splash screen renders (`docs/revit-2027-splash-under-wine.png`), Autodesk's licensing dialog opens |

After the run, with the WebView2 fix above: the licensing dialog renders, the
Autodesk browser sign-in (done by the account holder) returns to Revit, and
Revit starts as "TRIAL (NON COMMERCIAL)" with ribbon, quick-access toolbar and
status bar (`docs/revit-2027-main-window-under-wine.png`).

## Status of this build

Revit 2027.4 installs completely and repeatably, signs in, starts with its
ribbon, opens projects and shows sheets, plans and 3D views (checked with
"Pacific Continental Residence Sample.rvt" and "Snowdon Towers Sample
Architectural.rvt" on 2026-12-01). Sheet text is complete, Steel Connections
logs in to its database, and Revit exits cleanly. See `known_limitations.txt`
for the open points.
