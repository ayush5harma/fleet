#!/usr/bin/env bash
# remote-access's handling of keys, where a mistake is a security fault: a
# private key pasted at the prompt, a key that is said to be removed and is
# not, a key hiding in a second file or a second line, and a key sshd should
# not be given.
#
#   bash test/remote-access/keys.sh
#
# Scratch HOME and key folder; keys made here; the composition is the real
# scripts/sync-ssh-keys.sh run against them. A file iCloud has evicted is a
# sparse one (size, no blocks), with the download request made to fail. Needs
# jq and python3.
set -uo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PA="$W/scripts/remote-access.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $(printf '%s' "$2" | tail -c 500))" ;; esac; }
lacks() { case "$2" in *"$3"*) bad "$1 (found '$3' in: $(printf '%s' "$2" | tail -c 500))" ;; *) ok "$1" ;; esac; }
for t in jq python3 ssh-keygen; do
  command -v "$t" >/dev/null 2>&1 || { printf 'SKIP  %s is not available here\n0 passed, 0 failed\n' "$t"; exit 77; }
done

mkdir -p "$T/tmp" "$T/keys"
mk() { ssh-keygen -q -t "$1" ${3:+-b "$3"} -N '' -C "$2" -f "$T/keys/$2" </dev/null; }
mk ed25519 one; mk ed25519 two; mk ed25519 three; mk ed25519 fleetmac; mk rsa weak 1024; mk rsa strong 2048
fp()  { ssh-keygen -l -E sha256 -f "$T/keys/$1.pub" | awk '{ print $2 }'; }
pub() { cat "$T/keys/$1.pub"; }
blob() { awk '{ print $2 }' "$T/keys/$1.pub"; }

# fresh [off]: an empty world. `off` turns sshKeySync off in paths.env.
fresh() {
  rm -rf "${T:?}/home" "${T:?}/icloud"
  H="$T/home"; S="$T/icloud/SSH"; D="$S/authorized_keys.d"
  mkdir -p "$H/.ssh" "$D"
  { printf "SC_HOST='testhost'\nSC_REMOTE_SHELL='1'\nSC_SSH_DIR='%s'\n" "$S"
    [ -z "${1:-}" ] || printf "SC_FEATURES_OFF='sshKeySync'\n"
  } >"$T/paths.env"
}
pa() {
  env -i HOME="$T/home" USER="$(id -un)" TMPDIR="$T/tmp" PATH="$PATH" \
    SC_PATHS_ENV="$T/paths.env" PBPASTE_BIN="$T/pbpaste" REMOTE_ACCESS_FETCH_WAIT=1 \
    CLOUD_FETCH_REQUEST_CMD=/usr/bin/false SSH_SYNC_WAIT=1 TMUX_BIN=/usr/bin/false NC_BIN=/usr/bin/false \
    /bin/bash "$PA" "$@"
}
compose() { env -i HOME="$T/home" PATH="$PATH" TMPDIR="$T/tmp" /bin/bash "$W/scripts/sync-ssh-keys.sh" "$T/icloud/SSH" >/dev/null 2>&1; }
accepted() { grep -qF "$(blob "$1")" "$T/home/.ssh/authorized_keys" 2>/dev/null && echo yes || echo no; }
there() { [ -e "$1" ] && echo yes || echo no; }

echo "================ remove-key: said only when the key is gone"
fresh
pub one >"$D/phone.pub"; pub two >"$D/tablet.pub"; compose
is "both accepted to begin with" "$(accepted one) $(accepted two)" "yes yes"
out="$(pa remove-key phone 2>&1)"; is "exit 0" "$?" "0"
is "the file is gone" "$(there "$D/phone.pub")" "no"
is "the composed file no longer holds it" "$(accepted one)" "no"
is "and the other key stays" "$(accepted two)" "yes"
has "it says removed, with the fingerprint" "$out" "Removed $(fp one)"
has "and what other Macs must run" "$out" "sync-ssh-keys"
has "naming them" "$out" "Other Macs"

