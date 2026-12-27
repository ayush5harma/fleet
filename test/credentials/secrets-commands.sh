#!/usr/bin/env bash
# secrets-init, secrets-edit and secrets-doctor never lose a secret, and say
# the truth about one that is missing (2026-12-27). Each loss below was
# reproduced against the old scripts first:
#   - Ctrl-C during secrets-init: its INT trap cleaned up and returned, so the
#     run went on and encrypted what it had left over the only copy;
#   - secrets-init run again: an old Keychain token replaced a newer one;
#   - secrets-edit with a key that does not open the file: the editor opened
#     empty, and what was saved went over the original, encrypted to that key;
#   - secrets-init with a value over 1 MiB: awk did not start, and its empty
#     output was encrypted over everything;
#   - an editor that failed after emptying the file: saved, with "Done".
# Scratch HOME, keys, ciphertext and flake; security(1) is a stub, so no real
# keychain is read. Every value here is an invented marker.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
for t in age age-keygen; do command -v "$t" >/dev/null 2>&1 || { echo "SKIP: $t is not installed"; exit 77; }; done
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

F="$T/flake"; mkdir -p "$F/scripts" "$T/bin" "$T/home" "$T/tmp"
cp -R "$W/scripts/lib" "$F/scripts/lib"
cp "$W"/scripts/secrets-{init,edit,doctor}.sh "$F/scripts/"
cp "$W/secrets.env.example" "$F/"; : > "$F/flake.nix"
age-keygen -o "$T/right" 2>/dev/null; age-keygen -o "$T/wrong" 2>/dev/null
KEY="$T/right"; ENC="$F/secrets.env.age"
seed() { printf 'GH_TOKEN=newer\nES_URL=\nPROM_URL=kept\n' | age -r "$(age-keygen -y "$T/right")" -o "$ENC"; cp "$ENC" "$T/before"; }
value() { age -d -i "$T/right" "$ENC" 2>/dev/null | sed -n "s/^$1=//p"; }
same() { cmp -s "$ENC" "$T/before"; }

# The Keychain holds an old token and an address. With STUB_WAIT it signals
# that it was asked, then waits, so that Ctrl-C lands in the middle of a run.
cat > "$T/bin/security" <<'STUB'
#!/bin/sh
[ -z "${STUB_WAIT:-}" ] || { : > "$STUB_WAIT"; sleep 2; }
case "$*" in *kubeconfig*) [ -z "${STUB_BIG:-}" ] || cat "$STUB_BIG" ;; *mcp-github*) echo older ;; *mcp-elasticsearch*url*) echo from-keychain ;; esac
STUB
printf '#!/bin/sh\necho ADDED=1 >> "$1"\n' > "$T/bin/editor"
chmod +x "$T/bin/security" "$T/bin/editor"
sc() {   # sc <command> [args]: out, rc
  local c="$1"; shift
  out="$(env -i HOME="$T/home" USER=testuser TMPDIR="$T/tmp" PATH="$T/bin:$PATH" SC_PATHS_ENV="$T/none.env" SC_SYSTEM_REPO="$F" \
    SC_AGE_KEY="$KEY" AGE_KEY_FILE="$KEY" SECRETS_ENC="$ENC" EDITOR="${ED:-$T/bin/editor}" STUB_BIG="${BIG:-}" bash "$F/scripts/$c.sh" "$@" 2>&1)"; rc=$?
}

echo "================ 1. secrets-init on a file that exists"
seed; sc secrets-init
is "it succeeds" "$rc" 0
is "a value already there is not replaced by the Keychain's" "$(value GH_TOKEN)" newer
is "a blank one is filled from it" "$(value ES_URL)" from-keychain
is "what it does not know stays" "$(value PROM_URL)" kept
case "$out" in *"Imported: ES_URL"*) ok "it names what it took, and only that" ;; *) bad "it does not name what it took: $out" ;; esac

head -c 1500000 /dev/zero | tr '\0' 'k' > "$T/big"
seed; BIG="$T/big"; sc secrets-init; BIG=""
is "a value of 1.5 MB goes in" "$rc:$(value KUBECONFIG_B64 | tr -d '\n' | wc -c | tr -d ' ')" "0:1500000"
is "and the others are still there" "$(value GH_TOKEN):$(value PROM_URL)" "newer:kept"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/awk"; chmod +x "$T/bin/awk"
seed; sc secrets-init; rm -f "$T/bin/awk"
[ "$rc" -ne 0 ] && same && ok "a tool that fails on the way stops it, with the file untouched" || bad "a failed tool was passed over (rc=$rc)"

