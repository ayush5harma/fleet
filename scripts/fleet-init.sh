#!/bin/bash
# fleet-init: choose what a Mac gets from fleet, and write the choice into
# your own flake.
#
#   fleet-init [--dir DIR] [--host NAME] [--preset minimal|recommended|everything]
#              [--enable a,b] [--disable c,d] [--skip-apps x,y] [--yes]
#              [--catalogue FILE] [--fleet FLAKEREF] [--email ADDR] [--name NAME]
#              [--account ADDR]
#
# The menu is fleet's catalogue (`nix eval --json <fleet>#fleetCatalogue`, or
# --catalogue FILE): every `sc.features.<name>` toggle with its description,
# group, default, the features it requires and a probe, three presets, and
# the vendor apps a host may skip. Interactive by default; --yes takes the
# preset plus the flags and asks nothing.
#
# DIR (default: the current directory) is your flake. Empty or absent, it is
# created from fleet's starter template (`nix flake init -t fleet`) with this
# Mac in registry.nix and owner.nix filled in from this account, and made a
# git repository, because a flake sees tracked files only. An existing flake
# (the starter, or a fork of fleet) keeps every file but one block: the
# choices live in hosts/<host>/default.nix between
#   # BEGIN fleet-init choices
#   # END fleet-init choices
# and a re-run rewrites only those lines. A re-run with no --preset starts
# from what that block says, so hand edits there are kept.
#
# DIR may be a folder in iCloud Drive (2026-12-26). It is then a settings
# folder: plain files and no git repository, named in owner.nix as
# cloud.config, which every Mac builds from where it is. Give it a parent of
# its own ("<iCloud Drive>/System/Config") and the other files fleet keeps in
# iCloud go into that parent beside it.
#
# --fleet FLAKEREF is the `fleet` input a NEW flake points at (default: the
# address in the starter template's own `inputs.fleet.url`; no address is
# written in this script); the end-to-end job passes the commit under test.
#
# A NEW flake gets values this script cannot know, and it says which, from
# where, and which you must check before the first switch (2026-12-20):
#   --email ADDR    your git commit address (default: `git config --global
#                   user.email`, then <user>@example.com); owner.nix git.email.
#   --name NAME     your git name (default: the account's full name).
#   --account ADDR  the Google account whose Drive holds this Mac's data:
#                   registry.nix claudeAccount and personalAccount. Default:
#                   the --email address, except a GitHub no-reply address
#                   (never a Google account) or the invented one, which leave
#                   the placeholder you@example.com for you to replace.
#   labelPrefix     "local.<user>", invented: it names every launchd job, and
#                   changing it later leaves the old jobs loaded.
#   repoUrl         the placeholder https://github.com/you/my-macs.git: set it
#                   to where this flake lives before another Mac clones it.
#
# Runs on the stock /bin/bash 3.2 a fresh Mac has: no associative arrays, no
# ${x,,}, no mapfile. Needs jq (macOS 15 and later ship /usr/bin/jq; `nix run
# fleet#init` brings its own) and git.
#
# Exit status: 0 written (or unchanged), 1 refused or failed, 2 a usage error
# (an unknown flag, preset, feature or app).

set -u

say()  { printf '%s\n' "$*"; }
err()  { printf 'fleet-init: %s\n' "$*" >&2; }
die()  { err "$*"; exit 1; }
usage_die() { err "$*"; exit 2; }

# Where this script really lives: ~/.local/bin/fleet-init is a chain of
# symlinks into the store copy of fleet's tree, and the starter template and
# the flake to ask for the catalogue are beside it there.
self_path() {
  local p=$0 t
  while [ -L "$p" ]; do
    t=$(readlink "$p")
    case "$t" in /*) p=$t ;; *) p="$(dirname "$p")/$t" ;; esac
  done
  printf '%s' "$p"
}
FLEET_SRC="$(cd "$(dirname "$(self_path)")/.." 2>/dev/null && pwd)"

DIR="" HOST="" PRESET="" ENABLE="" DISABLE="" SKIP_APPS="" YES=0
CATALOGUE="${FLEET_INIT_CATALOGUE:-}" FLEET_REF="" EMAIL="" FULLNAME="" ACCOUNT=""
# Where each value written into a new flake came from, said at the end.
EMAIL_SRC="" NAME_SRC="" ACCOUNT_SRC=""
TEMPLATE="${FLEET_INIT_TEMPLATE:-$FLEET_SRC/template/starter}"
# The flake a NEW flake takes `fleet` from, when --fleet does not say: the one
# the starter template names (2026-12-13), never an address typed here.
template_fleet_ref() {
  sed -nE 's/^[[:space:]]*inputs\.fleet\.url[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "$TEMPLATE/flake.nix" 2>/dev/null | head -n 1
}

need_arg() { [ "$#" -ge 2 ] && [ -n "$2" ] && [ "${2#--}" = "$2" ] || usage_die "$1 needs a value"; }
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dir)       need_arg "$@"; DIR=$2; shift 2 ;;
    --host)      need_arg "$@"; HOST=$2; shift 2 ;;
    --preset)    need_arg "$@"; PRESET=$2; shift 2 ;;
    --enable)    need_arg "$@"; ENABLE="$ENABLE,$2"; shift 2 ;;
    --disable)   need_arg "$@"; DISABLE="$DISABLE,$2"; shift 2 ;;
    --skip-apps) need_arg "$@"; SKIP_APPS="$SKIP_APPS,$2"; shift 2 ;;
    --catalogue) need_arg "$@"; CATALOGUE=$2; shift 2 ;;
    --fleet)     need_arg "$@"; FLEET_REF=$2; shift 2 ;;
    --email)     need_arg "$@"; EMAIL=$2; shift 2 ;;
    --name)      need_arg "$@"; FULLNAME=$2; shift 2 ;;
    --account)   need_arg "$@"; ACCOUNT=$2; shift 2 ;;
    --dir=*)       DIR=${1#*=}; shift ;;
    --host=*)      HOST=${1#*=}; shift ;;
    --preset=*)    PRESET=${1#*=}; shift ;;
    --enable=*)    ENABLE="$ENABLE,${1#*=}"; shift ;;
    --disable=*)   DISABLE="$DISABLE,${1#*=}"; shift ;;
    --skip-apps=*) SKIP_APPS="$SKIP_APPS,${1#*=}"; shift ;;
    --catalogue=*) CATALOGUE=${1#*=}; shift ;;
    --fleet=*)     FLEET_REF=${1#*=}; shift ;;
    --email=*)     EMAIL=${1#*=}; shift ;;
    --name=*)      FULLNAME=${1#*=}; shift ;;
    --account=*)   ACCOUNT=${1#*=}; shift ;;
    -y|--yes)    YES=1; shift ;;
    -h|--help)   awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$(self_path)"; exit 0 ;;
    *) usage_die "unknown argument: $1 (try --help)" ;;
  esac
done

# The role a new host gets is the starter template's own, so fleet-init and
# `nix flake init -t` start a Mac the same way.
ROLE=$(sed -nE 's/^[[:space:]]*role[[:space:]]*=[[:space:]]*"([a-z][a-z0-9-]*)".*/\1/p' "$TEMPLATE/registry.nix" 2>/dev/null | head -1)
ROLE=${ROLE:-personal}

JQ=$(command -v jq 2>/dev/null || true)
[ -n "$JQ" ] || { [ -x /usr/bin/jq ] && JQ=/usr/bin/jq; }
[ -n "$JQ" ] || die "needs jq (macOS 15 ships /usr/bin/jq; or: nix run ${FLEET_REF:-$(template_fleet_ref)}#init)"

# ── The host name ────────────────────────────────────────────────────────────
# The registry key is the Mac's hostname (letters, digits, hyphens; flake.nix
# validateHost), and the first switch renames the Mac to it.
sanitise_host() {
  printf '%s' "$1" | tr -c 'A-Za-z0-9-' '-' | sed -e 's/--*/-/g' -e 's/^-//' -e 's/-$//'
}
if [ -z "$HOST" ]; then
  HOST=$(sanitise_host "$(scutil --get LocalHostName 2>/dev/null || hostname -s 2>/dev/null)")
  [ -n "$HOST" ] || HOST=my-mac
fi
case "$HOST" in
  *[!A-Za-z0-9-]*|'') usage_die "--host '$HOST' is not a hostname (letters, digits and hyphens)" ;;
