#!/usr/bin/env bash
# claude-sudo-expire, the root launchd job that removes Claude's session sudo
# grant once it is past its deadline (review F15). Driven against a scratch
# grant through the script's own overrides (CLAUDE_SUDO_GRANT, and
# CLAUDE_SUDO_EXPIRE_NOW for the clock); nothing here touches /etc or needs
# root. The deadline is the rule's NOTAFTER, capped at its mtime plus 1 h;
# the mtime plus 1 h alone when there is no NOTAFTER.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$W/scripts/claude-sudo-expire.sh"
H="$W/scripts/claude-sudo-session.sh"
T="$(mktemp -d)"; trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
exists(){ if [ -e "$1" ] || [ -L "$1" ]; then echo yes; else echo no; fi; }

G="$T/grant"
now=$(/bin/date -u +%s)
stamp() { /bin/date -u -r "$1" +%Y%m%d%H%M%SZ; }   # epoch -> NOTAFTER form
rule()  { printf 'someone ALL=(ALL) NOTAFTER=%s NOPASSWD: ALL\n' "$1" > "$G"; }
# reap [<now>]: run the job; OUT/ERR/RC are what launchd would record.
reap() {
  OUT=$(env CLAUDE_SUDO_GRANT="$G" CLAUDE_SUDO_EXPIRE_NOW="${1:-$now}" /bin/bash "$S" 2>"$T/err")
  RC=$?; ERR=$(cat "$T/err")
}

echo "================ nothing to do is silent ================"
rm -f "$G"; reap
is "no grant: exit 0"   "$RC"  "0"
is "no grant: no output" "$OUT$ERR" ""

echo
echo "================ the rule's own NOTAFTER is the deadline ================"
rule "$(stamp $((now + 3600)))"; reap
is "an hour before the deadline: kept" "$(exists "$G")" "yes"
is "and nothing is said"               "$OUT$ERR"       ""
rule "$(stamp $((now - 60)))"; reap
is "a minute past the deadline: removed" "$(exists "$G")" "no"
says "the removal is logged with its reason" "$OUT" "past its NOTAFTER"
rule "$(stamp "$now")"; reap
is "exactly at the deadline: removed (sudo stops honouring it there too)" "$(exists "$G")" "no"

echo
echo "================ no NOTAFTER outlives the file's mtime plus 1 h ================"
# The hook chose the NOTAFTER (its TTL can come from its environment), so this
# job caps it: an ancient file whose rule claims to be in date goes, and a
# fresh one dated 2 h out goes at 1 h (review L3).
rule "$(stamp $((now + 3600)))"; /usr/bin/touch -t 202501010000 "$G"; reap
is "an old file with a future NOTAFTER is removed" "$(exists "$G")" "no"
says "and the log says the cap, not the NOTAFTER, decided" "$OUT" "later than that cap"
rule "$(stamp $((now + 7200)))"; reap
is "a fresh grant dated 2 h out is kept for now" "$(exists "$G")" "yes"
reap $((now + 3600 - 60))
is "and a minute short of 1 h" "$(exists "$G")" "yes"
reap $((now + 3600 + 5))
is "and removed at 1 h, an hour before its own NOTAFTER" "$(exists "$G")" "no"

echo
echo "================ a rule from before NOTAFTER goes by its mtime ================"
printf 'someone ALL=(ALL) NOPASSWD: ALL\n' > "$G"; reap
is "a fresh legacy grant is kept" "$(exists "$G")" "yes"
reap $((now + 3600 + 5))
is "the same grant 1 h later is removed" "$(exists "$G")" "no"
says "and the log says it went by the mtime" "$OUT" "no NOTAFTER"
printf 'someone ALL=(ALL) NOTAFTER=2026Z NOPASSWD: ALL\n' > "$G"; reap
is "an unreadable date falls back to the mtime (fresh: kept)" "$(exists "$G")" "yes"

