#!/bin/sh
# Installed as WINE_RUNTIME/bin/ntlm_auth; Wine's NTLM (msv1_0) finds it first in PATH.
# Wine runs ntlm_auth in two ways:
#   client:  --helper-protocol=ntlmssp-client-1 --username=USER --use-cached-creds
#            (a program logging in as the current Windows user, e.g. Steel Connections to LocalDB)
#   server:  --helper-protocol=squid-2.5-ntlmssp
#            (a program checking a login, e.g. SQL Server LocalDB accepting Windows authentication)
# Both normally ask winbindd, which needs root to set up. Given --password, Samba's ntlm_auth instead
# answers as the client with that password and checks logins against it as the server. Both sides
# run in this prefix, so a random password kept in the prefix makes the current user's logins succeed.
# Logins with explicit credentials (a user name and password typed into a program) are passed through
# unchanged and fail against the local server; nothing in Revit's setup uses them locally.
here="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
prefix="$(dirname "$(dirname "$here")")"                     # the runtime lives in PREFIX/wine
[ -f "$prefix/system.reg" ] || prefix="${WINEPREFIX:-$HOME/.wine}"
password_file="$prefix/.revit-ntlm-password"
if [ ! -s "$password_file" ] && [ -d "$prefix" ]; then
    (umask 077; head -c 24 /dev/urandom | base64 >"$password_file.$$" && mv "$password_file.$$" "$password_file")
fi
password="$(cat "$password_file" 2>/dev/null)"
[ -n "$password" ] || echo "ntlm_auth (revit-wine): no password in $password_file; asking winbind instead" >&2

# shortcut: the password is visible in this user's process list (ps), like any ntlm_auth --password;
# upgrade by patching ntlm_auth to read it from a file if other local users matter.
for argument in "$@"; do
    shift
    [ -n "$password" ] || { set -- "$@" "$argument"; continue; }
    case "$argument" in
        --use-cached-creds) set -- "$@" "--password=$password" ;;
        --helper-protocol=squid-2.5-ntlmssp) set -- "$@" "$argument" "--password=$password" ;;
        *) set -- "$@" "$argument" ;;
    esac
done
LD_LIBRARY_PATH="$here/../samba/lib:$here/../lib/host-fallback${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
    exec "$here/../samba/bin/ntlm_auth" --configfile=/dev/null "$@"
