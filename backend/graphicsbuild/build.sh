#!/usr/bin/env bash
# Builds vkBasalt (a Vulkan post-processing layer) into the bundled Wine runtime, so revit.sh can smooth
# Revit's drawing canvas with SMAA. Revit draws sheets and 2D annotation without multisampling even with
# its own anti-aliasing on (only 3D and plan geometry go into 8x MSAA targets), so diagonal sheet text and
# thin lines stay jagged; SMAA works on the finished picture and smooths those too. Only the canvas
# (DXVK's Vulkan swapchain) is filtered: the ribbon, panels and dialogs are GDI/WPF and stay untouched.
#
#   build.sh [RUNTIME_FOLDER] [BUILD_FOLDER]
#     RUNTIME_FOLDER  default: ../../build/wine-runtime (made by ../winebuild/build.sh, which calls this)
#     BUILD_FOLDER    default: ~/.cache/revit-wine-installer/vkbasalt-bundle (about 30 MB)
#
# Result: RUNTIME_FOLDER/vkbasalt/vulkan/implicit_layer.d/{vkBasalt.json,libvkbasalt.so} and
# RUNTIME_FOLDER/vkbasalt/revit-smaa.conf. The layer is only active where ENABLE_VKBASALT=1 is set.
# Needs curl, meson, ninja, glslangValidator, SPIR-V headers, a C++20 compiler and X11 development files.
set -euo pipefail
script_folder="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
runtime_folder="${1:-$(dirname "$(dirname "$script_folder")")/build/wine-runtime}"
build_folder="${2:-${XDG_CACHE_HOME:-$HOME/.cache}/revit-wine-installer/vkbasalt-bundle}"
[ -d "$runtime_folder" ] || { echo "graphicsbuild: no Wine runtime in $runtime_folder" >&2; exit 1; }

vkbasalt_version=0.3.2.10
vkbasalt_url="https://github.com/DadSchoorse/vkBasalt/releases/download/v$vkbasalt_version/vkBasalt-$vkbasalt_version.tar.gz"
# The maintainer's release tarball (same files as the v0.3.2.10 tag; GitHub's generated tag archives can change).
vkbasalt_sha256=eb196ff446fa36ec0ca99c4406d753c1fa210afddeec5e7a76e1c2e74ed605e3

mkdir -p "$build_folder"
archive="$build_folder/vkBasalt-$vkbasalt_version.tar.gz"
if ! [ -f "$archive" ] || [ "$(sha256sum "$archive" | cut -d' ' -f1)" != "$vkbasalt_sha256" ]; then
    curl -fL --retry 3 -o "$archive.part" "$vkbasalt_url"
    [ "$(sha256sum "$archive.part" | cut -d' ' -f1)" = "$vkbasalt_sha256" ] \
        || { echo "graphicsbuild: checksum mismatch for $vkbasalt_url" >&2; exit 1; }
    mv "$archive.part" "$archive"
fi
source_folder="$build_folder/vkBasalt-$vkbasalt_version"
[ -d "$source_folder" ] || tar -C "$build_folder" -xzf "$archive"
[ -f "$build_folder/build/build.ninja" ] || meson setup "$build_folder/build" "$source_folder" --buildtype=release \
    >"$build_folder/configure.log" 2>&1 || { tail -20 "$build_folder/configure.log"; exit 1; }
ninja -C "$build_folder/build" >"$build_folder/make.log" 2>&1 || { tail -30 "$build_folder/make.log"; exit 1; }

# The Vulkan loader finds implicit layers in $XDG_DATA_DIRS/vulkan/implicit_layer.d (every loader version;
# VK_ADD_IMPLICIT_LAYER_PATH needs a newer loader than Ubuntu 22.04 has), and the manifest's "./" path is
# relative to the manifest itself, so the folder works wherever the runtime is copied.
layer_folder="$runtime_folder/vkbasalt.new/vulkan/implicit_layer.d"
rm -rf "$runtime_folder/vkbasalt.new"; mkdir -p "$layer_folder"
install -m 755 "$build_folder/build/src/libvkbasalt.so" "$layer_folder/"
strip --strip-unneeded "$layer_folder/libvkbasalt.so"
sed 's|"library_path": "libvkbasalt.so"|"library_path": "./libvkbasalt.so"|' "$build_folder/build/config/vkBasalt.json" \
    >"$layer_folder/vkBasalt.json"
grep -q '"./libvkbasalt.so"' "$layer_folder/vkBasalt.json" || { echo "graphicsbuild: layer manifest format changed" >&2; exit 1; }
install -m 644 "$script_folder/revit-smaa.conf" "$runtime_folder/vkbasalt.new/revit-smaa.conf"
install -m 644 "$source_folder/LICENSE" "$runtime_folder/vkbasalt.new/LICENSE"
rm -rf "$runtime_folder/vkbasalt"; mv "$runtime_folder/vkbasalt.new" "$runtime_folder/vkbasalt"

# install.sh re-copies the runtime into the prefix when this stamp changes.
stamp="$runtime_folder/.revit-wine-build"
grep -v '^vkbasalt ' "$stamp" >"$stamp.new" 2>/dev/null || true
echo "vkbasalt $vkbasalt_version smaa ($(sha256sum "$script_folder/revit-smaa.conf" | cut -c1-12))" >>"$stamp.new"
mv "$stamp.new" "$stamp"
echo "graphicsbuild: vkBasalt $vkbasalt_version in $runtime_folder/vkbasalt"
