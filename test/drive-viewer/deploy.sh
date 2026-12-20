#!/usr/bin/env bash
# drive-viewer-deploy end to end, offline: a scratch HOME, paths.env,
# secrets.env.age and age identity, and stubs standing in for npx (so clasp)
# and curl through the script's own seams, DRIVE_VIEWER_NPX and
# DRIVE_VIEWER_CURL -- the script puts the real tools first on PATH, so a
# stub on PATH alone would not be reached. Nothing here can reach Google,
# the real secrets or the real ~/.cache.
#
# The stub clasp keeps a scratch project: a deployments list, a login state,
# the argv of every call (and the environment it was started with), and at
# each push a copy of the Keys.gs it found, with its mode. The stub curl is a
# signed viewer: it serves a signed link only when the signature was made
# with the key in the LAST PUSHED Keys.gs, so a verified signing stamp here
# proves the key travelled through the push and nowhere else.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$W/scripts/drive-viewer-deploy.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $(printf '%s' "$2" | tr '\n' '|' | cut -c1-600))" ;; esac; }
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
command -v age >/dev/null 2>&1 && command -v age-keygen >/dev/null 2>&1 || { printf '  SKIP  age is not on PATH\n'; exit 77; }

# Obvious fakes, of the accepted shape.
SIGNKEY="FAKEsigningKEYforTESTSonly0123456789abcdefgh"
OWNKEY="FAKEownerKEYforTESTSonly0123456789xyz"
ACCT="owner@example.com"

export TMPDIR="$T/tmp"; mkdir -p "$TMPDIR"
export HOME="$T/home"; mkdir -p "$HOME"
MD="$T/drive/GoogleDrive-$ACCT/My Drive"
ART="$MD/[01] Personal/[09] Artifacts & Reports"
mkdir -p "$ART"
printf '<html></html>\n' > "$ART/Report (2026-09-27).html"
/usr/bin/xattr -w 'com.google.drivefs.item-id#S' 1PROBEaaaaaaaaaaaaaaaaaaaaaaaaaaa "$ART/Report (2026-09-27).html"
printf '{"doc_id":"1SCRIPTidAAAAAAAAAAAAAAA"}\n' > "$MD/Drive HTML Viewer.gscript"
WACCT="someone@work.example"
WMD="$T/drive/GoogleDrive-$WACCT/My Drive"
mkdir -p "$WMD/[01] Work/[04] Artifacts & Reports"
printf '{"doc_id":"1WORKSCRIPTidAAAAAAAAAA"}\n' > "$WMD/Drive HTML Viewer.gscript"
WSTAGE="$HOME/.cache/system-config/drive-viewer/work"
export SC_PATHS_ENV="$T/paths.env"
cat > "$SC_PATHS_ENV" <<EOF
SC_DRIVE_ACCOUNT="$ACCT"
SC_MY_DRIVE="$MD"
SC_PERSONAL_ACCOUNT="$ACCT"
SC_PERSONAL_MY_DRIVE="$MD"
SC_PERSONAL_ARTIFACTS_DIR="$ART"
SC_WORK_ACCOUNT="$WACCT"
SC_WORK_MY_DRIVE="$WMD"
SC_WORK_ARTIFACTS_DIR="$WMD/[01] Work/[04] Artifacts & Reports"
EOF
export AGE_KEY_FILE="$T/identity.txt"
export SECRETS_ENC="$T/repo/secrets.env.age"
mkdir -p "$T/repo"
age-keygen -o "$AGE_KEY_FILE" >/dev/null 2>&1
secrets() {   # secrets <line>... -> a fresh secrets.env.age holding exactly these
  printf '%s\n' "$@" | age --encrypt --recipient "$(age-keygen -y "$AGE_KEY_FILE")" -o "$SECRETS_ENC"
}
export DRIVE_VIEWER_STAMP_DIR="$T/stamp"
# verify_signing retries a miss while a deployment propagates; no real waits here.
export DRIVE_VIEWER_VERIFY_WAIT=0
STAGE="$HOME/.cache/system-config/drive-viewer/personal"

# ── the stub clasp (npx) ─────────────────────────────────────────────────────
export STUB="$T/stub"; mkdir -p "$STUB"
cat > "$T/npx" <<'NPXEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB/argv.log"
env >> "$STUB/env.log"
args=("$@"); i=0; project=""; json=0; user=""
while [ $i -lt ${#args[@]} ]; do
  case "${args[$i]}" in
    --yes|@google/clasp@*) i=$((i+1)) ;;
    --user) user="${args[$((i+1))]}"; i=$((i+2)) ;;
    --project) project="${args[$((i+1))]}"; i=$((i+2)) ;;
    --json) json=1; i=$((i+1)) ;;
    *) break ;;
  esac
done
cmd="${args[$i]:-}"; i=$((i+1)); rest=("${args[@]:$i}")
# One project per kind, told apart by the directory --project names.
P="$STUB/$(basename "${project:-none}")"; mkdir -p "$P"; touch "$P/deps"
# clasp 3.4.1 validates --project before every command, login included.
if [ -n "$project" ] && [ ! -e "$project" ]; then
  echo "Invalid --project path: $project. File or directory does not exist."; exit 1
