#!/bin/sh
# End-to-end check of the prompt chain: real ssh → Bastion binary in askpass mode → unix-socket broker,
# against a throwaway unprivileged sshd on 127.0.0.1:2222. No network, no root, nothing in ~/.ssh touched.
# Usage: scripts/e2e-askpass.sh [path/to/Bastion]   (needs python3 for the stand-in broker)
set -eu
cd "$(dirname "$0")/.."
BIN="$(cd "$(dirname "${1:-.build/debug/Bastion}")" && pwd)/$(basename "${1:-.build/debug/Bastion}")"
T="$(mktemp -d /tmp/bastion-e2e.XXXXXX)"   # short path: unix sockets cap at 104 bytes
SSHD_PID=""; BROKER_PID=""
cleanup() {
  ssh -F "$T/ssh_config" -O exit bastion-e2e >/dev/null 2>&1 || true
  for pid in $SSHD_PID $BROKER_PID; do kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; done || true
  rm -rf "$T"
}
trap cleanup EXIT
pause() { perl -e 'select(undef, undef, undef, 0.1)'; }

ssh-keygen -q -t ed25519 -N '' -f "$T/host_key"
ssh-keygen -q -t ed25519 -N 'pw' -f "$T/client_key" -C e2e
cp "$T/client_key.pub" "$T/authorized_keys"
mkdir -m 700 "$T/cm"

cat > "$T/sshd_config" <<EOF
Port 2222
ListenAddress 127.0.0.1
HostKey $T/host_key
PidFile $T/sshd.pid
AuthorizedKeysFile $T/authorized_keys
PasswordAuthentication no
KbdInteractiveAuthentication no
UsePAM no
StrictModes no
EOF

# Same shape as SSHConfig.render, plus the test key.
cat > "$T/ssh_config" <<EOF
Host bastion-e2e
  HostName 127.0.0.1
  Port 2222
  User $(id -un)
  IdentityFile "$T/client_key"
  IdentitiesOnly yes
  UserKnownHostsFile "$T/known_hosts"
  StrictHostKeyChecking ask
  ControlMaster auto
  ControlPath "$T/cm/%C"
  ControlPersist 60
  ServerAliveInterval 30
  ServerAliveCountMax 3
EOF

/usr/sbin/sshd -D -e -f "$T/sshd_config" 2>"$T/sshd.log" &
SSHD_PID=$!

python3 - "$T/askpass.sock" >"$T/broker.log" 2>&1 <<'PY' &
import json, socket, sys
srv = socket.socket(socket.AF_UNIX)
srv.bind(sys.argv[1]); srv.listen()
while True:
    conn, _ = srv.accept()
    req = json.loads(conn.makefile().readline())
    prompt = req["prompt"]
    print("PROMPT", prompt.strip().splitlines()[-1], flush=True)
    if req["token"] != "e2e": answer = None
    elif "continue connecting" in prompt: answer = "yes"
    elif prompt.startswith("Enter passphrase"): answer = "pw"
    else: answer = None
    conn.sendall((json.dumps({"answer": answer}) + "\n").encode()); conn.close()
PY
BROKER_PID=$!

i=0
until [ -S "$T/askpass.sock" ] && nc -z 127.0.0.1 2222 2>/dev/null; do
  i=$((i + 1)); [ $i -gt 50 ] && { echo "FAIL: sshd/broker did not start"; cat "$T/sshd.log"; exit 1; }
  pause
done

run() {
  SSH_ASKPASS="$BIN" SSH_ASKPASS_REQUIRE=force BASTION_ASKPASS_SOCK="$T/askpass.sock" BASTION_ASKPASS_TOKEN="${TOKEN:-e2e}" \
    ssh -F "$T/ssh_config" bastion-e2e "$@" </dev/null
}

out="$(run echo E2E_OK 2>"$T/ssh1.err")" || { echo "FAIL: first connect"; cat "$T/ssh1.err" "$T/broker.log" "$T/sshd.log"; exit 1; }
[ "$out" = "E2E_OK" ] || { echo "FAIL: unexpected output '$out'"; exit 1; }
grep -q "continue connecting" "$T/broker.log" || { echo "FAIL: host-key prompt did not reach the broker"; exit 1; }
grep -q "Enter passphrase" "$T/broker.log" || { echo "FAIL: passphrase prompt did not reach the broker"; exit 1; }
[ -s "$T/known_hosts" ] || { echo "FAIL: accepted host key was not saved"; exit 1; }
echo "ok 1 - host key confirmed + passphrase answered through Bastion askpass"

prompts_before=$(wc -l <"$T/broker.log")
out="$(run echo AGAIN)"
[ "$out" = "AGAIN" ] && [ "$(wc -l <"$T/broker.log")" -eq "$prompts_before" ] || { echo "FAIL: reconnect prompted again"; exit 1; }
ssh -F "$T/ssh_config" -O check bastion-e2e 2>/dev/null || { echo "FAIL: no ControlMaster"; exit 1; }
echo "ok 2 - second session reuses the ControlMaster, no prompts"

ssh -F "$T/ssh_config" -O exit bastion-e2e >/dev/null 2>&1
if TOKEN=wrong run echo NOPE >/dev/null 2>&1; then echo "FAIL: unknown token was answered"; exit 1; fi
echo "ok 3 - broker refuses an unknown token, ssh aborts"
echo "PASS"
