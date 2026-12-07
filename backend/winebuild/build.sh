#!/usr/bin/env bash
# Builds the Wine that ships with the installer: wine-staging 11.23 plus this project's fixes
# (../richeditfix/riched20-tom.patch, ../richeditfix/riched20-cell-top.patch,
# ../wineserverfix/named-pipe-disconnect.patch,
# ../wineserverfix/process-vm-thread-id.patch, token-restricted-sids.patch,
# token-groups-and-privileges.patch, service-sid-lookup.patch, printed-text-shape.patch, present1-dirty-rects.patch,
# child-window-drawing.patch, shell-url-parsing.patch), Samba's ntlm_auth and
# gnutls (../sambabuild/build.sh, which runs ../cryptobuild/build.sh), installed and stripped into
# OUTPUT_FOLDER. build-appimage.sh bundles it as wine/; install.sh copies it into
# PREFIX/wine and runs everything with it, so the fixes no longer depend on the host's Wine.
#
#   build.sh [OUTPUT_FOLDER] [BUILD_FOLDER]
#     OUTPUT_FOLDER  default: ../../build/wine-runtime (next to the GUI build)
#     BUILD_FOLDER   default: ~/.cache/revit-wine-installer/wine-bundle (about 10 GB)
#
# Needs curl, python3, git, autoconf, bison, flex, llvm-strip, a compiler for the Windows side (clang with lld,
# or mingw-w64 gcc as in ../portablebuild/build.sh; configure prefers mingw-w64 gcc) and Wine's usual development
# libraries (X11, Wayland, FreeType, GStreamer, FFmpeg, Vulkan loader, PulseAudio, ALSA, CUPS ...), and meson,
# ninja, glslangValidator and SPIR-V headers for vkBasalt (../graphicsbuild/build.sh).
# Takes about 30 minutes on 16 cores.
set -euo pipefail
script_folder="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
backend_folder="$(dirname "$script_folder")"
output_folder="${1:-$(dirname "$backend_folder")/build/wine-runtime}"
build_folder="${2:-${XDG_CACHE_HOME:-$HOME/.cache}/revit-wine-installer/wine-bundle}"

wine_version=11.23
wine_url="https://dl.winehq.org/wine/source/11.x/wine-$wine_version.tar.xz"
wine_sha256=b3eeee8837383b3eefb65e5b95851a2568d1dc54702cb100207dd0082b1a227f
staging_url="https://github.com/wine-staging/wine-staging/archive/refs/tags/v$wine_version.tar.gz"
staging_sha256=f63aad71782cf882e50a027540049641324d789b13491b2f3191c418891d463f
# These staging sets rewrite the ITextPara code that riched20-tom.patch implements; the setup tested
# with Revit is Wine's own riched20 plus riched20-tom.patch.
excluded_staging_sets=(riched20-IText_Interface richedit20-ImportDataObject)
project_patches=("$backend_folder/richeditfix/riched20-tom.patch" "$backend_folder/richeditfix/riched20-cell-top.patch"
                 "$backend_folder/wineserverfix/named-pipe-disconnect.patch"
                 "$backend_folder/wineserverfix/process-vm-thread-id.patch" "$script_folder/token-restricted-sids.patch"
                 "$script_folder/token-groups-and-privileges.patch" "$script_folder/service-sid-lookup.patch"
                 "$script_folder/printed-text-shape.patch" "$script_folder/present1-dirty-rects.patch"
                 "$script_folder/child-window-drawing.patch" "$script_folder/shell-url-parsing.patch")

download_checked() {   # URL FILE SHA256
    [ -f "$2" ] && [ "$(sha256sum "$2" | cut -d' ' -f1)" = "$3" ] && return 0
    curl -fL --retry 3 -o "$2.part" "$1"
    [ "$(sha256sum "$2.part" | cut -d' ' -f1)" = "$3" ] || { echo "build.sh: checksum mismatch for $1" >&2; exit 1; }
    mv "$2.part" "$2"
}