fi
case "$cmd" in
  show-authorized-user)
    if [ -n "${STUB_AUTH_RAW:-}" ]; then printf '%s\n' "$STUB_AUTH_RAW"; exit "${STUB_AUTH_RC:-0}"; fi
    L="$STUB/logged_in"; [ -f "$STUB/logged_in.$user" ] && L="$STUB/logged_in.$user"
    if [ -f "$L" ]; then
      [ "$json" = 1 ] && printf '{\n  "loggedIn": true,\n  "email": "%s",\n  "clientId": "x"\n}\n' "$(cat "$L")" \
                      || printf 'You are logged in as %s.\n' "$(cat "$L")"
    else
      [ "$json" = 1 ] && printf '{\n  "loggedIn": false\n}\n' || echo "Not logged in."
    fi ;;
  login) printf '%s' "${STUB_LOGIN_AS:-owner@example.com}" > "$STUB/logged_in"; echo "Logged in" ;;
  push)
    rm -f "$STUB/open-index"
    if [ -f "$PWD/Keys.gs" ]; then echo "$(basename "$PWD") keys" >> "$STUB/pushes.log"; else echo "$(basename "$PWD") none" >> "$STUB/pushes.log"; fi
    if [ -f "$PWD/Keys.gs" ]; then
      cp "$PWD/Keys.gs" "$STUB/pushed-Keys.gs"
      /usr/bin/stat -f '%Lp' "$PWD/Keys.gs" > "$STUB/pushed-Keys.mode"
    else
      rm -f "$STUB/pushed-Keys.gs" "$STUB/pushed-Keys.mode"; : > "$STUB/pushed-none"
    fi
    if [ -n "${STUB_KILL_ON_PUSH:-}" ]; then kill -TERM "$(cat "$STUB_KILL_ON_PUSH")"; sleep 1; fi
    echo "Pushed"; exit "${STUB_PUSH_RC:-0}" ;;
  deployments)
    [ "${STUB_LIST_RC:-0}" = 0 ] || exit "$STUB_LIST_RC"
    n=$(( $(grep -c . "$P/deps" 2>/dev/null || true) + 1 ))
    echo "Found $n deployments."
    echo "- AKfycHEADheadHEADhead @HEAD "
    # clasp 3.4.1 prints "- <id> @<v> " (a trailing space) when there is no description.
    while read -r id v d; do [ -n "$id" ] || continue; if [ "$d" = nodesc ]; then echo "- $id @$v "; else echo "- $id @$v - Drive HTML Viewer"; fi; done < "$P/deps" ;;
  deploy)
    echo "deploy ${rest[*]}" >> "$STUB/pushes.log"
    [ "${STUB_DEPLOY_RC:-0}" = 0 ] || { echo "deploy error"; exit "$STUB_DEPLOY_RC"; }
    if [ "${rest[0]:-}" = -i ]; then echo "Deployed ${rest[1]} @9"
    else id="AKfycNEWnewNEWnew"; echo "$id 1" >> "$P/deps"; echo "Deployed $id @1"; fi ;;
  undeploy)
    id="${rest[0]:-}"
    [ -n "$id" ] || { echo "undeploy with no id"; exit 3; }
    if grep -qxF "$id" "$STUB/undeploy-fails" 2>/dev/null; then echo "failed"; exit 1; fi
    grep -v "^$id " "$P/deps" > "$P/deps.new"; mv "$P/deps.new" "$P/deps"
    echo "Deleted deployment $id" ;;
  create) printf '{"scriptId":"1CREATED"}\n' > "$PWD/.clasp.json" ;;
  *) echo "stub: unexpected clasp command '$cmd'"; exit 9 ;;
esac
exit 0
NPXEOF
chmod +x "$T/npx"
export DRIVE_VIEWER_NPX="$T/npx"

