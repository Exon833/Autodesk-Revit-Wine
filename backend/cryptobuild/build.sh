#!/usr/bin/env bash
# Builds gnutls and the libraries it needs (nettle, gmp, libtasn1) for the bundled Wine runtime.
# gnutls is the one host library the runtime cannot do without and cannot work around: Wine's bcrypt
# and schannel use it for RSA/ECC and TLS (.NET cryptography, the Autodesk sign-in and downloads), and
# Samba's ntlm_auth links it. The libraries go to RUNTIME/lib/host-fallback, which host-fallback.sh puts
# in front of the library path only on hosts without their own libgnutls.so.30; ntlm_auth always uses them.
#
#   build.sh [RUNTIME_FOLDER] [BUILD_FOLDER]
#     RUNTIME_FOLDER  default: ../../build/wine-runtime
#     BUILD_FOLDER    default: ~/.cache/revit-wine-installer/crypto-bundle; headers and pkg-config files
#                     for building Samba against these libraries end up in BUILD_FOLDER/install
#
# Needs curl, a C compiler, make and m4. Takes about 3 minutes on 16 cores.
set -euo pipefail
script_folder="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
backend_folder="$(dirname "$script_folder")"
runtime_folder="${1:-$(dirname "$backend_folder")/build/wine-runtime}"
build_folder="${2:-${XDG_CACHE_HOME:-$HOME/.cache}/revit-wine-installer/crypto-bundle}"
[ -x "$runtime_folder/bin/wine" ] || { echo "cryptobuild: no Wine runtime in $runtime_folder" >&2; exit 1; }

# name, URL, SHA-256 (checked against Arch Linux's package recipes; gmp against Linux From Scratch).
# Same versions as the host the runtime was tested on.
sources=(
    "gmp-6.3.0       https://ftp.gnu.org/gnu/gmp/gmp-6.3.0.tar.xz                      a3c2b80201b89e68616f4ad30bc66aee4927c3ce50e33929ca819d5c43538898"
    "nettle-4.0      https://ftp.gnu.org/gnu/nettle/nettle-4.0.tar.gz                  3addbc00da01846b232fb3bc453538ea5468da43033f21bb345cb1e9073f5094"
    "libtasn1-4.21.0 https://ftp.gnu.org/gnu/libtasn1/libtasn1-4.21.0.tar.gz          1d8a444a223cc5464240777346e125de51d8e6abf0b8bac742ac84609167dc87"
    "gnutls-3.8.14   https://www.gnupg.org/ftp/gcrypt/gnutls/v3.8/gnutls-3.8.14.tar.xz 7e2d258071f5db9620aa7ff34259331d004f7beafa3eb18560cfaf60acfbf02a"
)
# Each library is configured without optional extras (documentation, tools, PKCS#11, TPM, IDN,
# compression): Wine and ntlm_auth use none of them. gmp and nettle are built "fat" (CPU features picked
# at run time), so the libraries run on any x86-64 CPU, not only on the build machine's.
# gmp 6.3.0's configure tests are older C that GCC 15's default C23 rejects ("too many arguments").
configure_options_gmp=(--enable-fat "CC=${CC:-gcc} -std=gnu17")
configure_options_nettle=(--enable-fat --disable-documentation --disable-openssl)
configure_options_libtasn1=(--disable-doc)
configure_options_gnutls=(--disable-doc --disable-tools --disable-tests --disable-cxx --disable-nls
    --disable-libdane --without-p11-kit --without-tpm --without-tpm2 --without-idn --with-included-unistring
    --without-brotli --without-zstd --without-zlib --without-leancrypto)

install_folder="$build_folder/install"
mkdir -p "$build_folder" "$install_folder"
export PKG_CONFIG_PATH="$install_folder/lib/pkgconfig" CPPFLAGS="-I$install_folder/include"
export LDFLAGS="-L$install_folder/lib" LD_LIBRARY_PATH="$install_folder/lib"
for source in "${sources[@]}"; do
    read -r name url sha256 <<<"$source"
    archive="$build_folder/$(basename "$url")"
    if ! [ -f "$archive" ] || [ "$(sha256sum "$archive" | cut -d' ' -f1)" != "$sha256" ]; then
        curl -fL --retry 3 -o "$archive.part" "$url"
        [ "$(sha256sum "$archive.part" | cut -d' ' -f1)" = "$sha256" ] || { echo "cryptobuild: checksum mismatch for $url" >&2; exit 1; }
        mv "$archive.part" "$archive"
    fi
    [ -f "$build_folder/$name/.revit-installed" ] && continue
    [ -d "$build_folder/$name" ] || tar -C "$build_folder" -xf "$archive"
    options_variable="configure_options_${name%-*}[@]"
    (cd "$build_folder/$name" &&
        ./configure --prefix="$install_folder" --libdir="$install_folder/lib" --disable-static \
            "${!options_variable}" >configure.log 2>&1 &&
        make -j"$(nproc)" >make.log 2>&1 && make install >install.log 2>&1) \
        || { echo "cryptobuild: $name failed, see $build_folder/$name/*.log" >&2; tail -n 20 "$build_folder/$name/"*.log >&2; exit 1; }
    touch "$build_folder/$name/.revit-installed"
done

# Only the shared libraries go into the runtime; headers and pkg-config files stay in the build folder.
fallback_folder="$runtime_folder/lib/host-fallback"
rm -rf "$fallback_folder.new"; mkdir -p "$fallback_folder.new"
cp -P "$install_folder"/lib/lib{gmp,nettle,hogweed,tasn1,gnutls}.so.* "$fallback_folder.new/"
find "$fallback_folder.new" -type f -exec strip --strip-unneeded {} +
rm -rf "$fallback_folder"; mv "$fallback_folder.new" "$fallback_folder"
install -m 644 "$script_folder/host-fallback.sh" "$runtime_folder/host-fallback.sh"
# Every library must resolve inside the folder or against the C library only.
! LD_LIBRARY_PATH="$fallback_folder" ldd "$fallback_folder/libgnutls.so.30" | grep -vE 'host-fallback|libc\.so|ld-linux|linux-vdso' \
    || { echo "cryptobuild: libgnutls needs the host libraries above" >&2; exit 1; }
# install.sh re-copies the runtime into the prefix when this stamp changes.
stamp="$runtime_folder/.revit-wine-build"
grep -v '^gnutls ' "$stamp" >"$stamp.new" 2>/dev/null || true
echo "gnutls 3.8.14 (nettle 4.0, gmp 6.3.0, libtasn1 4.21.0) for hosts without one" >>"$stamp.new"; mv "$stamp.new" "$stamp"
echo "built $fallback_folder ($(find "$fallback_folder" -type f | wc -l) libraries)"