mkdir -p "$build_folder"
source_folder="$build_folder/wine-$wine_version"
# The marker holds the checksums of the patches applied; a changed or added patch re-extracts the source.
patches_checksum="$(cat "${project_patches[@]}" | sha256sum | cut -d' ' -f1)"
if [ "$(cat "$source_folder/.revit-wine-patched" 2>/dev/null)" != "$patches_checksum" ]; then
    download_checked "$wine_url" "$build_folder/wine-$wine_version.tar.xz" "$wine_sha256"
    download_checked "$staging_url" "$build_folder/wine-staging-$wine_version.tar.gz" "$staging_sha256"
    rm -rf "$source_folder" "$build_folder/wine-staging-$wine_version"
    tar -C "$build_folder" -xf "$build_folder/wine-$wine_version.tar.xz"
    tar -C "$build_folder" -xzf "$build_folder/wine-staging-$wine_version.tar.gz"
    exclude_options=()
    for staging_set in "${excluded_staging_sets[@]}"; do exclude_options+=(-W "$staging_set"); done
    python3 -I "$build_folder/wine-staging-$wine_version/staging/patchinstall.py" DESTDIR="$source_folder" \
        --all "${exclude_options[@]}" --backend=patch >"$build_folder/staging-apply.log"
    for project_patch in "${project_patches[@]}"; do
        patch -d "$source_folder" -p1 --no-backup-if-mismatch -s <"$project_patch"
    done
    echo "$patches_checksum" >"$source_folder/.revit-wine-patched"
fi

object_folder="$build_folder/build"
mkdir -p "$object_folder"
cd "$object_folder"
[ -f Makefile ] || "$source_folder/configure" --prefix=/opt/revit-wine --enable-archs=x86_64,i386 --with-x \
    --with-wayland --with-gstreamer --with-ffmpeg --disable-tests >configure.log 2>&1 || { tail -20 configure.log; exit 1; }
make -j"$(nproc)" >make.log 2>&1 || { tail -30 make.log; exit 1; }

# Install into a fresh folder, strip debug data (ELF with strip, Windows PE with llvm-strip), then swap in.
# llvm-strip 14 cannot read two DLLs made by mingw-w64 gcc (bcrypt, rsaenh: "invalid SymbolTableIndex");
# mingw's own strip, present whenever mingw-w64 gcc compiled them, takes those.
staging_install="$output_folder.new"
rm -rf "$staging_install" "$staging_install.runtime"
make install DESTDIR="$staging_install" >install.log 2>&1 || { tail -20 install.log; exit 1; }
mv "$staging_install/opt/revit-wine" "$staging_install.runtime"
rm -rf "$staging_install" "$staging_install.runtime/include"   # development headers: not needed to run
find "$staging_install.runtime" -type f \( -name '*.so' -o -path '*/bin/*' \) -exec sh -c \
    'head -c4 "$1" | grep -q ELF && strip --strip-unneeded "$1"' _ {} \;
find "$staging_install.runtime/lib/wine" -type f \( -name '*.dll' -o -name '*.exe' -o -name '*.drv' -o -name '*.sys' \
    -o -name '*.ocx' -o -name '*.cpl' -o -name '*.acm' -o -name '*.ax' \) -exec sh -c \
    'llvm-strip --strip-debug "$1" 2>/dev/null || x86_64-w64-mingw32-strip --strip-debug "$1"' _ {} \;
# install.sh compares this stamp to decide whether the prefix's copy is current.
echo "wine-staging $wine_version with riched20-tom, riched20-cell-top, named-pipe-disconnect, process-vm-thread-id, token-restricted-sids, token-groups-and-privileges, service-sid-lookup, printed-text-shape, present1-dirty-rects, child-window-drawing and shell-url-parsing, built $(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    >"$staging_install.runtime/.revit-wine-build"
# Samba's ntlm_auth for Windows logins (Steel Connections' LocalDB); adds a "samba" line to the stamp.
"$backend_folder/sambabuild/build.sh" "$staging_install.runtime"
# vkBasalt's SMAA for Revit's drawing canvas (sheets are drawn without multisampling); adds a "vkbasalt" line.
"$backend_folder/graphicsbuild/build.sh" "$staging_install.runtime"
rm -rf "$output_folder"
mv "$staging_install.runtime" "$output_folder"
echo "built $output_folder ($("$output_folder/bin/wine" --version))"