# ── the stub curl: a signed viewer keyed by the last pushed Keys.gs ──────────
cat > "$T/curl" <<CURLEOF
#!/usr/bin/env bash
out="" hdr="" url=""
while [ \$# -gt 0 ]; do case "\$1" in -o) out="\$2"; shift 2 ;; -D) hdr="\$2"; shift 2 ;; -w|--max-time) shift 2 ;; -*) shift ;; *) url="\$1"; shift ;; esac; done
printf '%s\n' "\$url" >> "\$STUB/curl.log"
[ -n "\$hdr" ] && printf 'HTTP/1.1 200 OK\r\n' > "\$hdr"
if [ -f "\$STUB/gated-index" ] && [ "\${url#*exec}" = "" ]; then printf 'denied' > "\$out"; printf 403; exit 0; fi
if [ -f "\$STUB/open-index" ] && [ "\${url#*exec}" = "" ]; then printf '<title>Artifacts</title>index' > "\$out"; printf 200; exit 0; fi
key="\$(sed -nE 's/.*"DRIVE_VIEWER_SIGNING_KEY": "([^"]+)".*/\1/p' "\$STUB/pushed-Keys.gs" 2>/dev/null)"
case "\$url" in
  *"?id="*"&s="*)
    # STUB_STALE_PROBES=N: the first N signed requests meet the previous
    # version, as a deployment still propagating across Google's frontends.
    if [ -n "\${STUB_STALE_PROBES:-}" ]; then
      n="\$(cat "\$STUB/stale.count" 2>/dev/null || echo 0)"
      if [ "\$n" -lt "\$STUB_STALE_PROBES" ]; then echo "\$((n + 1))" > "\$STUB/stale.count"; printf '<div id="dv-nf">Not found</div>' > "\$out"; printf 200; exit 0; fi
    fi
    if [ -n "\$key" ]; then
      . "$W/scripts/lib/viewer-sign.sh"
      id="\${url#*?id=}"; id="\${id%%&*}"
      if [ "\${url##*&s=}" = "\$(viewer_sig "\$key" "\$id")" ]; then printf '<title>Report</title>page' > "\$out"; printf 200; exit 0; fi
    fi ;;
esac
printf '<div id="dv-nf">Not found</div>' > "\$out"; printf 200
CURLEOF
chmod +x "$T/curl"
export DRIVE_VIEWER_CURL="$T/curl"

reset_stub() {   # reset_stub <deps lines...>: a fresh personal project state, logged in
  rm -rf "$STUB"; mkdir -p "$STUB/personal" "$STUB/work"; : > "$STUB/argv.log"; : > "$STUB/pushes.log"
  : > "$STUB/personal/deps"; : > "$STUB/work/deps"
  printf '%s' "$ACCT" > "$STUB/logged_in"; printf '%s' "$WACCT" > "$STUB/logged_in.viewer-work"
  local l; for l in "$@"; do printf '%s\n' "$l" >> "$STUB/personal/deps"; done
  rm -rf "$DRIVE_VIEWER_STAMP_DIR"
}
deploy() { bash "$S" "$@" 2>&1; }
undeployed() { sed -nE 's/.* undeploy (AKfyc[A-Za-z0-9_-]+).*/\1/p' "$STUB/argv.log" | sort | tr '\n' ' '; }
pushes() { grep -c ' push -f' "$STUB/argv.log" || true; }
sstamp() { cat "$DRIVE_VIEWER_STAMP_DIR/personal.signing" 2>/dev/null || printf none; }

echo "================ login: before a project exists, and only on a positive answer ================"
secrets "DRIVE_VIEWER_SIGNING_KEY=$SIGNKEY" "DRIVE_VIEWER_OWNER_KEY=$OWNKEY"
reset_stub; rm -f "$STUB/logged_in"; rm -rf "$HOME/.cache"
out="$(deploy --login --personal)"; rc=$?
is "--login with no .clasp.json exits 0" "$rc" 0
has "... it opened the browser (clasp login ran)" "$(cat "$STUB/argv.log")" " login"
grep -q '\.clasp\.json' "$STUB/argv.log" && bad "... a call named a .clasp.json path (clasp rejects a missing one)" || ok "... no call named the missing .clasp.json"
[ "$(grep -c -- "--project $STAGE " "$STUB/argv.log")" = "$(grep -c . "$STUB/argv.log")" ] && ok "... every call names the staging directory, so clasp never searches the parents for a .clasp.json" || bad "a call ran without --project <staging dir>"
has "... and it confirmed the login afterwards" "$out" "clasp logged in"
[ -f "$STAGE/.clasp.json" ] && bad "... --login wrote a project file" || ok "... and wrote no project file"

# A rebuilt Mac: the URL arrived with the repo's secrets and answers, while
# clasp on this Mac was never signed in (measured 2026-09-27 on the personal Mac).
secrets "DRIVE_VIEWER_URL_PERSONAL=https://script.google.com/macros/s/AKfycKEEPkeepKEEPkeep/exec" \
        "DRIVE_VIEWER_SIGNING_KEY=$SIGNKEY" "DRIVE_VIEWER_OWNER_KEY=$OWNKEY"
reset_stub; rm -f "$STUB/logged_in"; rm -rf "$HOME/.cache"; : > "$STUB/open-index"
out="$(deploy --login --personal)"; rc=$?
is "--login with a stored URL that answers exits 0" "$rc" 0
has "... it saw the URL answer" "$out" "stored URL answers"
has "... and still ran clasp login" "$(cat "$STUB/argv.log")" " login"
has "... and confirmed the login afterwards" "$out" "clasp logged in"
[ -s "$STUB/pushes.log" ] && bad "... --login pushed" || ok "... and pushed nothing"
# The same Mac once signed in: --login must not open the browser again.
reset_stub; : > "$STUB/open-index"
out="$(deploy --login --personal)"; rc=$?
is "--login when clasp is already signed in exits 0" "$rc" 0
grep -q -E '(^| )login( |$)' "$STUB/argv.log" && bad "... it opened the browser anyway" || ok "... and never opened the browser"
[ -s "$STUB/pushes.log" ] && bad "... --login pushed" || ok "... and pushed nothing"
secrets "DRIVE_VIEWER_SIGNING_KEY=$SIGNKEY" "DRIVE_VIEWER_OWNER_KEY=$OWNKEY"

reset_stub; rm -rf "$HOME/.cache"
out="$(STUB_AUTH_RAW="Invalid --project path: /x/.clasp.json. File or directory does not exist." STUB_AUTH_RC=1 deploy --personal --redeploy)"; rc=$?
has "an error from show-authorized-user is NOT logged in" "$out" "clasp is not logged in"
is "... the run fails" "$rc" 1
is "... and nothing was pushed" "$(pushes)" 0
out="$(STUB_AUTH_RAW="Invalid --project path: x" STUB_AUTH_RC=0 deploy --personal --redeploy)"
has "an error text with a zero exit is not logged in either" "$out" "clasp is not logged in"
out="$(STUB_AUTH_RAW='{ "loggedIn": true }' deploy --personal --redeploy)"
has "logged in with no account named is not logged in" "$out" "clasp is not logged in"
reset_stub; printf 'someone@else.example' > "$STUB/logged_in"
out="$(deploy --personal --redeploy)"
has "logged in as another account is named" "$out" "signed in as someone@else.example, not $ACCT"
is "... and nothing is pushed to it" "$(pushes)" 0
reset_stub; printf 'someone@else.example' > "$STUB/logged_in"
out="$(STUB_LOGIN_AS=someone@else.example deploy --login --personal)"; rc=$?
has "a --login that picks the wrong account is refused" "$out" "did not leave clasp signed in as $ACCT"
is "... exit 1" "$rc" 1

echo "================ redeploy: keys rendered for the push, extras retired ================"
secrets "DRIVE_VIEWER_SIGNING_KEY=$SIGNKEY" "DRIVE_VIEWER_OWNER_KEY=$OWNKEY" \
        "DRIVE_VIEWER_URL_PERSONAL=https://script.google.com/macros/s/AKfycKEEPkeepKEEPkeep/exec"
reset_stub "AKfycOLDoneOLDoneOLD 2" "AKfycKEEPkeepKEEPkeep 5" "AKfycOLDtwoOLDtwoOLD 1"
out="$(deploy --personal --redeploy)"; rc=$?
printf '%s\n' "$out" | sed 's/^/    | /'
is "the redeploy exits 0" "$rc" 0
is "exactly the two non-stored deployments were undeployed" "$(undeployed)" "AKfycOLDoneOLDoneOLD AKfycOLDtwoOLDtwoOLD "
grep -q 'undeploy AKfycKEEP\|undeploy AKfycHEAD' "$STUB/argv.log" && bad "... the stored or the HEAD deployment was undeployed" || ok "... never the stored one, never @HEAD"
first_undeploy="$(grep -n ' undeploy ' "$STUB/argv.log" | head -1 | cut -d: -f1)"; first_push="$(grep -n ' push -f' "$STUB/argv.log" | head -1 | cut -d: -f1)"
[ -n "$first_undeploy" ] && [ -n "$first_push" ] && [ "$first_undeploy" -lt "$first_push" ] && ok "... and before the push, so no old copy is live beside a head with keys" || bad "undeploy did not precede the push"
has "the stored deployment was updated in place" "$(cat "$STUB/argv.log")" "deploy -i AKfycKEEPkeepKEEPkeep"
is "Keys.gs was in the push" "$([ -f "$STUB/pushed-Keys.gs" ] && echo yes)" yes
is "... mode 0600" "$(cat "$STUB/pushed-Keys.mode" 2>/dev/null)" 600
has "... holding the signing key under the viewer's name" "$(cat "$STUB/pushed-Keys.gs")" "\"DRIVE_VIEWER_SIGNING_KEY\": \"$SIGNKEY\""
has "... and the owner key" "$(cat "$STUB/pushed-Keys.gs")" "\"DRIVE_VIEWER_OWNER_KEY\": \"$OWNKEY\""
[ -e "$STAGE/Keys.gs" ] && bad "Keys.gs is still in the staging directory" || ok "Keys.gs is gone from the staging directory after the push"
if command -v node >/dev/null 2>&1; then
  is "the rendered Keys.gs, loaded by the viewer in either order, beats stale properties and adds no function" \
     "$(EXPECT_SIGNING="$SIGNKEY" EXPECT_OWNER="$OWNKEY" node "$W/test/drive-viewer/viewer-gs.mjs" --keys-gs "$STUB/pushed-Keys.gs")" "1 1 0"
  cp "$STUB/pushed-Keys.gs" "$STUB/keys-check.js"
  node --check "$STUB/keys-check.js" 2>/dev/null && ok "... and is valid JavaScript" || bad "the rendered Keys.gs does not parse"
  rm -f "$STUB/keys-check.js"
fi
is "signing recorded: the probe's signed link was served with the pushed key" "$(sstamp)" v1
has "the retired deployments are named by their ends only" "$out" "retired an older deployment: AKfycOLDon...eOLD"
case "$out" in *AKfycOLDoneOLDoneOLD*) bad "a retired deployment's full id was printed" ;; *) ok "... never in full" ;; esac
case "$(cat "$STUB/argv.log")" in *"$SIGNKEY"*|*"$OWNKEY"*) bad "a key reached clasp's argv" ;; *) ok "no key in any clasp argv" ;; esac
case "$(cat "$STUB/env.log")" in *"$SIGNKEY"*|*"$OWNKEY"*) bad "a key reached clasp's environment" ;; *) ok "no key in clasp's environment" ;; esac
case "$out" in *"$SIGNKEY"*|*"$OWNKEY"*) bad "the deploy printed a key" ;; *) ok "the deploy printed no key" ;; esac
leak="$(grep -rlF -e "$SIGNKEY" -e "$OWNKEY" "$T" 2>/dev/null | grep -vF "$STUB/pushed-Keys.gs" || true)"
is "no file under the scratch root holds a key, logs and temp files included (the stub's copy aside)" "$leak" ""