fresh
pub one >"$D/phone.pub"; compose
out="$(pa remove-key phone 2>&1)"; is "the last key: exit 1, the sync writes no empty file" "$?" "1"
lacks "not said to be removed" "$out" "Removed"
has "said to be still accepted" "$out" "STILL ACCEPTED"
is "and it is" "$(accepted one)" "yes"

fresh off
pub one >"$D/phone.pub"; pub two >"$D/tablet.pub"; compose
out="$(pa remove-key phone 2>&1)"; is "sshKeySync off, key composed: exit 1" "$?" "1"
has "still accepted" "$out" "STILL ACCEPTED"
has "with the command" "$out" "sync-ssh-keys"
lacks "not said to be removed" "$out" "Removed"

fresh off
pub one >"$D/phone.pub"
out="$(pa remove-key phone 2>&1)"; is "never composed: checked, and removed" "$?" "0"
has "said so" "$out" "Removed $(fp one)"

fresh
pub one >"$D/phone.pub"; pub two >"$D/tablet.pub"; compose
mv "$H/.ssh/authorized_keys" "$H/managed"; ln -s "$H/managed" "$H/.ssh/authorized_keys"
out="$(pa remove-key phone 2>&1)"; is "a composed file the sync will not rewrite: exit 1" "$?" "1"
has "still accepted" "$out" "STILL ACCEPTED"

fresh
pub one >"$D/phone.pub"; pub two >"$D/tablet.pub"; compose
rm "$D/phone.pub"; truncate -s 100 "$D/phone.pub"
out="$(pa remove-key phone 2>&1)"; is "a .pub that cannot be read: exit 1" "$?" "1"
lacks "not said to be removed" "$out" "Removed"
has "says it may still be accepted" "$out" "may still be accepted"
is "the file is left to try again" "$(there "$D/phone.pub")" "yes"

fresh
pub one >"$D/phone.pub"; pub two >"$D/tablet.pub"; compose
truncate -s 100 "$D/other.pub"
out="$(pa remove-key phone 2>&1)"; is "another file that cannot be read: exit 1" "$?" "1"
lacks "not said to be removed" "$out" "Removed"
has "naming the file" "$out" "other.pub"
is "what could be withdrawn was" "$(there "$D/phone.pub") $(accepted one)" "no no"

fresh
pub one >"$D/phone.pub"; pub two >"$D/tablet.pub"; pub one >"$S/id_fleet.pub"; compose
out="$(pa remove-key phone 2>&1)"; is "also one of the fleet's own keys: exit 1" "$?" "1"
has "names the file that keeps it" "$out" "id_fleet.pub"
is "which is left alone" "$(there "$S/id_fleet.pub")" "yes"

fresh off
pub one >"$D/phone.pub"; pub two >"$D/tablet.pub"; compose
pa remove-key phone >/dev/null 2>&1; compose
out="$(pa remove-key "$(fp one)" 2>&1)"; is "checking by fingerprint after the sync: exit 0" "$?" "0"
has "and it says the key is not accepted" "$out" "Not accepted on this Mac"

fresh
pub two >"$D/tablet.pub"; compose
printf 'command="id" %s\n' "$(pub one)" >>"$H/.ssh/authorized_keys"
out="$(pa remove-key "$(fp one)" 2>&1)"; is "only on a hand-made line with options: exit 1" "$?" "1"
has "still accepted" "$out" "STILL ACCEPTED"

echo "================ remove-key: every copy of the key, by name or fingerprint"
fresh
pub one >"$D/phone.pub"; pub one >"$D/phone 2.pub"; pub two >"$D/tablet.pub"; compose
out="$(pa remove-key phone 2>&1)"; is "an iCloud conflict copy: exit 0" "$?" "0"
is "both files go" "$(there "$D/phone.pub") $(there "$D/phone 2.pub")" "no no"
is "and the key with them" "$(accepted one)" "no"
has "each file is named" "$out" "phone 2.pub"

fresh
pub one >"$D/phone 2.pub"; pub two >"$D/tablet.pub"; compose
has "keys lists the spaced name" "$(pa keys)" "phone 2  "
pa remove-key "phone 2" >/dev/null 2>&1; is "and remove-key takes it" "$?" "0"
is "gone" "$(accepted one)" "no"

