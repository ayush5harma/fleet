#!/usr/bin/env bash
# Mutation checks for the signed-link gate in drive-html-viewer.gs, and for
# the link script framed pages carry: each mutant weakens one guard, and
# viewer-gs.mjs or link-shim.mjs must FAIL against every one of them. A suite
# that still passes with a guard removed is not testing it.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GS="$W/scripts/drive-html-viewer.gs"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
command -v node >/dev/null 2>&1 || { printf '  SKIP  node is not on PATH\n'; exit 77; }

mutant() {   # mutant <what> <perl substitution>
  perl -0pe "$2" "$GS" > "$T/m.gs"
  if cmp -s "$T/m.gs" "$GS"; then
    FAIL=$((FAIL+1)); printf '  FAIL  mutant "%s" did not change the source\n' "$1"; return
  fi
  if VIEWER_GS="$T/m.gs" node "$W/test/drive-viewer/viewer-gs.mjs" >/dev/null 2>&1 &&
     VIEWER_GS="$T/m.gs" node "$W/test/drive-viewer/link-shim.mjs" >/dev/null 2>&1; then
    FAIL=$((FAIL+1)); printf '  FAIL  the suite passes with: %s\n' "$1"
  else
    PASS=$((PASS+1)); printf '  PASS  the suite catches: %s\n' "$1"
  fi
}