echo "================ verification while the deployment propagates ================"
reset_stub "AKfycKEEPkeepKEEPkeep 5"
out="$(STUB_STALE_PROBES=2 deploy --personal --redeploy)"; rc=$?
is "two stale answers, then the new version: exit 0" "$rc" 0
is "... signing recorded" "$(sstamp)" v1
has "... and it said it was waiting" "$out" "may still be propagating"
reset_stub "AKfycKEEPkeepKEEPkeep 5"
out="$(STUB_STALE_PROBES=99 DRIVE_VIEWER_VERIFY_TRIES=3 deploy --personal --redeploy)"; rc=$?
is "a signed link that never serves: exit 1 once the tries run out" "$rc" 1
is "... nothing recorded" "$(sstamp)" none
has "... and the refusal is named" "$out" "the signed link was refused"

echo "================ a failing push, and a run killed during it ================"
reset_stub "AKfycKEEPkeepKEEPkeep 5"
out="$(STUB_PUSH_RC=1 deploy --personal --redeploy)"; rc=$?
is "a failing push: exit 1" "$rc" 1
is "... Keys.gs was in the failed push, and a push without it followed (HEAD scrubbed)" "$(tr '\n' '|' < "$STUB/pushes.log")" "personal keys|personal none|"
[ -e "$STAGE/Keys.gs" ] && bad "... and survived the failed push" || ok "... and is gone after it"
is "... nothing recorded" "$(sstamp)" none
reset_stub "AKfycKEEPkeepKEEPkeep 5"
out="$(STUB_DEPLOY_RC=1 deploy --personal --redeploy)"; rc=$?
is "a deploy that fails after the keyed push: exit 1, and HEAD pushed again without keys" "$rc:$(tr '\n' '|' < "$STUB/pushes.log")" "1:personal keys|deploy -i AKfycKEEPkeepKEEPkeep -d Drive HTML Viewer $(date +%F)|personal none|"
has "... and it says so" "$out" "HEAD holds no keys"

