#!/usr/bin/env bash
# Builds every Linux program the installer ships (the GUI, the LD_PRELOAD shims, the Wine runtime with
# Samba's ntlm_auth and gnutls, the AppImage) inside an Ubuntu 22.04 sandbox, so they start on
# distributions as old as Ubuntu 22.04 and Debian 12 (C library 2.35) and not only on the build machine.
# Same approach as Kron4ek/Wine-Builds (compile inside an old Ubuntu root filesystem entered with
# bubblewrap), but without root: the root filesystem is Canonical's Ubuntu Base archive unpacked as the
# current user, and apt installs the build packages inside it (apt checks Ubuntu's signatures).
#
#   build.sh                  create or update the sandbox, build everything, check the result
#   build.sh run COMMAND...   run COMMAND inside the sandbox (to try the built programs on Ubuntu 22.04)
#   build.sh check            only check which C and C++ library versions the built files need
#
# Results: ../../build/portable (revit-wine-installer, installshim.so, gosvcfix.so, wine-runtime,
#          Revit_Wine_Installer-x86_64.AppImage). The host-built ../../build is left alone.
# Sandbox: ~/.cache/revit-wine-installer/portable-sandbox (3.2 GB);
#          build folders: ~/.cache/revit-wine-installer/portable-build-cache (5 GB).
#
# Inside the sandbox the repository is read-only at its usual path, except that its build/ folder is the
# host's build/portable and ~/.cache/revit-wine-installer is the host's portable-build-cache. The existing
# build steps (make, ../winebuild/build.sh, ../../build-appimage.sh) therefore run unchanged and cannot
# touch the host-built files.
#
# Needs bwrap (bubblewrap), curl, tar, objdump and appimagetool (a static program, used inside the sandbox).
# Takes about 20 minutes on 16 cores the first time, one minute when nothing changed.
set -euo pipefail
script_folder="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
repository_folder="$(dirname "$(dirname "$script_folder")")"
cache_folder="${XDG_CACHE_HOME:-$HOME/.cache}/revit-wine-installer"
sandbox_folder="$cache_folder/portable-sandbox"
root_filesystem="$sandbox_folder/root-filesystem"
portable_cache_folder="$cache_folder/portable-build-cache"
portable_output_folder="$repository_folder/build/portable"

# SHA-256 as published in https://cdimage.ubuntu.com/ubuntu-base/releases/22.04/release/SHA256SUMS
ubuntu_base_url="https://cdimage.ubuntu.com/ubuntu-base/releases/22.04/release/ubuntu-base-22.04.5-base-amd64.tar.gz"
ubuntu_base_sha256=242cd8898b33ea806ef5f13b1076ed7c76f9f989d18384452f7166692438ff1a
# Ubuntu 22.04's kernel headers (5.15) lack this one file; with it Wine uses the kernel's NT
# synchronisation driver (/dev/ntsync, Linux 6.14 and later) where it exists and its server elsewhere.
ntsync_header_url="https://git.kernel.org/pub/scm/linux/kernel/git/torvalds/linux.git/plain/include/uapi/linux/ntsync.h?h=v6.14"
ntsync_header_sha256=006437ee52a3e04f921df77081eb5c21c44c71f598b10ac534c6ef9e78296262
# The newest symbol versions Ubuntu 22.04's C and C++ libraries have; nothing built may need newer ones.
newest_allowed_versions=(GLIBC_2.35 GLIBCXX_3.4.30)