fresh
pub one >"$D/phone.pub"; { pub two; pub one; } >"$D/bundle.pub"; pub three >"$D/tablet.pub"; compose
out="$(pa remove-key "$(fp one)" 2>&1)"; is "by fingerprint: exit 0" "$?" "0"
is "the file holding it alone is deleted" "$(there "$D/phone.pub")" "no"
is "a file with another key keeps that key" "$(cat "$D/bundle.pub")" "$(pub two)"
is "only the named key is withdrawn" "$(accepted one) $(accepted two) $(accepted three)" "no yes yes"
has "and it says the file was rewritten" "$out" "bundle.pub"

fresh
{ pub one; pub two; } >"$D/phone.pub"; pub one >"$D/copy.pub"; pub three >"$D/tablet.pub"; compose
pa remove-key phone >/dev/null 2>&1; is "by the name of a two-key file: exit 0" "$?" "0"
is "both its keys go, and their copies" "$(accepted one) $(accepted two) $(there "$D/copy.pub")" "no no no"

pa remove-key nosuch >/dev/null 2>&1; is "an unknown name: exit 1" "$?" "1"
pa remove-key "SHA256:notakey" >/dev/null 2>&1; is "an unknown fingerprint: exit 1" "$?" "1"
pa remove-key "../tablet" >/dev/null 2>&1; is "a path: exit 2" "$?" "2"
is "nothing else touched" "$(there "$D/tablet.pub")" "yes"

echo "================ keys lists every line"
fresh
{ pub one; printf '# a comment\n\n'; pub two; printf 'command="id" %s\n' "$(pub three)"; } >"$D/phone.pub"
out="$(pa keys)"
has "the first key" "$out" "$(fp one)"
has "the second" "$out" "$(fp two)"
has "the file is flagged" "$out" "holds 2 keys"
has "and the line the sync will not install is named" "$out" "not a plain key line"
has "add-key sees a key on a later line" "$(pa add-key other <"$T/keys/two.pub")" "Already enrolled as phone"
pub one >"$H/.ssh/authorized_keys"
has "status counts a later line that is not accepted" "$(pa status 2>&1)" "1 not in ~/.ssh/authorized_keys yet"

echo "================ RSA under 2048 bits"
fresh
out="$(pa add-key <"$T/keys/weak.pub" 2>&1)"; is "1024-bit: refused" "$?" "1"
has "says why" "$out" "2048"
is "nothing saved" "$(find "$D" -type f | wc -l | tr -d ' ')" "0"
pa add-key <"$T/keys/strong.pub" >/dev/null 2>&1; is "2048-bit: enrolled" "$?" "0"
pub weak >"$D/old.pub"
has "one dropped in by hand is flagged" "$(pa keys)" "under 2048 bits"

