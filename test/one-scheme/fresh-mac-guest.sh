#!/usr/bin/env bash
# fresh-mac-vm's guest identity: the host it is named after, its account, its
# full name and the label prefix of the agents kept off the real clouds all
# come from the host layer (this Mac's paths.env, the checkout's
# hosts/owner.nix) or an override, never from a name typed in the script
# (issue #367). No VM is created or reached: tart, ssh and id are stand-ins
# first on PATH, the guest's address is a documentation one, and every run
# has a scratch state directory, log, checkout and paths.env.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
SUT="$W/scripts/fresh-mac-vm.sh"
PASS=0; FAIL=0
ok()   { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$1"; }
bad()  { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"; }
is()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $(printf '%s' "$2" | tail -4)" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $(printf '%s' "$2" | tail -4)" ;; *) ok "$1" ;; esac; }
command -v nix >/dev/null 2>&1 || { echo "SKIP no nix (the prefix is read from hosts/owner.nix with it)"; exit 77; }

# Nothing of the Mac the suite runs on reaches a run.
unset SC_HOST SC_USERNAME SC_LABEL_PREFIX FRESH_MAC_VM_GUEST_HOST FRESH_MAC_VM_GUEST_USER \
      FRESH_MAC_VM_GUEST_FULLNAME FRESH_MAC_VM_NAME STUB_FULL STUB_VM_EXISTS STUB_RUNNING \
      STUB_SSH_FAIL STUB_GUEST_PREFIX STUB_LAUNCHCTL_LIST

mkdir -p "$T/bin"
# Every call is recorded. A VM exists only with STUB_VM_EXISTS, runs only with
# STUB_RUNNING; `create` answers like a macOS 27 restore image, `ip` with a
# documentation address.
cat > "$T/bin/tart" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "${TART_CALLS:-/dev/null}"
case "$1" in
  get)    [ -n "${STUB_VM_EXISTS-}" ] && [ ! -e "$TART_CALLS.deleted" ] ;;
  delete) : > "$TART_CALLS.deleted" ;;
  list)   [ -z "${STUB_RUNNING-}" ] || printf 'local fresh-mac 120 50 1 second ago running\n' ;;
  create) printf 'restoring UniversalMac_27.0_27A100_Restore.ipsw\n' ;;
  ip)     printf '192.0.2.10\n' ;;
  *)      : ;;
esac
STUB
# Every connection is recorded (its arguments, and what was piped to it) and
# succeeds unless STUB_SSH_FAIL is set; nothing leaves this Mac. The guest's
# paths.env prefix and its launchctl list are whatever the case sets.
cat > "$T/bin/ssh" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$SSH_ARGS"
cat >> "$SSH_STDIN" 2>/dev/null
[ -z "${STUB_SSH_FAIL-}" ] || exit 255
case "$*" in
  *SC_LABEL_PREFIX*) printf '%s' "${STUB_GUEST_PREFIX-}" ;;
  *"launchctl list"*) printf '%b' "${STUB_LAUNCHCTL_LIST-}" ;;
esac
exit 0
STUB
# Who runs the harness, as the script asks it. STUB_FULL=- is an account with
# no full name.
cat > "$T/bin/id" <<'STUB'
#!/bin/sh
case "${1-}" in
  -un) echo runner ;;
  -F)  [ "${STUB_FULL-Run Ner}" = - ] && exit 1; printf '%s\n' "${STUB_FULL-Run Ner}" ;;
  *)   exec /usr/bin/id "$@" ;;
esac
STUB
chmod +x "$T/bin/tart" "$T/bin/ssh" "$T/bin/id"

