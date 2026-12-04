#!/usr/bin/env bash
# Offline proof of the drive-viewer-deploy ROOT_PATH substitution for each
# account, retained when the Plans restore tests were retired on 2026-10-16.
set -u
# The checkout this suite belongs to, taken from the file's own path, so it
# runs from any clone or worktree without being edited.
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

echo "================ 1. the viewer's ROOT_PATH per account ================"
# WHAT THIS ASSERTED BEFORE, and why it passed while the branch was broken
# (PR #26 review): it re-implemented the substitution in the test and compared
# its OUTPUT, so it proved the rewrite and never ran deploy_one's assertion --
# which interpolated "[01]" into a BRE and could not pass for either account,
# aborting the deploy. The block is still LIFTED OUT of the script, so the
# test runs the real rewrite AND the real check and cannot drift from them.
#
# Since 2026-09-20 the whole assignment is rewritten, not just its first
# element: the two accounts share neither, the personal one's artifacts folder
# being [01] Personal/[09] Artifacts & Reports (flake.nix `claudeFolders`).
# The values come from paths.env, so the block is fed the two keys that
# carries -- scratch spellings here; the built generation's real ones are
# test/one-scheme/paths-claude-area.sh.
GS="$W/scripts/drive-html-viewer.gs"
SRC="$W/scripts/drive-viewer-deploy.sh"
LIFT="$T/rootpath.sh"
{
  printf 'say() { printf "   %%s\n" "$*"; }\nneed=0\n'
  printf 'rootpath_block() {\n  local kind="$1" dir="$2" GS_SRC="$3" KIND mydrive\n'
  printf '  if [ "$kind" = work ]; then KIND=WORK; mydrive="$WORK_MD"\n'
  printf '  else KIND=PERSONAL; mydrive="$PERS_MD"; fi\n'
  # Exactly deploy_one's rewrite and assertion, verbatim.
  sed -n '/^  local art_var=/,/^  say "   ROOT_PATH: \$rel"$/p' "$SRC"
  printf '  printf "DEPLOY-CONTINUES\\n"\n}\n'
} > "$LIFT"
grep -q 'grep -qF' "$LIFT" || bad "the lift did not capture deploy_one's assertion"

WORK_MD="$T/work/My Drive"
PERS_MD="$T/pers/My Drive"
export WORK_MD PERS_MD
export SC_WORK_ARTIFACTS_DIR="$WORK_MD/[01] Work/[04] Artifacts & Reports"
export SC_PERSONAL_ARTIFACTS_DIR="$PERS_MD/[01] Personal/[09] Artifacts & Reports"

check() {  # check <kind> [<.gs source>] -> the verdict plus the rewritten line
  # Two `local`s: an assignment is not visible to a later one in the SAME
  # `local` (shellcheck SC2318), which is what made the first version of this
  # block die on "kind: unbound variable".
  local kind="$1" src="${2:-$GS}"
  local d="$T/gs-$kind"
  [ -n "${2:-}" ] && d="$T/gs-$kind-alt"
  mkdir -p "$d"
  # shellcheck disable=SC1090
  ( . "$LIFT"; rootpath_block "$kind" "$d" "$src" )
  grep '^var ROOT_PATH' "$d/Code.gs" 2>/dev/null
}
check_src() { check "$1" "$2"; }
out_work="$(check work)"; out_pers="$(check personal)"
printf '%s\n' "$out_work" | sed 's/^/  work:     /'
printf '%s\n' "$out_pers" | sed 's/^/  personal: /'
case "$out_work" in
  *DEPLOY-CONTINUES*) ok "the work deployment's own assertion passes (the deploy continues)" ;;
  *) bad "the work deployment aborts on its own assertion" ;;
esac
case "$out_pers" in
  *DEPLOY-CONTINUES*) ok "the personal deployment's own assertion passes" ;;
  *) bad "the personal deployment aborts on its own assertion" ;;
esac
is "work ROOT_PATH"     "$(printf '%s\n' "$out_work" | grep '^var ROOT_PATH')" \
   "var ROOT_PATH = ['[01] Work', '[04] Artifacts & Reports'];"
is "personal ROOT_PATH" "$(printf '%s\n' "$out_pers" | grep '^var ROOT_PATH')" \
   "var ROOT_PATH = ['[01] Personal', '[09] Artifacts & Reports'];"
