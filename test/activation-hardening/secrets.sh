#!/usr/bin/env bash
# The two activation readers of secrets.env.age when the read fails (reviews
# L6, L7): restore-secrets splits "the key is not here yet" (exit 0, a record
# for `pending`) from "the key does not decrypt the file" (loud, non-zero, and
# in --check mode the preActivation gate), keeps a kubeconfig it replaces and
# leaves an identical one alone; generate-mcp-config keeps configs that carry
# real credentials when the key goes missing, and writes placeholders only
# where there is nothing real to lose, while still deleting the retired
# configs that hold a token. Why age failed is classified from its message
# and the key's state (review round 2, M1): only "no identity matched" is a
# wrong key; a key taken back mid-read, or one that cannot be opened, is not.
#
# A throwaway age identity encrypts a throwaway secrets file in a scratch
# directory; HOME is scratch too. The values are dummies, and still no
# assertion prints one: every check is a grep -q, a cmp or a file mode.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in the output" ;; esac; }
exists() { if [ -e "$1" ]; then echo yes; else echo no; fi; }
mode() { /usr/bin/stat -f %Lp "$1"; }

command -v age >/dev/null 2>&1 && command -v age-keygen >/dev/null 2>&1 || {
  echo "  SKIP  age / age-keygen not on PATH"; echo; echo "0 passed, 0 failed"; exit 77; }

# A host the MCP registry gates a server to, so the generator sees the same
# host gating the real switch gives that Mac; read, not spelled.
HOSTARG="$(jq -r '[.servers[].host // empty][0]' "$W/mcp-registry.json")"

K="$T/keys"; mkdir -p "$K"
age-keygen -o "$K/right.txt" 2>/dev/null; age-keygen -o "$K/wrong.txt" 2>/dev/null
KUBE_V1="apiVersion: v1 # dummy one"; KUBE_V2="apiVersion: v1 # dummy two"
TOKEN="dummy-token-$$"
seal() {  # seal <kubeconfig text>: the scratch secrets.env.age
  printf 'KUBECONFIG_B64=%s\nGH_TOKEN=%s\n' "$(printf '%s' "$1" | base64)" "$TOKEN" \
    | age -r "$(age-keygen -y "$K/right.txt")" -o "$T/secrets.env.age"
}
seal "$KUBE_V1"
H="$T/home"; mkdir -p "$H"; STATUS="$H/.cache/system-config/secrets.status"
restore() {  # restore <key file> [--check]: prints output, returns the status
  HOME="$H" AGE_KEY_FILE="$1" SECRETS_ENC="${ENC:-$T/secrets.env.age}" SC_PATHS_ENV="$T/no-paths" \
    SC_SECRETS_GATE_FILE="$T/gate.off" bash "$W/scripts/restore-secrets.sh" "${@:2}" 2>&1
}

echo "================ 1. the key is not here yet: skip, exit 0, record it ========"
out="$(restore "$K/absent.txt")"; rc=$?
is "exit 0"                                   "$rc" "0"
says "it says it is skipping"                 "$out" "not readable yet (rc=1"
is "the record says unavailable"              "$(cat "$STATUS")" "unavailable rc=1"
is "no kubeconfig was written"                "$(exists "$H/.kube/config")" "no"

echo "================ 2. the key does not decrypt: loud, non-zero ==============="
out="$(restore "$K/wrong.txt" --check)"; rc=$?
is "--check exits with secrets_load's status" "$rc" "4"
says "it says the key does not match"         "$out" "the age key here does not match the file"
says "the gate names its override"            "$out" "sudo touch $T/gate.off"
is "the record says failed"                   "$(cat "$STATUS")" "failed rc=4"
out="$(restore "$K/wrong.txt")"; rc=$?
is "a restore fails the same way"             "$rc" "4"

echo "================ 3. --check with the right key writes nothing ==============="
out="$(restore "$K/right.txt" --check)"; rc=$?
is "exit 0"                                   "$rc" "0"
is "the record is cleared"                    "$(exists "$STATUS")" "no"
is "and no kubeconfig was written"            "$(exists "$H/.kube")" "no"

