#!/usr/bin/env bash
# Packages the GUI installer and the backend scripts into a single AppImage.
# Needs: g++, pkg-config, libX11/libXft headers (build), appimagetool (packaging).
#   ./build-appimage.sh            -> build/Revit_Wine_Installer-x86_64.AppImage
set -euo pipefail
HERE="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
cd "$HERE"
command -v appimagetool >/dev/null || { echo "appimagetool not found (Arch: pacman -S appimagetool)" >&2; exit 1; }
[ -x build/wine-runtime/bin/wine ] ||
    { echo "build-appimage.sh: build/wine-runtime is missing: the AppImage must contain the installer's Wine. Build it with backend/winebuild/build.sh, or run backend/portablebuild/build.sh (it builds the runtime and the AppImage for older distributions into build/portable)" >&2; exit 1; }
make -s
# Shims must be prebuilt and newer than their sources, so the target machine needs no gcc.
for s in installshim gosvcfix; do
    [ "backend/$s.so" -nt "backend/$s.c" ] || gcc -O2 -shared -fPIC -o "backend/$s.so" "backend/$s.c" -ldl
done

APPDIR="$HERE/build/AppDir"
rm -rf "$APPDIR"
mkdir -p "$APPDIR/usr/bin" "$APPDIR/usr/share/revit-wine-installer/backend" "$APPDIR/usr/share/applications" \
         "$APPDIR/usr/share/icons/hicolor/scalable/apps"
cp build/revit-wine-installer "$APPDIR/usr/bin/"
tar -C backend --exclude='*.o' -cf - . | tar -C "$APPDIR/usr/share/revit-wine-installer/backend" -xf -
# The Wine that ships with the installer (backend/winebuild/build.sh); install.sh finds it as ../wine.
cp -a build/wine-runtime "$APPDIR/usr/share/revit-wine-installer/wine"
cp LICENSE README.md known_limitations.txt "$APPDIR/usr/share/revit-wine-installer/"
cp assets/revit-wine-installer.svg "$APPDIR/usr/share/icons/hicolor/scalable/apps/"
cp assets/revit-wine-installer.svg "$APPDIR/"
cp assets/revit-wine-installer.desktop "$APPDIR/usr/share/applications/"
cp assets/revit-wine-installer.desktop "$APPDIR/"
# AppRun: libX11/libXft/fontconfig come from the host (AppImage exclude list); winetricks, bsdtar,
# cabextract, curl and python3 must be installed on the host too (the GUI checks and says so).
cat >"$APPDIR/AppRun" <<'RUN'
#!/bin/sh
HERE="$(dirname "$(readlink -f "$0")")"
export APPDIR="$HERE"
exec "$HERE/usr/bin/revit-wine-installer" "$@"
RUN
chmod +x "$APPDIR/AppRun" "$APPDIR/usr/bin/revit-wine-installer" "$APPDIR/usr/share/revit-wine-installer/backend/"*.sh
OUT="$HERE/build/Revit_Wine_Installer-x86_64.AppImage"
rm -f "$OUT"
ARCH=x86_64 appimagetool --no-appstream "$APPDIR" "$OUT"
echo "Built $OUT"
