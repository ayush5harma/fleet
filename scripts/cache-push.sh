#!/usr/bin/env bash
# cache-push: push what this Mac built, and no upstream cache has, to the
# fleet's Cachix cache, so the next Mac like it substitutes instead of
# building (round 3 of issue #301, contract 3; hosts/common/cache.nix).
#
#   cache-push [options] [ROOT...]     ROOT defaults to /run/current-system
#     --env FILE          the rendered settings (default
#                         /etc/system-config/cache-push.env, from sc.cache.push)
#     --cache NAME        --cachix BIN   --upstreams "URL..."   --words FILE
#     --exclude ERE       --exclude-paths FILE   --public 0|1   --target-url URL
#                         each overrides the env file's value (CI has none)
#     --timeout SECS      bound on the push itself (default 900)
#     --dry-run           decide and report, push nothing, read no token
#     --list FILE         also write the paths that would be pushed to FILE
#
# Which paths. The closure of each ROOT, minus every path an upstream cache
# already has (cache.nixos.org, and the target cache itself: a narinfo HEAD
# per path, many in parallel; a file:// upstream is a directory, read
# directly). For a PUBLIC cache (the default), four kinds stay local, and so
# does every path whose closure holds one, because a Cachix push always
# carries the whole closure:
#   * a name matching the exclude ERE: what may not be redistributed (the
#     Android SDK's licence forbids it; fleet-cache.nix, pushExclude);
#   * a path listed in the exclude-paths file: packages whose meta.license
#     says not redistributable (cache.nix, sc.cache.push.unredistributable);
#   * a path whose contents (its NAR, symlink targets included) or name hold
#     a private word: a host name, a home folder, an account (fleet-cache.nix,
#     privateWords, rendered to the words file). A switch embeds those in
#     plists, scripts and config files, and a public cache is public;
#   * a path no Mac would substitute: the output of a derivation with
#     allowSubstitutes = false (every generated config file), or a source
#     the evaluation copied in, which no derivation of the roots builds.
#
# The token. CACHIX_AUTH_TOKEN from the environment when set (CI), else the
# secrets.env.age key the env file names, read with scripts/lib/secrets.sh.
# It reaches cachix through its environment only: never an argument, never
# printed, never logged.
#
# Output: one line, last, that nix-switch shows as the step's result:
#   pushed N paths (X MB) to NAME  |  nothing new to push  |  why it did not.
# Exit 0 whenever nothing went wrong, including "push off" and "no token";
# 1 when the push itself failed or timed out. Never fatal to a switch.
set -uo pipefail
_LIBDIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib"

ENV_FILE="${SC_CACHE_PUSH_ENV:-/etc/system-config/cache-push.env}"
DRYRUN=0 LIST_OUT="" TIMEOUT=900
o_cache="" o_cachix="" o_up="" o_words="" o_excl="" o_exclp="" o_public="" o_target=""
ROOTS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --env) [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "cache-push: --env needs a value" >&2; exit 2; }; ENV_FILE="$2"; shift 2 ;;
    --cache) [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "cache-push: --cache needs a value" >&2; exit 2; }; o_cache="$2"; shift 2 ;;
    --cachix) [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "cache-push: --cachix needs a value" >&2; exit 2; }; o_cachix="$2"; shift 2 ;;
    --upstreams) [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "cache-push: --upstreams needs a value" >&2; exit 2; }; o_up="$2"; shift 2 ;;
    --words) [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "cache-push: --words needs a value" >&2; exit 2; }; o_words="$2"; shift 2 ;;
    --exclude) [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "cache-push: --exclude needs a value" >&2; exit 2; }; o_excl="$2"; shift 2 ;;
    --exclude-paths) [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "cache-push: --exclude-paths needs a value" >&2; exit 2; }; o_exclp="$2"; shift 2 ;;
    --public) [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "cache-push: --public needs a value" >&2; exit 2; }; o_public="$2"; shift 2 ;;
    --target-url) [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "cache-push: --target-url needs a value" >&2; exit 2; }; o_target="$2"; shift 2 ;;
    --timeout) [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "cache-push: --timeout needs a value" >&2; exit 2; }; TIMEOUT="$2"; shift 2 ;;
    --dry-run) DRYRUN=1; shift ;;
    --list) [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "cache-push: --list needs a value" >&2; exit 2; }; LIST_OUT="$2"; shift 2 ;;
    -h|--help) sed -n '2,40p' "$0"; exit 0 ;;
    -*) echo "cache-push: unknown option $1" >&2; exit 2 ;;
    *) ROOTS+=("$1"); shift ;;
  esac
