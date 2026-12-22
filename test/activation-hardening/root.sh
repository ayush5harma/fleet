#!/usr/bin/env bash
# The root block of a switch, end to end, as far as it can run without root:
# the same call sequence hosts/common/activation.nix makes, through the real
# libs, with `ACT_AS_USER=env HOME=<scratch>` for `sudo -H -u <user>` and stub
# launchctl / open. Asserted: the switch goes on past a failed optional step,
# stops at a required one, the stamp says clean or "warnings=N" and is
# withheld when an essential step failed, root writes its stamps under its
# own state dir and never under the user's ~/.cache, and a stamp a previous
# generation left in the user's cache is migrated once. The root-only half of
# act_root_env (seams dropped, table and state dir pinned) is taken by the
# ACT_EUID=0 stand-in (section 10): the real EUID 0 is never needed.
# The ACT_* variables are read by the sourced libs, which shellcheck cannot see.
# shellcheck disable=SC2034,SC1090
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB="$W/scripts/lib/activation-steps.sh"
ROOTLIB="$W/scripts/lib/activation-root.sh"
T="$(mktemp -d)"; trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
lines() { if [ -f "$1" ]; then grep -c . "$1"; else echo 0; fi; }
exists() { if [ -e "$1" ]; then echo yes; else echo no; fi; }

H="$T/home"; CACHE="$H/.cache/system-config"; RS="$T/rootstate"; STUB="$T/stub"
mkdir -p "$H/.config/nix" "$STUB"
printf 'experimental-features = nix-command flakes\n' > "$H/.config/nix/nix.conf"
printf 'trusted-users = root\n' > "$T/custom.conf"
STAMP="$CACHE/activation.complete"; RECORD="$CACHE/activation.warnings"
# The protected-folder check reads these and nothing of this Mac's.
printf "SC_HOST='testhost'\n" > "$T/paths.env"
export SC_PATHS_ENV="$T/paths.env" SC_DA_ROOT="$T/system"
# launchctl: logs its argv; exit status from $T/launchctl-rc (default 0).
cat > "$STUB/launchctl" <<'EOF'
#!/bin/sh
echo "$*" >> "$STUB_LOG/launchctl.calls"
exit "$(cat "$STUB_LOG/launchctl-rc" 2>/dev/null || echo 0)"
EOF
# the GUI-session wrapper (launchctl asuser <uid> sudo -u <user>): logs the pane opened.
cat > "$STUB/gui" <<'EOF'
#!/bin/sh
echo "$*" >> "$STUB_LOG/gui.calls"
exit 0
EOF
chmod +x "$STUB/launchctl" "$STUB/gui"
export STUB_LOG="$T"
calls() { if [ -f "$T/$1.calls" ]; then grep -c . "$T/$1.calls"; else echo 0; fi; }

# rootblock <mcp-rc> <install-rc> [extra-body]: the root block's shape. Each
# step is one act_run; REACHED-END proves the script outlived the failures.
rootblock() {
  mkdir -p "$RS"   # nix-gc.nix's preActivation loop, in a switch
  ( set -eu -o pipefail
    ACT_ROOT_STATE="$RS" ACT_AS_USER="env HOME=$H" ACT_LAUNCHCTL="$STUB/launchctl" \
      ACT_GUI_AS_USER="$STUB/gui" ACT_NIX_CUSTOM_CONF="$T/custom.conf"
    # shellcheck disable=SC1090
    . "$LIB"; . "$ROOTLIB"
    act_root_begin alice "$H" /unused-when-ACT_ROOT_STATE-is-set
    act_run nix-daemon-kickstart act_nixconf_kickstart
    act_run fda-check act_fda_check
    act_run mcp-config sh -c "exit $1"
    act_run install-apps sh -c "touch '$T/install-ran'; exit $2"
    echo REACHED-END
    act_publish_root
    act_run pending-report true
    act_publish_root
    act_run activation-stamp act_write_stamp gen-1
  ) 2>&1
}

echo "================ 1. a failed optional step: the block still finishes ========"
out="$(rootblock 1 0)"; rc=$?
is "the root block exited 0"                 "$rc" "0"
says "it reached the end"                    "$out" "REACHED-END"
says "the step after it ran"                 "$(exists "$T/install-ran")" "yes"
says "one WARNING names the failed step"     "$out" "WARNING: mcp-config failed (exit 1)"
is "the user's record has that step only"    "$(cut -f1 "$RECORD")" "mcp-config"
is "recorded as a root-origin line"          "$(cut -f2 "$RECORD")" "root"
is "the stamp's first line is the generation" "$(sed -n 1p "$STAMP")" "gen-1"
is "the stamp says one warning"              "$(sed -n 2p "$STAMP")" "warnings=1"