# world <n> <paths.env text> <owner.nix text or ->: a scratch state, checkout
# and paths.env. An empty paths.env text means the file is not there.
world() {
  S="$T/state$1"; R="$T/repo$1"; P="$T/paths$1.env"
  rm -rf "$S" "$R" "$P"; mkdir -p "$S" "$R/hosts"
  [ -z "$2" ] || printf '%s\n' "$2" > "$P"
  [ "$3" = - ] || printf '%s\n' "$3" > "$R/hosts/owner.nix"
  SSH_ARGS="$T/ssh$1.args"; SSH_STDIN="$T/ssh$1.stdin"; : > "$SSH_ARGS"; : > "$SSH_STDIN"
  TART_CALLS="$T/tart$1.calls"; : > "$TART_CALLS"; rm -f "$TART_CALLS.deleted"
}
# A guest that is up, seeded and past the human gate, as far as the harness
# can tell from its own state.
ready() {
  printf '192.0.2.10\n' > "$S/vm.ip"
  printf "GUEST_PASSWORD='pw'\nBOOTSTRAP_REF='main'\nICLOUD_MODE='seeded'\n" > "$S/seed.env"
}
# The address the guest clones is the checkout's declared repoUrl or this
# override (2026-12-13); the scratch owner files here declare none, so every
# run names one, except the check that proves the run stops without it
# (GUEST_CLONE_URL set and empty).
vm() {
  out="$(PATH="$T/bin:$PATH" FRESH_MAC_VM_STATE="$S" FRESH_MAC_VM_LOG="$S/log" FRESH_MAC_VM_REPO="$R" \
         FRESH_MAC_VM_CLONE_URL="${GUEST_CLONE_URL-https://git.example/lab/fleet.git}" \
         SC_PATHS_ENV="$P" SSH_ARGS="$SSH_ARGS" SSH_STDIN="$SSH_STDIN" TART_CALLS="$TART_CALLS" \
         bash "$SUT" "$@" </dev/null 2>&1)"; rc=$?
}
DECLARED="SC_HOST='alpha'
SC_USERNAME='labuser'"
OWNER='{ labelPrefix = "org.example.lab"; }'

echo "================ 0. the harness parses under the bash a Mac ships"
# A runner with no Nix profile resolves `bash` to /bin/bash 3.2, which once
# failed on the whole file (a here-document inside $( ), 2026-12-04).
if [ -x /bin/bash ]; then
  if err="$(/bin/bash -n "$SUT" 2>&1)"; then ok "/bin/bash parses fresh-mac-vm.sh"; else bad "/bin/bash parses fresh-mac-vm.sh: $err"; fi
fi

echo "================ 1. the guest is this Mac's declared host and account"
world 1 "$DECLARED" "$OWNER"; vm status
is   "status exits 0"                         "$rc" "0"
says "the guest's host is paths.env's"        "$out" 'guest           : alpha as labuser ("Run Ner")'
says "its agents' labels are the checkout's"  "$out" 'guest agents    : org.example.lab.*'

echo "================ 2. each part has an override"
world 2 "$DECLARED" "$OWNER"
FRESH_MAC_VM_GUEST_HOST=beta FRESH_MAC_VM_GUEST_USER=other FRESH_MAC_VM_GUEST_FULLNAME='Other One' vm status
says "host, account and full name"            "$out" 'guest           : beta as other ("Other One")'

echo "================ 3. a Mac that was never switched"
world 3 "" "$OWNER"; vm status
says "the account is whoever runs the harness, the host is asked for" "$out" 'guest           : no host yet (FRESH_MAC_VM_GUEST_HOST=<a declared host>) as runner ("Run Ner")'
FRESH_MAC_VM_GUEST_HOST=gamma vm status
says "... and naming the host is enough"      "$out" 'guest           : gamma as runner ("Run Ner")'

echo "================ 4. a full name tart's option list cannot carry"
# --provisioning-opts is one comma-separated list of key=value.
world 4 "$DECLARED" "$OWNER"
STUB_FULL='Ner, Run' vm status
says "a comma: the short name stands in"      "$out" 'guest           : alpha as labuser ("labuser")'
STUB_FULL='Run=Ner' vm status
says "an equals sign too"                     "$out" 'guest           : alpha as labuser ("labuser")'
STUB_FULL='Run "R" Ner' vm status
says "a double quote"                         "$out" 'guest           : alpha as labuser ("labuser")'
STUB_FULL="Run O'Ner" vm status
says "a single quote"                         "$out" 'guest           : alpha as labuser ("labuser")'
STUB_FULL='Run\Ner' vm status
says "a backslash"                            "$out" 'guest           : alpha as labuser ("labuser")'
STUB_FULL=- vm status
says "and an account with no full name"       "$out" 'guest           : alpha as labuser ("labuser")'

echo "================ 5. where the label prefix comes from"
world 5 "$DECLARED
SC_LABEL_PREFIX='net.sample'" -; vm status
says "no owner file in the checkout: paths.env's" "$out" 'guest agents    : net.sample.*'
world 5 "$DECLARED
SC_LABEL_PREFIX='net.sample'" "$OWNER"; vm status
says "both: the checkout under test wins (the guest builds it)" "$out" 'guest agents    : org.example.lab.*'
world 5 "$DECLARED" -; vm status
is   "neither: status still exits 0"          "$rc" "0"
says "... and says the prefix is unknown"     "$out" 'guest agents    : label prefix unknown'

