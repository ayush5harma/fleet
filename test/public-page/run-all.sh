#!/usr/bin/env bash
# The public page (docs/index.html) covers what the tree adds, and stays a
# working page (issue #301, round 3).
#
#   bash test/public-page/run-all.sh
#
# What it pins:
#   - the inventory (scripts/public-page-inventory.sh) finds every kind of item
#     the page must cover, and the page mentions each one: a new toggle, app,
#     command, launchd job or module slice without docs fails here;
#   - the generated feature/app block is what public-page-build.sh renders now;
#   - a toggle added to a scratch copy of sc.nix fails coverage until the
#     block is rebuilt, so the loop "add a toggle, run the build" is the one
#     that closes;
#   - a catalogue's groups and presets reach the block, and nothing the
#     public tree does not declare does (a private-only feature or app);
#   - the page is one self-contained file: tabs with panels, anchors that
#     resolve, balanced markup, both colour schemes, no external script or
#     stylesheet, no emoji.
# Everything runs on scratch copies; the real page is only read.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PAGE="$W/docs/index.html"
PP="$W/scripts/lib/public-page.py"
PASS=0; FAIL=0; SKIP=0
ok()   { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
skip() { SKIP=$((SKIP+1)); printf '  SKIP  %s\n' "$1"; }
says()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $(printf '%s' "$2" | head -c 400)" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in the output" ;; *) ok "$1" ;; esac; }

if ! command -v python3 >/dev/null 2>&1; then
  echo "SKIP: python3 is not on PATH"; exit 77
fi
[ -f "$PAGE" ] || { echo "FAIL: $PAGE does not exist"; exit 1; }

echo "== inventory =="
inv="$(PUBLIC_PAGE_NO_NIX=1 bash "$W/scripts/public-page-inventory.sh")"
count() { printf '%s\n' "$inv" | awk -F'\t' -v k="$1" '$1==k' | wc -l | tr -d ' '; }
# Floors well under today's counts (12 features, 17 + 18 modules, 84
# commands, 25 jobs, 10 apps): a parser that silently stops matching shows
# up as a collapse, not as a smaller number.
for pair in feature:8 darwinModule:10 homeModule:10 command:50 agent:15 app:5; do
  k="${pair%%:*}"; min="${pair##*:}"; n="$(count "$k")"
  if [ "$n" -ge "$min" ]; then ok "inventory finds $n of kind $k (at least $min)"; else bad "inventory finds $n of kind $k, want at least $min"; fi
done
saysnt "the inventory never lists the lib folder as a command" "$inv" "$(printf 'command\tlib')"
says "a launchd job built by mkFleetAgent is listed under its label" "$inv" "$(printf 'agent\tfleet-quota')"
says "a resident agent with a literal label is listed" "$inv" "$(printf 'agent\ttmux-server')"
says "a feature default comes from sc.nix" "$inv" "$(printf 'feature\tremoteShell')"

echo "== the page covers the inventory =="
out="$(PUBLIC_PAGE_NO_NIX=1 python3 "$PP" coverage --page "$PAGE" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ]; then ok "every item is mentioned (sc.nix inventory)"; else bad "items the page does not mention:
$(printf '%s\n' "$out" | grep '^missing' | head -40)"; fi
if command -v nix >/dev/null 2>&1 && [ -z "${PUBLIC_PAGE_NO_NIX:-}" ]; then
  out="$(python3 "$PP" coverage --page "$PAGE" 2>&1)"; rc=$?
  if [ "$rc" -eq 0 ]; then ok "every item is mentioned (the flake's own inventory)"; else bad "items the page does not mention:
$(printf '%s\n' "$out" | grep '^missing' | head -40)"; fi
fi

echo "== the generated block is current =="
out="$(bash "$W/scripts/public-page-build.sh" --check 2>&1)"; rc=$?
case "$rc" in
  0) ok "public-page-build.sh --check: $out" ;;
  3) skip "block not compared: $out" ;;
  *) bad "public-page-build.sh --check (rc $rc): $out" ;;
esac

echo "== a new toggle without docs fails, and the build closes the gap =="
S="$T/tree"; mkdir -p "$S/hosts" "$S/docs"
cp "$W/flake.nix" "$W/app-sources.json" "$S/"
cp -R "$W/hosts/common" "$S/hosts/common"
[ -d "$W/hosts/roles" ] && cp -R "$W/hosts/roles" "$S/hosts/roles"
cp "$PAGE" "$S/docs/index.html"
python3 - "$S/hosts/common/sc.nix" <<'PY'
import re, sys
p = sys.argv[1]
t = open(p).read()
t, n = re.subn(r"(\n(\s*)features = \{\n)", r'\1\2  brandNewThing = toggle false "Adds a thing nobody has documented.";\n', t, count=1)
assert n == 1, "no features block"
open(p, "w").write(t)
PY
out="$(python3 "$PP" coverage --root "$S" --no-nix 2>&1)"; rc=$?
if [ "$rc" -ne 0 ]; then ok "coverage fails on an undocumented toggle"; else bad "coverage passed with an undocumented toggle"; fi
says "and names it" "$out" "missing feature brandNewThing"
python3 "$PP" build --root "$S" --no-nix >/dev/null 2>&1
out="$(python3 "$PP" coverage --root "$S" --no-nix 2>&1)"; rc=$?
if [ "$rc" -eq 0 ]; then ok "after the build the toggle is covered"; else bad "after the build: $out"; fi
says "the new toggle's text reached the table" "$(cat "$S/docs/index.html")" "Adds a thing nobody has documented."
out="$(python3 "$PP" build --root "$S" --no-nix --check 2>&1)"; rc=$?
if [ "$rc" -eq 0 ]; then ok "a fresh build checks as current"; else bad "fresh build --check rc $rc: $out"; fi