esac
DIR="${DIR:-$PWD}"
case "$DIR" in /*) ;; *) DIR="$PWD/$DIR" ;; esac
# Lexically, since the folder may not exist yet: owner.nix's repoDir is
# derived from DIR and its validator refuses '.' and '..' (the first
# starter-e2e run passed '<checkout>/../my-macs', 2026-12-05).
plain_path() {
  local part out="" parts
  IFS=/ read -r -a parts <<<"$1"
  for part in ${parts[@]+"${parts[@]}"}; do
    case "$part" in
      ''|.) ;;
      ..) out="${out%/*}" ;;
      *) out="$out/$part" ;;
    esac
  done
  printf '%s' "${out:-/}"
}
DIR=$(plain_path "$DIR")

# ── The catalogue ────────────────────────────────────────────────────────────
TMPD=$(mktemp -d) || die "mktemp failed"
trap 'rm -rf "$TMPD"' EXIT
if [ -z "$CATALOGUE" ]; then
  CATALOGUE="$TMPD/catalogue.json"
  src="path:$FLEET_SRC"
  if [ ! -f "$FLEET_SRC/flake.nix" ]; then
    src="${FLEET_REF:-$(template_fleet_ref)}"
    [ -n "$src" ] || die "no catalogue and no fleet flake to read it from: pass --fleet FLAKEREF or --catalogue FILE"
  fi
  command -v nix >/dev/null 2>&1 || die "no catalogue: pass --catalogue FILE, or install Nix so it can be read from $src"
  nix --extra-experimental-features 'nix-command flakes' eval --json "$src#fleetCatalogue" >"$CATALOGUE" \
    || die "could not read the catalogue from $src#fleetCatalogue"
fi
[ -r "$CATALOGUE" ] || die "cannot read the catalogue $CATALOGUE"
"$JQ" -e '(.features | type) == "object" and (.presets | type) == "object"' "$CATALOGUE" >/dev/null 2>&1 \
  || die "$CATALOGUE is not a fleet catalogue (it needs .features and .presets)"

US=$(printf '\037')
# Parallel indexed arrays, one slot per feature, in display order (group,
# then name): bash 3.2 has no associative arrays.
# F_CAUT: the catalogue's optional `caution`, present when a feature moves or
# deletes data or opens access; F_OK: confirmed in this run's menu.
F_NAME=(); F_GROUP=(); F_DEF=(); F_DESC=(); F_REQ=(); F_ON=(); F_CAUT=(); F_OK=()
# F_SAID: somebody turned it on or off by name, here or in the block already
# written. F_OUT: what the host's file sets it to outside the block, or empty.
F_SAID=(); F_OUT=()
A_NAME=(); A_GROUP=(); A_DEF=(); A_DESC=(); A_ON=()
JQ_ROWS='to_entries | sort_by((.value.group // "other"), .key)[]
  | [ .key, (.value.group // "other"), (if .value.default then "1" else "0" end),
      ((.value.description // "") | gsub("[\\t\\n\\r\u001f]+"; " ") | gsub("  +"; " ")),
      ((.value.requires // []) | join(",")),
      ((.value.caution // "") | gsub("[\\t\\n\\r\u001f]+"; " ") | gsub("  +"; " ")) ] | join("\u001f")'
while IFS="$US" read -r n g d desc req caut; do
  [ -n "$n" ] || continue
  F_NAME+=("$n"); F_GROUP+=("$g"); F_DEF+=("$d"); F_DESC+=("$desc"); F_REQ+=("$req"); F_ON+=("$d")
  F_CAUT+=("$caut"); F_OK+=(0); F_SAID+=(0); F_OUT+=("")
done <<EOF
$("$JQ" -r ".features | $JQ_ROWS" "$CATALOGUE")
EOF
while IFS="$US" read -r n g d desc _; do
  [ -n "$n" ] || continue
  A_NAME+=("$n"); A_GROUP+=("$g"); A_DEF+=("$d"); A_DESC+=("$desc"); A_ON+=("$d")
done <<EOF
$("$JQ" -r "(.apps // {}) | $JQ_ROWS" "$CATALOGUE")
EOF
NF=${#F_NAME[@]}; NA=${#A_NAME[@]}
[ "$NF" -gt 0 ] || die "the catalogue lists no features"

f_index() {  # f_index NAME: its slot, or nothing
  local i=0
  while [ "$i" -lt "$NF" ]; do [ "${F_NAME[$i]}" = "$1" ] && { printf '%s' "$i"; return 0; }; i=$((i + 1)); done
  return 1
}
a_index() {
  local i=0
  while [ "$i" -lt "$NA" ]; do [ "${A_NAME[$i]}" = "$1" ] && { printf '%s' "$i"; return 0; }; i=$((i + 1)); done
  return 1
}
presets() { "$JQ" -r '.presets | keys[]' "$CATALOGUE"; }
preset_known() { "$JQ" -e --arg p "$1" '.presets | has($p)' "$CATALOGUE" >/dev/null; }
# Comma or space lists in, one word per line out.
words() { printf '%s' "$1" | tr ', ' '\n\n' | sed '/^$/d'; }
# App names may hold spaces: split on commas only, one per line.
cwords() { printf '%s' "$1" | tr ',' '\n' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e '/^$/d'; }

# Every name the flags give is checked before anything changes: a typo is a
# usage error, never a silently ignored choice.
bad=""
for n in $(words "$ENABLE") $(words "$DISABLE"); do f_index "$n" >/dev/null || bad="$bad $n"; done
[ -z "$bad" ] || usage_die "unknown feature(s):$bad. Known: ${F_NAME[*]}"
while IFS= read -r n; do
  [ -z "$n" ] || a_index "$n" >/dev/null || bad="$bad '$n'"
done <<EOF
$(cwords "$SKIP_APPS")
EOF
[ -z "$bad" ] || usage_die "unknown app(s):$bad. Known: ${A_NAME[*]:-none}"
if [ -n "$PRESET" ] && ! preset_known "$PRESET"; then
  usage_die "unknown preset '$PRESET'. Known: $(presets | tr '\n' ' ')"
fi

# ── Choosing ─────────────────────────────────────────────────────────────────
NOTES="" FLAG_PHASE=0
note() { NOTES="$NOTES  $*
"; say "  $*"; }
in_list() { case ",$2," in *",$1,"*) return 0 ;; esac; return 1; }

# Turning a feature on turns on what it requires; turning one off turns off
# what requires it. A feature named in --enable that a --disable would turn
# off is a contradiction the user has to resolve, not one this picks for them.
enable_f() {  # enable_f INDEX [WHY]
  local i=$1 why=${2:-} r j
  [ "${F_ON[$i]}" = 1 ] && return 0
  F_ON[$i]=1
  [ -z "$why" ] || note "on:  ${F_NAME[$i]} ($why)"
  for r in $(words "${F_REQ[$i]}"); do
    j=$(f_index "$r") || { err "catalogue: ${F_NAME[$i]} requires unknown feature $r"; continue; }
    enable_f "$j" "${F_NAME[$i]} requires it"
  done
}
disable_f() {  # disable_f INDEX [WHY]
  local i=$1 why=${2:-} j=0
  F_SAID[$i]=1   # also when it is off already: --disable means it
  [ "${F_ON[$i]}" = 0 ] && return 0
  F_ON[$i]=0
  [ -z "$why" ] || note "off: ${F_NAME[$i]} ($why)"
  while [ "$j" -lt "$NF" ]; do
    if [ "${F_ON[$j]}" = 1 ] && in_list "${F_NAME[$i]}" "${F_REQ[$j]}"; then
      if [ "$FLAG_PHASE" = 1 ] && in_list "${F_NAME[$j]}" "$ENABLE"; then
        usage_die "--enable ${F_NAME[$j]} requires ${F_NAME[$i]}, which --disable turns off"
      fi
      disable_f "$j" "it requires ${F_NAME[$i]}"
    fi
    j=$((j + 1))
  done
}
close_requires() {  # after a preset or a block is loaded: what is on brings in what it needs
  local i=0
  while [ "$i" -lt "$NF" ]; do
    if [ "${F_ON[$i]}" = 1 ]; then F_ON[$i]=0; enable_f "$i"; fi
    i=$((i + 1))
  done
}
apply_preset() {
  local i=0 n
  while [ "$i" -lt "$NF" ]; do F_ON[$i]=0; i=$((i + 1)); done
  for n in $("$JQ" -r --arg p "$1" '.presets[$p][]' "$CATALOGUE"); do
    i=$(f_index "$n") || { err "catalogue: preset $1 names unknown feature $n"; continue; }
    F_ON[$i]=1
  done
  close_requires
}

# ── The files ────────────────────────────────────────────────────────────────
BEGIN_MARK="# BEGIN fleet-init choices"
END_MARK="# END fleet-init choices"
HOSTFILE="$DIR/hosts/$HOST/default.nix"

has_block() { [ -f "$HOSTFILE" ] && grep -qF "$BEGIN_MARK" "$HOSTFILE" && grep -qF "$END_MARK" "$HOSTFILE"; }
block_lines() { awk -v b="$BEGIN_MARK" -v e="$END_MARK" 'index($0,b){p=1;next} index($0,e){p=0} p' "$HOSTFILE"; }

# One statement a line, comments gone: a person may have written a list over
# several lines, or a note beside a value. A # inside quotes stays.
statements() {
  awk '{
    for (k = 1; k <= length($0); k++) {
      c = substr($0, k, 1)
      if (c == "\"") q = !q
      if (c == "#" && !q) break
      if (c == ";" && !q) { flush(";"); continue }
      s = s c
    }
    s = s " "
  }
  function flush(end) { gsub(/[ \t]+/, " ", s); sub(/^ /, "", s); sub(/ $/, "", s); if (s != "") print s end; s = "" }
  END { flush("") }'
}
# Start state: --preset, else what this host's block already says (features
# it does not name keep their default), else the `recommended` preset.
load_block() {
  local line n v i skips re='^sc\.features\.([A-Za-z0-9_-]+) ?= ?(true|false);$'
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    n=$(printf '%s' "$line" | sed -nE "s/$re/\1/p")
    v=$(printf '%s' "$line" | sed -nE "s/$re/\2/p")
    case "${n:+toggle}$line" in
      toggle*)
        if i=$(f_index "$n"); then
          F_SAID[$i]=1
          if [ "$v" = true ]; then F_ON[$i]=1; else F_ON[$i]=0; fi
        else
          say "  dropping sc.features.$n: the catalogue no longer lists it"
        fi ;;
      "sc.apps.skip = ["*"];")
        skips=$(printf '%s' "$line" | grep -o '"[^"]*"' | tr -d '"')
        while IFS= read -r n; do
          [ -n "$n" ] || continue
          if i=$(a_index "$n"); then A_ON[$i]=0
          else say "  dropping app '$n' from the skip list: the catalogue no longer lists it"; fi
        done <<SKIPS
$skips
SKIPS
        ;;
      *) die "hosts/$HOST/default.nix holds a line between the two fleet-init markers that fleet-init did not write, and would lose: $line
  Move it below the line \"$END_MARK\" and run this again. Nothing was changed." ;;
    esac
  done <<EOF
$(block_lines | statements)
EOF
}
# A toggle the host's file sets outside the block is its owner's own. A second
# line for it would be an error to Nix ("already defined"), so it is taken as
# the choice and never written here. F_OUT holds what it says, for write_block.
load_outside() {
  local line n i
  [ -f "$HOSTFILE" ] || return 0
  while IFS= read -r line; do
    n=$(printf '%s' "$line" | sed -nE 's/^sc\.features\.([A-Za-z0-9_-]+) ?=.*/\1/p')
    [ -n "$n" ] && i=$(f_index "$n") || continue
    case "${line#*=}" in *true*) F_ON[$i]=1 ;; *false*) F_ON[$i]=0 ;; esac
    F_OUT[$i]=${F_ON[$i]}
  done <<EOF
