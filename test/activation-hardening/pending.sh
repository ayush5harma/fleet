#!/usr/bin/env bash
# `pending` lists a step the last switch recorded as failed (the record
# scripts/lib/activation-steps.sh keeps in ~/.cache/system-config) with the
# table's hint and the time, says nothing about activation when there is no
# record, and words the last secrets read (lib/secrets.sh, secrets_record).
# The REAL pending-setup.sh runs against a scratch HOME; every other item it
# may print there is beside the point and is not asserted.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }

H="$T/home"; CACHE="$H/.cache/system-config"; mkdir -p "$CACHE"
# A `date` that fails on -r stands in for GNU date first on the activation
# PATH (review L2): the timestamp must survive it.
mkdir -p "$T/bin"; printf '#!/bin/sh\nexit 1\n' > "$T/bin/date"; chmod +x "$T/bin/date"
pend() { HOME="$H" PATH="$T/bin:$PATH" bash "$W/scripts/pending-setup.sh" 2>&1; }

echo "================ 1. no record: nothing about activation ===================="
out="$(pend)"
saysnt "silent about activation steps"     "$out" "Activation step"

echo "================ 2. a recorded failure is listed ============================"
printf 'mcp-config\troot\t1760000000\texit 1\n' > "$CACHE/activation.warnings"
printf 'gen-1\nwarnings=1\n' > "$CACHE/activation.complete"
out="$(pend)"
says "the step is named"                   "$out" "Activation step 'mcp-config' failed in the last switch (exit 1, 20"
says "with the table's hint"               "$out" "MCP config were not regenerated"
saysnt "the count is not repeated per item" "$out" "completed with"
says "and the retry command is given"      "$out" "nix-switch --no-update"

echo "================ 3. a record for a step the table dropped is ignored ========"
printf 'long-gone-step\troot\t1760000000\texit 1\n' > "$CACHE/activation.warnings"
out="$(pend)"
saysnt "an unknown step is not listed"     "$out" "long-gone-step"

echo "================ 4. a clean stamp and an empty record are silent ============"
: > "$CACHE/activation.warnings"
printf 'gen-1\nwarnings=0\n' > "$CACHE/activation.complete"
out="$(pend)"
saysnt "nothing for a clean switch"        "$out" "Activation step"
saysnt "no warning count"                  "$out" "completed with"

echo "================ 5. the last secrets read ==================================="
printf 'unavailable rc=6\n' > "$CACHE/secrets.status"
out="$(pend)"
says "a key iCloud has not delivered is named" "$out" "could not read secrets.env.age (rc=6"
printf 'failed rc=4\n' > "$CACHE/secrets.status"
out="$(pend)"
says "a key that does not decrypt is named"    "$out" "does not decrypt on this Mac (rc=4"
printf 'unavailable rc=8\n' > "$CACHE/secrets.status"
out="$(pend)"
says "a key that cannot be opened is its own item" "$out" "could not open the age key (rc=8"
saysnt "and is not called a wrong key"         "$out" "does not decrypt"
printf 'failed rc=9\n' > "$CACHE/secrets.status"
out="$(pend)"
says "a damaged key or file is named"          "$out" "9 = the key or the file is damaged"
says "with the gate's override"                "$out" "secrets-gate.off"
printf 'unavailable rc=1\n' > "$CACHE/secrets.status"
out="$(pend)"
saysnt "a missing key is left to the age-key item" "$out" "could not read secrets.env.age"
rm -f "$CACHE/secrets.status"
out="$(pend)"
saysnt "no record, no item"                    "$out" "secrets.env.age does not decrypt"

# A repository that keeps no secrets.env.age (a flake made from
# template/starter/): restore-secrets records `none`, and pending says how to
# start one instead of asking for an age key nothing needs.
echo "================ 6. no secrets.env.age: how to start one, no key asked for ="
R="$T/repo"; mkdir -p "$R" "$T/icloud"
printf "SC_SYSTEM_REPO='%s'\nSC_ICLOUD='%s'\n" "$R" "$T/icloud" > "$T/paths.env"
pendp() { SC_PATHS_ENV="$T/paths.env" pend; }
printf 'none\n' > "$CACHE/secrets.status"
out="$(pendp)"
says "it says there are none"                  "$out" "No secrets.env.age in $R"
says "and how to start one"                    "$out" "secrets-init"
saysnt "no age key is asked for"               "$out" "age key missing"
saysnt "and no failed read is reported"        "$out" "could not read secrets.env.age"
: > "$R/secrets.env.age"; rm -f "$CACHE/secrets.status"
out="$(pendp)"
says "with the file there, a missing key is still named" "$out" "age key missing"
saysnt "and the none item is gone"             "$out" "No secrets.env.age in"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