# The trap this rewrite has to survive: "&" in a sed REPLACEMENT is the whole
# match, so a sed-based substitution would have written the folder's name as
# the pattern it matched. The read loop cannot, and this pins it.
if grep -qF "'[09] Artifacts & Reports'" "$T/gs-personal/Code.gs"; then
  ok "the '&' in the folder name survived the rewrite verbatim"
else
  bad "the '&' was expanded or lost -- the sed trap is back"
fi
# And a source whose assignment changed shape must ABORT the deploy rather
# than push a viewer that walks nothing.
sed 's/^var ROOT_PATH = \[.*$/var ROOT_PATH = makeRootPath();/' "$GS" > "$T/shape-changed.gs"
out_shape="$(check_src personal "$T/shape-changed.gs")"
case "$out_shape" in
  *DEPLOY-CONTINUES*) bad "a changed assignment shape did not abort the deploy" ;;
  *"did not take"*)   ok "a changed assignment shape aborts the deploy and says so" ;;
  *)                  bad "a changed assignment shape produced no verdict" ;;
esac
# REQUIRE_SIGNED, rewritten in the same pass (signed links, 2026-09-27):
# deploy_one's signed_mode, true unless the work account has no key yet.
is "the personal copy is pushed with signing on" "$(grep '^var REQUIRE_SIGNED' "$T/gs-personal/Code.gs")" "var REQUIRE_SIGNED = true;"
out_ws="$(signed_mode=false check work)"
case "$out_ws" in *DEPLOY-CONTINUES*) ok "a work copy without its key continues" ;; *) bad "a work copy with signed_mode=false aborted" ;; esac
is "... and is pushed with signing off" "$(grep '^var REQUIRE_SIGNED' "$T/gs-work/Code.gs")" "var REQUIRE_SIGNED = false;"
# The WHOLE line is replaced, so a right-hand side of any shape becomes the
# deploy's value; a second assignment, or none, aborts.
sed 's/^var REQUIRE_SIGNED = true;$/var REQUIRE_SIGNED = decide();/' "$GS" > "$T/sig-shape.gs"
check_src personal "$T/sig-shape.gs" >/dev/null
is "a REQUIRE_SIGNED of another shape is replaced whole" "$(grep '^var REQUIRE_SIGNED' "$T/gs-personal-alt/Code.gs")" "var REQUIRE_SIGNED = true;"
sed 's/^var REQUIRE_SIGNED = true;$/var REQUIRE_SIGNED = true;\nvar REQUIRE_SIGNED = false;/' "$GS" > "$T/sig-twice.gs"
case "$(check_src personal "$T/sig-twice.gs")" in
  *"REQUIRE_SIGNED substitution did not take"*) ok "a source assigning REQUIRE_SIGNED twice aborts the deploy" ;;
  *) bad "a source assigning REQUIRE_SIGNED twice was pushed" ;;
esac
grep -v '^var REQUIRE_SIGNED' "$GS" > "$T/sig-gone.gs"
case "$(check_src personal "$T/sig-gone.gs")" in
  *"REQUIRE_SIGNED substitution did not take"*) ok "a source with no REQUIRE_SIGNED line aborts the deploy" ;;
  *) bad "a source with no REQUIRE_SIGNED line was pushed" ;;
esac


echo
echo "================ 1b. pending names a viewer left on the old root ================"
# The deployed ROOT_PATH lives in Google's copy of the script and `pending` is
# network-free by rule, so drive-viewer-deploy stamps what it pushed and
# `pending` compares that with SC_ARTIFACTS_DIR (the PR #54 review). Without
# it, a moved artifacts folder leaves every existing share link resolving
# through a folder the account no longer uses, and only a README bullet said so.
PT="$T/pending"; mkdir -p "$PT/home" "$PT/bin" "$PT/stamp" \
  "$PT/My Drive/[01] Personal/[09] Artifacts & Reports"
