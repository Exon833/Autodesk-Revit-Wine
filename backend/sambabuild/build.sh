#!/usr/bin/env bash
# Builds Samba's ntlm_auth into the bundled Wine runtime, so Windows logins (NTLM) work without
# setting up winbind as root. Wine's NTLM (msv1_0) runs "ntlm_auth" from PATH; the wrapper
# ntlm_auth.sh, installed as RUNTIME/bin/ntlm_auth, starts this build with a per-prefix password.
# See ntlm_auth.sh for why that is enough for SQL Server LocalDB (Steel Connections).
#
#   build.sh [RUNTIME_FOLDER] [BUILD_FOLDER]
#     RUNTIME_FOLDER  default: ../../build/wine-runtime (made by ../winebuild/build.sh, which calls this)
#     BUILD_FOLDER    default: ~/.cache/revit-wine-installer/samba-bundle (about 1 GB)
#
# Needs curl, python3, perl, a C compiler and zlib development files. gnutls comes from
# ../cryptobuild/build.sh (run first, into the sibling folder crypto-bundle) and Parse::Yapp (Samba's IDL
# compiler) from CPAN; nothing is installed system-wide.
set -euo pipefail
script_folder="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
backend_folder="$(dirname "$script_folder")"
runtime_folder="${1:-$(dirname "$backend_folder")/build/wine-runtime}"
build_folder="${2:-${XDG_CACHE_HOME:-$HOME/.cache}/revit-wine-installer/samba-bundle}"
[ -x "$runtime_folder/bin/wine" ] || { echo "sambabuild: no Wine runtime in $runtime_folder" >&2; exit 1; }

samba_version=4.25.2
samba_url="https://download.samba.org/pub/samba/stable/samba-$samba_version.tar.gz"
samba_sha256=d9b01dace5cadbc39f103eec4def471edce9af6c84f5ade95ecf47ddf0509f26
yapp_url="https://cpan.metacpan.org/authors/id/W/WB/WBRASWELL/Parse-Yapp-1.21.tar.gz"
yapp_sha256=3810e998308fba2e0f4f26043035032b027ce51ce5c8a52a8b8e340ca65f13e5

download_checked() {   # URL FILE SHA256
    [ -f "$2" ] && [ "$(sha256sum "$2" | cut -d' ' -f1)" = "$3" ] && return 0
    curl -fL --retry 3 -o "$2.part" "$1"
    [ "$(sha256sum "$2.part" | cut -d' ' -f1)" = "$3" ] || { echo "sambabuild: checksum mismatch for $1" >&2; exit 1; }
    mv "$2.part" "$2"
}

# Samba requires gnutls; build it against the copy the runtime ships (lib/host-fallback).
crypto_build_folder="$(dirname "$build_folder")/crypto-bundle"
"$backend_folder/cryptobuild/build.sh" "$runtime_folder" "$crypto_build_folder"
crypto_install="$crypto_build_folder/install"

mkdir -p "$build_folder"
download_checked "$samba_url" "$build_folder/samba-$samba_version.tar.gz" "$samba_sha256"
download_checked "$yapp_url" "$build_folder/Parse-Yapp-1.21.tar.gz" "$yapp_sha256"
source_folder="$build_folder/samba-$samba_version"
[ -d "$source_folder" ] || tar -C "$build_folder" -xzf "$build_folder/samba-$samba_version.tar.gz"
# libbsd only supplies setproctitle/closefrom/strlcpy here, which glibc or Samba's own replacements cover;
# pointing those checks at a library that does not exist keeps ntlm_auth off a host library some lack.
sed -i "s/'bsd', headers=/'revit_no_libbsd', headers=/" "$source_folder/lib/replace/wscript"
[ -d "$build_folder/Parse-Yapp-1.21" ] || tar -C "$build_folder" -xzf "$build_folder/Parse-Yapp-1.21.tar.gz"
mkdir -p "$build_folder/tools" && install -m 755 "$build_folder/Parse-Yapp-1.21/yapp" "$build_folder/tools/yapp"
# ICU (only used for UTF-8 normalisation, not by ntlm_auth) carries its version in the library name, so a
# build linked to it fails on hosts with another ICU; Samba finds it through pkg-config, so hide it there.
printf '#!/bin/sh\ncase " $* " in *" icu-"*) exit 1 ;; esac\nexec /usr/bin/pkg-config "$@"\n' >"$build_folder/tools/pkg-config"
chmod +x "$build_folder/tools/pkg-config"
export PERL5LIB="$build_folder/Parse-Yapp-1.21/lib${PERL5LIB:+:$PERL5LIB}" PATH="$build_folder/tools:$PATH"
export PKG_CONFIG_PATH="$crypto_install/lib/pkgconfig" LD_LIBRARY_PATH="$crypto_install/lib"

