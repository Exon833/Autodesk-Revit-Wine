# Checks the bundled ntlm_auth wrapper the way Wine's NTLM (dlls/msv1_0) uses it: one helper as the
# client (current user, --use-cached-creds) and one as the server (squid-2.5-ntlmssp), with no winbind.
# The server must accept the client's login.   Usage: python3 ntlm_login_check.py PATH_TO_ntlm_auth
import subprocess, sys

ntlm_auth = sys.argv[1]

def start_helper(*arguments):
    return subprocess.Popen([ntlm_auth, *arguments], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)

def send(helper, line):
    helper.stdin.write(line + "\n")
    helper.stdin.flush()
    return helper.stdout.readline().strip()

client = start_helper("--helper-protocol=ntlmssp-client-1", "--username=revit-test", "--use-cached-creds")
server = start_helper("--helper-protocol=squid-2.5-ntlmssp")
negotiate_message = send(client, "YR")
challenge_message = send(server, "YR " + negotiate_message[3:])
authenticate_message = send(client, "TT " + challenge_message[3:])
server_verdict = send(server, "KK " + authenticate_message[3:])
client.stdin.close(); server.stdin.close()
print("server verdict:", server_verdict)
sys.exit(0 if server_verdict.startswith("AF ") and server_verdict.endswith("\\revit-test") else 1)