# A viewer whose URL IS in secrets: the first branch probes `artifact-url`,
# which exits 0 exactly then.
printf '#!/bin/sh\nexit 0\n' > "$PT/bin/artifact-url"; chmod +x "$PT/bin/artifact-url"
cat > "$PT/paths.env" <<EOF
SC_HOST='TESTHOST'
SC_USERNAME='$(id -un)'
SC_ROLE='personal'
SC_DRIVE_ACCOUNT='owner@example.com'
SC_MY_DRIVE='$PT/My Drive'
SC_ARTIFACTS_DIR='$PT/My Drive/[01] Personal/[09] Artifacts & Reports'
EOF
pend() {
  HOME="$PT/home" SC_PATHS_ENV="$PT/paths.env" DRIVE_VIEWER_STAMP_DIR="$PT/stamp" \
    PATH="$PT/bin:$PATH" bash "$W/scripts/pending-setup.sh" 2>&1
}
out="$(pend)"
# --redeploy since 2026-09-27: a bare deploy whose stored URL answers returns
# before it pushes, so it never wrote the stamp this item waits for.
case "$out" in
  *"drive-viewer-deploy --personal --redeploy"*) ok "an unrecorded root is named, with the exact command" ;;
  *) bad "pending says nothing about the viewer's root" ;;
esac
printf '%s\n' "$out" | grep -o 'was last deployed for [^—]*' | head -1 | sed 's/^/  /'

printf '%s\n' "[02] Work/[04] Artifacts & Reports" > "$PT/stamp/personal.root"
out="$(pend)"
case "$out" in
  *"last deployed for [02] Work/[04] Artifacts & Reports"*) ok "a STALE stamp is named by the folder it still walks" ;;
  *) bad "a stale stamp was not detected" ;;
esac

printf '%s\n' "[01] Personal/[09] Artifacts & Reports" > "$PT/stamp/personal.root"
# The root is current but neither owner-only nor signing was recorded (a
# deploy from before 2026-09-27 wrote neither): the personal viewer must be
# named as anonymous and unsigned, once, with the signing steps in order.
out="$(pend)"
case "$out" in
  *"anonymous and does not sign its links yet"*"drive-viewer-deploy --login --personal"*"drive-viewer-keys --personal generate"*"drive-viewer-deploy --personal --redeploy"*"nix-switch"*"commit secrets.env.age"*) ok "a current root with no access or signing stamp names the signing steps, in order" ;;
  *) bad "a current root with no access stamp was not named" ;;
esac
case "$out" in
  *"was last deployed for"*) bad "... and the root item fired as well" ;;
  *) ok "... and only that item" ;;
esac
case "$out" in
  *"copy signing"*|*"Script properties"*) bad "... and its remedy still asks for a paste in the editor" ;;
  *) ok "... and its remedy asks for no paste in the editor" ;;
esac
printf '%s\n' ANYONE_ANONYMOUS > "$PT/stamp/personal.access"
out="$(pend)"
case "$out" in
  *"anonymous and does not sign its links yet"*) ok "an 'anyone' access stamp without signing is named too" ;;
  *) bad "an 'anyone' access stamp was not named" ;;
esac

mkdir -p "$PT/home/.local/state/system-config/html-sidecars"
printf '2026-09-27 08:00:00\t/x/page.txt\tID1\n' > "$PT/home/.local/state/system-config/html-sidecars/written.tsv"
out="$(pend)"
case "$out" in
  *"1 viewer link(s) html-sidecars wrote"*"html-sidecars --undo --apply"*) ok "links written while owner-only are named once the viewer is not" ;;
  *) bad "the written links were not named" ;;
esac
rm -f "$PT/home/.local/state/system-config/html-sidecars/written.tsv"

# The owner's choice: anonymous, with signing proved.
printf '%s\n' v1 > "$PT/stamp/personal.signing"
printf '2026-09-27 08:00:00\t/x/page.txt\tID1\n' > "$PT/home/.local/state/system-config/html-sidecars/written.tsv"
out="$(pend)"
case "$out" in
  *"does not sign"*|*"drive-viewer-deploy --personal"*) bad "an anonymous viewer with signing proved still nags" ;;
  *) ok "an anonymous viewer with signing proved is silent" ;;
esac
case "$out" in
  *"html-sidecars --undo"*) bad "... and still asks to undo links that now grant one page each" ;;
  *) ok "... and the written links are not named (each grants its own page only)" ;;
esac
rm -f "$PT/stamp/personal.signing" "$PT/home/.local/state/system-config/html-sidecars/written.tsv"
printf '%s\n' MYSELF > "$PT/stamp/personal.access"
out="$(pend)"
case "$out" in
  *"drive-viewer-deploy --personal"*) bad "a current stamp still nags" ;;
  *) ok "a stamp matching SC_ARTIFACTS_DIR, deployed owner-only, is silent" ;;
