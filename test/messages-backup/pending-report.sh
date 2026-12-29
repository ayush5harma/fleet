#!/usr/bin/env bash
# pending-setup's Messages-backup block against scratch fixtures: what it says
# about a fresh copy, a copy older than eight days, no copy at all, a host that
# does not declare the job, and a Mac with no Messages data. No cloud is
# touched; the destination comes from MESSAGES_BACKUP_DIR and the declaration
# from a scratch paths.env, both read through the same scripts/lib/messages.sh
# the writer uses.
#
# `pending` must be SILENT on a healthy Mac and must ALWAYS exit 0, so both are
# asserted on every fixture. Only the lines about the Messages backup are
# examined -- this Mac's other pending items are none of this suite's business.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PS="$W/scripts/pending-setup.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0; SKIP=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
# A SKIP IS NOT A PASS (PR #49 delta review): the activation-PATH case is the
# one that matters most here, so counting it green when it could not run would
# overstate exactly the wrong thing.
skip() { SKIP=$((SKIP+1)); printf '  SKIP  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

# A source that exists, so the "this Mac has Messages data" gate is satisfied
# without reading anything real.
SRC="$T/Messages"; mkdir -p "$SRC"; printf 'not really sqlite\n' > "$SRC/chat.db"

cat > "$T/on.env" <<EOF
SC_HOST='ScratchHost'
SC_ROLE='personal'
SC_MESSAGES_BACKUP='1'
EOF
cat > "$T/off.env" <<EOF
SC_HOST='ScratchHost'
SC_ROLE='work'
SC_MESSAGES_BACKUP='0'
EOF
# The label and the declaration apart: a Mac labelled personal whose
# paths.env does not say, and a Mac of another label that declares the job.
cat > "$T/label-only.env" <<EOF
SC_HOST='ScratchHost'
SC_ROLE='personal'
EOF
cat > "$T/lab-on.env" <<EOF
SC_HOST='ScratchHost'
SC_ROLE='lab7'
SC_MESSAGES_BACKUP='1'
EOF

mkroot() {   # mkroot <name> [dated dir ...]
  local r="$T/$1"; shift
  mkdir -p "$r"
  local d; for d in "$@"; do mkdir -p "$r/$d"; printf 'db\n' > "$r/$d/chat.db"; done
  printf '%s' "$r"
}
FRESH="$(mkroot fresh "$(date '+%Y-%m-%d')")"
# Nine days back: past the eight-day floor, whatever day the suite runs.
STALE="$(mkroot stale "$(date -v-9d '+%Y-%m-%d')")"
# Seven days back: inside the window a weekend-asleep Mac lands in.
RECENT="$(mkroot recent "$(date -v-7d '+%Y-%m-%d')")"
EMPTY="$(mkroot empty)"

# The root's PARENT has to exist for the block to judge at all (an unmounted
# Drive is not a stale backup), and it does for every fixture above.
run() {   # run <env file> <root> [source dir]
  HOME="$T/home" SC_PATHS_ENV="$1" MESSAGES_BACKUP_DIR="$2" \
    MESSAGES_SOURCE_DIR="${3:-$SRC}" bash "$PS" 2>&1
}
lines() { run "$@" | /usr/bin/grep -c -i 'messages backup'; }
rc()    { run "$@" >/dev/null 2>&1; echo $?; }
says()  { run "$@" | /usr/bin/grep -i -m1 'messages backup'; }

echo "================ a fresh copy is silent ========================"
is "today's copy says nothing"        "$(lines "$T/on.env" "$FRESH")"  "0"
is "and so does a seven-day-old one"  "$(lines "$T/on.env" "$RECENT")" "0"

echo "================ a stale copy is named, with the FDA remedy ===="
is "nine days old is reported, once"  "$(lines "$T/on.env" "$STALE")"  "1"
case "$(says "$T/on.env" "$STALE")" in
  *"over a week old"*) ok "it says how old" ;;
  *) bad "it says how old (got: $(says "$T/on.env" "$STALE"))" ;;
esac
case "$(says "$T/on.env" "$STALE")" in
  *"Full Disk Access"*) ok "and names Full Disk Access as the cause to check" ;;
  *) bad "and names Full Disk Access (got: $(says "$T/on.env" "$STALE"))" ;;
esac

echo "================ no copy at all is named ======================="
is "an empty destination is reported"  "$(lines "$T/on.env" "$EMPTY")" "1"
case "$(says "$T/on.env" "$EMPTY")" in
  *"exactly one copy"*) ok "it says what is at stake" ;;
  *) bad "it says what is at stake (got: $(says "$T/on.env" "$EMPTY"))" ;;
esac

