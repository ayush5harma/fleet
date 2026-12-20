#!/usr/bin/env bash
# pending-setup's resilience-snapshot block against scratch fixtures: what it
# says about a good snapshot, a stub, a missing file, no snapshot at all, and
# a weekly run that failed for a reason that is not the hive. No cloud is
# touched; the snapshot root comes from RESILIENCE_DIR, which pending reads
# through the same scripts/lib/resilience.sh the writer uses.
#
# `pending` must be SILENT on a healthy Mac and must ALWAYS exit 0, so both are
# asserted on every fixture. Only the lines about the snapshot are examined --
# this Mac's other pending items are none of this suite's business.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PS="$W/scripts/pending-setup.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

sc_host_name() { /usr/bin/sed -n "s/^SC_HOST='\(.*\)'$/\1/p" /etc/system-config/paths.env 2>/dev/null \
                 || scutil --get HostName 2>/dev/null || hostname -s; }
HOST="$(sc_host_name)"

# A tiny but GOOD hive tar (the shape the first 4 KiB floor wrongly called
# empty), a real-shaped STUB (an archive holding one directory entry and
# nothing else, which is exactly what the five broken snapshots held), and a
# large good one.
mkdir -p "$T/tiny/[06] Claude Hive/memory"
for i in $(seq 1 22); do printf 'x%s\n' "$i" > "$T/tiny/[06] Claude Hive/memory/f$i.md"; done
mkdir -p "$T/stubsrc/[06] Claude Hive"

mk() { mkdir -p "$T/$1/$HOST/2026-09-20_040000"; printf '%s/%s/%s/2026-09-20_040000' "$T" "$1" "$HOST"; }
d="$(mk small)"; /usr/bin/tar czf "$d/claude-hive.tgz" -C "$T/tiny" "[06] Claude Hive"
d="$(mk big)";   /usr/bin/tar czf "$d/claude-hive.tgz" -C "$W" scripts
d="$(mk stub)"
# tar refuses a directory it cannot list, leaving the one-entry archive.
chmod 000 "$T/stubsrc/[06] Claude Hive"
/usr/bin/tar czf "$d/claude-hive.tgz" -C "$T/stubsrc" "[06] Claude Hive" 2>/dev/null
chmod 755 "$T/stubsrc/[06] Claude Hive"
mk missing >/dev/null      # a snapshot with no claude-hive.tgz at all
mkdir -p "$T/none"         # no snapshot directory at all

printf 'small=%s stub=%s big=%s bytes\n' \
  "$(/usr/bin/stat -f%z "$T/small/$HOST/2026-09-20_040000/claude-hive.tgz")" \
  "$(/usr/bin/stat -f%z "$T/stub/$HOST/2026-09-20_040000/claude-hive.tgz")" \
  "$(/usr/bin/stat -f%z "$T/big/$HOST/2026-09-20_040000/claude-hive.tgz")"

# THE VERDICT STRINGS ARE NOT TYPED HERE. pending decides whether to report by
# matching the writer's verdict line, so a literal on both sides would let a
# reworded verdict keep this suite green while `pending` fired on every switch
# of both Macs for ever (the defect this PR removes). So the two forms come
# from running scripts/resilience-backup.sh itself, in a scratch world, with
# the hive unreadable -- the same wall the weekly agent hits on the real Mac.
WORLD="$T/world"
mkdir -p "$WORLD/hive/[06] Claude Hive/memory" "$WORLD/home" "$WORLD/snaps"
printf 'x\n' > "$WORLD/hive/[06] Claude Hive/memory/a.md"
cat > "$WORLD/paths.env" <<EOF
SC_HOST='VerdictHost'
SC_HIVE_DIR='$WORLD/hive/[06] Claude Hive'
SC_SYSTEM_REPO='$WORLD/no-repo'
SC_PLANS_GIT_DIR='$WORLD/no.git'
EOF
emit_verdict() {   # one full weekly run; prints the verdict between ": " and " -> "
  HOME="$WORLD/home" SC_PATHS_ENV="$WORLD/paths.env" RESILIENCE_DIR="$WORLD/snaps" \
    bash "$W/scripts/resilience-backup.sh" 2>&1 \
    | /usr/bin/sed -n 's/.*resilience-backup: \(.*\) -> .*/\1/p' | /usr/bin/tail -1
}
chmod 000 "$WORLD/hive/[06] Claude Hive"
V_HIVE="$(emit_verdict)"
mkdir -p "$WORLD/home/.claude/skills/inner"; printf 'y\n' > "$WORLD/home/.claude/skills/inner/b"
chmod 000 "$WORLD/home/.claude/skills"
V_MIXED="$(emit_verdict)"
chmod 755 "$WORLD/hive/[06] Claude Hive"; chmod -R 755 "$WORLD/home/.claude/skills"