$(awk -v b="$BEGIN_MARK" -v e="$END_MARK" 'index($0,b){p=1} !p; index($0,e){p=0}' "$HOSTFILE" | sed -nE '/^[[:space:]]*sc\.features\./p' | statements)
EOF
}

# A preset is a set of features: it resets those and leaves the block's app
# choices as they were. An app a block does not skip, or any app when there
# is no block, is on unless the catalogue says it is off by default (A_ON
# was seeded from that).
has_block && load_block
if [ -n "$PRESET" ]; then
  apply_preset "$PRESET"
elif has_block; then
  close_requires
elif preset_known recommended; then
  PRESET=recommended
  apply_preset recommended
fi
load_outside
for n in $(words "$ENABLE"); do enable_f "$(f_index "$n")" "--enable"; done
FLAG_PHASE=1
for n in $(words "$DISABLE"); do disable_f "$(f_index "$n")" "--disable"; done
FLAG_PHASE=0
while IFS= read -r n; do [ -z "$n" ] || A_ON[$(a_index "$n")]=0; done <<EOF
$(cwords "$SKIP_APPS")
EOF

# ── Interactive ──────────────────────────────────────────────────────────────
short_desc() {  # the first sentence, cut to fit one line
  local d=${1%%. *}
  [ "${#d}" -le 72 ] || d="${d:0:69}..."
  printf '%s' "$d"
}
show_menu() {
  local i=0 g="" mark
  say ""
  say "fleet-init: what $HOST gets (flake: $DIR)"
  while [ "$i" -lt "$NF" ]; do
    if [ "${F_GROUP[$i]}" != "$g" ]; then g=${F_GROUP[$i]}; say ""; say "  $g"; fi
    mark=" "; [ "${F_ON[$i]}" = 1 ] && mark=x
    printf '  %3d [%s] %-22s %s%s\n' "$((i + 1))" "$mark" "${F_NAME[$i]}" \
      "$(short_desc "${F_DESC[$i]}")" "$([ "${F_DEF[$i]}" = 0 ] || printf ' (default on)')"
    [ -z "${F_REQ[$i]}" ] || printf '              requires: %s\n' "${F_REQ[$i]}"
    [ -z "${F_CAUT[$i]}" ] || printf '              CAUTION: %s\n' "${F_CAUT[$i]}"
    i=$((i + 1))
  done
  if [ "$NA" -gt 0 ]; then
    say ""
    if i=$(f_index appInstallers) && [ "${F_ON[$i]}" = 0 ]; then
      say "  Apps (none is installed while appInstallers, number $((i + 1)), is off)"
    else say "  Apps (installed by appInstallers; unticked ones are skipped)"; fi
    i=0; g=""
    while [ "$i" -lt "$NA" ]; do
      mark=" "; [ "${A_ON[$i]}" = 1 ] && mark=x
      printf '  %3d [%s] %-22s %s\n' "$((NF + i + 1))" "$mark" "${A_NAME[$i]}" "$(short_desc "${A_DESC[$i]}")"
      i=$((i + 1))
    done
  fi
  say ""
  say "  Presets: $(presets | tr '\n' ' ')"
}
toggle() {  # toggle NUMBER
  local k=$1 i
  case "$k" in ''|*[!0-9]*) say "  '$k' is not a number"; return 1 ;; esac
  if [ "$k" -ge 1 ] && [ "$k" -le "$NF" ]; then
    i=$((k - 1))
    if [ "${F_ON[$i]}" = 1 ]; then disable_f "$i"
    elif confirm_closure "$i"; then enable_f "$i"
    else say "  ${F_NAME[$i]} stays off"; fi
  elif [ "$k" -gt "$NF" ] && [ "$k" -le "$((NF + NA))" ]; then
    i=$((k - NF - 1))
    if [ "${A_ON[$i]}" = 1 ]; then A_ON[$i]=0; else A_ON[$i]=1; fi
  else
    say "  no item $k"; return 1
  fi
}
describe() {
  local k=$1
  case "$k" in ''|*[!0-9]*) say "  '$k' is not a number"; return ;; esac
  if [ "$k" -ge 1 ] && [ "$k" -le "$NF" ]; then
    say "  ${F_NAME[$((k - 1))]}: ${F_DESC[$((k - 1))]}"
  elif [ "$k" -gt "$NF" ] && [ "$k" -le "$((NF + NA))" ]; then
    say "  ${A_NAME[$((k - NF - 1))]}: ${A_DESC[$((k - NF - 1))]}"
  else say "  no item $k"; fi
}
# What turning INDEX on turns on: itself and every requirement still off,
# transitively, one index per line.
closure_of() {
  local seen="," stack="$1" i r j
  while [ -n "$stack" ]; do
    i=${stack%% *}; stack=${stack#"$i"}; stack=${stack# }
    case "$seen" in *",$i,"*) continue ;; esac
    seen="$seen$i,"
    [ "${F_ON[$i]}" = 1 ] && continue
    printf '%s\n' "$i"
    for r in $(words "${F_REQ[$i]}"); do
      j=$(f_index "$r") && stack="$stack $j"
    done
  done
}
# A feature with a caution comes on in the menu only on a typed "yes", the
# features its requirements pull in included; once confirmed, not asked again.
ask_yes() {  # ask_yes INDEX...: lists their cautions, true on "yes"
  local i a
  for i in "$@"; do say "  CAUTION ${F_NAME[$i]}: ${F_CAUT[$i]}"; done
  printf '  Type yes to turn %s on: ' "$(for i in "$@"; do printf '%s ' "${F_NAME[$i]}"; done | sed 's/ $//')"
  IFS= read -r a || { say ""; say "  end of input: nothing written"; exit 1; }
  [ "$a" = yes ] || return 1
  for i in "$@"; do F_OK[$i]=1; done
}
confirm_closure() {
  local i need=""
  for i in $(closure_of "$1"); do
    [ -n "${F_CAUT[$i]}" ] && [ "${F_OK[$i]}" = 0 ] && need="$need $i"
  done
  [ -z "$need" ] && return 0
  # shellcheck disable=SC2086  # a list of indexes
  ask_yes $need
}
# At Return: whatever a preset or an earlier run turned on with a caution,
# and nobody confirmed here, is confirmed now or turned off.
confirm_on() {
  local i=0 need=""
  while [ "$i" -lt "$NF" ]; do
    [ "${F_ON[$i]}" = 1 ] && [ -n "${F_CAUT[$i]}" ] && [ "${F_OK[$i]}" = 0 ] && need="$need $i"
    i=$((i + 1))
  done
  [ -z "$need" ] && return 0
  say ""
  # shellcheck disable=SC2086  # a list of indexes
  ask_yes $need && return 0
  for i in $need; do disable_f "$i" "not confirmed"; done
  return 1
}
# Reads from stdin, a terminal or a pipe (the tests drive it with one). End
# of input before the Return that accepts is a quit: nothing is written.
interactive() {
  local line w
  while :; do
    show_menu
    say "  Type numbers to toggle (\"3 7 12\"), \"p NAME\" for a preset, \"? N\" to describe one,"
    printf '  Return to write these choices, q to quit: '
    IFS= read -r line || { say ""; say "  end of input: nothing written"; exit 1; }
    case "$line" in
      '') confirm_on && return 0 ;;
      q|Q|quit) say "  nothing written"; exit 1 ;;
      p\ *|preset\ *)
        w=${line#* }
        if preset_known "$w"; then PRESET=$w; apply_preset "$w"; say "  preset $w"
        else say "  no preset '$w' (presets: $(presets | tr '\n' ' '))"; fi ;;
      \?\ *) describe "${line#* }" ;;
      *) for w in $(printf '%s' "$line" | tr ',' ' '); do toggle "$w"; done ;;
    esac
  done
}