# Ubuntu 22.04's clang (15 at most) is too old for Wine's Windows side (function hot-patching needs
# clang 18), so the Windows (PE) programs are compiled with mingw-w64 gcc, as distribution packages of
# Wine are; llvm supplies llvm-strip.
sandbox_packages=(
    # tools
    gcc g++ make pkg-config autoconf bison flex git gettext m4 patch perl python3 file curl ca-certificates
    xz-utils gcc-mingw-w64 g++-mingw-w64 llvm squashfs-tools desktop-file-utils
    # the GUI and Wine's graphics drivers
    libx11-dev libxft-dev libxext-dev libxcursor-dev libxi-dev libxxf86vm-dev libxrender-dev libxrandr-dev
    libxfixes-dev libxinerama-dev libxcomposite-dev libgl-dev libegl-dev libvulkan-dev libfreetype-dev
    libfontconfig-dev libwayland-dev libxkbcommon-dev libxkbregistry-dev
    # sound, video, printing, devices, networking, logins: the same set the host-built Wine has
    libpulse-dev libasound2-dev libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev libavutil-dev
    libavformat-dev libavcodec-dev libva-dev libcups2-dev libdbus-1-dev libudev-dev libsdl2-dev
    libusb-1.0-0-dev libv4l-dev libgphoto2-dev libsane-dev libpcap-dev libpcsclite-dev libbluetooth-dev
    libgnutls28-dev libkrb5-dev samba-dev libgettextpo-dev zlib1g-dev
    # vkBasalt (../graphicsbuild/build.sh)
    meson ninja-build glslang-tools spirv-headers
)

log_step() { echo "portablebuild: $(date +%H:%M:%S) $*"; }
command -v bwrap appimagetool objdump curl >/dev/null || { echo "portablebuild: bwrap, appimagetool, objdump and curl are needed" >&2; exit 1; }

download_checked() {   # URL FILE SHA256
    [ -f "$2" ] && [ "$(sha256sum "$2" | cut -d' ' -f1)" = "$3" ] && return 0
    curl -fL --retry 3 -o "$2.part" "$1"
    [ "$(sha256sum "$2.part" | cut -d' ' -f1)" = "$3" ] || { echo "portablebuild: checksum mismatch for $1" >&2; exit 1; }
    mv "$2.part" "$2"
}

# Options shared by every entry into the sandbox. The host's environment is not passed on.
sandbox_options=(--bind "$root_filesystem" / --dev /dev --proc /proc --ro-bind /sys /sys --tmpfs /tmp --tmpfs /run
    --ro-bind /etc/resolv.conf /etc/resolv.conf --tmpfs "$HOME"
    --ro-bind "$repository_folder" "$repository_folder"
    --bind "$portable_output_folder" "$repository_folder/build"
    --bind "$portable_cache_folder" "$HOME/.cache/revit-wine-installer"
    --ro-bind "$(command -v appimagetool)" /usr/local/bin/appimagetool
    --ro-bind-try /tmp/.X11-unix /tmp/.X11-unix --ro-bind-try "${XAUTHORITY:-/nonexistent}" "${XAUTHORITY:-/nonexistent}"
    --unshare-pid --die-with-parent --chdir "$repository_folder" --clearenv --setenv HOME "$HOME"
    --setenv PATH /usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin --setenv LANG C.UTF-8 --setenv TERM "${TERM:-dumb}"
    --setenv DISPLAY "${DISPLAY:-}" --setenv XAUTHORITY "${XAUTHORITY:-}")

run_in_sandbox() {   # COMMAND...: as the current user, for building and trying the result
    bwrap "${sandbox_options[@]}" "$@"
}

run_in_sandbox_as_root() {   # COMMAND...: "root" is the current user under another name, enough for apt
    # Only one user exists in the sandbox, so changing a file's owner fails; fakeroot (told not to try the
    # real change) lets the packages' install scripts believe it worked.
    bwrap "${sandbox_options[@]}" --unshare-user --uid 0 --gid 0 --setenv HOME /root \
        --setenv DEBIAN_FRONTEND noninteractive --setenv FAKEROOTDONTTRYCHOWN 1 "$@"
}