echo "================ an unsigned live copy is replaced before the keys go in ================"
reset_stub "AKfycKEEPkeepKEEPkeep 5"; : > "$STUB/open-index"
out="$(deploy --personal --redeploy)"; rc=$?
is "the live copy serves an anonymous index: exit 0" "$rc" 0
is "... keyless push, deploy, then the keyed push and deploy" "$(sed -E 's/ -d .*//' "$STUB/pushes.log" | tr '\n' '|')" "personal none|deploy -i AKfycKEEPkeepKEEPkeep|personal keys|deploy -i AKfycKEEPkeepKEEPkeep|"
has "... and it says why" "$out" "without keys first"
is "... signing recorded" "$(sstamp)" v1
reset_stub "AKfycKEEPkeepKEEPkeep 5"; : > "$STUB/open-index"
out="$(STUB_DEPLOY_RC=1 deploy --personal --redeploy)"; rc=$?
is "... and when that first deploy fails, no keyed push happens at all" "$rc:$(grep -c keys "$STUB/pushes.log")" "1:0"
is "a login-gated live copy (403, which the unsigned viewer at DOMAIN or ANYONE access also gives) is treated as unsafe: keyless first" "$(reset_stub "AKfycKEEPkeepKEEPkeep 5"; : > "$STUB/gated-index"; deploy --personal --redeploy >/dev/null; sed -E 's/ -d .*//' "$STUB/pushes.log" | tr '\n' '|')" "personal none|deploy -i AKfycKEEPkeepKEEPkeep|personal keys|deploy -i AKfycKEEPkeepKEEPkeep|"
reset_stub "AKfycKEEPkeepKEEPkeep 5"; : > "$STUB/open-index"
out="$(STUB_PUSH_RC=1 deploy --personal --redeploy)"; rc=$?
is "... and when the keyless push fails, nothing keyed is pushed and nothing deployed" "$rc:$(tr '\n' '|' < "$STUB/pushes.log")" "1:personal none|"
reset_stub "AKfycKEEPkeepKEEPkeep 5"
mkdir -p "$DRIVE_VIEWER_STAMP_DIR"; printf 'v1\n' > "$DRIVE_VIEWER_STAMP_DIR/personal.signing"
STUB_PUSH_RC=1 deploy --personal --redeploy >/dev/null
is "a failed push leaves the live deployment's signing stamp alone (only a deploy changes it)" "$(sstamp)" v1
reset_stub "AKfycKEEPkeepKEEPkeep 5"
mkdir -p "$DRIVE_VIEWER_STAMP_DIR"; printf 'v1\n' > "$DRIVE_VIEWER_STAMP_DIR/personal.signing"
STUB_DEPLOY_RC=1 deploy --personal --redeploy >/dev/null
is "... while a failed deploy removes it (the live copy may have changed)" "$(sstamp)" none
reset_stub "AKfycKEEPkeepKEEPkeep 5"
out="$(deploy --personal --redeploy)"
is "a live copy already refusing anonymous requests: one keyed push, one deploy" "$(sed -E 's/ -d .*//' "$STUB/pushes.log" | tr '\n' '|')" "personal keys|deploy -i AKfycKEEPkeepKEEPkeep|"
# The stub's push sends TERM to the deploy's own pid (the subshell execs it).
reset_stub "AKfycKEEPkeepKEEPkeep 5"
( STUB_KILL_ON_PUSH="$T/deploy.pid" exec bash "$S" --personal --redeploy > "$T/killed.out" 2>&1 ) &
echo $! > "$T/deploy.pid"
wait "$(cat "$T/deploy.pid")"; krc=$?
is "a run killed (TERM) during the push exits 143" "$krc" 143
is "... Keys.gs was there during the push" "$([ -f "$STUB/pushed-Keys.gs" ] && echo yes)" yes
[ -e "$STAGE/Keys.gs" ] && bad "... and the EXIT trap left it behind" || ok "... and the EXIT trap removed it"

