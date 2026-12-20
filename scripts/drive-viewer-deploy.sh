#!/usr/bin/env bash
# Deploy scripts/drive-html-viewer.gs as an Apps Script web app for a Google
# account and store its /exec URL in secrets.env.age, so `artifact-url` and
# the SessionEnd archive hook can hand out shareable links for that account's
# published artifacts.
#
# WHY A SCRIPT
# The viewer used to be a paste-into-script.google.com job per account: the
# work account's project has existed since 2026-08 but its URL was never
# stored, and the personal account never got one -- so on BOTH Macs every
# <artifact>.url.txt was skipped (measured 2026-09-05: neither
# DRIVE_VIEWER_URL_* key in secrets). An Apps Script project cannot be made
# with Drive alone, but Google's own CLI (clasp, run as `npx @google/clasp`)
# creates, pushes and deploys one through the Apps Script API. Two things
# stay human, once per account per Mac, and this script names them instead
# of hiding them: `clasp login` is a browser OAuth grant (the token lands in
# ~/.clasprc.json, outside every cloud), and the account must have
# "Google Apps Script API" switched ON at script.google.com/home/usersettings
# (clasp's push fails with exactly that message otherwise). Everything after
# that is unattended and idempotent.
#
# EACH ACCOUNT FROM A MAC THAT MOUNTS IT
# The work account is mounted on every Mac, the personal one only on a Mac that
# declares it (the owner's decision, 2026-10-07), so any Mac deploys the work viewer
# and only a Mac that mounts the personal Drive the personal one: elsewhere --personal
# stops with that line and --all deploys the work half and prints it. The URL lands in
# secrets.env.age, which travels with the repo (commit, then pull on the
# other Mac); a Mac only USES its own account's URL (artifact-url picks it
# by SC_DRIVE_ACCOUNT), and --all on a Mac that mounts both stores both in one sitting.
#
# IDEMPOTENT: an existing project is found through the Drive file
# "Drive HTML Viewer.gscript" at the account's My Drive root (an Apps Script
# project's Drive id IS its script id), the source is pushed over it, and an
# existing web-app deployment is UPDATED in place so a URL already handed
# out keeps working. Nothing is created twice; a stored URL that still
# answers is left alone unless --redeploy.
#
# Usage:
#   drive-viewer-deploy [--work|--personal|--all] [--check|--login|--redeploy]
#     default account: this host's own (SC_DRIVE_ACCOUNT from paths.env)
#     --check     report state only: login, project, deployment, stored URL
#     --login     run `clasp login` for the account (opens a browser)
#     --redeploy  push + new version even when the stored URL still answers
#
# SCOPES AND ACCESS. The personal deployment reads Drive only
# (drive.readonly). The WORK deployment carries the write scope, because the
# self-saving pages (the sprint allocator, removed 2026-11-30) save state back through the viewer
# (drive-html-viewer.gs, "WRITE-BACK"). ACCESS differs per account since
# 2026-09-27. The WORK one stays "anyone, no sign-in": teammates open
# shared pages through it, and the /exec URL is the capability, which is why it
# lives in secrets and never in paths.env. The PERSONAL one is anonymous too
# (the owner's decision, 2026-09-27: public links stay), but with SIGNED
# LINKS: an unsigned viewer answered ?path=/ and ?id= for every file in the
# account (the personal /exec served its index to an anonymous curl that day,
# HTTP 200), so the personal copy is pushed with REQUIRE_SIGNED = true and
# serves an anonymous visitor one signed .html per link and nothing else
# (drive-html-viewer.gs, "SIGNED LINKS"; drive-viewer-keys makes the keys).
# The work copy keeps REQUIRE_SIGNED = false, for teammates
# and the links already handed out, until DRIVE_VIEWER_SIGNING_KEY_WORK
# exists. A personal anonymous deploy with no signing key in secrets is
# refused: it would push a viewer that answers everything with Not found.
# VIEWER_ACCESS overrides either default (MYSELF, DOMAIN, ANYONE for
# signed-in Google users, ANYONE_ANONYMOUS); a Workspace policy that forbids
# anonymous web apps makes an ANYONE_ANONYMOUS deploy fail with an access
# error, and ANYONE is the fallback there.
#
# WHAT A VERIFIED DEPLOY RECORDS, for `pending` and html-sidecars, both of
# which must stay network-free: ~/.cache/system-config/drive-viewer/<kind>.root
# (the folder ROOT_PATH walks), <kind>.access (the access the anonymous probe
# measured) and <kind>.signing ("v1" once the probe proved signing live: the
# bare index and an unsigned ?id= of a real page answered with Not found,
# and the same page's signed link was served -- which is also the proof that
# the key rendered into the push is the one in secrets).
# The manifest also enables the Advanced Drive service (v3), which the
# viewer's ?view=all picker lists the Drive through.
#
# KEYS AND DEPLOYMENTS, WITHOUT THE EDITOR (2026-09-27). Two steps that were
# the owner's in the Apps Script editor are the deploy's own now, so the one
# human step left is the `--login` consent:
#   - the signing and owner keys are rendered from secrets.env.age into a
#     generated Keys.gs in the local staging directory right before
#     `clasp push` and removed right after it, whatever the push did, and by
#     an EXIT trap (render_keys_gs); the viewer prefers them over a script
#     property of the same name, so a rotation is delivered by --redeploy;
#   - for a signed copy, every web-app deployment except the one the stored
#     DRIVE_VIEWER_URL_<KIND> names is undeployed before the push
#     (retire_deployments), so no older copy keeps serving the unsigned
#     read-anything code; with the stored one not listed, nothing is retired.
#     An unsigned copy (the work viewer) retires nothing;
#   - keys never reach HEAD while the kept deployment still serves unsigned
#     code: `clasp push` changes HEAD at once and the deployment only at
#     `deploy -i`, so such a deployment is first updated to the signed viewer
#     without keys, and a keyed push that no deploy follows is pushed over
#     again without them (scrub_head).
# The keys then live in the project's source and every version snapshot:
# anyone the project FILE is shared with, even view-only, can read them or
# copy the project with them, which a script property does not allow. Keep
# "Drive HTML Viewer.gscript" unshared.
# The whole personal deploy is therefore:
#   drive-viewer-deploy --login --personal     the browser consent, once per Mac
#   drive-viewer-keys --personal generate      the keys, into secrets.env.age
#   drive-viewer-deploy --personal --redeploy  keys pushed, extras retired, probed
#   nix-switch                                 html-sidecars writes signed links
#   git add secrets.env.age && git commit      so the other Mac signs alike

set -uo pipefail

HERE="$(cd "$(dirname "$(readlink -f "$0" 2>/dev/null || echo "$0")")" && pwd)"
_LIBDIR="$HERE/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
unset _LIBDIR

export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:$HOME/.local/bin:/usr/bin:/bin:/usr/sbin:$PATH"

sc_load_paths

GS_SRC=""
for c in "$HERE/drive-html-viewer.gs" "${SC_SYSTEM_REPO:-}/scripts/drive-html-viewer.gs"; do
  [ -f "$c" ] && { GS_SRC="$c"; break; }
