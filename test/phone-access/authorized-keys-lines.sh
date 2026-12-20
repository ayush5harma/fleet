#!/usr/bin/env bash
# sync-ssh-keys: what may land in ~/.ssh/authorized_keys from the cloud folder
# (security audit finding 9). Only the KEY is taken from a line, `<type>
# <base64> [comment]`; a line that starts with options (command=, from=,
# permitopen=, environment=), cert-authority, a @marker or a certificate type is
# refused by name of file and never installed, and authorized_keys2 is not
# restored. Scratch HOME and scratch folders only; the throwaway keys are
# generated here with ssh-keygen into the scratch tree.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SYNC="$W/scripts/sync-ssh-keys.sh"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
H="$T/home"; SRC="$T/src"; AK="$H/.ssh/authorized_keys"
mkdir -p "$SRC/authorized_keys.d" "$H/.ssh" "$T/gen"

gen() {  # gen <type-args...> <name> -> prints the public line of a fresh throwaway key
  local name="${*: -1}"; local args=("${@:1:$#-1}")
  ssh-keygen -q "${args[@]}" -N '' -C "$name" -f "$T/gen/$name" </dev/null
  cat "$T/gen/$name.pub"
}
run() { rm -f "$AK"; rm -rf "$H/.local"; HOME="$H" bash "$SYNC" "$SRC" >"$T/out" 2>&1; }
b64() { awk '{print $2}' <<<"$1"; }
inak() { grep -qF "$(b64 "$1")" "$AK" 2>/dev/null; }
# A key line is installed iff its base64 is in the file; this never looks at
# the options text, so a prefix that survived would show as a line that does not
# START with the key type.
bad_starts() { grep -v '^#' "$AK" | grep -v '^[[:space:]]*$' | grep -vcE '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com) ' || true; }

clean="$(gen -t ed25519 clean)"
ecd="$(gen -t ecdsa -b 256 ecdsa_clean)"
rsa="$(gen -t rsa -b 2048 rsa_clean)"
evil1="$(gen -t ed25519 evil_cmd)"
evil2="$(gen -t ed25519 evil_ca)"
evil3="$(gen -t ed25519 evil_mix)"
good3="$(gen -t ed25519 good_mix)"
evil4="$(gen -t ed25519 evil_env)"
evil5="$(gen -t ed25519 evil_marker)"