# ── Creating a flake from the template ───────────────────────────────────────
dir_empty() { [ ! -e "$1" ] || [ -z "$(ls -A "$1" 2>/dev/null)" ]; }
# The default address and name, and where each came from (DEF_*_SRC), for the
# review list at the end. Not command substitutions: a subshell could not set
# the source.
default_email() {
  DEF_EMAIL=$(git config --global user.email 2>/dev/null || true)
  DEF_EMAIL_SRC="git config --global user.email"
  if [ -z "$DEF_EMAIL" ]; then
    DEF_EMAIL="$(id -un | tr -c 'A-Za-z0-9._-' '-' | sed 's/-$//')@example.com"
    DEF_EMAIL_SRC="an address invented from your user name, since no git email is set"; EMAIL_INVENTED=1
  fi
}
default_name() {
  DEF_NAME=$(id -F 2>/dev/null || true)
  DEF_NAME_SRC="the account's full name"
  if [ -z "$DEF_NAME" ]; then DEF_NAME=$(id -un); DEF_NAME_SRC="your user name"; fi
}
# The Google account written into registry.nix. A git address is not one: a
# GitHub no-reply address (what git config often holds) is not a Google
# account, so it is never copied there (found 2026-12-20: both fields became
# the user's no-reply address). Left as the placeholder, said so.
PLACEHOLDER_ACCOUNT=you@example.com
choose_account() {
  if [ -n "$ACCOUNT" ]; then ACCOUNT_SRC="--account"; return 0; fi
  case "$EMAIL" in
    *@users.noreply.github.com|*@noreply.github.com)
      ACCOUNT=$PLACEHOLDER_ACCOUNT
      ACCOUNT_SRC="PLACEHOLDER: $EMAIL is a GitHub no-reply address, not a Google account" ;;
    *)
      if [ "${EMAIL_INVENTED:-0}" = 1 ] && [ "$EMAIL_SRC" = "$DEF_EMAIL_SRC" ]; then
        ACCOUNT=$PLACEHOLDER_ACCOUNT
        ACCOUNT_SRC="PLACEHOLDER: no email was given and none is set in git"
      else
        ACCOUNT=$EMAIL
        ACCOUNT_SRC="copied from the git address ($EMAIL_SRC); it is only right if that is also your Google account"
      fi ;;
  esac
}
# The legacy tz name macOS's systemsetup knows; Etc/UTC and the like are not
# among them and stop the switch (template/starter/owner.nix), so a runner
# or a Mac set to UTC gets Europe/London, which is UTC for half the year.
local_tz() {
  local z; z=$(readlink /etc/localtime 2>/dev/null | sed 's#.*/zoneinfo/##')
  case "$z" in ''|Etc/*|UTC|UCT|GMT*|Universal|Zulu) z=Europe/London ;; esac
  printf '%s' "$z"
}
label_prefix() { printf 'local.%s' "$(id -un | tr -c 'A-Za-z0-9-' '-' | sed -e 's/--*/-/g' -e 's/^-//' -e 's/-$//')"; }
in_home() { case "$DIR" in "$HOME"/?*) return 0 ;; esac; return 1; }
repo_dir() {  # DIR under the home directory, as owner.nix's repoDir wants it
  if in_home; then printf '%s' "${DIR#"$HOME"/}"; else printf 'Github/my-macs'; fi
}
# DIR below the iCloud Drive folder, or nothing when it is not in there.
ICLOUD_DRIVE="$HOME/Library/Mobile Documents/com~apple~CloudDocs"
icloud_rel() { case "$DIR" in "$ICLOUD_DRIVE"/?*) printf '%s' "${DIR#"$ICLOUD_DRIVE"/}" ;; esac; }
# owner.nix's lines saying where this flake is kept.
where_lines() {
  local rel up; rel=$(icloud_rel)
  if [ -z "$rel" ]; then
    printf '  repoDir     = "%s";%s\n' "$(repo_dir)" "$(in_home || printf '  # PLACEHOLDER: where this folder will be, under your home folder')"
    printf '  repoUrl     = "https://github.com/you/my-macs.git";  # PLACEHOLDER: the remote this flake will live at\n'
    return 0
  fi
  printf '  # Paths below the iCloud Drive folder. config is this folder; the rest is where\n'
  printf '  # fleet keeps the age key, SSH keys, certificates, bootstrap.sh and installers.\n'
  printf '  cloud = {\n    config    = "%s";\n' "$(nix_str "$rel")"
  up="${rel%/*}"
  if [ "$up" != "$rel" ]; then
    up=$(nix_str "$up")
    printf '    system    = "%s";\n    bootstrap = "%s";\n    apps      = "%s/Custom Apps";\n' "$up" "$up" "$up"
  fi
  printf '  };\n'
}
nix_str() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/\$/\\$/g'; }
registry_entry() {
  cat <<EOF
  $HOST = {
    role = "$ROLE";
    system = "aarch64-darwin";
    user = "$(id -un)";
    claudeAccount = "$(nix_str "$ACCOUNT")";     # REVIEW: the Google account whose Drive holds this Mac's data
    personalAccount = "$(nix_str "$ACCOUNT")";   # REVIEW: your personal Google account
  };
EOF
}
create_flake() {
  [ -d "$TEMPLATE" ] && [ -f "$TEMPLATE/flake.nix" ] || die "no starter template at $TEMPLATE"
  mkdir -p "$DIR" || die "cannot create $DIR"
  cp -R "$TEMPLATE/." "$DIR/" || die "could not copy the template into $DIR"
  # Store copies are read-only, and the user will edit these.
  chmod -R u+w "$DIR"
  [ "$HOST" = my-mac ] || mv "$DIR/hosts/my-mac" "$DIR/hosts/$HOST"
  if [ -n "$(icloud_rel)" ] && [ -f "$TEMPLATE/../icloud-folder.md" ]; then
    cat "$TEMPLATE/../icloud-folder.md" >"$DIR/README.md"
  fi
  {
    say "# Every Mac this flake builds, one entry each; the key is the Mac's hostname."
    say "# Written by fleet-init; fleet's hosts/registry.nix documents each field."
    say "{"
    registry_entry
    say "}"
  } >"$DIR/registry.nix"
  cat >"$DIR/owner.nix" <<EOF
# What is true of you on every Mac. Written by fleet-init; fleet's
# hosts/owner.nix documents each field.
{
  labelPrefix = "$(label_prefix)";     # invented by fleet-init; prefixes every launchd job, so choose it now and keep it
  # workAccount = "you@employer.example";  # your employer's Google account, if any
  timeZone    = "$(local_tz)";
$(where_lines)
  git = {
    name  = "$(nix_str "$FULLNAME")";
    email = "$(nix_str "$EMAIL")";
  };
}
EOF
  if [ -n "$FLEET_REF" ]; then
    # Escaped for sed's replacement: in "...?ref=a&dir=b" a bare & put the whole
    # matched line into the address (2026-12-27).
    local ref; ref="$(nix_str "$FLEET_REF" | sed 's/[\\&#]/\\&/g')"
    sed -i.bak "s#^\([[:space:]]*inputs\.fleet\.url[[:space:]]*=[[:space:]]*\)\"[^\"]*\";#\1\"$ref\";#" "$DIR/flake.nix" \
      && rm -f "$DIR/flake.nix.bak"
  fi
  say "  created $DIR from fleet's starter template (host $HOST, user $(id -un))"
}
# An existing flake with no folder or registry entry for this host gets both;
# nothing else in it is touched.
add_host() {
  local reg=""
  [ -f "$DIR/registry.nix" ] && reg="$DIR/registry.nix"
  [ -z "$reg" ] && [ -f "$DIR/hosts/registry.nix" ] && reg="$DIR/hosts/registry.nix"
  if [ -n "$reg" ] && ! grep -qE "^[[:space:]]*\"?$HOST\"?[[:space:]]*=" "$reg"; then
    registry_entry >"$TMPD/entry"
    # BSD awk takes no newline in a -v value, so the entry is read from a file.
    awk -v f="$TMPD/entry" '{ l[NR] = $0 } /^}[[:space:]]*$/ { last = NR }
      END { for (i = 1; i <= NR; i++) { if (i == last) while ((getline e < f) > 0) print e; print l[i] } }' "$reg" >"$TMPD/reg" \
      && grep -q "^  $HOST = {" "$TMPD/reg" && cat "$TMPD/reg" >"$reg" \
      && say "  added $HOST to ${reg#"$DIR"/}" \
      || die "could not add $HOST to $reg (no closing brace at the start of a line); add it by hand"
  fi
  if [ ! -f "$HOSTFILE" ]; then
    mkdir -p "$DIR/hosts/$HOST"
    if [ -f "$TEMPLATE/hosts/my-mac/default.nix" ]; then
      cp "$TEMPLATE/hosts/my-mac/default.nix" "$HOSTFILE" && chmod u+w "$HOSTFILE"
      [ -f "$DIR/hosts/$HOST/home.nix" ] || { cp "$TEMPLATE/hosts/my-mac/home.nix" "$DIR/hosts/$HOST/home.nix" && chmod u+w "$DIR/hosts/$HOST/home.nix"; }
    else
      printf '{ inputs, ... }: {\n  imports = [ inputs.self.darwinModules.default ];\n}\n' >"$HOSTFILE"
    fi
    say "  created hosts/$HOST/"
  fi
}