echo "== a catalogue's groups and presets, and nothing private =="
cat > "$T/cat.json" <<'JSON'
{ "features": {
    "remoteShell":  { "description": "Remote Login, keys only.", "group": "remote", "default": true, "requires": [], "probe": "true" },
    "tailscale":    { "description": "The tailnet daemon.", "group": "remote", "default": false, "requires": ["remoteShell", "secretPrivateToggle"], "probe": "true" },
    "icloudFiling": { "description": "iCloud as a filing root.", "group": "clouds", "default": false, "requires": [], "probe": "true" },
    "secretPrivateToggle": { "description": "Only in a private host layer.", "group": "private", "default": false, "requires": [], "probe": "true" } },
  "presets": { "minimal": ["remoteShell"], "recommended": ["remoteShell", "icloudFiling"],
               "everything": ["remoteShell", "tailscale", "icloudFiling", "secretPrivateToggle"] },
  "apps": { "Gemini": { "description": "Google's Gemini app.", "group": "assistants", "default": true },
            "SecretCorpApp": { "description": "Only in a private manifest.", "group": "work", "default": false } } }
JSON
cp "$PAGE" "$T/cat-page.html"
err="$(python3 "$PP" build --catalogue "$T/cat.json" --page "$T/cat-page.html" 2>&1 >/dev/null)"
body="$(cat "$T/cat-page.html")"
says "the block records its source" "$body" 'data-source="catalogue"'
says "a group is shown" "$body" '<td class="nw">clouds</td>'
says "the presets are shown" "$body" '<h3>minimal</h3>'
says "a preset membership is shown" "$body" '<span class="st move">recommended</span>'
says "a requirement is shown" "$body" 'Needs <code>remoteShell</code>'
saysnt "a toggle no public module declares stays off the page" "$body" "secretPrivateToggle"
saysnt "an app the public manifest lacks stays off the page" "$body" "SecretCorpApp"
says "and the build says it left one off, without naming it" "$err" "1 catalogue app(s)"
saysnt "the warning does not name the app" "$err" "SecretCorpApp"
python3 "$PP" build --catalogue "$T/cat.json" --page "$T/cat-page.html" --check >/dev/null 2>&1
rc=$?; if [ "$rc" -eq 0 ]; then ok "a catalogue build checks as current against the same catalogue"; else bad "catalogue --check rc $rc"; fi
python3 "$PP" build --no-nix --page "$T/cat-page.html" --check >/dev/null 2>&1
rc=$?; if [ "$rc" -eq 3 ]; then ok "a catalogue block is not compared with the sc.nix fallback (exit 3)"; else bad "want exit 3, got $rc"; fi

echo "== the page is a working, self-contained page =="
out="$(python3 - "$PAGE" <<'PY'
import re, sys
from html.parser import HTMLParser
text = open(sys.argv[1], encoding="utf-8").read()
problems = []
VOID = {"meta", "link", "br", "hr", "img", "input", "path", "rect", "circle", "line",
        "polyline", "polygon", "ellipse", "use", "stop", "source", "wbr", "col"}