echo "================ 2. a second run is idempotent =============================="
before="$(cut -f1,2,4 "$RECORD")|$(cat "$STAMP")"
out="$(rootblock 1 0)"
after="$(cut -f1,2,4 "$RECORD")|$(cat "$STAMP")"
is "same record and same stamp"              "$after" "$before"
is "still a single record line"              "$(lines "$RECORD")" "1"

echo "================ 3. a failed essential step withholds the stamp (L5) ======="
out="$(rootblock 1 3)"; rc=$?
is "still exit 0"                            "$rc" "0"
says "it reached the end"                    "$out" "REACHED-END"
says "install-apps is named"                 "$(cut -f1 "$RECORD" | tr '\n' ' ')" "install-apps"
is "both failures are recorded"              "$(lines "$RECORD")" "2"
is "activation.complete is gone, so bootstrap runs the switch again" "$(exists "$STAMP")" "no"
says "and the switch output says why"        "$out" "activation.complete withheld: 'install-apps' failed"

echo "================ 4. a clean run clears them and the stamp says so ==========="
out="$(rootblock 0 0)"; rc=$?
is "exit 0"                                  "$rc" "0"
is "no records left"                         "$(lines "$RECORD")" "0"
is "the stamp says clean"                    "$(sed -n 2p "$STAMP")" "warnings=0"

echo "================ 5. a required step that fails stops the block =============="
printf 'gen-0\nwarnings=0\n' > "$STAMP"
rm -f "$T/install-ran"
out="$( ( set -eu -o pipefail
  ACT_ROOT_STATE="$RS" ACT_AS_USER="env HOME=$H"
  # shellcheck disable=SC1090
  . "$LIB"; . "$ROOTLIB"
  act_root_begin alice "$H" /unused
  act_run etc-preflight sh -c 'exit 4'
  touch "$T/install-ran"
  act_write_stamp gen-2 ) 2>&1 )"; rc=$?
is "status is the required step's own"       "$rc" "4"
says "named as required"                     "$out" "required activation step 'etc-preflight' failed (exit 4)"
is "nothing after it ran"                    "$(exists "$T/install-ran")" "no"
is "the stamp still names the last completed generation" "$(sed -n 1p "$STAMP")" "gen-0"

echo "================ 6. root writes no stamp under the user's cache (F16) ======="
rootblock 0 0 >/dev/null
is "no nix-conf stamp in ~/.cache"           "$(exists "$CACHE/nix-conf.sha")" "no"
is "no FDA stamp in ~/.cache"                "$(exists "$CACHE/fda-prompted")" "no"
is "the nix.conf stamp is in the root state dir" "$(exists "$RS/nix-conf.sha")" "yes"
is "the only files in ~/.cache are the user's own two" \
   "$(ls "$CACHE" | tr '\n' ' ')" "activation.complete activation.warnings "

echo "================ 6b. a state dir that is a symlink is refused, not followed ="
rm -rf "$RS"; mkdir -p "$T/elsewhere"; ln -s "$T/elsewhere" "$RS"
out="$( ( set -eu -o pipefail
  ACT_ROOT_STATE="$RS" ACT_AS_USER="env HOME=$H" ACT_LAUNCHCTL="$STUB/launchctl" ACT_NIX_CUSTOM_CONF="$T/custom.conf"
  . "$LIB"; . "$ROOTLIB"
  act_root_begin alice "$H" /unused
  act_run mcp-config false
  act_run nix-daemon-kickstart act_nixconf_kickstart
  echo REACHED-END ) 2>&1 )"; rc=$?
is "the block still finishes"                "$rc" "0"
says "it says the state dir is unusable"     "$out" "is not a directory"
is "nothing was written through the link"    "$(ls -A "$T/elsewhere" | wc -l | tr -d ' ')" "0"
rm -f "$RS"

echo "================ 7. the nix.conf stamp: kickstart once, retry on failure ===="
rm -rf "$RS" "$CACHE"; : > "$T/launchctl.calls"
rootblock 0 0 >/dev/null
is "first run kickstarts the daemon"         "$(calls launchctl)" "1"
rootblock 0 0 >/dev/null
is "an unchanged nix.conf does not"          "$(calls launchctl)" "1"
printf 'trusted-users = root alice\n' > "$T/custom.conf"
rootblock 0 0 >/dev/null
is "a changed one does"                      "$(calls launchctl)" "2"
printf 'trusted-users = root bob\n' > "$T/custom.conf"
echo 1 > "$T/launchctl-rc"
out="$(rootblock 0 0)"; rc=$?
is "a failed kickstart does not stop the block" "$rc" "0"
says "it warns once and records the step"    "$(cut -f1 "$RECORD")" "nix-daemon-kickstart"
is "the stamp says one warning"              "$(sed -n 2p "$STAMP")" "warnings=1"
rm -f "$T/launchctl-rc"
rootblock 0 0 >/dev/null
is "the failure was retried on the next run" "$(calls launchctl)" "4"
is "and cleared once it worked"              "$(lines "$RECORD")" "0"