echo
echo "================ the rule the hook writes ================"
# The grant script's own date command, evaluated here, then read back.
line=$(bash "$H" --print-grant-script | /usr/bin/grep -E '^d=\$\(/bin/date ')
says "the grant script computes a UTC NOTAFTER at install time" "$line" "/bin/date -u -v+"
# The script now takes the TTL as its third argument; bind the one the hook
# passes (read by the eval'd date line).
# shellcheck disable=SC2034
ttl=$(bash "$H" --print-grant-argv | /usr/bin/sed -n 4p)
d=""; eval "$line"
case "$d" in
  [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]Z) ok "it is yyyymmddHHMMSSZ ($d)" ;;
  *) bad "the computed NOTAFTER is not yyyymmddHHMMSSZ: '$d'" ;;
esac
rule "$d"; reap
is "a grant the hook just wrote is kept" "$(exists "$G")" "yes"
reap $((now + 3600 + 120))
is "and removed once its 1 h is up" "$(exists "$G")" "no"

echo
echo "================ only the one path, and a failure is not fatal ================"
printf 'target\n' > "$T/target"; rule "$(stamp $((now - 60)))"; mv "$G" "$T/real-rule"
ln -s "$T/real-rule" "$G"; reap
is "a symlink at the path is removed"       "$(exists "$G")"           "no"
is "and what it pointed at is left alone"   "$(exists "$T/real-rule")" "yes"
mkdir -p "$T/ro"; G="$T/ro/grant"; rule "$(stamp $((now - 60)))"; chmod 0555 "$T/ro"; reap
is "a grant that cannot be removed: still exit 0" "$RC" "0"
says "and the failure goes to stderr" "$ERR" "could not remove"
chmod 0755 "$T/ro"

echo
echo "================ both hosts declare the job ================"
# What the switch will load: a root daemon (launchd.daemons, not agents) that
# runs this script from the store copy of scripts/, at load and every 300 s.
# The two hosts are a personal and a work Mac, the roles that turn the job on
# (test/lib/two-macs.sh).
# A shell here may lack nix on PATH while the default profile has it; with
# neither this SKIPs, and test/claude-floor/run-all.sh counts that a failure.
command -v nix >/dev/null 2>&1 || PATH="$PATH:/nix/var/nix/profiles/default/bin"
if ! command -v nix >/dev/null 2>&1; then
  printf '  SKIP  no nix on PATH\n'
else
  # shellcheck source=test/lib/two-macs.sh
  . "$W/test/lib/two-macs.sh"
  two_macs "$T/flake" || exit 1
  # The label's prefix is the owner's (hosts/owner.nix), the hosts are the
  # registry's: both are read back from the copy, not spelled twice.
  # shellcheck disable=SC1091
  if ! . "$T/flake/test/lib/hosts.sh"; then
    printf '  SKIP  the host registry could not be read\n'
    printf '%d passed, %d failed\n' "$PASS" "$FAIL"
    [ "$FAIL" -eq 0 ]; exit
  fi
  prefix="$REG_LABEL_PREFIX"
  for host in $REG_HOSTS; do
    attr="path:$T/flake#darwinConfigurations.\"$host\".config.launchd.daemons.claude-sudo-expire"
    sc=$(nix eval --raw "$attr.serviceConfig" \
          --apply 'c: "${c.Label} ${toString c.StartInterval} ${if c.RunAtLoad then "load" else "noload"}"' 2>/dev/null)
    is "$host: a root daemon, at load and every 300 s" "$sc" "$prefix.claude-sudo-expire 300 load"
    body=$(nix eval --raw "$attr.script" 2>/dev/null)
    case "$body" in
      *'/nix/store/'*'/scripts/claude-sudo-expire.sh'*) ok "$host: it runs the store copy, which no user can edit" ;;
      *) bad "$host: the job does not run the store copy of the script: '$body'" ;;
    esac
  done
fi

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