LOG="$T/home/.cache/system-config/resilience-backup.log"
mkdir -p "$(dirname "$LOG")"
# The live log's shape: a weekly verdict, then the --hive-only lines every
# switch appends after it. `tail -1` could never see the verdict again.
mklog() {
  : > "$LOG"
  printf '2026-09-20 05:33:43 resilience-backup: %s -> /x/2026-09-20_053342\n' "$1" >> "$LOG"
  printf '2026-09-20 05:43:46 resilience-backup --hive-only: packed the hive into 2026-09-20_053404\n' >> "$LOG"
  printf '2026-09-20 05:44:22 resilience-backup --hive-only: hive unchanged since the last good tar\n' >> "$LOG"
}
# The legacy-archive item ("old resilience snapshot(s) ... still hold
# mcp-auth.tgz") reads this Mac's real iCloud folder, not RESILIENCE_DIR: on a
# Mac that still has one, it is another item and none of this suite's business
# (it made 12 of these checks fail on the work Mac until 2026-12-12).
lines() { RESILIENCE_DIR="$T/$1" HOME="$T/home" bash "$PS" 2>&1 | /usr/bin/grep -v 'still hold mcp-auth.tgz' \
            | /usr/bin/grep -c -i 'resilience snapshot\|resilience-backup run\|hive pass' ; }
rc()    { RESILIENCE_DIR="$T/$1" HOME="$T/home" bash "$PS" >/dev/null 2>&1; echo $?; }
says()  { RESILIENCE_DIR="$T/$1" HOME="$T/home" bash "$PS" 2>&1 | /usr/bin/grep -v 'still hold mcp-auth.tgz' \
            | /usr/bin/grep -i -m1 'resilience snapshot\|resilience-backup run\|hive pass'; }

echo "================ the last weekly verdict is OK ================"
mklog OK
is "a large good tar is silent"           "$(lines big)"     "0"
is "a small GOOD tar is silent too"       "$(lines small)"   "0"
is "no snapshot at all is silent"         "$(lines none)"    "0"
is "a stub is reported"                   "$(lines stub)"    "1"
is "a missing hive tar is reported"       "$(lines missing)" "1"
case "$(says stub)"    in *"bytes (empty)"*)  ok "the stub line gives its size" ;; *) bad "the stub line gives its size" ;; esac
case "$(says missing)" in *"is missing from"*) ok "the missing line says missing" ;; *) bad "the missing line says missing" ;; esac
case "$(says stub)"    in *"the SWITCH fills that tar in"*) ok "and names the remedy (the switch, not a hand-run)" ;; *) bad "and names the remedy (got: $(says stub))" ;; esac

echo "================ the weekly verdict is FAILED (claude-hive) ==="
# The EXPECTED steady state on this fleet: the agent cannot read the Drive
# mount, so its hive tar fails every Sunday and the switch fills that tar in.
# Reporting it would fire on every switch of both Macs for ever.
is "the writer really emits the form pending skips" "$V_HIVE" "FAILED (claude-hive)"
mklog "$V_HIVE"
is "a good snapshot stays SILENT"         "$(lines big)"   "0"
is "and so does a small good one"         "$(lines small)" "0"
is "a stub is still reported (by size)"   "$(lines stub)"  "1"

echo "================ the weekly verdict is a REAL other failure ==="
is "the writer lists the parts when more than the hive failed" "$V_MIXED" "FAILED [claude-hive claude-settings]"
mklog "$V_MIXED"
is "a good snapshot reports the run"      "$(lines big)" "1"
case "$(says big)" in *"FAILED on: claude-hive claude-settings"*) ok "it prints the parts the writer named" ;; *) bad "it prints the parts the writer named (got: $(says big))" ;; esac
case "$(says big)" in *"claude-hive in that list is expected"*) ok "and says the hive in that list is not news" ;; *) bad "and says the hive in that list is not news" ;; esac
is "a stub reports the hive only, once"   "$(lines stub)" "1"