done
[ ${#ROOTS[@]} -gt 0 ] || ROOTS=(/run/current-system)

# The env file is data, read by key, never sourced: a value is the text
# between the first pair of single quotes, as paths-env readers do.
env_get() { [ -r "$ENV_FILE" ] && sed -n "s/^$1='\(.*\)'\$/\1/p" "$ENV_FILE" | head -n 1; }
CACHE="${o_cache:-$(env_get SC_CACHE_PUSH_CACHE)}"
CACHIX="${o_cachix:-$(env_get SC_CACHE_CACHIX)}"
UPSTREAMS="${o_up:-$(env_get SC_CACHE_UPSTREAMS)}"
WORDS="${o_words:-$(env_get SC_CACHE_PUSH_WORDS)}"
EXCLUDE="${o_excl:-$(env_get SC_CACHE_PUSH_EXCLUDE)}"
EXCLUDE_PATHS="${o_exclp:-$(env_get SC_CACHE_PUSH_EXCLUDE_PATHS)}"
PUBLIC="${o_public:-$(env_get SC_CACHE_PUSH_PUBLIC)}"; PUBLIC="${PUBLIC:-1}"
TOKEN_SECRET="$(env_get SC_CACHE_PUSH_TOKEN_SECRET)"; TOKEN_SECRET="${TOKEN_SECRET:-CACHIX_AUTH_TOKEN}"
: "${UPSTREAMS:=https://cache.nixos.org}"
: "${CACHIX:=cachix}"

if [ -z "$CACHE" ]; then
  echo "cache: push off (no sc.cache.push settings at $ENV_FILE)"; exit 0
fi
LOG="${SC_CACHE_PUSH_LOG:-$HOME/.cache/system-config/cache-push.log}"
mkdir -p "$(dirname "$LOG")" 2>/dev/null || LOG=/dev/null
T="$(mktemp -d "${TMPDIR:-/tmp}/cache-push.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
: >"$LOG" 2>/dev/null || LOG=/dev/null

hash_of() { local b="${1##*/}"; printf '%s\n' "${b%%-*}"; }
name_of() { local b="${1##*/}"; printf '%s\n' "${b#*-}"; }

# ── The closure, and what no upstream has ───────────────────────────────────
if ! nix-store -qR "${ROOTS[@]}" 2>>"$LOG" | sort -u >"$T/closure"; then
  echo "cache: could not read the closure of ${ROOTS[*]} -- see $LOG"; exit 1
fi
cp "$T/closure" "$T/missing"
# The target cache is an upstream too: a path it has needs no push.
for up in $UPSTREAMS "${o_target:-https://$CACHE.cachix.org}"; do
  [ -s "$T/missing" ] || break
  : >"$T/present"
  case "$up" in
    file://*)
      dir="${up#file://}"
      while IFS= read -r p; do
        [ -e "$dir/$(hash_of "$p").narinfo" ] && printf '%s\n' "$p" >>"$T/present"
      done <"$T/missing" ;;
    *)
      # One curl, many requests: HEAD each narinfo, print code and URL.
      while IFS= read -r p; do
        printf 'url = "%s/%s.narinfo"\noutput = "/dev/null"\n' "$up" "$(hash_of "$p")"
      done <"$T/missing" >"$T/curl.cfg"
      curl -s -I -Z --parallel-max 32 --connect-timeout 5 --max-time 20 \
        -w '%{http_code} %{url_effective}\n' -K "$T/curl.cfg" >"$T/codes" 2>>"$LOG" || true
      n_req=$(wc -l <"$T/missing"); n_ans=$(grep -cE '^(200|401|403|404) ' "$T/codes")
      if [ "$n_ans" -lt $(( (n_req + 1) / 2 )) ]; then
        echo "cache: $up answered $n_ans of $n_req lookups (offline?) -- nothing pushed"; exit 0
      fi
      sed -n 's#^200 .*/\([a-z0-9]*\)\.narinfo$#\1#p' "$T/codes" | sort -u >"$T/hit"
      while IFS= read -r p; do
        grep -qxF "$(hash_of "$p")" "$T/hit" && printf '%s\n' "$p" >>"$T/present"
      done <"$T/missing" ;;
  esac
  sort -u "$T/present" | comm -23 "$T/missing" - >"$T/m2" && mv "$T/m2" "$T/missing"
done
# A .drv is never pushed: what a cache serves is outputs.
grep -v '\.drv$' "$T/missing" >"$T/cand" || true

# ── What stays local (a public cache only) ──────────────────────────────────
# `verdict_of_grep CMD... -- GREP-ARGS...`: whether CMD's output matches, as
# grep alone says. grep -q exits at its first match and CMD then dies of
# SIGPIPE; under pipefail that pipeline reads as "no match", and a dry run on
# a real system pushed 6 paths holding a private word that way (2026-12-05).
verdict_of_grep() {
  local cmd=()
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do cmd+=("$1"); shift; done
  shift
  ( set +o pipefail; "${cmd[@]}" 2>/dev/null | LC_ALL=C grep "$@" )
}
: >"$T/excluded"
n_lic=0 n_priv=0 n_local=0 n_dep=0
if [ "$PUBLIC" = 1 ]; then
  if [ -n "$EXCLUDE" ]; then
    while IFS= read -r p; do
      name_of "$p" | grep -qE "$EXCLUDE" && { printf '%s\n' "$p" >>"$T/excluded"; n_lic=$((n_lic+1)); }
    done <"$T/cand"
  fi
  if [ -n "$EXCLUDE_PATHS" ] && [ -r "$EXCLUDE_PATHS" ]; then
    while IFS= read -r p; do
      grep -qxF "$p" "$T/cand" && ! grep -qxF "$p" "$T/excluded" && { printf '%s\n' "$p" >>"$T/excluded"; n_lic=$((n_lic+1)); }
    done <"$EXCLUDE_PATHS"
  fi
  # Only what a derivation builds and lets others substitute. A trivial
  # builder (writeText, runCommandLocal, buildEnv: every environment.etc and
  # home.file entry, the system itself) sets allowSubstitutes = false, so no
  # Mac would ever fetch it, and it is where a Mac's own settings live (its
  # authorized keys, its credential table, its tailnet name: a dry run on a
  # real host listed 31 such paths that named no private word, 2026-12-05). A
  # path no derivation of the roots builds is a source the evaluation copied
  # in, and nobody substitutes a source either. The map comes from the roots'
  # own derivations: a path's recorded deriver is often another evaluation's
  # (28 of the same 75 had none in the store, terraform among them).
  : >"$T/drvs"
  for r in "${ROOTS[@]}"; do
    d="$(nix-store -q --deriver "$r" 2>/dev/null)"
    case "$d" in /nix/store/*.drv) [ -e "$d" ] && printf '%s\n' "$d" >>"$T/drvs" ;; esac
  done
  if [ -s "$T/drvs" ]; then
    # shellcheck disable=SC2046 # one argument per derivation is the intent
    nix-store -qR $(cat "$T/drvs") 2>>"$LOG" | grep '\.drv$' | sort -u >"$T/alldrvs"
    xargs nix-store -q --outputs <"$T/alldrvs" 2>>"$LOG" | sort -u >"$T/built"
    # A derivation's environment as Nix writes it: ("allowSubstitutes","")
    # for false, or inside the JSON of a structured-attrs one.
    xargs grep -lF -e '("allowSubstitutes","")' -e '\"allowSubstitutes\":false' <"$T/alldrvs" 2>/dev/null \
      | xargs nix-store -q --outputs 2>>"$LOG" | sort -u >"$T/trivial"
  else
    : >"$T/built"; : >"$T/trivial"
  fi
  while IFS= read -r p; do
    grep -qxF "$p" "$T/excluded" && continue
    if grep -qxF "$p" "$T/trivial" || ! grep -qxF "$p" "$T/built"; then
      printf '%s\n' "$p" >>"$T/excluded"; n_local=$((n_local+1))
    fi
  done <"$T/cand"
  # An empty pattern would match every line, so blank lines go first.
  if [ -n "$WORDS" ] && [ -r "$WORDS" ]; then grep -v '^[[:space:]]*$' "$WORDS" >"$T/words" || true; else : >"$T/words"; fi
  if [ -s "$T/words" ]; then
    while IFS= read -r p; do
      grep -qxF "$p" "$T/excluded" && continue
      # Any letter case: macOS paths ignore it, and a name is written both ways.
      if printf '%s\n' "$p" | LC_ALL=C grep -qiF -f "$T/words" \
         || verdict_of_grep nix-store --dump "$p" -- -aqiF -f "$T/words"; then
        printf '%s\n' "$p" >>"$T/excluded"; n_priv=$((n_priv+1))
      fi
    done <"$T/cand"
  fi
  # Anything that depends on a path kept local stays local too.
  if [ -s "$T/excluded" ]; then
    sort -u "$T/excluded" -o "$T/excluded"
    while IFS= read -r p; do
      grep -qxF "$p" "$T/excluded" && continue
      if verdict_of_grep nix-store -qR "$p" -- -qxF -f "$T/excluded"; then
        printf '%s\n' "$p" >>"$T/dep"; n_dep=$((n_dep+1))
      fi
    done <"$T/cand"
    [ -s "$T/dep" ] && cat "$T/dep" >>"$T/excluded"
  fi
fi
sort -u "$T/excluded" | comm -23 <(sort -u "$T/cand") - >"$T/push"
[ -n "$LIST_OUT" ] && cp "$T/push" "$LIST_OUT"

n=$(wc -l <"$T/push" | tr -d ' ')
bytes=0
if [ "$n" -gt 0 ]; then
  # shellcheck disable=SC2046 # one argument per store path is the intent
  bytes=$(nix-store -q --size $(cat "$T/push") 2>>"$LOG" | awk '{ s += $1 } END { printf "%d", s }')
fi
mb=$(awk -v b="$bytes" 'BEGIN { printf "%.1f", b / 1048576 }')
kept=""
[ $((n_lic + n_priv + n_local + n_dep)) -gt 0 ] && kept=" · kept local: $n_lic not redistributable, $n_priv private, $n_local never substituted, $n_dep depending on those"
printf '%s\n' "closure $(wc -l <"$T/closure" | tr -d ' ') paths, $(wc -l <"$T/cand" | tr -d ' ') on no upstream$kept" >>"$LOG"

if [ "$n" -eq 0 ]; then echo "cache: nothing new to push to $CACHE$kept"; exit 0; fi
if [ "$DRYRUN" -eq 1 ]; then echo "cache: would push $n paths ($mb MB) to $CACHE$kept"; exit 0; fi

# ── The token, then the push ────────────────────────────────────────────────
tok="${CACHIX_AUTH_TOKEN:-}"
if [ -z "$tok" ] && [ -r "$_LIBDIR/secrets.sh" ]; then
  # shellcheck disable=SC1091
  . "$_LIBDIR/secrets.sh"
  if declare -F secrets_get >/dev/null 2>&1; then tok="$(secrets_get "$TOKEN_SECRET" 2>/dev/null || true)"; fi
fi
if [ -z "$tok" ]; then
  echo "cache: no $TOKEN_SECRET in secrets.env.age -- $n paths ($mb MB) not pushed (secrets-edit to add it)"; exit 0
fi
command -v "$CACHIX" >/dev/null 2>&1 || [ -x "$CACHIX" ] || { echo "cache: cachix not found ($CACHIX)"; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/proc.sh"
# Exported in a subshell only, so nothing else this script starts inherits it.
( export CACHIX_AUTH_TOKEN="$tok"
  run_bounded "$TIMEOUT" /bin/sh -c 'exec "$0" push "$1" <"$2" >>"$3" 2>&1' \
    "$CACHIX" "$CACHE" "$T/push" "$LOG" )
rc=$?
unset tok
case "$rc" in
  0)   echo "cache: pushed $n paths ($mb MB) to $CACHE$kept" ;;
  124) echo "cache: push to $CACHE timed out after ${TIMEOUT}s -- see $LOG"; exit 1 ;;
  *)   echo "cache: push to $CACHE failed (exit $rc) -- see $LOG"; exit 1 ;;
esac