esac

echo "================ 1c. url_answers: a login-gated 403/302 stamps, 404 does not ================"
# drive-viewer-deploy's step 6 writes the stamp `pending` compares against
# SC_ARTIFACTS_DIR only when url_answers says the index served -- and on this
# Mac an anonymous curl to a deployment that is login-gated (a Workspace
# access policy, or a project still needing its one-time Apps Script
# authorization) gets a 403 from script.google.com itself even though the
# SAME url renders fine for the signed-in owner in Safari, and the personal
# account's real deployment answers every anonymous curl with Apps Script's
# own IFRAME-sandbox loader (200, the wrapper's OWN title, ours only
# hex-escaped inside its JSON) rather than a raw page at all (both measured
# 2026-09-20 against the real personal deployment). Lifted verbatim, the way
# section 1's ROOT_PATH block is, so a stubbed curl proves the real code
# rather than a reimplementation of it.
LIFT2="$T/verify.sh"
{
  printf 'say() { printf "   %%s\\n" "$*"; }\n'
  sed -n '/^url_answers() {/,/^}/p' "$SRC"
  printf 'verify_block() {\n  local url="$1" rel="$2" kind="$3" STAMP_DIR="$4" access="$5" ndeps="$6" dep=AKfycTEST need=0 uarc\n'
  sed -n '/^  # 6. verify by effect/,/^  fi$/p' "$SRC"
  printf '  printf "NEED=%%s\\n" "$need"\n}\n'
} > "$LIFT2"
grep -qF 'url_answers "$url"; uarc=$?' "$LIFT2" \
  || bad "the lift did not capture step 6's call to url_answers"

FAKEBIN="$T/fakebin"; mkdir -p "$FAKEBIN"
stub_curl() {   # stub_curl <code> [location] -> a fake curl answering exactly that shape
  case "$1" in
    200)
      cat > "$FAKEBIN/curl" <<'CURLEOF'
#!/bin/sh
out="" hdr=""
while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift 2 ;; -D) hdr="$2"; shift 2 ;; *) shift ;; esac; done
printf '<html><title>Artifacts</title></html>' > "$out"
printf 'HTTP/1.1 200 OK\r\n' > "$hdr"
printf 200
CURLEOF
      ;;
    # Apps Script's own IFRAME-sandbox loader (measured against the real
    # personal deployment 2026-09-20): 200, the WRAPPER's own title
    # ("Published artifacts"), and OUR title only hex-escaped inside its
    # "userHtml" JSON payload -- a plain curl was never going to see the
    # literal <title>Artifacts</title> a browser's JS unpacks into a second
    # iframe. The body is a nested, single-quoted heredoc so the backslash
    # sequences below land in the file BYTE FOR BYTE, with no printf or
    # shell escape processing at any layer.
    sandbox)
      cat > "$FAKEBIN/curl" <<'CURLEOF'
#!/bin/sh
out="" hdr=""
while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift 2 ;; -D) hdr="$2"; shift 2 ;; *) shift ;; esac; done
cat > "$out" <<'BODYEOF'
<title>Published artifacts</title>"userHtml":"\x3ctitle\x3eArtifacts\x3c\/title\x3e"
BODYEOF
printf 'HTTP/1.1 200 OK\r\n' > "$hdr"
printf 200
CURLEOF
      ;;
    403)
      cat > "$FAKEBIN/curl" <<'CURLEOF'
#!/bin/sh
out="" hdr=""
while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift 2 ;; -D) hdr="$2"; shift 2 ;; *) shift ;; esac; done
printf '' > "$out"
printf 'HTTP/1.1 403 Forbidden\r\n' > "$hdr"
printf 403
CURLEOF
      ;;
    404)
      cat > "$FAKEBIN/curl" <<'CURLEOF'
#!/bin/sh
out="" hdr=""
while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift 2 ;; -D) hdr="$2"; shift 2 ;; *) shift ;; esac; done
printf 'not found' > "$out"
printf 'HTTP/1.1 404 Not Found\r\n' > "$hdr"
printf 404
CURLEOF
      ;;
    302)
      # The only case that needs a value substituted at GENERATION time (the
      # redirect target), so the heredoc delimiter is unquoted and every
      # variable meant for the GENERATED script's own run time is escaped.
      cat > "$FAKEBIN/curl" <<CURLEOF
