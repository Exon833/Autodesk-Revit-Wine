# Sourced by install.sh, revit.sh and urlhandler.sh (installed as PREFIX/wine/host-fallback.sh) after
# they put the bundled Wine first in PATH. Wine cannot work without gnutls (cryptography, TLS); the
# runtime ships a copy in lib/host-fallback (built by cryptobuild/build.sh). It is used only when the
# host has no libgnutls.so.30, so a host's own, security-updated gnutls stays in charge when it exists.
# REVIT_WINE_HOST_FALLBACK=always uses the shipped copy anyway (for testing it).
revit_wine_fallback_libraries="$WINEPREFIX/wine/lib/host-fallback"
if [ -d "$revit_wine_fallback_libraries" ] && { [ "${REVIT_WINE_HOST_FALLBACK:-}" = always ] ||
    ! { ldconfig -p 2>/dev/null || /sbin/ldconfig -p 2>/dev/null; } | grep -q 'libgnutls\.so\.30 (libc6,x86-64)'; }; then
    export LD_LIBRARY_PATH="$revit_wine_fallback_libraries${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
fi