echo "================ 4. a restore writes 0600, a second run changes nothing ===="
out="$(restore "$K/right.txt")"; rc=$?
is "exit 0"                                   "$rc" "0"
if printf '%s' "$KUBE_V1" | cmp -s - "$H/.kube/config"; then ok "the kubeconfig holds the secrets copy"; else bad "the kubeconfig is not the secrets copy"; fi
is "mode 0600"                                "$(mode "$H/.kube/config")" "600"
before="$(/usr/bin/stat -f '%i %m' "$H/.kube/config")"
out="$(restore "$K/right.txt")"
is "an identical config is left alone"        "$(/usr/bin/stat -f '%i %m' "$H/.kube/config")" "$before"
is "and no backup is made for it"             "$(exists "$H/.kube/config.pre-restore")" "no"
is "it prints nothing"                        "$out" ""

echo "================ 5. a different config is backed up before it is replaced ==="
printf 'local edit\n' > "$H/.kube/config"; chmod 644 "$H/.kube/config"
seal "$KUBE_V2"
out="$(restore "$K/right.txt")"
says "the replacement is announced"           "$out" "previous copy kept as ~/.kube/config.pre-restore"
if printf 'local edit\n' | cmp -s - "$H/.kube/config.pre-restore"; then ok "the backup holds the local edit"; else bad "the backup is not the local edit"; fi
is "the backup is 0600"                       "$(mode "$H/.kube/config.pre-restore")" "600"
if printf '%s' "$KUBE_V2" | cmp -s - "$H/.kube/config"; then ok "the new secrets copy is in place"; else bad "the new secrets copy is not in place"; fi
left=0; for f in "$H/.kube"/.config.*; do [ -e "$f" ] && left=$((left + 1)); done
is "no temp file is left"                     "$left" "0"

echo "================ 6. the generator reads no secret: a lost key changes nothing ="
# Until 2026-11-30 the generator inlined GitHub's and Prometheus's tokens, kept
# the previous configs when the age key could not be read and wrote PLACEHOLDER
# values and a secrets-missing marker when there was nothing to keep. It reads
# no secret now (both servers start through mcp-secret-launcher, which reads
# secrets.env.age at launch), so none of that exists: the key is irrelevant to
# it, and what is asserted is exactly that.
G="$T/ghome"; mkdir -p "$G/.claude"; printf '{}\n' > "$G/.claude.json"
gen() {  # gen <key file>
  HOME="$G" AGE_KEY_FILE="$1" SECRETS_ENC="$T/secrets.env.age" SC_PATHS_ENV="$T/no-paths" \
    SC_CODEX_CLI=0 SC_ANTIGRAVITY_CLI=0 bash "$W/scripts/generate-mcp-config.sh" "$HOSTARG" 2>&1
}
out="$(gen "$K/right.txt")"; rc=$?
is "with the key readable: exit 0"            "$rc" "0"
is "a config is written"                      "$(exists "$G/.claude/.mcp.json")" "yes"
if grep -rqF "$TOKEN" "$G/.claude.json" "$G/.claude" "$G/.config" 2>/dev/null; then bad "a credential reached a generated file"; else ok "no credential reaches any generated file"; fi
snap() { (cd "$G" && find . -type f ! -path './.cache/*' -exec /usr/bin/stat -f '%N' {} + | sort); }
before="$(snap)"
rm -f "$G/.claude/.mcp.json"
out="$(gen "$K/absent.txt")"; rc=$?
is "with the key absent: exit 0"              "$rc" "0"
is "no warning"                               "$(printf '%s\n' "$out" | grep -c 'WARNING')" "0"
is "the config is regenerated, not kept"      "$(exists "$G/.claude/.mcp.json")" "yes"
is "the same set of files is written"         "$(snap)" "$before"
is "no placeholder marker"                    "$(exists "$G/.cache/system-config/mcp-config.secrets-missing")" "no"
is "the generator leaves no secrets record"   "$(exists "$G/.cache/system-config/secrets.status")" "no"
if grep -rqF "$TOKEN" "$G/.claude.json" "$G/.claude" "$G/.config" 2>/dev/null; then bad "a credential reached a generated file"; else ok "and still no credential in any file"; fi
# A marker an earlier generator left is removed, since nothing writes it now.
mkdir -p "$G/.cache/system-config"; : > "$G/.cache/system-config/mcp-config.secrets-missing"
gen "$K/absent.txt" >/dev/null
is "a stale placeholder marker is cleared"    "$(exists "$G/.cache/system-config/mcp-config.secrets-missing")" "no"