# ── The block ────────────────────────────────────────────────────────────────
render_block() {
  local i skips=""
  say "  $BEGIN_MARK"
  say "  # fleet-init writes this block from fleet's catalogue (\`nix eval --json"
  say "  # <fleet>#fleetCatalogue\`): what is on, and what was turned off by name."
  say "  # The rest is as your role file, or else fleet's default, has it. Add, change"
  say "  # or remove lines here yourself, or re-run it to choose again: without"
  say "  # --preset it starts from what is here."
  for i in $(i=0; while [ "$i" -lt "$NF" ]; do printf '%s %s\n' "${F_NAME[$i]}" "$i"; i=$((i + 1)); done | LC_ALL=C sort | awk '{print $2}'); do
    [ -z "${F_OUT[$i]}" ] || continue
    # An explicit false beats a role's default, so it is written only for what
    # somebody turned off, or for what fleet turns on unasked. Every feature used
    # to be written: a line added as the documentation says was then a second
    # definition, and a role file did nothing (review, 2026-12-26).
    if [ "${F_ON[$i]}" = 1 ]; then say "  sc.features.${F_NAME[$i]} = true;"
    elif [ "${F_SAID[$i]}" = 1 ] || [ "${F_DEF[$i]}" = 1 ]; then say "  sc.features.${F_NAME[$i]} = false;"; fi
  done
  i=0
  while [ "$i" -lt "$NA" ]; do [ "${A_ON[$i]}" = 1 ] || skips="$skips,${A_NAME[$i]}"; i=$((i + 1)); done
  [ -z "$skips" ] || say "  sc.apps.skip = [ $(cwords "$skips" | LC_ALL=C sort | sed 's/.*/"&"/' | tr '\n' ' ')];"
  say "  $END_MARK"
}
# Replace the block in place, or put it before the module's closing brace
# (the first line that is only "}"), which is where the starter's ends.
write_block() {
  local out="$TMPD/default.nix" i=0
  while [ "$i" -lt "$NF" ]; do
    [ -z "${F_OUT[$i]}" ] || [ "${F_OUT[$i]}" = "${F_ON[$i]}" ] \
      || say "  hosts/$HOST/default.nix sets sc.features.${F_NAME[$i]} below fleet-init's lines: change it there, it is left as it is"
    i=$((i + 1))
  done
  render_block >"$TMPD/block"
  if has_block; then
    awk -v b="$BEGIN_MARK" -v e="$END_MARK" -v f="$TMPD/block" '
      index($0,b) { while ((getline l < f) > 0) print l; skip = 1; next }
      skip && index($0,e) { skip = 0; next }
      !skip { print }' "$HOSTFILE" >"$out"
  else
    grep -q '^}[[:space:]]*$' "$HOSTFILE" \
      || die "hosts/$HOST/default.nix has no line that is only \"}\": put the two marker lines ($BEGIN_MARK / $END_MARK) inside its attribute set and re-run"
    awk -v f="$TMPD/block" '!done && /^}[[:space:]]*$/ { while ((getline l < f) > 0) print l; done = 1 } { print }' "$HOSTFILE" >"$out"
  fi
  if cmp -s "$out" "$HOSTFILE"; then
    say "  hosts/$HOST/default.nix: unchanged"
  else
    cat "$out" >"$HOSTFILE" || die "could not write $HOSTFILE"
    say "  hosts/$HOST/default.nix: choices written"
  fi
}