echo "================ 6. bootstrap names the guest and keeps its agents off the clouds"
world 6 "$DECLARED" "$OWNER"; ready; vm bootstrap
is   "bootstrap runs to its end against the stand-ins" "$rc" "0"
is   "every connection is to the declared account at the guest's address" \
     "$(grep -c . "$SSH_ARGS")/$(grep -c 'labuser@192\.0\.2\.10' "$SSH_ARGS")" "$(grep -c . "$SSH_ARGS")/$(grep -c . "$SSH_ARGS")"
is   "all three name records are the declared host" \
     "$(grep -c "^scutil --set [A-Za-z]*Name 'alpha'\$" "$SSH_STDIN")" "3"
says "the VM-only sudoers rule names the declared account" "$(cat "$SSH_STDIN")" "ALL\\n' 'labuser' > /etc/sudoers.d/fresh-mac-vm"
boots="$(grep 'launchctl bootout' "$SSH_ARGS")"
for agent in resilience-backup claude-hive icloud-drive-mirror downloads-sweep morning-brief; do
  says "the $agent agent is booted out under the declared prefix" "$boots" "launchctl bootout gui/\$(id -u)/org.example.lab.$agent >"
done
is   "no agent is asked about under any other prefix" \
     "$(printf '%s\n' "$boots" | grep -o ')/[^ ]*' | grep -c .)/$(printf '%s\n' "$boots" | grep -o ')/[^ ]*' | grep -vc '^)/org\.example\.lab\.')" "20/0"
is   "ten agents in all (five live, five of the retired pipeline)" "$(printf '%s\n' "$boots" | grep -c .)" "10"
world 6 "$DECLARED" "$OWNER"; ready
FRESH_MAC_VM_GUEST_HOST=beta FRESH_MAC_VM_GUEST_USER=other vm bootstrap
is   "with overrides the guest is named after the other host" \
     "$(grep -c "^scutil --set [A-Za-z]*Name 'beta'\$" "$SSH_STDIN")" "3"
says "... and reached as the other account"   "$(head -1 "$SSH_ARGS")" "other@192.0.2.10"

echo "================ 7. what is missing stops the run before the guest is touched"
world 7 "" "$OWNER"; ready; vm bootstrap
is   "no host: bootstrap fails"               "$([ "$rc" -ne 0 ] && echo failed)" "failed"
says "... naming the variable"                "$out" "FRESH_MAC_VM_GUEST_HOST"
is   "... with no connection made"            "$(grep -c . "$SSH_ARGS")" "0"
vm create
is   "no host: create fails too"              "$([ "$rc" -ne 0 ] && echo failed)" "failed"
says "... the same way"                       "$out" "FRESH_MAC_VM_GUEST_HOST"
vm run
says "... and so does run, before it looks for a seed or a VM" "$out" "FRESH_MAC_VM_GUEST_HOST"
world 7 "$DECLARED" -; ready; vm bootstrap
is   "no label prefix: bootstrap fails"       "$([ "$rc" -ne 0 ] && echo failed)" "failed"
says "... saying which agents it could not keep off the clouds" "$out" "label prefix"
is   "... before any connection: the guest's switch would register them" "$(grep -c . "$SSH_ARGS")" "0"
world 7 "$DECLARED" "$OWNER"; ready; GUEST_CLONE_URL="" vm bootstrap
is   "no clone address: bootstrap fails"      "$([ "$rc" -ne 0 ] && echo failed)" "failed"
says "... naming the override and the owner file's repoUrl" "$out" "set FRESH_MAC_VM_CLONE_URL, or declare repoUrl"
is   "... before any connection"              "$(grep -c . "$SSH_ARGS")" "0"

echo "================ 8. a value that is not a name never reaches the guest's shell"
# All four are pasted into commands the guest runs, the first two as root.
world 8 "$DECLARED" "$OWNER"; ready
FRESH_MAC_VM_GUEST_HOST="al'; touch /tmp/x; '" vm bootstrap
is   "a host with a quote in it is refused"   "$([ "$rc" -ne 0 ] && echo failed)/$(grep -c . "$SSH_ARGS")" "failed/0"
FRESH_MAC_VM_GUEST_USER='lab user' vm bootstrap
is   "an account with a space is refused"     "$([ "$rc" -ne 0 ] && echo failed)/$(grep -c . "$SSH_ARGS")" "failed/0"
world 8 "$DECLARED" '{ labelPrefix = "org.example; reboot"; }'; ready; vm bootstrap
is   "a prefix with a semicolon is refused"   "$([ "$rc" -ne 0 ] && echo failed)/$(grep -c . "$SSH_ARGS")" "failed/0"
world 8 "$DECLARED
SC_LABEL_PREFIX='net.\$(reboot)'" -; ready; vm bootstrap
is   "... from paths.env as well"             "$([ "$rc" -ne 0 ] && echo failed)/$(grep -c . "$SSH_ARGS")" "failed/0"