echo "================ 8. a legacy stamp in the user's cache is migrated =========="
rm -rf "$RS" "$CACHE"; : > "$T/launchctl.calls"
rootblock 0 0 >/dev/null
mv "$RS/nix-conf.sha" "$CACHE/nix-conf.sha"          # what the last generation left
rootblock 0 0 >/dev/null
is "the migrated hash prevented a second kickstart" "$(calls launchctl)" "1"
is "the legacy file is gone"                 "$(exists "$CACHE/nix-conf.sha")" "no"
is "its value now lives in the root state dir" "$(exists "$RS/nix-conf.sha")" "yes"
rootblock 0 0 >/dev/null
is "a third run is the same"                 "$(calls launchctl)" "1"
printf 'not a hash\n' > "$CACHE/nix-conf.sha"; rm -f "$RS/nix-conf.sha"
rootblock 0 0 >/dev/null
is "a legacy file that is not a hash is not trusted" "$(calls launchctl)" "2"
is "and is removed all the same"             "$(exists "$CACHE/nix-conf.sha")" "no"

echo "================ 9. the privacy pane is opened once, from a root stamp ======"
rm -rf "$RS" "$CACHE"; : > "$T/gui.calls"
# Messages: a switch opens no folder macOS may raise a dialog for.
printf "SC_MESSAGES_BACKUP='1'\n" >> "$T/paths.env"
DB="$H/Library/Messages/chat.db"
mkdir -p "${DB%/*}"; printf 'x' > "$DB"; chmod 000 "$DB"
out="$(rootblock 0 0)"
says "a refusal is reported"                 "$out" "macOS refuses Messages -- skipped:"
is "the pane was opened"                     "$(calls gui)" "1"
is "the stamp is under the root state dir"   "$(exists "$RS/fda-prompted")" "yes"
rootblock 0 0 >/dev/null
is "not opened again"                        "$(calls gui)" "1"
rm -f "$RS/fda-prompted"; : > "$CACHE/fda-prompted"   # a previous generation's stamp
rootblock 0 0 >/dev/null
is "a legacy stamp also suppresses the pane" "$(calls gui)" "1"
is "the legacy stamp is gone"                "$(exists "$CACHE/fda-prompted")" "no"
chmod 644 "$DB"
out="$(rootblock 0 0)"
case "$out" in *"macOS refuses"*) bad "nothing refused is silent: $out" ;; *) ok "nothing refused is silent" ;; esac
is "and clears the root stamp"               "$(exists "$RS/fda-prompted")" "no"

echo "================ 10. as root, every test seam is dropped and the table and state dir are pinned ====="
# ACT_EUID=0 takes act_root_env's root branch without being root. Every seam is
# set to a marker; none may survive, and the table and state dir are Nix's.
SEAMS="ACT_AS_USER ACT_GUI_AS_USER ACT_LAUNCHCTL ACT_EUID ACT_STAMP ACT_NIX_CUSTOM_CONF ACT_SYSTEMSETUP ACT_PREV_SYSTEM"
root_env() {  # root_env <ACT_EUID value or -> : the variables left after act_root_env alice
  ( export ACT_AS_USER=seam ACT_GUI_AS_USER=seam ACT_LAUNCHCTL=seam ACT_STAMP=seam ACT_NIX_CUSTOM_CONF=seam \
      ACT_SYSTEMSETUP=seam ACT_PREV_SYSTEM=seam ACT_TABLE=/seam/table ACT_ROOT_STATE=/seam/state
    [ "$1" = - ] || export ACT_EUID="$1"
    . "$LIB"
    act_root_env alice "$H" /pinned/state
    left=""; for v in $SEAMS; do [ -z "${!v+x}" ] || left="$left $v"; done
    echo "left:${left:- none}"; echo "table:$ACT_TABLE"; echo "state:$ACT_ROOT_STATE" )
}
out="$(root_env 0)"
says "no seam survives a root activation"    "$out" "left: none"
says "the table is the lib's own"            "$out" "table:$W/scripts/lib/activation-steps.tsv"
says "the state dir is the one Nix passed"   "$out" "state:/pinned/state"
out="$(root_env 1000)"
says "without root (and no stand-in) the seams stay, as the offline tests need" "$out" "left: ACT_AS_USER ACT_GUI_AS_USER ACT_LAUNCHCTL ACT_EUID ACT_STAMP ACT_NIX_CUSTOM_CONF ACT_SYSTEMSETUP ACT_PREV_SYSTEM"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