summary() {
  local i on="" off="" skip=""
  i=0; while [ "$i" -lt "$NF" ]; do
    if [ "${F_ON[$i]}" = 1 ]; then on="$on ${F_NAME[$i]}"; else off="$off ${F_NAME[$i]}"; fi; i=$((i + 1)); done
  i=0; while [ "$i" -lt "$NA" ]; do [ "${A_ON[$i]}" = 1 ] || skip="$skip '${A_NAME[$i]}'"; i=$((i + 1)); done
  say "  on: ${on:- none}"
  say "  off:${off:- none}"
  [ "$NA" -eq 0 ] || say "  apps skipped:${skip:- none}"
}

# ── Main ─────────────────────────────────────────────────────────────────────
NEW=0
if dir_empty "$DIR"; then NEW=1
elif [ ! -f "$DIR/flake.nix" ]; then
  die "$DIR is neither empty nor a flake: pass --dir with an empty directory, or your own flake"
fi
if [ "$NEW" = 1 ] || ! grep -qE "^[[:space:]]*\"?$HOST\"?[[:space:]]*=" "$DIR/registry.nix" "$DIR/hosts/registry.nix" 2>/dev/null; then
  default_email; default_name
  [ -z "$EMAIL" ] || EMAIL_SRC="--email"
  [ -z "$FULLNAME" ] || NAME_SRC="--name"
  if [ "$YES" = 0 ]; then
    if [ -z "$EMAIL" ]; then
      printf 'Your email (the git commit address; also copied into registry.nix as your Google account unless it is a GitHub no-reply address) [%s]: ' "$DEF_EMAIL"
      IFS= read -r EMAIL || exit 1
      [ -z "$EMAIL" ] || EMAIL_SRC="typed at the prompt"
    fi
    if [ -z "$FULLNAME" ]; then
      printf 'Your name (git) [%s]: ' "$DEF_NAME"
      IFS= read -r FULLNAME || exit 1
      [ -z "$FULLNAME" ] || NAME_SRC="typed at the prompt"
    fi
  fi
  if [ -z "$EMAIL" ]; then EMAIL=$DEF_EMAIL; EMAIL_SRC=$DEF_EMAIL_SRC; fi
  if [ -z "$FULLNAME" ]; then FULLNAME=$DEF_NAME; NAME_SRC=$DEF_NAME_SRC; fi
  case "$EMAIL" in *@*.*|*@*) ;; *) usage_die "'$EMAIL' is not an email address" ;; esac
  choose_account
  case "$ACCOUNT" in *@*.*|*@*) ;; *) usage_die "'$ACCOUNT' is not an email address (--account)" ;; esac