echo "================ which deployment stays: refusals retire nothing ================"
secrets "DRIVE_VIEWER_SIGNING_KEY=$SIGNKEY" "DRIVE_VIEWER_OWNER_KEY=$OWNKEY" \
        "DRIVE_VIEWER_URL_PERSONAL=https://script.google.com/macros/s/AKfycGONEgoneGONEgone/exec"
reset_stub "AKfycAAAAaaaaAAAAaaaa 3" "AKfycBBBBbbbbBBBBbbbb 2"
out="$(deploy --personal --redeploy)"; rc=$?
is "the stored id is not listed: exit 1" "$rc" 1
reset_stub "AKfycAAAAaaaaAAAAaaaa 3" "AKfycBBBBbbbbBBBBbbbb 2"
mkdir -p "$DRIVE_VIEWER_STAMP_DIR"; printf 'v1\n' > "$DRIVE_VIEWER_STAMP_DIR/personal.signing"; printf 'ANYONE_ANONYMOUS\n' > "$DRIVE_VIEWER_STAMP_DIR/personal.access"
deploy --personal --redeploy >/dev/null
is "... and a refusal leaves the stamps of the live deployment alone (pending must not call it unsigned)" "$(sstamp):$(cat "$DRIVE_VIEWER_STAMP_DIR/personal.access" 2>/dev/null)" "v1:ANYONE_ANONYMOUS"
is "... nothing undeployed" "$(undeployed)" ""
is "... nothing pushed" "$(pushes)" 0
has "... and the next step is named" "$out" "secrets-edit --set DRIVE_VIEWER_URL_PERSONAL="
[ -e "$STAGE/Keys.gs" ] || [ -f "$STUB/pushed-Keys.gs" ] && bad "... Keys.gs was written anyway" || ok "... and no Keys.gs was written"
reset_stub
out="$(deploy --personal --redeploy)"; rc=$?
is "the stored id and no deployments at all: exit 1, nothing created" "$rc:$(grep -c ' deploy -d' "$STUB/argv.log" || true)" "1:0"
has "... and it says how to start fresh" "$out" "secrets-edit --set DRIVE_VIEWER_URL_PERSONAL="
secrets "DRIVE_VIEWER_SIGNING_KEY=$SIGNKEY" "DRIVE_VIEWER_OWNER_KEY=$OWNKEY" \
        "DRIVE_VIEWER_URL_PERSONAL=https://script.google.com/macros/s/AKfycKEEPkeepKEEPkeep/exec"