#!/bin/sh
out="" hdr=""
while [ \$# -gt 0 ]; do case "\$1" in -o) out="\$2"; shift 2 ;; -D) hdr="\$2"; shift 2 ;; *) shift ;; esac; done
printf '' > "\$out"
printf 'HTTP/1.1 302 Found\r\nLocation: $2\r\n' > "\$hdr"
printf 302
CURLEOF
      ;;
    fail)
      cat > "$FAKEBIN/curl" <<'CURLEOF'
#!/bin/sh
exit 7
CURLEOF
      ;;
    # A viewer with signed links: the loader wrapping notFound_'s page, whose
    # marker survives the loader's escaping.
    notfound)
      cat > "$FAKEBIN/curl" <<'CURLEOF'
#!/bin/sh
out="" hdr=""
while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift 2 ;; -D) hdr="$2"; shift 2 ;; *) shift ;; esac; done
cat > "$out" <<'BODYEOF'
<title>Not found</title>"userHtml":"\x3cdiv id=\x22dv-nf\x22\x3eNot found\x3c\/div\x3e"
BODYEOF
[ -n "$hdr" ] && printf 'HTTP/1.1 200 OK\r\n' > "$hdr"
printf 200
CURLEOF
      ;;
  esac
  chmod +x "$FAKEBIN/curl"
}
run_verify() {   # run_verify <code> [location] -> the lifted step 6's own output, stamp left in $T/stamp
  # ACCESS and NDEPS (the deployment count step 5 read) default to the work
  # account's shared viewer with one deployment; section 1d varies them.
  stub_curl "$1" "${2:-}"
  rm -rf "$T/stamp"; mkdir -p "$T/stamp"
  PATH="$FAKEBIN:$PATH" bash -c ". \"$LIFT2\"; verify_block 'https://script.google.com/macros/s/X/exec' '[01] Work/[04] Artifacts & Reports' work '$T/stamp' '${ACCESS:-ANYONE_ANONYMOUS}' '${NDEPS:-1}'"
}

out="$(run_verify 403)"; printf '%s\n' "$out" | sed 's/^/  /'
[ -f "$T/stamp/work.root" ] && ok "403 (login-gated) stamps" || bad "403 (login-gated) did not stamp"
case "$out" in *login-gated*) ok "403 is announced as login-gated, not a failure" ;; *) bad "403 was not announced as login-gated" ;; esac
case "$out" in *NEED=0*) ok "403 does not set need=1" ;; *) bad "403 set need=1" ;; esac

out="$(run_verify 404)"
[ -f "$T/stamp/work.root" ] && bad "404 stamped (it should not)" || ok "404 does not stamp"
case "$out" in *NEED=1*) ok "404 sets need=1" ;; *) bad "404 did not set need=1" ;; esac

out="$(run_verify 302 "https://accounts.google.com/o/oauth2/auth")"
[ -f "$T/stamp/work.root" ] && ok "302 to accounts.google.com stamps" || bad "302 to accounts.google.com did not stamp"

out="$(run_verify 302 "https://example.com/elsewhere")"
[ -f "$T/stamp/work.root" ] && bad "302 to an unrelated host stamped (it should not)" || ok "302 to an unrelated host does not stamp"

out="$(run_verify 200)"
[ -f "$T/stamp/work.root" ] && ok "200 with the viewer's title stamps" || bad "200 with the viewer's title did not stamp"

out="$(run_verify sandbox)"; printf '%s\n' "$out" | sed 's/^/  /'
[ -f "$T/stamp/work.root" ] && ok "the real Apps Script sandbox wrapper stamps" || bad "the sandbox wrapper did not stamp"
case "$out" in *login-gated*) bad "the sandbox wrapper was announced as login-gated (it is not)" ;; *) ok "the sandbox wrapper is treated as a clean serve, not login-gated" ;; esac

out="$(run_verify fail)"
[ -f "$T/stamp/work.root" ] && bad "a connection failure stamped (it should not)" || ok "a connection failure does not stamp"