fi

# owner.nix names the folder, and flake.nix (validateOwner) refuses a name it
# cannot carry: said before anything is written, not at the first switch.
if [ "$NEW" = 1 ]; then
  if [ -n "$(icloud_rel)" ]; then
    case "$(icloud_rel)" in *[\'\"\`\$\\\#\?]*) usage_die "--dir: a folder in iCloud Drive whose path has none of ' \" \` \$ \\ # ? in it ($DIR)" ;; esac
  elif in_home; then
    case "$(repo_dir)" in *[!A-Za-z0-9._/-]*) usage_die "--dir: only letters, digits, dots, dashes and underscores in the folder's path ($DIR)" ;; esac
  fi
fi

[ "$YES" = 1 ] || interactive
# Unattended, the flags are the explicit choice; the cautions are still said.
i=0
while [ "$i" -lt "$NF" ]; do
  [ "${F_ON[$i]}" = 1 ] && [ -n "${F_CAUT[$i]}" ] && [ "${F_OK[$i]}" = 0 ] && say "  CAUTION ${F_NAME[$i]}: ${F_CAUT[$i]}"
  i=$((i + 1))
done

say ""
say "fleet-init: $HOST in $DIR${PRESET:+ (from preset $PRESET)}"
summary
if [ "$NEW" = 1 ]; then create_flake; fi
add_host
write_block