done
SECRETS_EDIT=""
for c in "$HERE/secrets-edit.sh" "$HOME/.local/bin/secrets-edit" "${SC_SYSTEM_REPO:-}/scripts/secrets-edit.sh"; do
  [ -f "$c" ] && { SECRETS_EDIT="$c"; break; }
done

MODE=deploy; TARGETS=""; ALL=0
while [ $# -gt 0 ]; do
  case "$1" in
    --work)     TARGETS="$TARGETS work" ;;
    --personal) TARGETS="$TARGETS personal" ;;
    --all)      TARGETS="work personal"; ALL=1 ;;
    --check)    MODE=check ;;
    --login)    MODE=login ;;
    --redeploy) MODE=redeploy ;;
    -h|--help)  awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    *) echo "drive-viewer-deploy: unknown argument '$1' (see --help)" >&2; exit 2 ;;
  esac
  shift
done

say() { printf '%s\n' "$*"; }
need=0   # set when a human step is still missing; drives the exit code

# ── Which account is which ───────────────────────────────────────────────────
# paths.env (rendered from flake.nix) is the source; the fallbacks cover a
# paths.env from before SC_WORK_ACCOUNT / SC_PERSONAL_* existed, deriving the
# account from a path paths.env ITSELF supplied -- never from a mount glob.
acct_of_path() { basename "$(dirname "$1")" | sed 's/^GoogleDrive-//'; }
WORK_ACCT="${SC_WORK_ACCOUNT:-}"; WORK_DRIVE="${SC_WORK_MY_DRIVE:-}"
[ -n "$WORK_ACCT" ] || { [ -n "$WORK_DRIVE" ] && WORK_ACCT="$(acct_of_path "$WORK_DRIVE")"; }
PERS_ACCT="${SC_PERSONAL_ACCOUNT:-}"; PERS_DRIVE="${SC_PERSONAL_MY_DRIVE:-}"
if [ -z "$PERS_ACCT" ] && [ -n "${SC_DRIVE_ACCOUNT:-}" ] && [ "${SC_DRIVE_ACCOUNT:-}" != "$WORK_ACCT" ]; then
  PERS_ACCT="$SC_DRIVE_ACCOUNT"; PERS_DRIVE="${SC_MY_DRIVE:-}"
fi

if [ -z "$TARGETS" ]; then
  case "${SC_DRIVE_ACCOUNT:-}" in
    "") say "drive-viewer-deploy: no /etc/system-config/paths.env -- run nix-switch first, or name --work/--personal" >&2; exit 2 ;;
    "$WORK_ACCT") TARGETS=work ;;
    *)            TARGETS=personal ;;
  esac
fi

[ -n "$GS_SRC" ] || { say "drive-viewer-deploy: drive-html-viewer.gs not found beside this script or in the repo" >&2; exit 2; }
# The two network tools are seams (DRIVE_VIEWER_NPX, DRIVE_VIEWER_CURL) so the
# offline suite (test/drive-viewer/deploy.sh) can stand stubs in for them:
# the PATH set above puts the real ones first, whatever a test prepends.
NPX="${DRIVE_VIEWER_NPX:-npx}"
command -v "$NPX" >/dev/null 2>&1 || { say "drive-viewer-deploy: npx (Node) is not on PATH -- nix-switch installs it" >&2; exit 2; }

# clasp is run through npx so nothing is installed globally; the version is
# pinned so the output parsed below cannot change under this script.
CLASP_PKG="@google/clasp@3.4.1"
clasp() {   # clasp <user> <dir> <args...>   (global flags must precede the command)
  local user="$1" dir="$2"; shift 2
  # --project names the DIRECTORY, which always exists, never the file.
  # clasp 3.4 validates --project before EVERY command, login included, so a
  # missing .clasp.json named directly failed: measured 2026-09-20 and again
  # 2026-09-27 on the rebuilt personal Mac, `--project <missing>/.clasp.json
  # show-authorized-user` printed "Invalid --project path ... does not exist"
  # and `--login` never reached the browser (PR #47's fix left the flag out
  # instead, folded in here and then replaced). Leaving it out has its own
  # trap: clasp then searches the parent directories for a .clasp.json
  # (findUpSync), so a stray ~/.clasp.json would be used. Given a directory,
  # clasp 3.4.1 joins ".clasp.json" itself and, when that file is absent,
  # falls back to defaults rooted at the cwd (core/clasp.js,
  # findProjectRootDir and initClaspInstance) -- hence also the cd.
  ( cd "$dir" && "$NPX" --yes "$CLASP_PKG" --user "$user" --project "$dir" "$@" )
}
# logged_in <user> <dir> <account>: 0 only on a POSITIVE answer -- a zero exit
# and clasp's JSON naming a signed-in account -- and that account the one this
# deploy is for. It used to be "the output is not 'Not logged in'", so the
# "Invalid --project path" error above read as logged in and --login returned
# without opening the browser. 2 is logged in as some other account.
# LOGGED_IN_AS holds the account clasp named.
logged_in() {
  local out want
  LOGGED_IN_AS=""
  out="$(clasp "$1" "$2" --json show-authorized-user 2>/dev/null)" || return 1
  printf '%s' "$out" | grep -qE '"loggedIn"[[:space:]]*:[[:space:]]*true' || return 1
  LOGGED_IN_AS="$(printf '%s' "$out" | sed -nE 's/.*"email"[[:space:]]*:[[:space:]]*"([^"@[:space:]]+@[^"[:space:]]+)".*/\1/p' | head -1)"
  [ -n "$LOGGED_IN_AS" ] || return 1
  want="$(printf '%s' "${3:-}" | tr '[:upper:]' '[:lower:]')"
  [ -z "$want" ] || [ "$(printf '%s' "$LOGGED_IN_AS" | tr '[:upper:]' '[:lower:]')" = "$want" ] || return 2
  return 0
}

stored_secret() {   # stored_secret <NAME>  -> prints the secret, or nothing
  local lib
  for lib in "$HERE/lib/secrets.sh" "${SC_SYSTEM_REPO:-}/scripts/lib/secrets.sh"; do
    # shellcheck disable=SC1090
    [ -f "$lib" ] && { . "$lib"; break; }
  done
  declare -F secrets_get >/dev/null 2>&1 && secrets_get "$1" 2>/dev/null || true
}
stored_url() { stored_secret "DRIVE_VIEWER_URL_$1"; }   # stored_url <WORK|PERSONAL>

# ── Keys rendered at push time ───────────────────────────────────────────────
# The viewer's keys reach Google as a generated Keys.gs pushed beside Code.gs
# (drive-html-viewer.gs, scriptKey_), because nothing else a deploy can drive
# reaches the project: clasp has no command for script properties, the Apps
# Script API no endpoint, and `clasp run` needs a GCP project of the owner's
# own. The file exists only in the local staging directory, only for the
# length of one `clasp push`, and is removed after it whatever the push did,
# and again by the EXIT trap below if the run dies in between. The values go
# from secrets_get into shell variables and out through printf, a builtin:
# never an argument of any process (ps shows argv), never echoed, never logged.
KEYS_GS_FILES=()
remove_keys_gs() {
  local f
  for f in ${KEYS_GS_FILES[@]+"${KEYS_GS_FILES[@]}"}; do rm -f "$f" 2>/dev/null || true; done
}
trap remove_keys_gs EXIT
trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM

# render_keys_gs <dir> <signing secret name> <owner secret name>: write
# <dir>/Keys.gs, mode 0600. The object's property names are the viewer's own
# (SIGNING_KEY_PROP, OWNER_KEY_PROP), whichever account's secrets the values
# come from. 1 when the signing key is not in secrets; the owner key is
# optional (without it the picker's tokens are refused, which fails closed).
render_keys_gs() {
  local f="$1/Keys.gs" s o
  s="$(stored_secret "$2")"; o="$(stored_secret "$3")"
  if ! viewer_key_ok "$s"; then s=""; o=""; return 1; fi
  viewer_key_ok "$o" || o=""
  KEYS_GS_FILES+=("$f")
  rm -f "$f"
  # The shape check above is also what makes the values safe inside a JS
  # string literal: [A-Za-z0-9_-] only.
  if ! ( umask 077; set -o noclobber
         { printf '// Generated by drive-viewer-deploy for one clasp push and deleted after it.\n'
           printf '// Never commit, copy or print this file.\n'
           printf 'var RENDERED_KEYS_ = {\n  "DRIVE_VIEWER_SIGNING_KEY": "%s"' "$s"
           [ -z "$o" ] || printf ',\n  "DRIVE_VIEWER_OWNER_KEY": "%s"' "$o"
           printf '\n};\n'
         } > "$f" ); then
    s=""; o=""; rm -f "$f"; return 1
  fi
  [ -n "$o" ] && RENDERED_OWNER=1 || RENDERED_OWNER=0
  s=""; o=""
  return 0
}

# ── Deployments ─────────────────────────────────────────────────────────────
# webapp_deployments: the versioned deployment ids in `clasp deployments`
# output, one per line. clasp 3.4.1 prints "- <id> @<version> - <description>"
# for each ("- <id> @<version> " with none) and "- <id> @HEAD" for the
# editor's head deployment, which is never one to keep or retire
# (list-deployments.ts at that tag). clasp does not say which kind a
# deployment is; every one this project has is a web app, since this script
# makes no other kind.
webapp_deployments() { sed -nE 's/^- (AKfyc[A-Za-z0-9_-]+) @[0-9]+( .*)?$/\1/p'; }
# A deployment id is the /exec URL's capability (for the unsigned work viewer,
# one that reads the whole Drive), and this output lands in transcripts when a
# session runs the deploy: every deployment is named by its ends only, enough
# to match it against `clasp deployments`. --check alone lists them in full,
# because choosing which one to store needs the id.
short_id() { printf '%s...%s' "${1:0:10}" "${1: -4}"; }
# short_url <url>: the same URL with its deployment id shortened, for output.
short_url() {
  local id
  id="$(printf '%s' "$1" | grep -oE 'AKfyc[A-Za-z0-9_-]+' | head -1 || true)"
  if [ -n "$id" ]; then printf '%s' "${1/"$id"/$(short_id "$id")}"; else printf '%s' "$1"; fi
}

# retire_deployments <user> <dir> <stored URL> <kind> <KIND>: leave exactly one
# web-app deployment, the one the stored DRIVE_VIEWER_URL_<KIND> names, and set
# KEEP_DEP to it ("" when the project has none yet, so one is created). Every
# other versioned deployment keeps the code it was made from -- for this
# project the unsigned read-anything viewer -- at its old access, and a probe
# of one /exec URL says nothing about another (the security review of
# 2026-09-27), so the deploy undeploys them itself instead of asking for an
# archive in the editor. It runs BEFORE the push, so an older deployment is
# never live beside a head that carries the keys. When the stored id is not
# among the listed ones, or several are listed and none is stored, nothing is
# retired: the choice of which link stays live is not a guess. 1 on any
# refusal or failure, with the next step said.
retire_deployments() {
  local user="$1" dir="$2" stored="$3" kind="$4" KIND="$5" listing deps stored_id n d left
  KEEP_DEP=""
  if ! listing="$(clasp "$user" "$dir" deployments 2>/dev/null)"; then
    say "   could not list this project's deployments -- nothing retired, nothing pushed"
    return 1
  fi
  deps="$(printf '%s\n' "$listing" | webapp_deployments)"
  n="$(printf '%s\n' "$deps" | grep -c . || true)"
  stored_id="$(printf '%s' "$stored" | grep -oE 'AKfyc[A-Za-z0-9_-]+' | head -1 || true)"
  if [ -z "$stored_id" ]; then
    [ "$n" -eq 0 ] && return 0
    if [ "$n" -eq 1 ]; then KEEP_DEP="$deps"; return 0; fi
    say "   REFUSED: this project has $n web-app deployments and no DRIVE_VIEWER_URL_$KIND says"
    say "   which one is live, so none was retired and nothing was pushed. Store the one to keep"
    say "   (drive-viewer-deploy --$kind --check lists them):"
    say "     secrets-edit --set DRIVE_VIEWER_URL_$KIND=https://script.google.com/macros/s/<id>/exec"
    say "   then drive-viewer-deploy --$kind --redeploy retires the rest."
    return 1
  fi
  if ! printf '%s\n' "$deps" | grep -qxF "$stored_id"; then
    say "   REFUSED: the stored DRIVE_VIEWER_URL_$KIND names deployment $(short_id "$stored_id"), which this"
    say "   project does not list ($n web-app deployment(s) listed), so none was retired and nothing"
    say "   was pushed. Either it was deleted in the editor or the URL belongs to another project."
    say "   See drive-viewer-deploy --$kind --check, store the /exec URL of the deployment to keep"
    say "   with secrets-edit --set DRIVE_VIEWER_URL_$KIND=<url>, then --redeploy."
    [ "$n" -eq 0 ] && say "   The project has none, so to start fresh clear it instead: secrets-edit --set DRIVE_VIEWER_URL_$KIND="
    return 1
  fi
  KEEP_DEP="$stored_id"
  local failed=0
  while IFS= read -r d; do
    [ -n "$d" ] && [ "$d" != "$stored_id" ] || continue
    # Never an empty or odd id: `clasp undeploy` with none deletes the only
    # deployment, or prompts for one.
    [[ "$d" =~ ^AKfyc[A-Za-z0-9_-]+$ ]] || continue
    if clasp "$user" "$dir" undeploy "$d" >/dev/null 2>&1; then
      say "   retired an older deployment: $(short_id "$d")"
    else
      say "   could NOT retire deployment $(short_id "$d")"; failed=1
    fi
  # Process substitution, not a here-string: bash backs a here-string with a
  # temp file (scripts/lib/secrets.sh records it), and these ids are the
  # capability.
  done < <(printf '%s\n' "$deps")
  # Proved by effect: listed again, only the kept one may be left.
  if ! listing="$(clasp "$user" "$dir" deployments 2>/dev/null)"; then
    say "   could not list the deployments again to confirm the retirement -- nothing pushed"
    return 1
  fi
  left="$(printf '%s\n' "$listing" | webapp_deployments)"
  if [ "$failed" -ne 0 ] || [ "$left" != "$stored_id" ]; then
    say "   REFUSED: $(printf '%s\n' "$left" | grep -c . || true) web-app deployments remain where one should; nothing pushed."
    say "   Run drive-viewer-deploy --$kind --redeploy again (it retires what is left)."
    return 1
  fi
  return 0
}