echo "================ 7. a Mac with no key and no configs gets them ============="
P="$T/phome"; mkdir -p "$P/.claude"; printf '{}\n' > "$P/.claude.json"
out="$(HOME="$P" AGE_KEY_FILE="$K/absent.txt" SECRETS_ENC="$T/secrets.env.age" SC_PATHS_ENV="$T/no-paths" \
  SC_CODEX_CLI=0 SC_ANTIGRAVITY_CLI=0 bash "$W/scripts/generate-mcp-config.sh" "$HOSTARG" 2>&1)"; rc=$?
is "exit 0"                                   "$rc" "0"
is "it gets them"                             "$(exists "$P/.claude/.mcp.json")" "yes"
is "no marker"                                "$(exists "$P/.cache/system-config/mcp-config.secrets-missing")" "no"
is "and no word about placeholders"           "$(printf '%s\n' "$out" | grep -c 'PLACEHOLDER')" "0"
is "the 0600 rule holds for what was written" "$(mode "$P/.claude.json")" "600"

echo "================ 8. why age failed: only a wrong key is a wrong key ========"
# The lib on its own, so a stand-in age can go first on PATH (the scripts
# seed the real one ahead of it). Every case works on a copy of the right
# key, and nothing prints a value.
lib_load() {  # lib_load <key file> [<dir first on PATH>]: secrets_load's stderr, then rc=<n>
  # shellcheck disable=SC2034  # read by the sourced secrets.sh
  ( unset SC_AGE_KEY; AGE_KEY_FILE="$1"; SECRETS_ENC="${ENC:-$T/secrets.env.age}"
    [ -z "${2:-}" ] || PATH="$2:$PATH"
    # shellcheck source=../../scripts/lib/fs.sh
    . "$W/scripts/lib/fs.sh"
    # shellcheck source=../../scripts/lib/secrets.sh
    . "$W/scripts/lib/secrets.sh"
    # A test double: a key with a .stub marker beside it has no local bytes.
    has_local_bytes() { [ -f "$1" ] && [ ! -e "$1.stub" ]; }
    { secrets_load >/dev/null; } 2>&1; echo "rc=$?" )
}
stand_in() {  # stand_in <dir> <what it does to the key ($3)>: an age that fails after it
  mkdir -p "$1"
  printf '#!/bin/bash\n%s\necho "age: error: failed to read the identity file" >&2\nexit 1\n' "$2" > "$1/age"
  chmod +x "$1/age"
}
out="$(lib_load "$K/wrong.txt")"
says "a wrong key is rc 4"                    "$out" "rc=4"
stand_in "$T/vanish" 'rm -f "$3"'
cp "$K/right.txt" "$K/copy.txt"
out="$(lib_load "$K/copy.txt" "$T/vanish")"
says "a key that vanished mid-read is rc 6"   "$out" "rc=6"
says "and is called not delivered"            "$out" "went away during the read"
stand_in "$T/evict" 'touch "$3.stub"'
cp "$K/right.txt" "$K/copy.txt"
out="$(lib_load "$K/copy.txt" "$T/evict")"
says "a key evicted mid-read is rc 6"         "$out" "rc=6"
rm -f "$K/copy.txt.stub"
cp "$K/right.txt" "$K/locked.txt"; chmod 000 "$K/locked.txt"
out="$(lib_load "$K/locked.txt")"
says "a key that cannot be opened is rc 8"    "$out" "rc=8"
out="$(restore "$K/locked.txt" --check)"; rc=$?
is "and the gate passes it"                   "$rc" "0"
is "recorded as unavailable"                  "$(cat "$STATUS")" "unavailable rc=8"
: > "$K/empty.txt"
out="$(lib_load "$K/empty.txt")"
says "an empty key is rc 9, not 4"            "$out" "rc=9"
head -c 100 "$T/secrets.env.age" > "$T/damaged.age"
out="$(ENC="$T/damaged.age" restore "$K/right.txt" --check)"; rc=$?
is "a damaged ciphertext stops the gate"      "$rc" "9"
says "and is called damaged, not a wrong key" "$out" "9 = the key or the file is damaged"
is "recorded as failed"                       "$(cat "$STATUS")" "failed rc=9"