echo "================ 1d. the access stamp records what the probe measured ================"
# html-sidecars spreads the /exec URL beyond the artifacts folder only when
# <kind>.access says MYSELF, so the stamp must be the probe's verdict, never
# just the manifest's request (the PR review of 2026-09-27).
acc() { cat "$T/stamp/work.access" 2>/dev/null || printf 'none'; }
out="$(ACCESS=MYSELF run_verify 403)"
is "owner-only asked, login gate measured: MYSELF" "$(acc)" MYSELF
out="$(ACCESS=MYSELF run_verify 302 "https://accounts.google.com/ServiceLogin")"
is "owner-only asked, redirect to sign-in measured: MYSELF" "$(acc)" MYSELF
out="$(ACCESS=MYSELF run_verify sandbox)"
is "owner-only asked, index served anonymously: recorded as ANYONE_ANONYMOUS" "$(acc)" ANYONE_ANONYMOUS
case "$out" in *NEED=1*) ok "... and the deploy reports it as needing a human" ;; *) bad "an anonymous serve of an owner-only request set no need" ;; esac
out="$(ACCESS=MYSELF NDEPS=2 run_verify 403)"
is "owner-only with two deployments: nothing recorded" "$(acc)" none
case "$out" in *"2 web-app deployments"*NEED=1*) ok "... and it says why" ;; *) bad "two deployments were not named" ;; esac
out="$(ACCESS=ANYONE_ANONYMOUS run_verify sandbox)"
is "a shared viewer is recorded as shared" "$(acc)" ANYONE_ANONYMOUS
out="$(ACCESS=MYSELF run_verify 404)"
is "a deploy that did not serve records no access" "$(acc)" none
out="$(ACCESS=ANYONE_ANONYMOUS run_verify notfound)"
[ -f "$T/stamp/work.root" ] && ok "a signed viewer's Not found index stamps the root (it served)" || bad "a Not found index did not stamp the root"
is "... and records the anonymous access it measured" "$(acc)" ANYONE_ANONYMOUS
case "$out" in *NEED=0*) ok "... with no human step" ;; *) bad "a Not found index set need=1" ;; esac
out="$(ACCESS=MYSELF run_verify notfound)"
is "owner-only asked, but the script answered anonymously: ANYONE_ANONYMOUS" "$(acc)" ANYONE_ANONYMOUS

echo "================ 1e. verify_signing: the signing stamp is earned by three requests ================"
# Lifted verbatim with the helpers it calls; curl is a stub that answers by
# URL like a signed viewer would, the signing key a scratch one handed over
# through a stubbed stored_secret, and the probe page a scratch file with a
# real Drive-id xattr. The stamp is what opens html-sidecars' gate under
# anonymous access, so every way short of proof must leave none.
LIFT3="$T/signing.sh"
{
  printf 'say() { printf "   %%s\\n" "$*"; }\n'
  printf '. "%s/scripts/lib/viewer-sign.sh"\n' "$W"
  printf 'stored_secret() { [ "$1" = DRIVE_VIEWER_SIGNING_KEY ] && printf %%s "${TEST_KEY:-}"; }\n'
  sed -n '/^url_answers() {/,/^}/p' "$SRC"
  sed -n '/^page_answers() {/,/^}/p' "$SRC"
  sed -n '/^probe_page() {/,/^}/p' "$SRC"
  sed -n '/^verify_signing() {/,/^}/p' "$SRC"
} > "$LIFT3"
grep -q '^verify_signing() {' "$LIFT3" && grep -q '^probe_page() {' "$LIFT3" || bad "the lift did not capture verify_signing and its helpers"
KEY_OK="$(printf 's%.0s' $(seq 1 64))"
ART="$T/art"; mkdir -p "$ART"
printf '<html></html>\n' > "$ART/Report (2026-09-27).html"
/usr/bin/xattr -w 'com.google.drivefs.item-id#S' 1PROBEaaaaaaaaaaaaaaaaaaaaaaaaaaa "$ART/Report (2026-09-27).html"
GOODSIG="$(. "$W/scripts/lib/viewer-sign.sh"; viewer_sig "$KEY_OK" 1PROBEaaaaaaaaaaaaaaaaaaaaaaaaaaa)"
# The router: SERVE_KEYED=1 serves a request carrying exactly GOODSIG;
# OPEN=1 serves everything (a copy pushed without signing).
cat > "$FAKEBIN/curl" <<CURLEOF
#!/bin/sh
out="" hdr="" url=""
while [ \$# -gt 0 ]; do case "\$1" in -o) out="\$2"; shift 2 ;; -D) hdr="\$2"; shift 2 ;; -w|--max-time) shift 2 ;; -*) shift ;; *) url="\$1"; shift ;; esac; done
printf '%s\n' "\$url" >> "$T/curl.log"
[ -n "\$hdr" ] && printf 'HTTP/1.1 200 OK\r\n' > "\$hdr"
if [ "\${OPEN:-0}" = 1 ]; then printf '<title>Artifacts</title>page' > "\$out"; printf 200; exit 0; fi
case "\$url" in
  *"&s=$GOODSIG") if [ "\${SERVE_KEYED:-1}" = 1 ]; then printf '<title>Report</title>page' > "\$out"; printf 200; exit 0; fi ;;