echo "================ a host that does not declare it is silent ====="
is "the work role says nothing"        "$(lines "$T/off.env" "$EMPTY")" "0"
is "not even about a stale copy"       "$(lines "$T/off.env" "$STALE")" "0"
is "the label personal is not the declaration" "$(lines "$T/label-only.env" "$EMPTY")" "0"
is "a Mac of another label that declares it is told" "$(lines "$T/lab-on.env" "$EMPTY")" "1"

echo "================ a Mac with no Messages data is silent ========="
is "no chat.db, no report"             "$(lines "$T/on.env" "$EMPTY" "$T/no-such-messages")" "0"

echo "================ an unmounted destination is silent ============"
# The PARENT of the root is what says the Drive is there. Missing means "not
# mounted", which is not the same as "the backup is stale".
is "an absent parent is not an accusation" \
   "$(lines "$T/on.env" "$T/not-mounted/deeper/Messages Backup")" "0"

echo "================ ...and under the ACTIVATION PATH too ==========="
# THE CHANNEL THAT MATTERS IS THE SWITCH, and it does not run under a login
# shell's PATH. pending-setup's own `sc_seed_path` call omits /usr/bin, so the
# system directories land BEHIND the store ones and a bare `date` there is GNU
# coreutils', which has no `-v`: the cutoff came out empty and the item was
# swallowed -- dead on every switch while green in this suite (PR #49 review).
# So the stale case is re-run under home-manager's real activation PATH, taken
# from the built generation rather than typed.
# LIFTED, not typed: the PATH comes out of the BUILT home-manager generation,
# the same way test/remote-access lifts its activation block, so the proof
# cannot drift from what ships. Needs a working Nix; skipped without one.
HM_PATH=""
HM_HOST="${1:-$(hostname -s)}"
if HM_GEN="$(cd "$W" && nix build --no-link --print-out-paths \
      ".#darwinConfigurations.$HM_HOST.config.home-manager.users.${USER:-$(id -un)}.home.activationPackage" \
      2>/dev/null)"; then
  HM_PATH="$(/usr/bin/sed -n 's/^export PATH="\(.*\)"$/\1/p' "$HM_GEN/activate" 2>/dev/null | /usr/bin/head -1)"
fi
if [ -n "$HM_PATH" ]; then
  # The store-only set really is missing /usr/bin, which is the whole reason
  # the bare `date` resolved to GNU's.
  case "$HM_PATH" in *"/usr/bin"*) bad "the activation PATH has no /usr/bin" ;; *) ok "the activation PATH has no /usr/bin, as the module header says" ;; esac
  actlines() { PATH="$HM_PATH" HOME="$T/home" SC_PATHS_ENV="$T/on.env" \
      MESSAGES_BACKUP_DIR="$STALE" MESSAGES_SOURCE_DIR="$SRC" \
      bash "$PS" 2>&1 | /usr/bin/grep -c -i 'messages backup'; }
  is "a stale copy is reported under the activation PATH" "$(actlines)" "1"
else
  skip "the activation PATH has no /usr/bin (could not build the home-manager generation to lift it)"
  skip "the stale copy under the activation PATH, for the same reason"
fi

echo "================ a FAILED export is named on its own ==========="
# The copy and the export are separate steps: a perfectly fresh dated copy
# says nothing about whether the transcript is still being written, and the
# export runs where stdout is discarded (PR #49 review).
MBSTATE="$T/home/.local/state/system-config/messages-backup"
mkdir -p "$MBSTATE"
printf '2026-09-20 16:00:00\texit 1 on 2026-07-05..2026-07-12\n' > "$MBSTATE/export.failed"
efail() { run "$T/on.env" "$FRESH" | /usr/bin/grep -c -i 'transcript export'; }
is "a fresh copy with a failed export is still reported" "$(efail)" "1"
case "$(run "$T/on.env" "$FRESH" | /usr/bin/grep -i -m1 'transcript export')" in
  *"exit 1 on 2026-07-05..2026-07-12"*) ok "it carries the reason the writer left" ;;
  *) bad "it carries the reason the writer left" ;;
esac
is "exit 0 with a failed export"  "$(rc "$T/on.env" "$FRESH")" "0"
rm -f "$MBSTATE/export.failed"
is "and it is silent once the stamp is gone" "$(efail)" "0"

echo "================ always exit 0 ================================="
is "exit 0 on a stale copy"   "$(rc "$T/on.env" "$STALE")" "0"
is "exit 0 on no copy"        "$(rc "$T/on.env" "$EMPTY")" "0"
is "exit 0 on a fresh copy"   "$(rc "$T/on.env" "$FRESH")" "0"

printf '\n%s: %d passed, %d failed, %d skipped\n' "$(basename "$0")" "$PASS" "$FAIL" "$SKIP"
[ "$FAIL" -eq 0 ]