echo "== clean keys of every supported type land, with their comments =="
printf '%s\n' "$clean" > "$SRC/clean.pub"
printf '%s\n' "$ecd" > "$SRC/ecdsa.pub"
printf '%s\n' "$rsa" > "$SRC/rsa.pub"
run
if inak "$clean"; then ok "ed25519 installed"; else bad "ed25519 installed"; fi
if inak "$ecd"; then ok "ecdsa installed"; else bad "ecdsa installed"; fi
if inak "$rsa"; then ok "rsa installed"; else bad "rsa installed"; fi
is "no line starts with anything but a key type" "$(bad_starts)" "0"
if grep -q 'WARNING' "$T/out"; then bad "a clean run prints no warning"; else ok "a clean run prints no warning"; fi
rm -f "$SRC"/*.pub

echo
echo "== a security-key type is accepted (fabricated blob, parsed by ssh-keygen) =="
sk=$(python3 -I - <<'PY'
import base64, struct
def s(b): return struct.pack(">I", len(b)) + b
blob = s(b"sk-ssh-ed25519@openssh.com") + s(bytes(range(32))) + s(b"ssh:")
print("sk-ssh-ed25519@openssh.com " + base64.b64encode(blob).decode() + " sk@example")
PY
)
printf '%s\n' "$sk" > "$SRC/sk.pub"
run
if inak "$sk"; then ok "sk-ssh-ed25519 installed"; else bad "sk-ssh-ed25519 installed"; fi
rm -f "$SRC"/*.pub

echo
echo "== a command= prefix is refused and nothing of it is installed =="
printf 'command="touch /tmp/pwned-by-test",no-pty %s\n' "$evil1" > "$SRC/cmd.pub"
printf '%s\n' "$clean" > "$SRC/clean.pub"
run
if inak "$evil1"; then bad "the command= key is NOT installed"; else ok "the command= key is NOT installed"; fi
if grep -q 'pwned-by-test' "$AK"; then bad "the options text is NOT installed"; else ok "the options text is NOT installed"; fi
if inak "$clean"; then ok "the clean key beside it still is"; else bad "the clean key beside it still is"; fi
if grep -q 'cmd.pub' "$T/out"; then ok "the refusal names the file"; else bad "the refusal names the file"; fi
if grep -q 'pwned-by-test' "$T/out"; then bad "the refusal never prints the line's content"; else ok "the refusal never prints the line's content"; fi
rm -f "$SRC"/*.pub

echo
echo "== cert-authority, a @marker, environment= and from= are refused =="
printf 'cert-authority %s\n' "$evil2" > "$SRC/ca.pub"
printf '@cert-authority *.example.com %s\n' "$evil5" > "$SRC/marker.pub"
printf 'environment="LD_PRELOAD=/x" %s\n' "$evil4" > "$SRC/env.pub"
printf 'from="*",permitopen="127.0.0.1:1" %s\n' "$evil3" > "$SRC/from.pub"
printf '%s\n' "$clean" > "$SRC/clean.pub"
run
for k in "$evil2" "$evil5" "$evil4" "$evil3"; do
  if inak "$k"; then bad "an option-prefixed key was installed"; else ok "an option-prefixed key was not installed"; fi
done
is "only the clean key is in the file" "$(grep -vc -e '^#' -e '^[[:space:]]*$' "$AK")" "1"
for n in ca.pub marker.pub env.pub from.pub; do
  if grep -q "$n" "$T/out"; then ok "the refusal names $n"; else bad "the refusal names $n"; fi
done
rm -f "$SRC"/*.pub

echo
echo "== a certificate is refused =="
ssh-keygen -q -t ed25519 -N '' -f "$T/gen/ca" </dev/null
ssh-keygen -q -s "$T/gen/ca" -I testcert -n someone "$T/gen/clean.pub" 2>/dev/null
cp "$T/gen/clean-cert.pub" "$SRC/cert.pub"
run
if [ ! -s "$SRC/cert.pub" ]; then bad "the test made a certificate"; fi
if grep -q 'cert-v01' "$AK" 2>/dev/null; then bad "the certificate was NOT installed"; else ok "the certificate was NOT installed"; fi
if grep -q 'cert.pub' "$T/out"; then ok "the refusal names cert.pub"; else bad "the refusal names cert.pub"; fi
rm -f "$SRC"/*.pub

echo
echo "== one good and one bad line in ONE file: the good one lands, the bad one does not =="
{ printf '%s\n' "$good3"; printf 'command="id" %s\n' "$evil3"; } > "$SRC/mixed.pub"
run
if inak "$good3"; then ok "the good line is installed"; else bad "the good line is installed"; fi
if inak "$evil3"; then bad "the bad line is not installed"; else ok "the bad line is not installed"; fi
is "no line starts with anything but a key type" "$(bad_starts)" "0"
if grep -q 'mixed.pub' "$T/out"; then ok "the refusal names mixed.pub"; else bad "the refusal names mixed.pub"; fi
rm -f "$SRC"/*.pub

echo
echo "== blank lines and comment lines in a .pub are not refused and not copied =="
{ printf '# my phone\n\n'; printf '%s\n' "$clean"; printf '\n'; } > "$SRC/c.pub"
run
if inak "$clean"; then ok "the key is installed"; else bad "the key is installed"; fi
if grep -q 'WARNING' "$T/out"; then bad "no warning for blank/comment lines"; else ok "no warning for blank/comment lines"; fi
if grep -q 'my phone' "$AK"; then bad "a comment line from the folder is not copied"; else ok "a comment line from the folder is not copied"; fi
rm -f "$SRC"/*.pub

echo
echo "== the same rule holds for authorized_keys.d/ and the host-local drop-in =="
mkdir -p "$H/.ssh/authorized_keys.d"
printf 'command="id" %s\n' "$evil1" > "$SRC/authorized_keys.d/phone.pub"
printf 'command="id" %s\n' "$evil2" > "$H/.ssh/authorized_keys.d/local.pub"
printf '%s\n' "$clean" > "$SRC/clean.pub"
run
if inak "$evil1" || inak "$evil2"; then bad "neither drop-in installs an option-prefixed key"; else ok "neither drop-in installs an option-prefixed key"; fi
rm -f "$SRC"/*.pub "$SRC"/authorized_keys.d/*.pub "$H"/.ssh/authorized_keys.d/*.pub

echo
echo "== authorized_keys2 is not restored into ~/.ssh (nor reported by --check) =="
printf '%s\n' "$clean" > "$SRC/clean.pub"
printf 'command="id" %s\n' "$evil1" > "$SRC/authorized_keys2"
run
if [ -e "$H/.ssh/authorized_keys2" ]; then bad "authorized_keys2 not restored"; else ok "authorized_keys2 not restored"; fi
HOME="$H" bash "$SYNC" --check "$SRC" >"$T/chk" 2>&1
if grep -q 'authorized_keys2' "$T/chk"; then bad "--check does not ask for authorized_keys2"; else ok "--check does not ask for authorized_keys2"; fi
rm -f "$SRC/authorized_keys2"

echo
echo "== control: other cloud files are still restored (known_hosts, a private key) =="
printf 'example.org ssh-ed25519 AAAA\n' > "$SRC/known_hosts"
cp "$T/gen/clean" "$SRC/clean"
run
if [ -f "$H/.ssh/known_hosts" ] && [ -f "$H/.ssh/clean" ]; then ok "known_hosts and the private key are restored as before"; else bad "known_hosts and the private key are restored as before"; fi

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