class P(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.stack, self.ids, self.hrefs, self.tabs, self.panels = [], set(), [], [], []
    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if "id" in a:
            if a["id"] in self.ids:
                problems.append("duplicate id " + a["id"])
            self.ids.add(a["id"])
        if tag == "a" and a.get("href", "").startswith("#"):
            self.hrefs.append(a["href"][1:])
        if a.get("role") == "tab":
            self.tabs.append((a.get("data-tab"), a.get("aria-controls")))
        if a.get("role") == "tabpanel":
            self.panels.append(a.get("id"))
        if tag == "script" and a.get("src"):
            problems.append("external script " + a["src"])
        if tag == "link" and a.get("rel") == "stylesheet" and not a.get("href", "").startswith("https://fonts.googleapis.com/"):
            problems.append("external stylesheet " + a.get("href", ""))
        if tag not in VOID:
            self.stack.append((tag, self.getpos()[0]))
    def handle_startendtag(self, tag, attrs):
        self.handle_starttag(tag, attrs)
        if tag not in VOID and self.stack and self.stack[-1][0] == tag:
            self.stack.pop()
    def handle_endtag(self, tag):
        if tag in VOID:
            return
        if not self.stack or self.stack[-1][0] != tag:
            problems.append("</%s> at line %d closes %s" % (tag, self.getpos()[0], self.stack[-1] if self.stack else "nothing"))
            for i in range(len(self.stack) - 1, -1, -1):
                if self.stack[i][0] == tag:
                    del self.stack[i:]
                    break
            return
        self.stack.pop()
p = P(); p.feed(text); p.close()
for tag, line in p.stack:
    if tag not in ("html", "body", "head", "p", "li"):
        problems.append("<%s> at line %d is never closed" % (tag, line))
want = ["home", "choose", "fresh", "customise", "cache", "agents", "daily", "reference", "contribute"]
names = [t for t, _ in p.tabs]
for w in want:
    if w not in names:
        problems.append("no tab " + w)
for t, c in p.tabs:
    if c not in p.panels:
        problems.append("tab %s controls a missing panel %s" % (t, c))
for h in p.hrefs:
    # An id, not a tab's name: the tab handler resolves a bare tab name, but
    # without JavaScript only an id is a target (the page's own links used
    # #choose, #cache ... until 2026-12-20 and did nothing there).
    if h and h not in p.ids:
        problems.append("anchor #%s is no element's id" % h)
if not re.search(r'<meta name="viewport" content="width=device-width', text):
    problems.append("no viewport meta")
if "prefers-color-scheme: dark" not in text or ':root[data-theme="dark"]' not in text:
    problems.append("no dark scheme")
t = re.search(r"<title>([^<]+)</title>", text)
if not t or not (2 <= len(t.group(1).split()) <= 4):
    problems.append("title is not two to four words")
if re.search("[\U0001F000-\U0001FAFF☀-➿️]", text):
    problems.append("an emoji")
if re.search(r"\b(?:src|href)=\"(?:https?:)?//[^\"]+\.(?:js|css)\b", text):
    problems.append("an external script or stylesheet URL")
print("\n".join(problems) if problems else "ok")
PY
)"
if [ "$out" = "ok" ]; then ok "markup, tabs, anchors, schemes, no external assets, no emoji"; else bad "page problems:
$out"; fi

echo "== the cache tab's defaults are the options' defaults =="
# The generated block covers the toggles only; the cache tab's table is hand
# written, and it once said the project's cache was on by default and gave two
# push defaults wrong (found 2026-12-20). The expected values are read from
# the option declarations, never from the page.
if ! command -v nix >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
  skip "the cache defaults: nix and jq are needed to evaluate the options"
else
  H="$(nix eval --json --file "$W/test/lib/hosts.nix" hosts 2>/dev/null | jq -r '.[0] // empty')"
  D="$(nix eval --json "path:$W#darwinConfigurations.\"$H\".options.sc.cache" --apply 'o: {
      substituters = o.substituters.default; community = map (c: c.url) o.community.default;
      pushEnable = o.push.enable.default; pushCache = o.push.cache.default;
      tokenSecret = o.push.tokenSecret.default; pushPublic = o.push.public.default; }' 2>/dev/null)"
  if [ -z "$H" ] || [ -z "$D" ]; then bad "the cache options did not evaluate (host '$H')"
  else
    out="$(DEFAULTS="$D" python3 -I - "$PAGE" <<'PY'
import json, os, re, sys
d = json.loads(os.environ["DEFAULTS"])
page = open(sys.argv[1], encoding="utf-8").read()
def cell(opt):
    m = re.search(r"<tr><td><code>%s</code></td><td>(.*?)</td>" % re.escape(opt), page, re.S)
    return re.sub(r"<[^>]+>", "", m.group(1)) if m else None
problems = []
def want(opt, ok, why):
    c = cell(opt)
    if c is None: problems.append("no row for " + opt)
    elif not ok(c): problems.append("%s: the page says %r, %s" % (opt, c, why))
want("sc.cache.substituters", (lambda c: "none" in c) if d["substituters"] == [] else (lambda c: False), "the option's default is %r" % d["substituters"])
want("sc.cache.community", lambda c: all(u in c for u in d["community"]), "the option's default is %r" % d["community"])
want("sc.cache.push.enable", lambda c: c.strip() == ("on" if d["pushEnable"] else "off"), "the option's default is %r" % d["pushEnable"])
want("sc.cache.push.cache", lambda c: d["pushCache"] in c, "the option's default is %r" % d["pushCache"])
want("sc.cache.push.tokenSecret", lambda c: d["tokenSecret"] in c, "the option's default is %r" % d["tokenSecret"])
want("sc.cache.push.public", lambda c: c.strip() == ("true" if d["pushPublic"] else "false"), "the option's default is %r" % d["pushPublic"])
print("\n".join(problems) if problems else "ok")
PY
)"
    if [ "$out" = "ok" ]; then ok "every cache option's default on the page is the option's own"; else bad "cache defaults differ from the options:
$out"; fi
  fi
fi

echo
echo "public-page: $PASS passed, $FAIL failed, $SKIP skipped"
[ "$FAIL" -eq 0 ]