reset_stub "AKfycKEEPkeepKEEPkeep 5 nodesc" "AKfycOLDoneOLDoneOLD 2 nodesc"
out="$(deploy --personal --redeploy)"; rc=$?
is "clasp's no-description line ('- <id> @<v> '): parsed, the extra retired" "$rc:$(undeployed)" "0:AKfycOLDoneOLDoneOLD "
secrets "DRIVE_VIEWER_SIGNING_KEY=$SIGNKEY" "DRIVE_VIEWER_OWNER_KEY=$OWNKEY"
reset_stub "AKfycAAAAaaaaAAAAaaaa 3" "AKfycBBBBbbbbBBBBbbbb 2"
out="$(deploy --personal --redeploy)"; rc=$?
is "no stored URL and two deployments: exit 1, nothing undeployed or pushed" "$rc:$(undeployed):$(pushes)" "1::0"
has "... it says which one cannot be guessed" "$out" "no DRIVE_VIEWER_URL_PERSONAL says"
reset_stub "AKfycAAAAaaaaAAAAaaaa 3"
out="$(deploy --personal --redeploy)"; rc=$?
has "no stored URL and one deployment: that one is updated in place" "$(cat "$STUB/argv.log")" "deploy -i AKfycAAAAaaaaAAAAaaaa"
is "... nothing undeployed" "$(undeployed)" ""
secrets "DRIVE_VIEWER_SIGNING_KEY=$SIGNKEY" "DRIVE_VIEWER_OWNER_KEY=$OWNKEY"
reset_stub
out="$(deploy --personal --redeploy)"; rc=$?
has "no stored URL and no deployment: one is created" "$(cat "$STUB/argv.log")" " deploy -d "
is "... and signing is recorded for it" "$(sstamp)" v1
secrets "DRIVE_VIEWER_SIGNING_KEY=$SIGNKEY" "DRIVE_VIEWER_OWNER_KEY=$OWNKEY" \
        "DRIVE_VIEWER_URL_PERSONAL=https://script.google.com/macros/s/AKfycKEEPkeepKEEPkeep/exec"
reset_stub "AKfycKEEPkeepKEEPkeep 5" "AKfycSTUCKstuckSTUCK 4"
printf 'AKfycSTUCKstuckSTUCK\n' > "$STUB/undeploy-fails"
out="$(deploy --personal --redeploy)"; rc=$?
is "an undeploy that fails: exit 1, nothing pushed" "$rc:$(pushes)" "1:0"
has "... and it says to run it again" "$out" "remain where one should"
reset_stub "AKfycKEEPkeepKEEPkeep 5"
out="$(STUB_LIST_RC=1 deploy --personal --redeploy)"; rc=$?
is "a listing that fails: exit 1, nothing undeployed or pushed" "$rc:$(undeployed):$(pushes)" "1::0"

echo "================ no key, and a cloud staging directory ================"
secrets "DRIVE_VIEWER_URL_PERSONAL=https://script.google.com/macros/s/AKfycKEEPkeepKEEPkeep/exec"
reset_stub "AKfycKEEPkeepKEEPkeep 5" "AKfycOLDoneOLDoneOLD 2"
out="$(deploy --personal --redeploy)"; rc=$?
is "no signing key in secrets: refused, nothing undeployed or pushed" "$rc:$(undeployed):$(pushes)" "1::0"
has "... naming generate and redeploy, not a paste" "$out" "drive-viewer-keys --personal generate, then drive-viewer-deploy --personal --redeploy"
secrets "DRIVE_VIEWER_SIGNING_KEY=$SIGNKEY" \
        "DRIVE_VIEWER_URL_PERSONAL=https://script.google.com/macros/s/AKfycKEEPkeepKEEPkeep/exec"
reset_stub "AKfycKEEPkeepKEEPkeep 5"
out="$(deploy --personal --redeploy)"; rc=$?
is "the signing key alone: pushed and recorded" "$rc:$(sstamp)" "0:v1"
case "$(cat "$STUB/pushed-Keys.gs")" in *DRIVE_VIEWER_OWNER_KEY*) bad "... an absent owner key was rendered" ;; *) ok "... Keys.gs names no owner key" ;; esac
has "... and says the picker's tokens will be refused" "$out" "picker"
mkdir -p "$T/cloud/Library/CloudStorage/GoogleDrive-x/home"
reset_stub "AKfycKEEPkeepKEEPkeep 5"
out="$(HOME="$T/cloud/Library/CloudStorage/GoogleDrive-x/home" deploy --personal --redeploy)"; rc=$?
is "a staging directory inside a cloud folder: refused, nothing pushed" "$rc:$(pushes)" "1:0"
has "... and said why" "$out" "not a local folder"

echo "================ the unsigned work copy, a leftover Keys.gs, and --all ================"
secrets "DRIVE_VIEWER_SIGNING_KEY=$SIGNKEY" "DRIVE_VIEWER_OWNER_KEY=$OWNKEY" \
        "DRIVE_VIEWER_URL_PERSONAL=https://script.google.com/macros/s/AKfycKEEPkeepKEEPkeep/exec" \
        "DRIVE_VIEWER_URL_WORK=https://script.google.com/a/macros/work.example/s/AKfycWORKtwoWORKtwo/exec"