echo "================ the SWITCH's own pass failed last ============"
# A good-but-STALE tar: the size check is happy, so only the --hive-only line
# says the hive has moved on since it was packed (final review's low).
mklog "$V_HIVE"
printf '2026-09-20 05:45:01 resilience-backup --hive-only: FAILED (see above); pending names this until a run that can read the hive\n' >> "$LOG"
is "a good snapshot now reports the stale tar" "$(lines big)" "1"
case "$(says big)" in *"good but STALE"*) ok "it says the tar no longer matches the hive" ;; *) bad "it says the tar no longer matches the hive (got: $(says big))" ;; esac
# ...and a later good pass clears it by itself.
printf '2026-09-20 05:46:02 resilience-backup --hive-only: packed the hive into 2026-09-20_053404\n' >> "$LOG"
is "a later good pass clears it"          "$(lines big)" "0"

echo "================ sign-ins left in the legacy iCloud snapshots (finding 3) ===="
# The pre-2026-11-30 snapshots in the shared iCloud hold mcp-auth.tgz, OAuth
# sign-ins that must not live in a cloud. resilience-backup ages them out with the
# snapshots; `pending` names them for as long as any remains in THIS host's folder.
# A scratch paths.env: pending loads the declared paths over the environment, so
# the legacy root has to come from here and not from this Mac's real one.
printf "SC_HOST='%s'\nSC_ICLOUD_BACKUPS='%s'\n" "$HOST" "$T/legacy" > "$T/paths-pending.env"
mcp_lines() { SC_PATHS_ENV="$T/paths-pending.env" RESILIENCE_DIR="$T/big" HOME="$T/home" bash "$PS" 2>&1 | /usr/bin/grep -c 'still hold mcp-auth.tgz'; }
mcp_says()  { SC_PATHS_ENV="$T/paths-pending.env" RESILIENCE_DIR="$T/big" HOME="$T/home" bash "$PS" 2>&1 | /usr/bin/grep -A1 -m1 'still hold mcp-auth.tgz'; }
mklog OK
is "no legacy snapshot is silent" "$(mcp_lines)" "0"
mkdir -p "$T/legacy/$HOST/2026-11-01_000000" "$T/legacy/OtherHost/2026-11-01_000000"
printf 'x\n' > "$T/legacy/OtherHost/2026-11-01_000000/mcp-auth.tgz"
printf 'h\n' > "$T/legacy/$HOST/2026-11-01_000000/claude-hive.tgz"
is "another host's sign-ins are that host's item" "$(mcp_lines)" "0"
is "this host's snapshot with no mcp-auth.tgz is silent" "$(mcp_lines)" "0"
printf 'x\n' > "$T/legacy/$HOST/2026-11-01_000000/mcp-auth.tgz"
mkdir -p "$T/legacy/$HOST/2026-11-08_000000"; printf 'x\n' > "$T/legacy/$HOST/2026-11-08_000000/mcp-auth.tgz"
is "mcp-auth.tgz in this host's folder is one item" "$(mcp_lines)" "1"
case "$(mcp_says)" in *"2 old"*) ok "which counts the snapshots that hold one" ;; *) bad "which counts them (got: $(mcp_says))" ;; esac
case "$(mcp_says)" in *"-name mcp-auth.tgz -delete"*) ok "and names the exact removal" ;; *) bad "and names the exact removal (got: $(mcp_says))" ;; esac
is "pending still exits 0" "$(SC_PATHS_ENV="$T/paths-pending.env" RESILIENCE_DIR="$T/big" HOME="$T/home" bash "$PS" >/dev/null 2>&1; echo $?)" "0"
rm -f "$T/legacy/$HOST"/*/mcp-auth.tgz
is "once they are gone it is silent again" "$(mcp_lines)" "0"

echo "================ always exit 0 ================================"
for f in big small none stub missing; do is "exit 0 on $f" "$(rc "$f")" "0"; done

printf '\n%s: %d passed, %d failed\n' "$(basename "$0")" "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