# choose_deployment <user> <dir> <stored URL>: KEEP_DEP for a copy with signing
# off, which retires nothing -- the stored deployment when it is listed, else
# the first one listed (what this script always updated), else none.
choose_deployment() {
  local listing deps stored_id
  KEEP_DEP=""
  if ! listing="$(clasp "$1" "$2" deployments 2>/dev/null)"; then
    say "   could not list this project's deployments -- nothing pushed"
    return 1
  fi
  deps="$(printf '%s\n' "$listing" | webapp_deployments)"
  stored_id="$(printf '%s' "$3" | grep -oE 'AKfyc[A-Za-z0-9_-]+' | head -1 || true)"
  if [ -n "$stored_id" ] && printf '%s\n' "$deps" | grep -qxF "$stored_id"; then
    KEEP_DEP="$stored_id"
  else
    KEEP_DEP="$(printf '%s\n' "$deps" | head -1)"
  fi
  return 0
}

# The three steps below act on deploy_one's own $user and $dir (bash scoping
# makes a caller's locals visible to the functions it calls).
# push_head: `clasp push -f` of the staging directory, and Keys.gs removed
# after it whatever the push did.
push_head() {
  local rc=0
  ( cd "$dir" && clasp "$user" "$dir" push -f ) || rc=$?
  rm -f "$dir/Keys.gs"
  return "$rc"
}
# deploy_head <id or ''>: a new version of HEAD, onto that deployment in place
# or onto a new one; DEPLOYED is its id.
deploy_head() {
  local out
  DEPLOYED=""
  if [ -n "${1:-}" ]; then
    out="$(clasp "$user" "$dir" deploy -i "$1" -d "Drive HTML Viewer $(date +%F)" 2>&1)" \
      || { say "   redeploy failed: $out"; return 1; }
    DEPLOYED="$1"
    say "   deployment updated in place: $(short_id "$1")"
  else
    out="$(clasp "$user" "$dir" deploy -d "Drive HTML Viewer $(date +%F)" 2>&1)" \
      || { say "   deploy failed: $out"; return 1; }
    DEPLOYED="$(printf '%s' "$out" | grep -oE 'AKfyc[[:alnum:]_-]+' | head -1)"
    [ -n "$DEPLOYED" ] || { say "   deploy printed no deployment id"; return 1; }
    say "   deployment created: $(short_id "$DEPLOYED")"
  fi
}
# drop_stamps <kind>: the access and signing stamps go right before a deploy,
# the one step that changes what the live deployment serves -- not before a
# refusal or a push, which leave it as it was and must not make `pending`
# call a signing viewer unsigned and suggest undoing its sidecars (both
# reviews of this change). The access stamp is what lets html-sidecars spread
# this URL, so a deploy that fails from here leaves none rather than the
# previous one's; signing is re-earned by step 6b or not at all.
drop_stamps() { rm -f "$STAMP_DIR/$1.access" "$STAMP_DIR/$1.signing" 2>/dev/null || true; }
# scrub_head: after a push that carried keys was not followed by a deploy,
# push once more without them, so HEAD does not keep keys no deployment
# serves under the code that was reviewed with them.
scrub_head() {
  rm -f "$dir/Keys.gs"
  if push_head; then
    say "   pushed again without Keys.gs, so HEAD holds no keys; --redeploy once the cause is fixed"
  else
    say "   WARNING: HEAD may still hold the keys (a push without them failed too): --redeploy again,"
    say "   and if it keeps failing rotate them (drive-viewer-keys --$kind rotate both)"
  fi
}
for lib in "$HERE/lib/viewer-sign.sh" "${SC_SYSTEM_REPO:-}/scripts/lib/viewer-sign.sh"; do
  # shellcheck disable=SC1090
  [ -f "$lib" ] && { . "$lib"; break; }
done
# Where the deployed ROOT_PATH is recorded, for `pending` (see step 6).
STAMP_DIR="${DRIVE_VIEWER_STAMP_DIR:-$HOME/.cache/system-config/drive-viewer}"
url_answers() {   # the index page: 0 serves cleanly, 2 serves but login-gated, 3 serves the signed viewer's Not found, 1 did not serve
  # No -L: a login-gated deployment (a Workspace policy short of the fully
  # anonymous ANYONE_ANONYMOUS access, or a project still needing its
  # one-time Apps Script authorization) answers an anonymous curl with a
  # 403 from script.google.com itself, or a 302/303 to accounts.google.com.
  # Following either with -L used to render GOOGLE'S OWN login page instead
  # (200, no <title>Artifacts</title>) -- indistinguishable from a real
  # failure, so a deployment a human had already opened and granted access
  # to in Safari still read as "did not serve" forever (measured 2026-09-20:
  # Safari rendered the viewer for a signed-in owner while curl kept getting
  # 403). A connection failure, a 404 and a 200 whose body is not the viewer
  # stay "did not serve" (1); only the two login-gate shapes return 2, which
  # callers below treat as served for the stamp but say so out loud.
  local url="$1" body hdr code loc rc
  body="$(mktemp)"; hdr="$(mktemp)"
  code="$("${DRIVE_VIEWER_CURL:-curl}" -sS -o "$body" -D "$hdr" -w '%{http_code}' --max-time 30 "$url" 2>/dev/null)"
  rc=$?
  if [ "$rc" -ne 0 ]; then rm -f "$body" "$hdr"; return 1; fi
  # Apps Script's HtmlService has served every web app through an
  # IFRAME-sandboxed loader page since NATIVE sandbox mode was removed --
  # the literal <title> only exists after client-side JS unpacks a second,
  # JSON-escaped page into a nested iframe, so a plain curl NEVER sees it
  # raw, signed in or not. That loader's own JSON carries our title
  # hex-escaped (title\x3eArtifacts\x3c); matching it is what lets a script
  # confirm the SAME deployment a browser renders (measured 2026-09-20: the
  # personal deployment answers exactly this wrapper, 200, every time).
  if [ "$code" = "200" ] \
     && { grep -q '<title>Artifacts</title>' "$body" || grep -qF 'title\x3eArtifacts\x3c' "$body"; }; then
    rm -f "$body" "$hdr"; return 0
  fi
  # A viewer with signed links answers an anonymous index with its Not found
  # page (drive-html-viewer.gs, notFound_): served, by THIS script, and
  # refusing -- which is the answer wanted there. "dv-nf" survives the
  # sandbox loader's escaping (no character in it is escaped).
  if [ "$code" = "200" ] && grep -qF 'dv-nf' "$body"; then
    rm -f "$body" "$hdr"; return 3
  fi
  if [ "$code" = "403" ]; then rm -f "$body" "$hdr"; return 2; fi
  if [ "$code" = "302" ] || [ "$code" = "303" ]; then
    loc="$(grep -i '^location:' "$hdr" | tail -1 | tr -d '\r\n' | sed -E 's/^[Ll]ocation:[[:space:]]*//')"
    rm -f "$body" "$hdr"
    case "$loc" in
      https://accounts.google.com/*) return 2 ;;
      *) return 1 ;;
    esac
  fi
  rm -f "$body" "$hdr"
  return 1
}