esac
printf '<div id="dv-nf">Not found</div>' > "\$out"; printf 200
CURLEOF
chmod +x "$FAKEBIN/curl"
run_sign() {   # run_sign [art dir] -> verify_signing's output plus NEED=, stamp in $T/sstamp
  rm -rf "$T/sstamp"; mkdir -p "$T/sstamp"; : > "$T/curl.log"
  PATH="$FAKEBIN:$PATH" bash -c ". \"$LIFT3\"; STAMP_DIR='$T/sstamp'; need=0; verify_signing 'https://script.google.com/macros/s/X/exec' personal '${1:-$ART}' DRIVE_VIEWER_SIGNING_KEY '${NDEPS:-1}'; printf 'NEED=%s\n' \"\$need\""
}
sstamp() { cat "$T/sstamp/personal.signing" 2>/dev/null || printf none; }
out="$(TEST_KEY="$KEY_OK" run_sign)"; printf '%s\n' "$out" | sed 's/^/  /'
is "all three answers right: signing recorded as v1" "$(sstamp)" v1
case "$out" in *NEED=0*) ok "... with no human step" ;; *) bad "a verified signing set need=1" ;; esac
is "... from exactly three requests: the index, the unsigned id, the signed id" "$(tr '\n' '|' < "$T/curl.log")" \
   "https://script.google.com/macros/s/X/exec|https://script.google.com/macros/s/X/exec?id=1PROBEaaaaaaaaaaaaaaaaaaaaaaaaaaa|https://script.google.com/macros/s/X/exec?id=1PROBEaaaaaaaaaaaaaaaaaaaaaaaaaaa&s=$GOODSIG|"
case "$out" in *"$KEY_OK"*) bad "verify_signing printed the key" ;; *) ok "the key is never printed" ;; esac
out="$(TEST_KEY="$KEY_OK" SERVE_KEYED=0 run_sign)"
is "the deployed key differs from secrets (signed link refused): nothing recorded" "$(sstamp)" none
case "$out" in *"the key this push rendered did not"*"DRIVE_VIEWER_SIGNING_KEY changed"*"--redeploy again"*NEED=1*) ok "... and it names the redeploy, not a paste" ;; *) bad "wrong-key output: $out" ;; esac
out="$(TEST_KEY="$KEY_OK" OPEN=1 run_sign)"
is "a copy that serves everything: nothing recorded" "$(sstamp)" none
case "$out" in *"bare index did not answer Not found"*"UNSIGNED link to a real page was not refused"*NEED=1*) ok "... and both refusals it failed are named" ;; *) bad "open-copy output: $out" ;; esac
out="$(TEST_KEY='' run_sign)"
is "no signing key in secrets: nothing recorded" "$(sstamp)" none
case "$out" in *"not in secrets.env.age"*"drive-viewer-keys --personal generate"*) ok "... and it names the generate step" ;; *) bad "no-key output: $out" ;; esac
mkdir -p "$T/empty-art"
out="$(TEST_KEY="$KEY_OK" run_sign "$T/empty-art")"
is "no page to probe with: nothing recorded" "$(sstamp)" none
case "$out" in *"no .html with a Drive id"*) ok "... and says so" ;; *) bad "no-probe output: $out" ;; esac
: > "$T/curl.log"
out="$(TEST_KEY="$KEY_OK" NDEPS=2 run_sign)"
is "two web-app deployments, every probe of this one right: nothing recorded" "$(sstamp)" none
case "$out" in *"2 web-app deployments"*"retires them before it pushes"*"--redeploy again"*NEED=1*) ok "... and it names the older deployment as the reason" ;; *) bad "two-deployments output: $out" ;; esac
is "... without a single request (the other deployment is what cannot be probed)" "$(wc -l < "$T/curl.log" | tr -d ' ')" 0

echo
printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