echo "================ 9. create records the guest; every later command reads the record"
world 9 "$DECLARED" "$OWNER"
FRESH_MAC_VM_GUEST_HOST=beta FRESH_MAC_VM_GUEST_USER=other vm create
is   "create runs to its end against the stand-ins" "$rc" "0"
is   "it records the guest it made" "$(cat "$S/guest.env" 2>/dev/null | tr '\n' ' ')" "host=beta user=other fullname=Run Ner "
vm status
says "status, with no override: the record's host and account" "$out" 'guest           : beta as other ("Run Ner"), recorded by create'
ready; FRESH_MAC_VM_GUEST_USER=third vm bootstrap
is   "an override that disagrees: refused, with no connection made" "$([ "$rc" -ne 0 ] && echo failed)/$(grep -c . "$SSH_ARGS")" "failed/0"
says "... naming it and the record"           "$out" "FRESH_MAC_VM_GUEST_USER says otherwise"
FRESH_MAC_VM_GUEST_HOST=gamma STUB_VM_EXISTS=1 vm destroy --force
is   "... destroy too, before the VM is deleted" "$([ "$rc" -ne 0 ] && echo failed)/$(grep -c '^delete' "$TART_CALLS")" "failed/0"
FRESH_MAC_VM_GUEST_USER=third vm status
says "status shows the conflict instead of refusing" "$out" "guest conflict  : FRESH_MAC_VM_GUEST_USER"
FRESH_MAC_VM_GUEST_USER=other vm bootstrap
is   "an override equal to the record is no conflict" "$rc" "0"
says "... and bootstrap reaches the recorded account" "$(head -1 "$SSH_ARGS")" "other@192.0.2.10"
is   "... named after the recorded host" "$(grep -c "^scutil --set [A-Za-z]*Name 'beta'\$" "$SSH_STDIN")" "3"
FRESH_MAC_VM_GUEST_HOST=delta FRESH_MAC_VM_GUEST_USER=fourth STUB_VM_EXISTS=1 vm create --recreate
is   "create --recreate writes the new guest's record" "$rc/$(sed -n 1,2p "$S/guest.env" | tr '\n' ' ')" "0/host=delta user=fourth "

echo "================ 10. run gives tart the recorded identity"
world 10 "$DECLARED" "$OWNER"; vm create
mkdir -p "$S/seed"; ready
STUB_VM_EXISTS=1 vm run --no-wait
is   "run --no-wait runs to its end against the stand-ins" "$rc" "0"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do grep -q '^run ' "$TART_CALLS" && break; sleep 0.25; done
says "the provisioning options carry the recorded name, account and the seed's password" "$(grep '^run ' "$TART_CALLS")" \
     "--provisioning-opts=fullName=Run Ner,username=labuser,password=pw,logsInAutomatically=true,enablesRemoteLogin=true"
world 10 "$DECLARED" "$OWNER"; STUB_FULL='Ner, Run' vm create
mkdir -p "$S/seed"; ready
STUB_VM_EXISTS=1 vm run --no-wait
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do grep -q '^run ' "$TART_CALLS" && break; sleep 0.25; done
says "a full name the list cannot carry reaches tart as the short name" "$(grep '^run ' "$TART_CALLS")" "fullName=labuser,username=labuser,"

echo "================ 11. after the switch the guest's own prefix wins"
world 11 "$DECLARED" "$OWNER"; ready
STUB_GUEST_PREFIX=org.example.lab vm bootstrap
saysnt "the same prefix: no warning about it" "$out" "declares the label prefix"
world 11 "$DECLARED" "$OWNER"; ready
STUB_GUEST_PREFIX=net.guest.side vm bootstrap
says "another prefix: said"                   "$out" "WARNING the guest declares the label prefix net.guest.side, not org.example.lab"
boots="$(grep 'launchctl bootout' "$SSH_ARGS")"
is   "... and every bootout and probe is under the guest's" \
     "$(printf '%s\n' "$boots" | grep -o ')/[^ ]*' | grep -c '^)/net\.guest\.side\.')" "20"