page_answers() {   # one page, anonymously: 0 served (200, not the Not found page), 3 Not found, 1 anything else
  local url="$1" body code rc
  body="$(mktemp)"
  code="$("${DRIVE_VIEWER_CURL:-curl}" -sS -o "$body" -w '%{http_code}' --max-time 30 "$url" 2>/dev/null)"; rc=$?
  if [ "$rc" -ne 0 ] || [ "$code" != 200 ]; then rm -f "$body"; return 1; fi
  if grep -qF 'dv-nf' "$body"; then rm -f "$body"; return 3; fi
  rm -f "$body"; return 0
}

# probe_page <artifacts dir>: the Drive id of one page the viewer may serve
# (a real .html with its id stamped), for the signing probe. Metadata only:
# the id is an xattr, and no page's bytes are read.
probe_page() {
  local d="$1" f id n=0
  [ -d "$d" ] || return 1
  while IFS= read -r -d '' f; do
    n=$((n + 1)); [ "$n" -le 20 ] || break
    id="$(/usr/bin/xattr -p 'com.google.drivefs.item-id#S' "$f" 2>/dev/null || true)"
    [[ "$id" =~ ^[A-Za-z0-9_-]{10,200}$ ]] && { printf '%s' "$id"; return 0; }
  done < <(/usr/bin/find "$d" -maxdepth 2 -type f -iname '*.html' ! -name '.*' -print0 2>/dev/null)
  return 1
}

# verify_signing <url> <kind> <artifacts dir> <signing key name> <deployments>: prove by
# effect that the deployment serves signed links and nothing else, and record
# it as <kind>.signing. Three anonymous requests: the bare index and an
# unsigned ?id= of a real page must be the Not found page, and that page's
# signed link must be served -- which also proves the key the push rendered
# (Keys.gs) is the one in secrets and reached the deployment. Anything short
# of all three records nothing -- and so does a project with more than one
# web-app deployment left after step 5a retired the rest: an older one keeps its
# pinned code at its old access, which for this project is the read-anything
# viewer, and a probe of one /exec URL says nothing about the other (the
# security review of 2026-09-27).
verify_signing() {
  local url="$1" kind="$2" art="$3" keyname="$4" ndeps="${5:-1}" id key signed a b c
  rm -f "$STAMP_DIR/$kind.signing" 2>/dev/null || true
  if [ "${ndeps:-1}" -gt 1 ] 2>/dev/null; then
    say "   signing NOT recorded: this project has $ndeps web-app deployments and only one was"
    say "   updated; the others still serve their old code to anyone holding their URL."
    say "   The deploy retires them before it pushes, so one survived that: run --redeploy again."
    need=1; return
  fi
  key="$(stored_secret "$keyname")"
  if ! declare -F viewer_signed_url >/dev/null 2>&1 || ! viewer_key_ok "$key"; then
    key=""; say "   signing NOT verified: $keyname is not in secrets.env.age (drive-viewer-keys --$kind generate)"; need=1; return
  fi
  if ! id="$(probe_page "$art")"; then
    key=""; say "   signing NOT verified: no .html with a Drive id under the artifacts folder to probe with"; need=1; return
  fi
  signed="$(viewer_signed_url "$url" "$key" "$id")"; key=""
  # An in-place update takes a while to reach every Google frontend: measured
  # 2026-09-27, the three requests made seconds after `deploy -i` met the
  # previous version (the signed link refused), and the same three a minute
  # later passed on every page tried. So a miss is retried for a bounded
  # window before it is reported; a real refusal still fails, just later.
  local tries="${DRIVE_VIEWER_VERIFY_TRIES:-8}" wait_s="${DRIVE_VIEWER_VERIFY_WAIT:-15}" try=1
  while :; do
    url_answers "$url"; a=$?
    page_answers "$url?id=$id"; b=$?
    page_answers "$signed"; c=$?
    { [ "$a" -eq 3 ] && [ "$b" -eq 3 ] && [ "$c" -eq 0 ]; } && break
    [ "$try" -ge "$tries" ] && break
    [ "$try" -eq 1 ] && say "   the deployment may still be propagating: probing again every ${wait_s}s, up to $tries tries"
    try=$((try + 1)); sleep "$wait_s"
  done
  signed=""
  if [ "$a" -eq 3 ] && [ "$b" -eq 3 ] && [ "$c" -eq 0 ]; then
    mkdir -p "$STAMP_DIR" 2>/dev/null && printf 'v1\n' > "$STAMP_DIR/$kind.signing" 2>/dev/null || true
    say "   signed links verified: the index and an unsigned link answer Not found, a signed link is served"
    return
  fi
  need=1
  [ "$a" -eq 3 ] || say "   signing NOT verified: the bare index did not answer Not found (is REQUIRE_SIGNED on in the pushed copy?)"
  [ "$b" -eq 3 ] || say "   signing NOT verified: an UNSIGNED link to a real page was not refused"
  if [ "$c" -ne 0 ]; then
    say "   signing NOT verified: the signed link was refused -- the key this push rendered did not"
    say "   reach the deployment, or $keyname changed in secrets.env.age since: --redeploy again"
  fi
}