echo "================ 9. the gate's override ====================================="
out="$(SC_SECRETS_GATE=off restore "$K/wrong.txt" --check)"; rc=$?
is "with the gate off a wrong key passes"     "$rc" "0"
says "loudly"                                 "$out" "the secrets gate is OFF"
says "naming how to turn it back on"          "$out" "sudo rm $T/gate.off"
is "the failure is still recorded"            "$(cat "$STATUS")" "failed rc=4"
out="$(SC_SECRETS_GATE=off restore "$K/wrong.txt")"; rc=$?
is "the override is the gate's alone"         "$rc" "4"
out="$(SC_SECRETS_GATE=off restore "$K/right.txt" --check)"; rc=$?
is "a good key with the gate off passes"      "$rc" "0"
says "and says the override can go"           "$out" "decrypts again"

# The file is found where paths.env says the repository is (SC_SYSTEM_REPO,
# the owner file's repoDir), not at this fleet's own clone path: a flake
# built from template/starter/ lives elsewhere, and its restore looked in a
# directory that does not exist.
echo "================ 10. the repository paths.env declares holds the file ======="
R="$T/elsewhere/my-macs"; mkdir -p "$R"; seal "$KUBE_V1"; cp "$T/secrets.env.age" "$R/secrets.env.age"
printf "SC_SYSTEM_REPO='%s'\n" "$R" > "$T/paths.env"
restore_declared() {  # as restore, with SECRETS_ENC left to the lib
  HOME="$H" AGE_KEY_FILE="$1" SC_PATHS_ENV="$T/paths.env" \
    SC_SECRETS_GATE_FILE="$T/gate.off" bash "$W/scripts/restore-secrets.sh" "${@:2}" 2>&1
}
rm -rf "$H/.kube" "$STATUS"
out="$(restore_declared "$K/right.txt")"; rc=$?
is "exit 0"                                   "$rc" "0"
if printf '%s' "$KUBE_V1" | cmp -s - "$H/.kube/config" 2>/dev/null; then ok "the declared repository's file was decrypted"
else bad "the declared repository's file was not decrypted: $out"; fi

# A repository with no secrets.env.age has no secrets: that is a state, not a
# fault. The switch goes on whether or not a key exists, and the record tells
# `pending` to say how to start one rather than to wait for a key.
echo "================ 11. no secrets.env.age: no secrets, the switch goes on ====="
rm -f "$R/secrets.env.age" "$STATUS"
for key in "$K/absent.txt" "$K/right.txt"; do
  out="$(restore_declared "$key" --check)"; rc=$?
  is "--check exits 0 (key $(basename "$key"))"  "$rc" "0"
  says "it says there is nothing to restore"  "$out" "no secrets.env.age in $R"
  is "the record says none"                   "$(cat "$STATUS" 2>/dev/null)" "none"
done
out="$(restore_declared "$K/right.txt")"; rc=$?
is "a restore exits 0 too"                    "$rc" "0"
is "and the kubeconfig is left as it was"     "$(printf '%s' "$KUBE_V1" | cmp -s - "$H/.kube/config" && echo kept)" "kept"
cp "$T/secrets.env.age" "$R/secrets.env.age"
out="$(restore_declared "$K/right.txt" --check)"
is "a file that appears clears the record"    "$(exists "$STATUS")" "no"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