# A flake sees tracked files only; a new flake is a new repository. Not in
# iCloud Drive, where a synced .git breaks: there nix takes the folder as it is.
if [ -n "$(icloud_rel)" ] && [ ! -e "$DIR/.git" ]; then
  say "  $DIR is in iCloud Drive: a settings folder of plain files, no git repository"
elif command -v git >/dev/null 2>&1; then
  if [ "$NEW" = 1 ] && [ ! -d "$DIR/.git" ]; then git -C "$DIR" init -q -b main 2>/dev/null || git -C "$DIR" init -q; fi
  if git -C "$DIR" rev-parse --git-dir >/dev/null 2>&1; then
    if [ "$NEW" = 1 ]; then
      git -C "$DIR" add -A
      # The first switch is what writes git's identity, and the folder is to be
      # committed before that.
      if [ -z "$(git -C "$DIR" config user.email 2>/dev/null)" ]; then
        if [ "${EMAIL_INVENTED:-0}" = 1 ] && [ "$EMAIL_SRC" = "$DEF_EMAIL_SRC" ]; then
          say "  git has no name and address for you yet, and asks for them at the first commit"
        else
          git -C "$DIR" config user.name "$FULLNAME" && git -C "$DIR" config user.email "$EMAIL" \
            && say "  git has no identity on this Mac yet: commits in this folder are by $FULLNAME, $EMAIL"
        fi
      fi
    else git -C "$DIR" add -- "hosts/$HOST" 2>/dev/null
      for f in registry.nix hosts/registry.nix; do [ -f "$DIR/$f" ] && git -C "$DIR" add -- "$f"; done
    fi
  fi
else
  say "  git is not installed: run \`git init && git add -A\` in $DIR before the first switch (a flake sees tracked files only)"
fi

# The lock is written now, as the user: the switch runs under sudo, and a
# lock it wrote would belong to root. Best effort (it needs the network and
# nix); FLEET_INIT_NO_LOCK=1 skips it, as the offline tests do.
if [ ! -f "$DIR/flake.lock" ] && [ -z "${FLEET_INIT_NO_LOCK:-}" ] && command -v nix >/dev/null 2>&1; then
  if nix --extra-experimental-features 'nix-command flakes' flake lock "$DIR" 2>&1 | sed 's/^/  /'; then
    [ -f "$DIR/flake.lock" ] && git -C "$DIR" add -- flake.lock 2>/dev/null
    [ -f "$DIR/flake.lock" ] && say "  flake.lock written: fleet pinned at the revision it resolved to now"
  fi
fi

# The switch runs the darwin-rebuild of the fleet THIS flake's lock pins
# (the starter re-exports fleet's apps), not whatever fleet's main is today.
# What was filled in on the user's behalf, from where, and what to check
# (2026-12-20): a flake written without this list looked finished and was not.
review_notes() {
  say ""
  say "Review before the first switch. fleet-init filled these in; it verified none of them:"
  say "  registry.nix  claudeAccount, personalAccount = $ACCOUNT"
  say "                $ACCOUNT_SRC"
  say "                (the Google account whose Drive holds this Mac's data; only the Drive-backed features read it)"
  if [ "$NEW" = 1 ]; then
    say "  owner.nix     git.email = $EMAIL (from $EMAIL_SRC), git.name = $FULLNAME (from $NAME_SRC)"
    say "  owner.nix     labelPrefix = $(label_prefix): invented from your user name. It names every launchd job"
    say "                this flake declares and is meant to be kept for good; change it now if you want another."
    if [ -n "$(icloud_rel)" ]; then
      say "  owner.nix     cloud.config = $(icloud_rel) (from --dir), timeZone = $(local_tz) (from this Mac)"
    else
      say "  owner.nix     repoUrl = https://github.com/you/my-macs.git is a PLACEHOLDER. Set it to the remote this flake"
      say "                will live at before another Mac bootstraps from it."
      if in_home; then say "  owner.nix     timeZone = $(local_tz) (from this Mac), repoDir = $(repo_dir) (from --dir)"
      else
        say "  owner.nix     timeZone = $(local_tz) (from this Mac)"
        say "  owner.nix     repoDir = $(repo_dir) is a PLACEHOLDER: $DIR is not in your home folder,"
        say "                where fleet's commands look for it. Move the folder there, or change repoDir to match."
      fi
    fi
  fi
  say "  Edit them in $DIR before the switch; nothing else in the flake needs a value from you."
}
if [ "$NEW" = 1 ] || [ -n "$EMAIL_SRC" ]; then review_notes; fi

sh_path() {   # quoted only where a shell needs it
  case "$1" in *[!A-Za-z0-9/._#-]*) printf '"%s"' "$1" ;; *) printf '%s' "$1" ;; esac
}
THIS_MAC=$(sanitise_host "$(scutil --get LocalHostName 2>/dev/null || hostname -s 2>/dev/null)")
say ""
if [ "$HOST" = "$THIS_MAC" ]; then
  say "Next: the first switch builds exactly this (sudo asks for your password):"
else
  say "Next, on the Mac that is to be $HOST, with this folder there too (sudo asks for your password)."
  say "This Mac is $THIS_MAC: run here, the switch would turn it into $HOST, name included."
fi
if grep -Eq 'inherit \(fleet\) apps|^[[:space:]]*apps = .*fleet\.apps' "$DIR/flake.nix" 2>/dev/null; then
  say "  sudo nix run $(sh_path "$DIR#darwin-rebuild") -- switch --flake $(sh_path "$DIR#$HOST")"
else
  say "  sudo nix run --inputs-from $(sh_path "$DIR") fleet#darwin-rebuild -- switch --flake $(sh_path "$DIR#$HOST")"
fi