create_sandbox() {   # downloads, checks and unpacks Ubuntu Base once
    mkdir -p "$sandbox_folder" "$portable_cache_folder" "$portable_output_folder"
    [ -d "$root_filesystem" ] && return 0
    log_step "creating the Ubuntu 22.04 sandbox in $sandbox_folder"
    download_checked "$ubuntu_base_url" "$sandbox_folder/$(basename "$ubuntu_base_url")" "$ubuntu_base_sha256"
    rm -rf "$root_filesystem.new"; mkdir "$root_filesystem.new"
    tar -C "$root_filesystem.new" -xzf "$sandbox_folder/$(basename "$ubuntu_base_url")"
    echo 'APT::Sandbox::User "root";' >"$root_filesystem.new/etc/apt/apt.conf.d/90-no-download-user"
    echo "$(id -un):x:$(id -u):$(id -g)::$HOME:/bin/bash" >>"$root_filesystem.new/etc/passwd"
    mv "$root_filesystem.new" "$root_filesystem"
}

install_packages() {   # runs apt again only when the package list above changed
    local installed_list="$root_filesystem/.revit-packages-installed"
    [ "$(cat "$installed_list" 2>/dev/null)" = "${sandbox_packages[*]}" ] && return 0
    log_step "installing ${#sandbox_packages[@]} build packages with apt (log: $sandbox_folder/apt.log)"
    run_in_sandbox_as_root sh -c 'apt-get update && apt-get install -y --no-install-recommends fakeroot &&
        fakeroot apt-get install -y --no-install-recommends "$@"' sh "${sandbox_packages[@]}" >"$sandbox_folder/apt.log" 2>&1 \
        || { tail -20 "$sandbox_folder/apt.log"; exit 1; }
    mkdir -p "$root_filesystem/usr/local/include/linux"
    download_checked "$ntsync_header_url" "$root_filesystem/usr/local/include/linux/ntsync.h" "$ntsync_header_sha256"
    echo "${sandbox_packages[*]}" >"$installed_list"
}

build_everything() {   # the same steps as on the host, each inside the sandbox
    local shim_name
    log_step "GUI (make)"
    run_in_sandbox make
    for shim_name in installshim gosvcfix; do
        log_step "shim $shim_name.so"
        run_in_sandbox gcc -O2 -shared -fPIC -o "build/$shim_name.so" "backend/$shim_name.c" -ldl
        # From here on the sandbox sees the portable shim in place of the host-built one in backend/.
        sandbox_options+=(--ro-bind "$portable_output_folder/$shim_name.so" "$repository_folder/backend/$shim_name.so")
    done
    log_step "Wine runtime with ntlm_auth and gnutls (backend/winebuild/build.sh; the long step)"
    run_in_sandbox backend/winebuild/build.sh
    log_step "AppImage (build-appimage.sh)"
    run_in_sandbox ./build-appimage.sh
}

check_library_versions() {   # fails when a built file needs a newer C or C++ library than Ubuntu 22.04 has
    local needed_versions allowed_version newest_needed
    # One line per (symbol version, file) that objdump finds in the dynamic symbols of the built files.
    # (objdump reports an error for every file that is not a Linux program, e.g. Windows DLLs: ignored.)
    needed_versions="$({ find "$portable_output_folder" -type f -exec objdump -T {} + 2>/dev/null || true; } | awk '
        /file format/ { file_name = $1; sub(/:$/, "", file_name) }
        match($0, /\(GLIBC(XX)?_[0-9.]+\)/) { print substr($0, RSTART + 1, RLENGTH - 2), file_name }' | sort -uV)"
    for allowed_version in "${newest_allowed_versions[@]}"; do
        newest_needed="$(grep "^${allowed_version%%_*}_" <<<"$needed_versions" | tail -1 || true)"
        log_step "newest ${allowed_version%%_*} version needed: ${newest_needed:-none} (allowed: $allowed_version)"
        [ "$(printf '%s\n' "$allowed_version" "${newest_needed%% *}" | sort -V | tail -1)" = "$allowed_version" ] \
            || { echo "portablebuild: too new for Ubuntu 22.04: $newest_needed" >&2; exit 1; }
    done
}

if [ "${1:-}" = check ]; then check_library_versions; exit; fi
create_sandbox
install_packages
if [ "${1:-}" = run ]; then shift; run_in_sandbox "$@"; exit; fi
build_everything
check_library_versions
log_step "done: $portable_output_folder ($("$portable_output_folder/wine-runtime/bin/wine" --version))"
