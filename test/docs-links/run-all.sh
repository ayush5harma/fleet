#!/usr/bin/env bash
# Every relative link in a Markdown file leads to a file and a heading that
# exist, and so does every path that CLAUDE.md and AGENTS.md name: an
# instruction that points at a suite nobody can find protects nothing.
#
#   bash test/docs-links/run-all.sh
#
# Then the checker itself, on a scratch tree with one of each fault. Needs
# python3 and git; no network, so links to other sites are not followed.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
for t in python3 git; do command -v "$t" >/dev/null 2>&1 || { echo "SKIP: $t is not installed"; exit 77; }; done
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
is() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; else FAIL=$((FAIL+1)); printf '  FAIL  %s\n        want: %s\n        got:  %s\n' "$1" "$3" "$2"; fi; }

cat >"$T/check.py" <<'PY'
import os, re, subprocess, sys
os.chdir(sys.argv[1])
tracked = subprocess.check_output(["git", "ls-files"], text=True).splitlines()

def slug(heading):   # GitHub's: the text of links, no punctuation, spaces as hyphens
    heading = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", heading).replace("`", "").strip().lower()
    return re.sub(r"[^\w\- ]", "", heading).replace(" ", "-")

def prose(path):     # the lines outside code fences
    fenced = False
    for line in open(path, encoding="utf-8"):
        if line.lstrip().startswith("```"): fenced = not fenced
        elif not fenced: yield line

def anchors(path):
    seen, found = {}, set()
    for line in prose(path):
        m = re.match(r"#+ (.*)", line)
        if m:
            s = slug(m[1]); n = seen.get(s, 0); seen[s] = n + 1
            found.add(f"{s}-{n}" if n else s)
    return found

links = 0
for f in tracked:
    if not f.endswith(".md"): continue
    for m in re.finditer(r"\]\(([^)\s]+)\)", "".join(prose(f))):
        if re.match(r"[a-z]+:", m[1]): continue
        links += 1
        path, _, anchor = m[1].partition("#")
        target = os.path.normpath(os.path.join(os.path.dirname(f), path)) if path else f
        if not os.path.exists(target): print(f"{f}: {m[1]}: no such file")
        elif anchor and target.endswith(".md") and anchor not in anchors(target): print(f"{f}: {m[1]}: no such heading")

# What the agents' files name in backticks: a path, or a suite in [brackets].
named = 0
for f in ("CLAUDE.md", "AGENTS.md"):
    if f not in tracked: continue
    text = "".join(prose(f))
    paths = [p for p in re.findall(r"`([\w.\-]+(?:/[\w.\-]+)+/?)`", text) if p.split("/")[0] in ("docs", "hosts", "scripts", "template", "test")]
    suites = [s for group in re.findall(r"\[(`[^\]]+`)\]", text) for s in re.findall(r"`([^`]+)`", group)]
    for p in paths + ["test/" + s for s in suites]:
        named += 1
        if not os.path.exists(p): print(f"{f}: {p}: no such file")
print(f"links={'some' if links else 'none'} named={'some' if named else 'none'}")
PY

is "every link and every named path exists" "$(python3 -I "$T/check.py" "$W" 2>&1)" "links=some named=some"

R="$T/repo"; mkdir -p "$R/docs"; git -C "$T" init -q repo
# shellcheck disable=SC2016  # backticks are Markdown here
printf '# One\n[a](docs/b.md#there) [b](docs/b.md#gone) [c](docs/none.md) [d](#one)\n```\n[e](in/code.md)\n```\n' >"$R/README.md"
printf '# There\n' >"$R/docs/b.md"
# shellcheck disable=SC2016
printf 'See `docs/b.md` and `docs/lost.md`. [`no-suite`]\n' >"$R/CLAUDE.md"
git -C "$R" add -A
is "a checker that finds one of each fault" "$(python3 -I "$T/check.py" "$R" 2>&1)" "README.md: docs/b.md#gone: no such heading
README.md: docs/none.md: no such file
CLAUDE.md: docs/lost.md: no such file
CLAUDE.md: test/no-suite: no such file
links=some named=some"

echo "docs-links: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
