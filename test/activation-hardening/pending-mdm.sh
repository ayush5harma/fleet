#!/usr/bin/env bash
# What `pending` says about the device-management enrolment profile: on a Mac
# that declares the enrolment (sc.features.mdmEnrollment renders
# SC_MDM_PROFILE, whatever the Mac's label), while the profile file is there
# and the Mac is not enrolled, one item that names the file; silent everywhere
# else. The REAL pending-setup.sh runs against a scratch HOME and a scratch
# paths.env, and a stand-in answers for /usr/bin/profiles, so nothing is read
# from the real Mac.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in the output" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in the output" ;; *) ok "$1" ;; esac; }

H="$T/home"; mkdir -p "$H" "$T/bin"
PROFILE="$T/cloud/enrolment.mobileconfig"; mkdir -p "$T/cloud"
PATHS="$T/paths.env"
ITEM='not MDM-enrolled'
# The stand-in for /usr/bin/profiles: it answers what $T/enrolled holds and
# records that it was asked.
cat > "$T/bin/profiles" <<STUB
#!/bin/bash
echo asked >> "$T/profiles.calls"
echo "Enrolled via DEP: No"
echo "MDM enrollment: \$(cat "$T/enrolled")"
STUB
chmod +x "$T/bin/profiles"
paths() {  # paths <role label, "" for none> [profile path, "" for undeclared]
  { printf "SC_HOST='testhost'\n"
    [ -z "$1" ] || printf "SC_ROLE='%s'\n" "$1"
    [ -z "${2-}" ] || printf "SC_MDM_PROFILE='%s'\n" "$2"; } > "$PATHS"
}
pend() { HOME="$H" SC_PATHS_ENV="$PATHS" PENDING_PROFILES_BIN="$T/bin/profiles" bash "$W/scripts/pending-setup.sh" 2>&1; }

echo "================ 1. declared, the file there, not enrolled ================"
printf 'profile\n' > "$PROFILE"; printf 'No\n' > "$T/enrolled"
paths lab7 "$PROFILE"; out="$(pend)"
says "a Mac of any label that declares the enrolment: the item" "$out" "$ITEM"
says "it names the file to open" "$out" "open \"$PROFILE\""
paths personal "$PROFILE"; out="$(pend)"
says "a Mac labelled personal that declares it: the item" "$out" "$ITEM"
paths "" "$PROFILE"; out="$(pend)"
says "a Mac with no label that declares it: the item" "$out" "$ITEM"

echo "================ 2. not declared ================"
: > "$T/profiles.calls"
paths work; out="$(pend)"
saysnt "a Mac labelled work that does not declare it is told nothing" "$out" "$ITEM"
paths lab7; out="$(pend)"
saysnt "nor one of another label" "$out" "$ITEM"
[ ! -s "$T/profiles.calls" ] && ok "and the enrolment is not even asked about" || bad "the enrolment was queried on a Mac that does not declare it"

echo "================ 3. declared, nothing to do ================"
printf 'Yes (User Approved)\n' > "$T/enrolled"
paths work "$PROFILE"; out="$(pend)"
saysnt "an enrolled Mac is told nothing" "$out" "$ITEM"
printf 'No\n' > "$T/enrolled"; rm -f "$PROFILE"
paths work "$PROFILE"; out="$(pend)"
saysnt "with no profile file there is nothing to open, so nothing is said" "$out" "$ITEM"
printf 'profile\n' > "$PROFILE"
paths work "$PROFILE"; out="$(pend)"
says "(the same Mac with the file back: the item, so the two cases above are real)" "$out" "$ITEM"

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
