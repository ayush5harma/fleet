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
#     stylesheet, no emoji;
#   - its links into README.md and docs/*.md name headings that exist;
#   - the files the Start tab shows are files Nix accepts, for a folder in
#     iCloud Drive and for one in git, whatever is typed into the tab.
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
cat >"$T/check-1.py" <<'PY'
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
want = ["home", "start", "choose", "fresh", "customise", "cache", "agents", "daily", "reference", "contribute"]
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
out="$(python3 "$T/check-1.py" "$PAGE")"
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
    cat >"$T/check-2.py" <<'PY'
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
    out="$(DEFAULTS="$D" python3 -I "$T/check-2.py" "$PAGE")"
    if [ "$out" = "ok" ]; then ok "every cache option's default on the page is the option's own"; else bad "cache defaults differ from the options:
$out"; fi
  fi
fi

echo "== links into the README and the guides name real headings =="
# GitHub makes a heading's anchor from its text; a renamed heading breaks the
# link without breaking anything else.
cat >"$T/check-3.py" <<'PY'
import os, re, sys
root = sys.argv[1]
def anchors(path):
    seen, out, fenced = {}, set(), False
    for line in open(path, encoding="utf-8"):
        if line.startswith("```"):
            fenced = not fenced
        m = None if fenced else re.match(r"#{1,6}\s+(.*?)\s*$", line)
        if not m:
            continue
        s = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", m.group(1)).lower()
        s = re.sub(r"[^\w\- ]", "", s).replace(" ", "-")
        n = seen.get(s, 0); seen[s] = n + 1
        out.add(s if n == 0 else "%s-%d" % (s, n))
    return out
page = open(os.path.join(root, "docs/index.html"), encoding="utf-8").read()
repo = r"https://github\.com/ayush5harma/fleet"
links = [("README.md", a) for a in re.findall(repo + r"#([\w-]+)", page)]
links += [(f, a) for f, a in re.findall(repo + r"/blob/main/([\w./-]+\.md)(?:#([\w-]+))?", page)]
# The Start tab's own links: a page under docs/ and a heading of it.
links += [("docs/" + f, a) for f, a in re.findall(r'doc: "([\w.-]+\.md)#([\w-]+)"', page)]
known, problems = {}, []
for f, a in links:
    path = os.path.join(root, f)
    if not os.path.exists(path):
        problems.append("no file " + f); continue
    if f not in known:
        known[f] = anchors(path)
    if a and a not in known[f]:
        problems.append("%s has no heading #%s" % (f, a))
if len(links) < 20:
    problems.append("only %d links found: the page changed shape and this check reads nothing" % len(links))
print("\n".join(sorted(set(problems))) if problems else "ok")
PY
out="$(python3 -I "$T/check-3.py" "$W")"
if [ "$out" = "ok" ]; then ok "every link into README.md and docs/ resolves"; else bad "broken links:
$out"; fi

echo "== the Start tab's files are files Nix accepts =="
# The tab builds its examples from what the reader types. This writes them
# out as it shows them, with input that needs quoting, beside the template's
# own flake.nix (the tab's is marked as shortened), and evaluates the result.
if ! command -v node >/dev/null 2>&1 || ! command -v nix >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
  skip "the Start tab's files: node, nix and jq are needed"
else
  python3 -I - "$PAGE" > "$T/model.js" <<'PY'
import re, sys
print("globalThis.window = {};")
print(re.search(r'<script id="sx-model">(.*?)</script>', open(sys.argv[1], encoding="utf-8").read(), re.S).group(1))
PY
  cat >> "$T/model.js" <<'JS'