reset_stub
printf 'AKfycWORKoneWORKone 2\nAKfycWORKtwoWORKtwo 1\n' > "$STUB/work/deps"
mkdir -p "$WSTAGE"; printf 'var RENDERED_KEYS_ = {"DRIVE_VIEWER_SIGNING_KEY": "%s"};\n' "$SIGNKEY" > "$WSTAGE/Keys.gs"
out="$(deploy --work --redeploy)"; rc=$?
is "the work copy (no work key): exit 0" "$rc" 0
has "... pushed with signing off" "$out" "signed links: off"
is "... retiring nothing, though two deployments are listed" "$(undeployed)" ""
has "... the stored one updated in place" "$(cat "$STUB/argv.log")" "deploy -i AKfycWORKtwoWORKtwo"
is "... and its push carried no Keys.gs, the one a killed run left included" "$(grep -v '^deploy' "$STUB/pushes.log" | tr '\n' '|')" "work none|"
[ -e "$WSTAGE/Keys.gs" ] && bad "... the leftover Keys.gs is still there" || ok "... and the leftover Keys.gs is gone"
reset_stub "AKfycKEEPkeepKEEPkeep 5"
printf 'var RENDERED_KEYS_ = {};\n' > "$STAGE/Keys.gs"
deploy --personal --check >/dev/null
[ -e "$STAGE/Keys.gs" ] && bad "--check left a leftover Keys.gs" || ok "--check removes a leftover Keys.gs too"
reset_stub "AKfycKEEPkeepKEEPkeep 5" "AKfycOLDoneOLDoneOLD 2"
printf 'AKfycWORKoneWORKone 2\nAKfycWORKtwoWORKtwo 1\n' > "$STUB/work/deps"
out="$(deploy --all --redeploy)"; rc=$?
is "--all: exit 0" "$rc" 0
is "... keys only in the personal push" "$(grep -v '^deploy' "$STUB/pushes.log" | sort | tr '\n' '|')" "personal keys|work none|"
is "... only the personal extra retired" "$(undeployed)" "AKfycOLDoneOLDoneOLD "
if [ -e "$STAGE/Keys.gs" ] || [ -e "$WSTAGE/Keys.gs" ]; then bad "... a Keys.gs survived --all"; else ok "... and no Keys.gs survives either target"; fi
case "$out" in *AKfycKEEPkeepKEEPkeep*|*AKfycWORKtwoWORKtwo*) bad "... a live deployment id was printed in full" ;; *) ok "... and no live deployment id is printed in full" ;; esac

echo "================ a Mac without the personal Drive (mounted only where declared) ================"
# The owner's decision of 2026-10-07: the personal Drive mounts on the personal Mac
# only. A work-shaped paths.env whose personal My Drive does not exist.
cat > "$T/paths-work.env" <<EOF
SC_DRIVE_ACCOUNT="$WACCT"
SC_MY_DRIVE="$WMD"
SC_PERSONAL_ACCOUNT="$ACCT"
SC_PERSONAL_MY_DRIVE="$T/never-mounted/GoogleDrive-$ACCT/My Drive"
SC_PERSONAL_ARTIFACTS_DIR="$T/never-mounted/GoogleDrive-$ACCT/My Drive/[01] Personal/[09] Artifacts & Reports"
SC_WORK_ACCOUNT="$WACCT"
SC_WORK_MY_DRIVE="$WMD"
SC_WORK_ARTIFACTS_DIR="$WMD/[01] Work/[04] Artifacts & Reports"
EOF
secrets "DRIVE_VIEWER_SIGNING_KEY=$SIGNKEY" "DRIVE_VIEWER_OWNER_KEY=$OWNKEY" \
        "DRIVE_VIEWER_URL_PERSONAL=https://script.google.com/macros/s/AKfycKEEPkeepKEEPkeep/exec" \
        "DRIVE_VIEWER_URL_WORK=https://script.google.com/a/macros/work.example/s/AKfycWORKtwoWORKtwo/exec"
reset_stub "AKfycKEEPkeepKEEPkeep 5"
printf 'AKfycWORKtwoWORKtwo 1\n' > "$STUB/work/deps"
out="$(SC_PATHS_ENV="$T/paths-work.env" deploy --all --redeploy)"; rc=$?
is "--all on the work Mac: exit 0" "$rc" 0
is "... the work copy pushed, the personal one not touched" "$(grep -v '^deploy' "$STUB/pushes.log" | tr '\n' '|')" "work none|"
has "... saying where the personal one is deployed from" "$out" "the personal Drive is not mounted on this Mac: run \`drive-viewer-deploy --personal\` on a Mac that mounts it"
is "... said once" "$(printf '%s\n' "$out" | grep -c "the personal Drive is not mounted on this Mac")" 1
reset_stub "AKfycKEEPkeepKEEPkeep 5"
out="$(SC_PATHS_ENV="$T/paths-work.env" deploy --personal --redeploy)"; rc=$?
is "--personal on the work Mac: exit 1, nothing pushed or retired" "$rc:$(pushes):$(undeployed)" "1:0:"
has "... with the same line" "$out" "the personal Drive is not mounted on this Mac"
reset_stub "AKfycKEEPkeepKEEPkeep 5"
out="$(SC_PATHS_ENV="$T/paths-work.env" deploy --personal)"; rc=$?
is "... even when the stored URL answers, it does not report success" "$rc" 1

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