echo "================ a key pasted at the prompt"
fresh
# paste <file>: add-key under a terminal, the file typed in one write at its
# prompt, then whatever the shell behind it can still read. Prints one JSON.
paste() {
  python3 -I - "$PA" "$T" "$1" <<'PY'
import json, os, pty, sys, time
pa, T, src = sys.argv[1:]
data = open(src, "rb").read()
env = {"HOME": T + "/home", "PATH": os.environ["PATH"], "TMPDIR": T + "/tmp", "SC_PATHS_ENV": T + "/paths.env", "TERM": "dumb"}
# The shell stands for the owner's: anything add-key leaves unread is its input.
script = ('/bin/bash "$0" add-key; echo "RC=$?"; IFS= read -r -t 10 l; echo "LEFT=[$l]"; '
          'while IFS= read -r -t 2 l; do echo "MORE=[$l]"; done; stty -a </dev/tty | tr " " "\\n" | grep -E "^-?(echo|icanon)$" | tr "\\n" " "; echo END')
pid, fd = pty.fork()
if pid == 0:
    os.execve("/bin/bash", ["/bin/bash", "-c", script, pa], env)
os.set_blocking(fd, False)
out = b""
def pump(until, limit=30):
    global out
    end = time.time() + limit
    while time.time() < end and until not in out:
        try:
            chunk = os.read(fd, 65536)
            if not chunk: break
            out += chunk
        except BlockingIOError: time.sleep(0.02)
        except OSError: break
    return until in out
def send(b):
    while b:
        try: b = b[os.write(fd, b):]
        except BlockingIOError:
            pump(b"\0never", 0.05)
pump(b"press Return")
time.sleep(0.3)
send(data)
pump(b"RC=")
time.sleep(0.2)
send(b"\n")
pump(b"END")
# macOS holds an exiting process until its terminal output is read, so a plain
# waitpid can hang (measured 2026-12-28): read to the end, then close.
pump(b"\0never", 2)
try: os.kill(pid, 9)
except OSError: pass
os.close(fd)
os.waitpid(pid, 0)
print(json.dumps(out.decode("utf-8", "replace").replace("\r", "")))
PY
}
screen() { paste "$1" | jq -r .; }
# Line 3 of a private key file is key material, never a header.
mk ed25519 pasted; body="$(sed -n 3p "$T/keys/pasted")"
for tail in newline none; do
  if [ "$tail" = newline ]; then cp "$T/keys/pasted" "$T/in"; else printf '%s' "$(cat "$T/keys/pasted")" >"$T/in"; fi
  out="$(screen "$T/in")"
  has "private key ($tail at the end): refused" "$out" "RC=1"
  has "private key ($tail): says what it was" "$out" "PRIVATE key was pasted"
  has "private key ($tail): when to treat it as exposed" "$out" "only if"
  has "private key ($tail): nothing reaches the shell" "$out" "LEFT=[]"
  lacks "private key ($tail): not one more line either" "$out" "MORE=["
  lacks "private key ($tail): never shown" "$out" "$body"
  has "private key ($tail): the terminal is as it was" "$out" "icanon echo END"
done
{ printf '\n'; cat "$T/keys/pasted"; } >"$T/in"; out="$(screen "$T/in")"
has "a blank line first: still refused" "$out" "RC=1"
lacks "and none of it reaches the shell" "$out" "MORE=["
lacks "or the screen" "$out" "$body"
{ pub two; pub three; } >"$T/in"; out="$(screen "$T/in")"
has "two public keys: refused" "$out" "more than one line"
has "and both are consumed" "$out" "LEFT=[]"
is "nothing was saved by any of those" "$(find "$D" -type f | wc -l | tr -d ' ')" "0"
pub one >"$T/in"; out="$(screen "$T/in")"
has "one public key: enrolled" "$out" "Enrolled one "
# A terminal line in canonical mode ends at 1024 bytes on macOS.
printf '%s %s\n' "$(awk '{ print $1, $2 }' "$T/keys/two.pub")" "$(printf 'c%.0s' $(seq 1 1500))" >"$T/in"
out="$(screen "$T/in")"; has "a line longer than 1024 bytes: enrolled whole" "$out" "RC=0"
printf '#!/bin/sh\ncat "%s/keys/pasted"\n' "$T" >"$T/pbpaste"; chmod 755 "$T/pbpaste"
has "a private key on the clipboard: refused the same way" "$(pa add-key --clipboard 2>&1)" "PRIVATE key was pasted"

# The installed layout: no `.sh` on any name, `lib` beside the commands.
I="$T/installed"; mkdir -p "$I"
cp "$W/scripts/remote-access.sh" "$I/remote-access"; ln -s "$W/scripts/lib" "$I/lib"
printf '#!/bin/bash\nprintf "%%s\\n" "$1" >"%s/sync.called"\n' "$T" >"$I/sync-ssh-keys"; chmod 755 "$I/remote-access" "$I/sync-ssh-keys"
printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIInstalledLayoutKeyForTheSyncTestOnly0000000 t\n' >"$T/icloud/SSH/authorized_keys.d/installed-layout.pub"
rm -f "$T/sync.called"
out="$(PA="$I/remote-access" pa remove-key installed-layout 2>&1)"
is "installed, remove-key finds the sync beside it" "$(cat "$T/sync.called" 2>/dev/null)" "$T/icloud/SSH"
case "$out" in *"No such file"*) is "and prints no missing-file error" "printed" "silent" ;; *) is "and prints no missing-file error" ok ok ;; esac

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