const fs = require("fs"), path = require("path"), M = window.fleetStart, [out, place] = process.argv.slice(2);
const state = { host: ' 2nd "Mac"; ', user: "Ada$(id)", name: 'A "B" ${c} \\d', place };
/* Each goal changes one file, so one folder can hold every goal's change. */
for (const f of M.FILES.filter(x => !x.shown)) {
  const goal = f.id === "host" ? (place === "git" ? "restore" : "app") : (M.GOALS.find(g => g.file === f.id && g.id !== "setup") || M.GOALS[0]).id;
  const to = path.join(out, f.path(state));
  fs.mkdirSync(path.dirname(to), { recursive: true });
  fs.writeFileSync(to, f.lines({ ...state, goal }).map(l => l.add === undefined ? l : l.add).join("\n") + "\n");
}
for (const g of M.GOALS) if (!M.FILES.some(f => f.id === g.file)) throw new Error("goal " + g.id + " opens no file");
process.stdout.write(M.steps(state).map(s => s[2]).concat(M.restore(state)).join("\n"));
JS
  for place in icloud git; do
    D="$T/start-$place"; mkdir -p "$D"; cp "$W/template/starter/flake.nix" "$D/flake.nix"
    cmds="$(node "$T/model.js" "$D" "$place" 2>"$T/err")" || { bad "$place: the tab's model does not run: $(tail -3 "$T/err")"; continue; }
    if printf '%s\n' "$cmds" | bash -n 2>"$T/err"; then ok "$place: the commands parse"; else bad "$place: the commands do not parse: $(cat "$T/err")"; fi
    saysnt "$place: what was typed cannot add a command" "$cmds" ";"
    got="$(nix --extra-experimental-features 'nix-command flakes' eval --json --override-input fleet "path:$W" "path:$D#darwinConfigurations" --apply 'c: {
        hosts = builtins.attrNames c;
        drv = map (h: builtins.match ".*[.]drv" h.system.drvPath != null) (builtins.attrValues c);
        user = c."2nd-Mac".config.system.primaryUser;
        features = { inherit (c."2nd-Mac".config.sc.features) appInstallers bootstrapCopy; };
      }' 2>"$T/err")"
    if [ -z "$got" ]; then bad "$place: Nix refuses the files: $(tail -4 "$T/err")"; continue; fi
    want_app=true; want_copy=false; if [ "$place" = git ]; then want_app=false; want_copy=true; fi
    if printf '%s' "$got" | jq -e --argjson a "$want_app" --argjson b "$want_copy" \
        '.hosts == ["2nd-Mac", "second-mac"] and .drv == [true, true] and .user == "adaid" and .features == { appInstallers: $a, bootstrapCopy: $b }' >/dev/null; then
      ok "$place: both Macs evaluate, with the feature the goal turned on"
    else bad "$place: evaluated to $got"; fi
  done
fi

echo "---------------- the keys table names every Option key tmux binds ----------------"
# The owner reads the keys from the page (2026-12-28: "or I will forget
# them"). Each row of the table carries the tmux key names it documents in
# data-keys; the set must equal what the two key files bind with `bind -n`,
# so a key added or removed without its row fails here, in both directions.
bound="$(sed -nE 's/^bind -n (M-[^ ]+) .*/\1/p' "$W/hosts/common/home/tmux-keys.conf" "$W/hosts/common/home/tmux-panes.conf" 2>/dev/null \
  | sed 's/^M-\\\(.\)$/M-\1/' | LC_ALL=C sort -u)"
documented="$(python3 - "$PAGE" <<'PY' | LC_ALL=C sort -u
import html, re, sys
page = open(sys.argv[1], encoding="utf-8").read()
for row in re.findall(r'<tr data-keys="([^"]*)"', page):
    for key in html.unescape(row).split():
        print(key)
PY
)"
[ -n "$bound" ] && ok "the key files bind Option keys ($(printf '%s\n' "$bound" | wc -l | tr -d ' '))" || bad "no bind -n M- line found in the key files"
missing="$(LC_ALL=C comm -23 <(printf '%s\n' "$bound") <(printf '%s\n' "$documented") | tr '\n' ' ')"
extra="$(LC_ALL=C comm -13 <(printf '%s\n' "$bound") <(printf '%s\n' "$documented") | tr '\n' ' ')"
[ -z "$missing" ] && ok "every bound key has a row on the page" || bad "bound but not on the page: $missing"
[ -z "$extra" ] && ok "the page documents no key that is not bound" || bad "on the page but not bound: $extra"

echo
echo "public-page: $PASS passed, $FAIL failed, $SKIP skipped"
[ "$FAIL" -eq 0 ]