deploy_one() {   # deploy_one <work|personal>
  local kind="$1" acct mydrive KIND scope access user dir gsfile sid url dep out uarc signed_mode signkey _ownkey
  case "$kind" in
    work)     acct="$WORK_ACCT"; mydrive="$WORK_DRIVE"; KIND=WORK
              scope='"https://www.googleapis.com/auth/drive"'
              access="${VIEWER_ACCESS:-ANYONE_ANONYMOUS}" ;;
    personal) acct="$PERS_ACCT"; mydrive="$PERS_DRIVE"; KIND=PERSONAL
              scope='"https://www.googleapis.com/auth/drive.readonly"'
              access="${VIEWER_ACCESS:-ANYONE_ANONYMOUS}" ;;
  esac
  read -r signkey _ownkey <<<"$(viewer_key_names "$kind" 2>/dev/null || printf 'DRIVE_VIEWER_SIGNING_KEY DRIVE_VIEWER_OWNER_KEY')"
  # Signing is on for the personal viewer always, and for the work one once
  # its own key exists (see the header).
  signed_mode=true
  if [ "$kind" = work ] && [ "$MODE" != check ] && [ "$MODE" != login ] \
     && ! viewer_key_ok "$(stored_secret "$signkey")"; then
    signed_mode=false
  fi
  case "$access" in
    MYSELF|DOMAIN|ANYONE|ANYONE_ANONYMOUS) ;;
    *) say "   VIEWER_ACCESS must be MYSELF, DOMAIN, ANYONE or ANYONE_ANONYMOUS, not '$access'"; need=1; return ;;
  esac
  say ""
  say "== $kind account: ${acct:-unknown}"
  if [ -z "$acct" ]; then
    say "   paths.env predates SC_${KIND}_ACCOUNT -- re-run nix-switch (or run this from the Mac whose own account this is)"
    need=1; return
  fi
  # Everything below needs the account's Drive mounted: the project file at
  # its root, the artifacts folder ROOT_PATH and the signing probe read. The
  # personal one is not, by design, anywhere but the Mac that declares it, so from another Mac
  # this says where to run it; under --all that is a note and the work half
  # still runs, since it is the half this Mac can do. Without the check the
  # offline suite's work-shaped run pushed the personal copy anyway, from the
  # staging directory's .clasp.json, for a Drive that is not there.
  if [ "$kind" = personal ] && [ ! -d "${mydrive:-/nonexistent}" ] && [ "${SC_DRIVE_ACCOUNT:-}" != "$acct" ]; then
    say "   the personal Drive is not mounted on this Mac: run \`drive-viewer-deploy --personal\` on a Mac that mounts it"
    [ "$ALL" -eq 1 ] || need=1
    return
  fi
  user="viewer-$kind"
  # The clasp staging directory holds Keys.gs for the length of a push, so it
  # must be local: never a Drive or iCloud folder, which would upload the keys
  # to a second place the moment the file appeared. ~/.cache is local on this
  # fleet (checked 2026-09-27: a real directory, 0700), and the resolved path
  # is checked anyway in case a link ever points it into a cloud.
  dir="$HOME/.cache/system-config/drive-viewer/$kind"
  mkdir -p "$dir" && chmod 700 "$dir" 2>/dev/null
  local realdir
  realdir="$(cd "$dir" 2>/dev/null && pwd -P)" || realdir=""
  case "$realdir" in
    ""|*/Library/CloudStorage/*|*"/Library/Mobile Documents/"*|"${mydrive:-/nonexistent}"/*)
      say "   REFUSED: the clasp staging directory is not a local folder (${realdir:-$dir}): the"
      say "   generated Keys.gs would sync to a cloud. Make ~/.cache/system-config a local directory."
      need=1; return ;;
  esac
  # A Keys.gs only a SIGKILLed run could have left: gone in every mode, not
  # only before the next push.
  rm -f "$dir/Keys.gs"
  if [ "$MODE" = check ]; then
    say "   recorded by the last verified deploy: root '$(head -n 1 "$STAMP_DIR/$kind.root" 2>/dev/null)', access '$(head -n 1 "$STAMP_DIR/$kind.access" 2>/dev/null)', signing '$(head -n 1 "$STAMP_DIR/$kind.signing" 2>/dev/null)' (a redeploy would use $access)"
  fi
  gsfile="$mydrive/Drive HTML Viewer.gscript"

  # 1. stored URL. live_safe: the live deployment runs signed code -- an
  # anonymous index answered with the Not found page, which only the signed
  # viewer emits -- so keys may reach HEAD before it is updated (step 5b).
  # A login-gated answer (rc 2) proves nothing: a DOMAIN or ANYONE deployment
  # of the unsigned viewer gives an anonymous curl that same 403 (the second
  # review of this change; the work viewer is exactly that).
  local live_safe=0
  url="$(stored_url "$KIND")"
  if [ -n "$url" ]; then
    url_answers "$url"; uarc=$?
    [ "$uarc" -eq 3 ] && live_safe=1
    if [ "$uarc" -eq 2 ]; then
      say "   stored URL serves but is login-gated (curl gets 403 from script.google.com; a signed-in browser renders it): $(short_url "$url")"
    elif [ "$uarc" -eq 0 ]; then
      say "   stored URL answers: $(short_url "$url")"
    elif [ "$uarc" -eq 3 ]; then
      say "   stored URL answers, with signed links on (the bare index is Not found): $(short_url "$url")"
    else
      say "   stored URL does NOT answer (will redeploy): $(short_url "$url")"
    fi
    # --login must reach step 2 whatever the URL does: a rebuilt Mac has the
    # URL in secrets (it travels with the repo) and it answers, while clasp on
    # that Mac was never signed in (measured 2026-09-27 on the rebuilt personal Mac:
    # --login printed "stored URL answers" and exited 0 without a browser).
    [ "$uarc" -eq 1 ] || { [ "$MODE" = redeploy ] || [ "$MODE" = check ] || [ "$MODE" = login ] || return; }
  else
    say "   no DRIVE_VIEWER_URL_$KIND in secrets yet"
  fi

  # 2. login
  local lrc=0
  logged_in "$user" "$dir" "$acct" || lrc=$?
  [ "$lrc" -eq 2 ] && say "   clasp user '$user' is signed in as $LOGGED_IN_AS, not $acct"
  if [ "$lrc" -ne 0 ]; then
    if [ "$MODE" = login ]; then
      say "   opening the browser for $acct -- sign in AS THAT ACCOUNT and allow clasp"
      clasp "$user" "$dir" login || { say "   login failed"; need=1; return; }
      lrc=0; logged_in "$user" "$dir" "$acct" || lrc=$?
      if [ "$lrc" -ne 0 ]; then
        say "   the login did not leave clasp signed in as $acct${LOGGED_IN_AS:+ (it names $LOGGED_IN_AS)} -- run --login again and pick that account"
        need=1; return
      fi
    else
      say "   clasp is not logged in for this account. Once, on this Mac:"
      say "     1. script.google.com/home/usersettings (as $acct): Google Apps Script API -> ON"
      say "     2. drive-viewer-deploy --login --$kind      (browser consent, as $acct)"
      say "     3. drive-viewer-deploy --$kind"
      need=1; return
    fi
  fi
  say "   clasp logged in (user '$user')"
  [ "$MODE" = login ] && return

  # 3. the project: reuse the Drive-side one, else create
  sid=""
  if [ -f "$gsfile" ]; then
    sid="$(xattr -p 'com.google.drivefs.item-id#S' "$gsfile" 2>/dev/null || true)"
    [ -n "$sid" ] || sid="$(sed -n 's/.*"doc_id":"\([^"]*\)".*/\1/p' "$gsfile" 2>/dev/null | head -1)"
  fi
  [ -n "$sid" ] || sid="$(sed -n 's/.*"scriptId": *"\([^"]*\)".*/\1/p' "$dir/.clasp.json" 2>/dev/null | head -1)"
  if [ -n "$sid" ]; then
    say "   project: $sid (Drive HTML Viewer.gscript at the My Drive root)"
  elif [ "$MODE" = check ]; then
    say "   project: none yet (deploy creates it)"
  else
    say "   creating the Apps Script project 'Drive HTML Viewer'"
    ( cd "$dir" && rm -f .clasp.json && clasp "$user" "$dir" create --type standalone --title "Drive HTML Viewer" --rootDir "$dir" ) \
      || { say "   create failed -- is the Apps Script API switched on for $acct?"; need=1; return; }
    sid="$(sed -n 's/.*"scriptId": *"\([^"]*\)".*/\1/p' "$dir/.clasp.json" 2>/dev/null | head -1)"
    [ -n "$sid" ] || { say "   create left no scriptId behind"; need=1; return; }
    say "   project: $sid"
  fi
  [ "$MODE" = check ] && { clasp "$user" "$dir" deployments 2>/dev/null | sed 's/^/   /'; return; }

  # 4. local project files: the source and the manifest this script owns
  printf '{"scriptId":"%s","rootDir":"%s"}\n' "$sid" "$dir" > "$dir/.clasp.json"
  # ROOT_PATH is THIS ACCOUNT's artifacts folder, rendered from paths.env
  # rather than from any [NN] spelled here. Until 2026-09-20 only the first
  # element moved (the work area's number, [01] Work against [02] Work) and
  # substituting it was enough; since the personal account's Claude folders
  # went under [01] Personal as [09] Artifacts & Reports (flake.nix
  # `claudeFolders`), the two accounts share neither element, so the WHOLE
  # assignment is replaced -- and with it the last reason this script had to
  # know a folder name of its own.
  #
  # The line is replaced by a read loop, not by sed: the folder name contains
  # "&", which a sed replacement expands to the whole match, and an escaping
  # pass over a path full of brackets and spaces is exactly the kind of thing
  # that fails silently here. The result is asserted with `grep -F`, a FIXED
  # STRING, and that is load-bearing: the name contains "[01]", which a basic
  # regular expression reads as a BRACKET EXPRESSION matching one character of
  # {0,1}. A `grep -q` with the value interpolated raw demanded "['" followed
  # by a single digit while the file held "['[01] Work'", could never pass for
  # EITHER account, and deploy_one returned before pushing -- the viewer both
  # clouds' artifact links go through could never be deployed again (PR #26
  # review, reproduced for both values).
  # REQUIRE_SIGNED is rewritten in the same pass and asserted the same way:
  # a copy pushed with the wrong value is either the read-anything viewer
  # this exists to close or, for the work account, a viewer that refuses the
  # links its teammates hold.
  local art_var="SC_${KIND}_ARTIFACTS_DIR" art rel js="" parts=() part line hit=0 sig_hit=0
  art="${!art_var:-}"
  rel=""
  case "${art:-/nonexistent}" in "${mydrive:-/nonexistent}"/*) rel="${art#"$mydrive"/}" ;; esac
  if [ -z "$rel" ]; then
    say "   paths.env does not place the $kind account's artifacts folder under its My Drive ($art_var='${art:-unset}') -- re-run nix-switch"
    need=1; return
  fi
  IFS='/' read -ra parts <<< "$rel"
  for part in "${parts[@]}"; do js="${js:+$js, }'$part'"; done
  : > "$dir/Code.gs"
  while IFS= read -r line; do
    case "$line" in
      "var ROOT_PATH = ["*) line="var ROOT_PATH = [$js];"; hit=1 ;;
      "var REQUIRE_SIGNED = "*) line="var REQUIRE_SIGNED = ${signed_mode:-true};"; sig_hit=$((sig_hit + 1)) ;;
    esac
    printf '%s\n' "$line" >> "$dir/Code.gs"
  done < "$GS_SRC"
  if [ "$hit" -eq 0 ] || ! grep -qF "var ROOT_PATH = [$js];" "$dir/Code.gs"; then
    say "   the ROOT_PATH substitution did not take -- drive-html-viewer.gs's assignment must have changed shape"
    need=1; return
  fi
  if [ "$sig_hit" -ne 1 ] || ! grep -qxF "var REQUIRE_SIGNED = ${signed_mode:-true};" "$dir/Code.gs"; then
    say "   the REQUIRE_SIGNED substitution did not take -- drive-html-viewer.gs's assignment must have changed shape"
    need=1; return
  fi
  say "   ROOT_PATH: $rel"
  say "   signed links: $([ "${signed_mode:-true}" = true ] && echo on || echo 'off (no signing key for this account yet)')"
  cat > "$dir/appsscript.json" <<MANIFEST
{
  "timeZone": "${SC_TIME_ZONE:-Etc/UTC}",
  "dependencies": {
    "enabledAdvancedServices": [
      { "userSymbol": "Drive", "serviceId": "drive", "version": "v3" }
    ]
  },
  "exceptionLogging": "STACKDRIVER",
  "runtimeVersion": "V8",
  "oauthScopes": [
    $scope,
    "https://www.googleapis.com/auth/script.external_request"
  ],
  "webapp": {
    "executeAs": "USER_DEPLOYING",
    "access": "$access"
  }
}
MANIFEST
  say "   access: $access"
  printf '.clasp.json\n' > "$dir/.claspignore"

  # 5. push (force: the manifest is ours), then deploy or update in place.
  # A signed viewer anyone can reach, with no key to sign with, answers every
  # request with Not found -- every artifact link dead -- so it is not pushed.
  if [ "$signed_mode" = true ] && [ "$access" != MYSELF ] && ! viewer_key_ok "$(stored_secret "$signkey")"; then
    say "   REFUSED: this viewer is pushed with signed links on and $access access, but"
    say "   $signkey is not in secrets.env.age, so every link would be refused. First:"
    say "     drive-viewer-keys --$kind generate, then drive-viewer-deploy --$kind --redeploy"
    say "     (drive-viewer-keys steps lists the whole order)"
    need=1; return
  fi
  # 5a. which deployment is updated. A signed copy leaves exactly one: the
  # rest are retired before anything is pushed (retire_deployments). An
  # unsigned copy (the work viewer, for its teammates) retires nothing: the
  # one it keeps is as open as the rest, so undeploying them would gain no
  # safety and break links teammates hold (the security review of this
  # change).
  if [ "$signed_mode" = true ]; then
    retire_deployments "$user" "$dir" "$url" "$kind" "$KIND" || { need=1; return; }
  else
    choose_deployment "$user" "$dir" "$url" || { need=1; return; }
  fi
  local keys=0
  if [ "$signed_mode" = true ] && viewer_key_ok "$(stored_secret "$signkey")"; then keys=1; fi
  # 5b. keys never sit in HEAD while the deployment kept is serving code that
  # hands an anonymous visitor any file by id (the unsigned viewer, or one
  # whose state step 1 could not show): `clasp push` changes HEAD at once,
  # the deployment only at `deploy -i`, and whether Google renders a script
  # project's own source through DriveApp is unverified. So such a copy is
  # first updated to the signed viewer WITHOUT keys -- it then refuses
  # everything -- and only then are the keys pushed.
  if [ "$keys" = 1 ] && [ "$live_safe" = 0 ] && [ -n "$KEEP_DEP" ]; then
    say "   the kept deployment does not refuse anonymous requests yet: updating it to the signed"
    say "   viewer without keys first, so no key is ever in HEAD while it serves unsigned code"
    push_head || { say "   push failed (Apps Script API off for $acct? see step 1 above)"; need=1; return; }
    drop_stamps "$kind"
    deploy_head "$KEEP_DEP" || { need=1; return; }
  fi
  # 5c. the keys, rendered for this push only (render_keys_gs); a copy with
  # signing off gets none.
  if [ "$keys" = 1 ]; then
    if ! render_keys_gs "$dir" "$signkey" "$_ownkey"; then
      say "   could not write Keys.gs into $dir -- nothing more pushed"; need=1; return
    fi
    if [ "${RENDERED_OWNER:-0}" = 1 ]; then
      say "   keys: both rendered into this push (Keys.gs, removed after it)"
    else
      say "   keys: the signing key rendered into this push; $_ownkey is not a key in secrets,"
      say "   so picker tokens will be refused (drive-viewer-keys --$kind generate or rotate owner)"
    fi
  fi
  if ! push_head; then
    say "   push failed (Apps Script API off for $acct? see step 1 above)"
    [ "$keys" = 1 ] && scrub_head
    need=1; return
  fi
  local ndeps
  drop_stamps "$kind"
  if ! deploy_head "$KEEP_DEP"; then
    [ "$keys" = 1 ] && scrub_head
    need=1; return
  fi
  dep="$DEPLOYED"
  url="https://script.google.com/macros/s/$dep/exec"
  # Counted again after the deploy, not assumed from the retirement: this is
  # the number verify_signing and the owner-only stamp refuse on. A listing
  # that fails counts as "more than one", which records nothing.
  if ndeps="$(clasp "$user" "$dir" deployments 2>/dev/null)"; then
    ndeps="$(printf '%s\n' "$ndeps" | webapp_deployments | grep -c . || true)"
  else
    ndeps=99; say "   could not list the deployments after the deploy; nothing will be recorded"
  fi

  # 6. verify by effect: the index must actually render (or answer the
  # login-gate shape a signed-in-only deployment gives an anonymous curl --
  # url_answers's rc 2, treated as served here too)
  url_answers "$url"; uarc=$?
  if [ "$uarc" -eq 0 ] || [ "$uarc" -eq 2 ] || [ "$uarc" -eq 3 ]; then
    if [ "$uarc" -eq 2 ]; then
      say "   serves the index but is login-gated (curl gets 403 from script.google.com;"
      say "   a signed-in browser renders it) -- treating as served: $(short_url "$url")"
    elif [ "$uarc" -eq 3 ]; then
      say "   serves, and refuses an anonymous index (signed links on): $(short_url "$url")"
    else
      say "   index renders: $(short_url "$url")"
    fi
    # And record WHICH root this deployment walks (the PR #54 review). The
    # deployed ROOT_PATH lives in Google's copy of the script and cannot be
    # read back without the network, and `pending` is network-free by rule --
    # so the one place that knows writes it down. `pending` compares this
    # stamp with SC_ARTIFACTS_DIR and names the redeploy when they differ,
    # which is exactly the state a move of the artifacts folder leaves behind:
    # every existing ?path= link resolving through a viewer that walks a
    # folder the account no longer uses.
    mkdir -p "$STAMP_DIR" 2>/dev/null \
      && printf '%s\n' "$rel" > "$STAMP_DIR/$kind.root" 2>/dev/null || true
    # The access it deployed, beside it, for the same reason: html-sidecars
    # spreads this URL beyond the artifacts folder only when it says MYSELF.
    # It records what the probe MEASURED, not what the manifest asked for
    # (the PR review of 2026-09-27): an owner-only deployment answers an
    # anonymous curl with the login gate (rc 2), so rc 0 -- the index served
    # to nobody in particular -- disproves MYSELF whatever was pushed. And
    # only ONE deployment is updated in place above, so with several an older
    # /exec URL may still serve anonymously: MYSELF is not stamped then.
    # rc 3 is an anonymous request answered by the script itself, so it
    # disproves MYSELF just as rc 0 does.
    local stamped="$access"
    if [ "$access" = MYSELF ] && { [ "$uarc" -eq 0 ] || [ "$uarc" -eq 3 ]; }; then
      stamped=ANYONE_ANONYMOUS
      say "   WARNING: asked for owner-only (MYSELF), but an anonymous request was answered by"
      say "   the viewer -- recording ANYONE_ANONYMOUS. Check the"
      say "   deployment's access in the Apps Script editor (Deploy > Manage deployments)."
      need=1
    elif [ "$access" = MYSELF ] && [ "${ndeps:-0}" -gt 1 ]; then
      stamped=""
      say "   WARNING: this project has $ndeps web-app deployments and only $(short_id "$dep") was updated;"
      say "   the others may still serve anyone holding their URL, so owner-only is NOT recorded."
      if [ "$signed_mode" = true ]; then
        say "   The deploy retires them before it pushes, so one survived that: run --redeploy again."
      else
        say "   A copy with signing off retires nothing: archive the others in the editor (Deploy >"
        say "   Manage deployments), then --redeploy."
      fi
      need=1
    fi
    [ -z "$stamped" ] || printf '%s\n' "$stamped" > "$STAMP_DIR/$kind.access" 2>/dev/null || true
  else
    say "   WARNING: $(short_url "$url") did not serve the index (first deployments can need the"
    say "   one-time authorization in the Apps Script editor: Deploy > Test deployments,"
    say "   or VIEWER_ACCESS=ANYONE if the Workspace forbids anonymous web apps)"
    need=1
  fi

  # 6b. signed links, proved by effect (verify_signing) wherever an anonymous
  # request reaches the viewer at all; a login-gated one cannot be probed
  # from here and needs no signing to be private.
  if [ "$signed_mode" = true ] && { [ "$uarc" -eq 0 ] || [ "$uarc" -eq 3 ]; }; then
    verify_signing "$url" "$kind" "$art" "$signkey" "${ndeps:-1}"
  fi

  # 7. store it
  if [ -n "$SECRETS_EDIT" ] && bash "$SECRETS_EDIT" --set "DRIVE_VIEWER_URL_$KIND=$url" >/dev/null; then
    say "   stored as DRIVE_VIEWER_URL_$KIND in secrets.env.age -- commit it so the other Mac gets it"
  else
    say "   WARNING: could not store the URL -- add it by hand: secrets-edit -> DRIVE_VIEWER_URL_$KIND=$url"
    # The stamps vouch for the URL the probe tested; with another one still
    # stored, html-sidecars would spread a URL nobody probed.
    rm -f "$STAMP_DIR/$kind.signing" "$STAMP_DIR/$kind.access" 2>/dev/null || true
    need=1
  fi
}

for t in $TARGETS; do deploy_one "$t"; done
say ""
[ "$need" -eq 0 ] || exit 1
exit 0