world 11 "$DECLARED" "$OWNER"; ready
STUB_GUEST_PREFIX='net;reboot' vm bootstrap
says "a prefix that is not a name: said, and the host-side one kept" "$out" "not a reverse-DNS name; booting out under org.example.lab"
is   "... for every bootout" \
     "$(grep 'launchctl bootout' "$SSH_ARGS" | grep -o ')/[^ ]*' | grep -c '^)/org\.example\.lab\.')" "20"
world 11 "$DECLARED" "$OWNER"; ready
# The label column, as the guest-side awk prints it; one agent under the
# harness's own prefix, which the loop above already reports.
# Two near misses: a longer name that only begins like an agent's, and one
# whose "." is another character (a "." in the pattern must not be a wildcard).
STUB_LAUNCHCTL_LIST='Label\ncom.other.claude-hive\ncom.apple.x\ncom.other.claude-hivex\ncom.other.icloud-to-google-photosXsync\ncom.other.icloud-to-google-photos.sync\norg.example.lab.claude-hive\n' vm bootstrap
says "an agent still loaded under another label is named" "$out" "WARNING com.other.claude-hive is loaded in the guest"
says "... a dotted one too"                   "$out" "WARNING com.other.icloud-to-google-photos.sync is loaded"
is   "... and nothing else"                   "$(printf '%s\n' "$out" | grep -c 'is loaded in the guest')" "2"

echo "================ 12. destroy does not take silence for 'signed out'"
world 12 "$DECLARED" "$OWNER"; ready
STUB_VM_EXISTS=1 STUB_RUNNING=1 STUB_SSH_FAIL=1 vm destroy
is   "running and not answering: refused, nothing deleted" "$([ "$rc" -ne 0 ] && echo failed)/$(grep -c '^delete' "$TART_CALLS")" "failed/0"
says "... and it says how to go on"           "$out" "destroy --force"
[ -s "$S/seed.env" ] && ok "... the state is kept" || bad "the state went with a refused destroy"
STUB_VM_EXISTS=1 STUB_RUNNING=1 STUB_SSH_FAIL=1 vm destroy --force
is   "with --force it is deleted"             "$rc/$(grep -c '^delete' "$TART_CALLS")" "0/1"
world 12 "$DECLARED" "$OWNER"; ready
STUB_VM_EXISTS=1 STUB_SSH_FAIL=1 vm destroy
is   "a guest that is off is deleted as before" "$rc/$(grep -c '^delete' "$TART_CALLS")" "0/1"

echo "================ 13. every command checks the names"
world 13 "$DECLARED" "$OWNER"
FRESH_MAC_VM_GUEST_USER='-oProxyCommand=x' vm status
is   "an account that reads as an ssh option is refused, even by status" "$([ "$rc" -ne 0 ] && echo failed)" "failed"
FRESH_MAC_VM_GUEST_USER='-labuser' vm status
is   "an account that starts with '-', however plain otherwise, is refused" "$([ "$rc" -ne 0 ] && echo failed)" "failed"
FRESH_MAC_VM_GUEST_HOST='-lab' vm status
is   "a host that starts with '-' is refused" "$([ "$rc" -ne 0 ] && echo failed)" "failed"
# The script needs a bash newer than the system's 3.2 (it does not parse
# there, on main as well), so the locale is the only thing that varies here.
LC_ALL=en_US.UTF-8 FRESH_MAC_VM_GUEST_HOST="l$(printf '\303\251')b" vm status
is   "an accented host in a UTF-8 locale is refused" "$([ "$rc" -ne 0 ] && echo failed)" "failed"
says "... as not a host name"                 "$out" "is not a host name"
LC_ALL=en_US.UTF-8 FRESH_MAC_VM_GUEST_USER="l$(printf '\303\251')b" vm status
is   "... and an accented account"            "$([ "$rc" -ne 0 ] && echo failed)" "failed"
says "... as not a short name"                "$out" "is not a short name"
for p in 'org..lab' 'single' '.org.lab' 'org.lab.'; do
  world 13 "$DECLARED" "{ labelPrefix = \"$p\"; }"; ready; vm bootstrap
  is "the prefix '$p' is refused before any connection" "$([ "$rc" -ne 0 ] && echo failed)/$(grep -c . "$SSH_ARGS")" "failed/0"
done

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