# Only the NTLM client/server helper is needed: no AD, LDAP, printing, Python or system integration.
# All Samba libraries are bundled (not taken from the host) and found through LD_LIBRARY_PATH set by
# the wrapper, so the build runs from wherever the runtime is copied.
cd "$source_folder"
configure_options=(--prefix=/opt/revit-wine/samba --without-ad-dc --without-ads --without-ldap --without-pam
    --without-systemd --without-acl-support --without-libarchive --without-json --without-quotas --without-gpgme
    --without-ldb-lmdb --disable-python --disable-cups --disable-iprint --bundled-libraries=ALL
    --disable-rpath --disable-rpath-install --disable-rpath-private-install)
configure_stamp="${configure_options[*]} no-icu no-libbsd gnutls=$crypto_install"
if [ "$(cat "$build_folder/configured-with" 2>/dev/null)" != "$configure_stamp" ]; then
    ./configure "${configure_options[@]}" >"$build_folder/configure.log" 2>&1 \
        || { tail -20 "$build_folder/configure.log"; exit 1; }
    echo "$configure_stamp" >"$build_folder/configured-with"
fi
PYTHONHASHSEED=1 ./buildtools/bin/waf build --targets=ntlm_auth -j"$(nproc)" >"$build_folder/make.log" 2>&1 \
    || { tail -30 "$build_folder/make.log"; exit 1; }

# Copy ntlm_auth and exactly the Samba libraries it loads (host system libraries stay the host's).
samba_runtime="$runtime_folder/samba"
rm -rf "$samba_runtime.new"; mkdir -p "$samba_runtime.new/bin" "$samba_runtime.new/lib"
cp bin/default/source3/utils/ntlm_auth "$samba_runtime.new/bin/"
LD_LIBRARY_PATH="$(find "$source_folder/bin/default" -name '*.so*' -printf '%h\n' | sort -u | paste -sd:):$crypto_install/lib" \
    ldd bin/default/source3/utils/ntlm_auth | awk -v build="$source_folder/bin" 'index($3, build) == 1 {print $3}' \
    | xargs -r cp -L -t "$samba_runtime.new/lib/"
strip --strip-unneeded "$samba_runtime.new/bin/ntlm_auth" "$samba_runtime.new/lib/"*
# Apart from the shipped libraries, ntlm_auth may only use libraries every Linux desktop has.
! LD_LIBRARY_PATH="$samba_runtime.new/lib:$runtime_folder/lib/host-fallback" ldd "$samba_runtime.new/bin/ntlm_auth" \
    | grep -vE "$runtime_folder/|linux-vdso|ld-linux|lib(c|m|z|cap|resolv|gcc_s)\.so" \
    || { echo "sambabuild: ntlm_auth needs the host libraries above" >&2; exit 1; }
rm -rf "$samba_runtime"; mv "$samba_runtime.new" "$samba_runtime"
install -m 755 "$script_folder/ntlm_auth.sh" "$runtime_folder/bin/ntlm_auth"

# install.sh re-copies the runtime into the prefix when this stamp changes.
stamp="$runtime_folder/.revit-wine-build"
grep -v '^samba ' "$stamp" >"$stamp.new" 2>/dev/null || true
echo "samba $samba_version ntlm_auth" >>"$stamp.new"; mv "$stamp.new" "$stamp"
"$runtime_folder/bin/ntlm_auth" --version 2>/dev/null   # no prefix here, so no password: just proves it starts