echo "================ 2. secrets-init interrupted"
seed
# A process group of its own, so that the signal is what a terminal sends at
# Ctrl-C: every process of the run gets it, this test does not. perl also puts
# SIGINT back to its default: a run started in the background inherits it
# ignored, and a shell cannot trap a signal it was born ignoring.
perl -e '$SIG{INT} = "DEFAULT"; setpgrp(0, 0); exec @ARGV' env -i HOME="$T/home" USER=testuser TMPDIR="$T/tmp" PATH="$T/bin:$PATH" SC_PATHS_ENV="$T/none.env" SC_SYSTEM_REPO="$F" \
  SC_AGE_KEY="$KEY" STUB_WAIT="$T/asked" bash "$F/scripts/secrets-init.sh" > "$T/int.out" 2>&1 &
pid=$!
i=0; while [ ! -e "$T/asked" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i+1)); done
[ -e "$T/asked" ] && ok "the run is in the middle of its Keychain reads" || bad "the run never got to the Keychain"
kill -INT -"$pid" 2>/dev/null; wait "$pid"; rc=$?
[ "$rc" -ne 0 ] && ok "it stops (rc=$rc)" || bad "it carried on and exited 0"
same && ok "the encrypted file is untouched" || bad "the encrypted file was rewritten"
is "no plaintext is left" "$(find "$T/tmp" -mindepth 1 | wc -l | tr -d ' ')" 0

echo "================ 3. secrets-edit with a key that does not open the file"
seed; KEY="$T/wrong"
sc secrets-edit
[ "$rc" -ne 0 ] && ok "the editor's route stops (rc=$rc)" || bad "the editor's route exited 0"
same && ok "the encrypted file is untouched" || bad "the encrypted file was replaced"
case "$out" in *"does not open"*"nothing was changed"*) ok "it says which key and that nothing changed" ;; *) bad "it does not say why: $out" ;; esac
sc secrets-edit --set A=1
[ "$rc" -ne 0 ] && same && ok "--set stops too" || bad "--set went on (rc=$rc)"
KEY="$T/right"
sc secrets-edit --set NOEQUALS
is "--set without a value is refused" "$rc" 2
same && ok "and changes nothing" || bad "and changed the file"
sc secrets-edit
is "with the right key the edit is saved" "$rc:$(value ADDED):$(value GH_TOKEN)" "0:1:newer"
printf '#!/bin/sh\n: > "$1"\n' > "$T/bin/empties"
printf '#!/bin/sh\necho HALF=1 >> "$1"\nexit 1\n' > "$T/bin/fails"; chmod +x "$T/bin/empties" "$T/bin/fails"
seed; ED="$T/bin/fails"; sc secrets-edit
[ "$rc" -ne 0 ] && same && ok "an editor that fails, or is left with :cq, saves nothing" || bad "a failed editor's file was saved (rc=$rc)"
ED="$T/bin/empties"; sc secrets-edit
[ "$rc" -ne 0 ] && same && ok "nor does an emptied file" || bad "an empty file went over the secrets (rc=$rc)"
printf '#!/bin/sh\n[ "$1" = --wait ] && echo WAITED=1 >> "$2"\n' > "$T/bin/code"; chmod +x "$T/bin/code"
ED="code --wait"; sc secrets-edit; ED=""
is "an EDITOR with a flag of its own works" "$rc:$(value WAITED)" "0:1"
is "no plaintext is left" "$(find "$T/tmp" -mindepth 1 | wc -l | tr -d ' ')" 0

echo "================ 4. secrets-doctor for someone who uses one secret"
chmod 600 "$T/right"
printf "SC_FEATURES_OFF='cloudClis mcpConfigs'\n" > "$T/none.env"
printf 'GH_TOKEN=x\nES_URL=\n' | age -r "$(age-keygen -y "$T/right")" -o "$ENC"
sc secrets-doctor
is "blank variables and features that are off do not fail it" "$rc" 0
case "$out" in *"ES_URL (blank)"*) ok "it still names what is blank" ;; *) bad "it does not name what is blank" ;; esac
printf "SC_FEATURES_OFF=''\n" > "$T/none.env"
sc secrets-doctor
is "with those features on, their missing files do" "$rc" 1
KEY="$T/wrong"; chmod 600 "$T/wrong"; sc secrets-doctor
is "a key that does not open the file does" "$rc" 1

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