mutant 'safeEqual_ always true'             's/return d === 0;/return true;/'
mutant 'no signature check'                 's/if \(!key \|\| !safeEqual_\(signId_\(key, String\(id\)\), String\(s\)\)\) return null;/if (!key) return null;/'
mutant 'no page-type check'                 's/return servableHtml_\(f\) \? f : null;/return f;/'
mutant 'Markdown allowed'                   's/if \(!\/\\\.html\?\$\/i\.test\(name\) \|\| \/\^\\\.\/\.test\(name\)\) return false;//'
mutant 'trashed allowed'                    's/if \(f\.isTrashed\(\)\) return false;//'
mutant 'any MIME type allowed'              's/if \(mime !== .text\/html. && mime !== .application\/octet-stream.\) return false;//'
mutant 'another account'\''s file allowed'   's/if \(!o \|\| !me \|\| String\(o\.getEmail\(\) \|\| ..\)\.toLowerCase\(\) !== me\) return false;//'
mutant 'machine trees allowed'              's/return !inMachineTree_\(f\);/return true;/'
mutant 'revocation ignored'                 's/if \(revoked_\(id\)\) return null;//'
mutant 'the legacy routes open to all'      's/if \(!REQUIRE_SIGNED \|\| owner\) \{/if (true) {/'
mutant 'owner token unchecked'              's/return !!key && safeEqual_\(hmac22_\(key, .pk1:. \+ m\[1\]\), m\[2\]\);/return true;/'
mutant 'owner token never expires'          's/if \(!\(exp > now\) \|\| exp > now \+ OWNER_TOKEN_MAX_S\) return false;//'
mutant 'the picker open without a token'    's/if \(keyed\) return renderPicker_/if (true) return renderPicker_/'
mutant 'errors shown to anyone'             's/if \(REQUIRE_SIGNED && !owner\) return notFound_\(\);//'
mutant 'pickerRender owner branch back'     's/var file = s \? signedFile_\(id, s\) : null;/var file = isOwner_() ? DriveApp.getFileById(String(id)) : (s ? signedFile_(id, s) : null);/'
mutant 'pages served bare'                  's/    text = sandboxed_\(name, text\);/    text = String(text);/'
mutant 'owner routes frameable'             's/return frameable \? out\.setXFrameOptionsMode/return true ? out.setXFrameOptionsMode/'
mutant 'saveState ungated'                  's/  if \(REQUIRE_SIGNED && !isOwner_\(\)\) throw new Error\(.view-only[^\n]*\n//'
mutant 'a helper made public'               's/function signedFile_\(/function signedFile(/; s/signedFile_\(/signedFile(/g'
mutant 'the source ships unsigned'          's/^var REQUIRE_SIGNED = true;/var REQUIRE_SIGNED = false;/m'
mutant 'a short key accepted'               's/var ok = \/\^\[A-Za-z0-9_-\]\{32,64\}\$\//var ok = \/^[A-Za-z0-9_-]{1,64}\$\//'
mutant 'the rendered keys ignored'          's/      if \(ok\.test\(v\)\) return v;\n//'
mutant 'a stale property beats the render'  's/(function scriptKey_\(name\) \{\n  var ok = [^\n]*\n)/$1  try { var pv = String(PropertiesService.getScriptProperties().getProperty(name) || \x27\x27); if (ok.test(pv)) return pv; } catch (e) {}\n/'
mutant 'Google-native files rendered'       's/  if \(\/\^application\\\/vnd\\\.google-apps\\\.\/\.test/  if (false \&\& \/^application\\\/vnd\\.google-apps\\.\/.test/'
mutant 'a malformed render not refused'     's/      if \(ok\.test\(v\)\) return v;/      return v;/'
mutant 'ownership read from Session again'  's/    var me = accountEmail_\(\);/    var me = String(Session.getEffectiveUser().getEmail() || \x27\x27).toLowerCase();/'
mutant 'two blank addresses compare equal'  's/if \(!o \|\| !me \|\| String/if (!o || String/'
# The link script framed pages carry (2026-11-17).
mutant 'framed pages without the link script' 's/function withFrameLinks_\(text\) \{ return String\(text\) \+ FRAME_LINK_SHIM; \}/function withFrameLinks_(text) { return String(text); }/'
mutant 'the picker frame without it'        's/html: withFrameLinks_\(text\) \}/html: text }/'
mutant 'a bare self-saving page shimmed'    's/(window\.__DRIVE_FILE_ID=. \+ JSON\.stringify\(file\.getId\(\)\) \+ .;<\/script>\\n. \+ text);/$1 + FRAME_LINK_SHIM;/'
mutant 'the resolved href read'             's/var raw = \(a\.getAttribute\("href"\) \|\| ""\)/var raw = (a.href || "")/'
mutant 'the raw href not trimmed'           's/var raw = (\(a\.getAttribute\("href"\) \|\| ""\))\.replace\([^;]*;/var raw = $1;/'
mutant 'a prevented click handled again'    's/if \(e\.defaultPrevented \|\| e\.button !== 0\) return;/if (e.button !== 0) return;/'
mutant 'any mouse button handled'           's/if \(e\.defaultPrevented \|\| e\.button !== 0\) return;/if (e.defaultPrevented) return;/'
mutant 'a fragment link left to navigate'   's/\{ e\.preventDefault\(\); jump\(raw\.slice\(1\)\); return; \}/{ jump(raw.slice(1)); return; }/'
mutant 'collapsed <details> left shut'      's/ if \(n\.nodeName === "DETAILS"\) n\.open = true;/ if (false) n.open = true;/'
mutant 'decodeURIComponent unguarded'       's/try \{ id = decodeURIComponent\(frag\); \} catch \(err\) \{ id = frag; \}/id = decodeURIComponent(frag);/'
mutant 'external links kept in the frame'   's/    a\.setAttribute\("target", "_blank"\);\x27,\n//'
mutant 'an explicit target overridden'      's/if \(t && t !== "_self" && t !== "_parent" && t !== "_top"\) return;/if (t === "_blank") return;/'
mutant 'no noopener'                        's/if \(has\.indexOf\(" noopener "\) < 0\) rel \+= " noopener";//'
mutant 'mailto: and relative links rewritten' 's/if \(!\/\^\(https\?:\)\?\\\\\/\\\\\/\/i\.test\(raw\)\) return;/if (\/^javascript:\/i.test(raw)) return;/'
mutant 'the frame reaches its parent'       's/  d\.__dvFrameLinks = true;/  d.__dvFrameLinks = true; window.parent;/'
mutant 'run twice, listening twice'         's/  if \(d\.__dvFrameLinks\) return;//'
printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
