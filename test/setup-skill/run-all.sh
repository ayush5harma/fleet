#!/usr/bin/env bash
# The setup skill (.claude/skills/build-my-fleet) sends a newcomer to commands,
# flags, features, options and files by name: every one of them has to exist,
# or the first thing they meet is a command that is not there.
#
#   bash test/setup-skill/run-all.sh
#
# Then the checker itself, on a skill with one of each fault. Needs python3 and
# git; no network and no Nix. Links are checked here too, though docs-links
# does that for every Markdown file, so that this suite says it all at once.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
for t in python3 git; do command -v "$t" >/dev/null 2>&1 || { echo "SKIP: $t is not installed"; exit 77; }; done
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
is() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; else FAIL=$((FAIL+1)); printf '  FAIL  %s\n        want: %s\n        got:  %s\n' "$1" "$3" "$2"; fi; }

SKILL=.claude/skills/build-my-fleet/SKILL.md
bash "$W/scripts/public-page-inventory.sh" --no-nix --kind feature | cut -f2 >"$T/features"

cat >"$T/check.py" <<'PY'
import os, re, sys
root, skill, features = sys.argv[1], sys.argv[2], set(open(sys.argv[3]).read().split())
os.chdir(root)
def read(p):
    return open(p, encoding="utf-8").read() if os.path.isfile(p) else ""
text = read(skill)
head = re.match(r"---\n(.*?)\n---\n", text, re.S)
fields = dict(l.split(": ", 1) for l in head[1].splitlines() if ": " in l) if head else {}
if fields.get("name") != os.path.basename(os.path.dirname(skill)) or not fields.get("description"):
    print("the front matter needs the folder's name and a description")

def slug(h):
    h = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", h).replace("`", "").strip().lower()
    return re.sub(r"[^\w\- ]", "", h).replace(" ", "-")
for m in re.finditer(r"\]\(([^)\s]+)\)", text):
    if re.match(r"[a-z]+:", m[1]):
        continue
    path, _, anchor = m[1].partition("#")
    target = os.path.normpath(os.path.join(os.path.dirname(skill), path)) if path else skill
    heads = {slug(h) for h in re.findall(r"^#+ (.*)", read(target), re.M)}
    if not os.path.exists(target) or (anchor and anchor not in heads):
        print(f"link: {m[1]}")

fence = re.compile(r"^```\w*\n(.*?)^```", re.M | re.S)
fenced = fence.findall(text)
spans = [" ".join(s.split()) for s in re.findall(r"`([^`\n]+(?:\n[^`\n]+)?)`", fence.sub("", text))]
words = " ".join(spans + fenced)

# Flags: a case label of one of fleet's scripts named here, or one of Nix's and git's.
labels = set()
for s in ("fleet-init", "nix-switch", "bootstrap"):
    for l in read(f"scripts/{s}.sh").splitlines():
        arm = re.match(r"\s*((?:-{1,2}[\w=*-]+\|?)+)\)", l)
        if arm:
            labels |= set(re.findall(r"(?<![\w-])--[a-z][a-z-]*", arm[1]))
labels |= {"--json", "--dry-run", "--short", "--get", "--global"}
for flag in sorted(set(re.findall(r"(?<![\w-])--[a-z][a-z-]*", words)) - labels):
    print(f"flag: {flag}")

# Files of fleet's own, and files the settings folder or a Mac has.
for p in sorted(set(re.findall(r"(?<![\w/.-])((?:scripts|docs|template|test|hosts/common)/[\w.\-/]+)", words))):
    if not os.path.exists(p):
        print(f"file: {p}")
theirs = {"owner.nix", "registry.nix", "app-sources.json", "paths.env"}
for p in sorted(set(re.findall(r"(?<![\w./-])[\w\-]+\.(?:nix|json|sh|md|env)\b", words))):
    if p not in theirs and not os.path.exists(p) and not os.path.exists(f"scripts/{p}"):
        print(f"file: {p}")

options = "".join(read(os.path.join(d, f)) for d, _, fs in os.walk("hosts/common") for f in fs if f.endswith(".nix"))
for o in sorted(set(re.findall(r"\bsc\.[A-Za-z][\w.]*\w", words))):
    if o not in options and o.removeprefix("sc.features.") not in features:
        print(f"option: {o}")

# A name alone in backticks: a command fleet installs, a feature, a preset, a
# field of the settings, or one of the few other things below.
installed = set(re.findall(r'"\.local/bin/([\w-]+)"', read("hosts/common/home/scripts.nix")))
# `pending` is a shell alias.
installed |= set(re.findall(r'^\s+([a-z][\w-]*)\s+= "', read("hosts/common/home/shell.nix"), re.M))
preset = re.search(r"--preset (minimal[a-z|]+)", read("scripts/fleet-init.sh"))
presets = set(preset[1].split("|")) if preset else set()
declared = read("flake.nix") + options
known = {f for f in ("user", "repoUrl", "cloud.config", "apps")
         if re.search(r"\b" + re.escape(f.split(".")[-1]) + r"\b", declared)}
other = {"arm64", "nix", "git", "sudo", "darwin-rebuild", "SC_SYSTEM_REPO"}
for s in sorted(set(s for s in spans if re.fullmatch(r"[A-Za-z][\w.\-]*", s))):
    if not s.startswith("sc.") and not re.search(r"\.(nix|json|sh|env|md)$", s) and s not in installed | features | presets | known | other:
        print(f"name: {s}")
for line in "\n".join(fenced).splitlines():
    first = line.split()[:1]
    if first and not line.startswith(" ") and first[0] not in {"nix", "bash", "jq", "git"} | installed:
        print(f"command: {first[0]}")
print("checked" if spans and fenced else "nothing to check")
PY

is "everything the skill names exists" "$(python3 -I "$T/check.py" "$W" "$SKILL" "$T/features" 2>&1)" "checked"

R="$T/repo"; mkdir -p "$R/.claude/skills/bad" "$R/scripts" "$R/hosts/common/home"
printf '  case "$1" in\n    --dir) ;;\n  esac\n' >"$R/scripts/fleet-init.sh"
printf '".local/bin/pending" = {\n' >"$R/hosts/common/home/scripts.nix"
# shellcheck disable=SC2016  # backticks are Markdown here
printf -- '---\nname: other\n---\n# One\n[a](#gone) `scripts/none.sh` `sc.nothing.here` `noSuchFeature` `pending` `--dir` `--nope`\n```sh\nfrobnicate --dir x\n```\n' >"$R/.claude/skills/bad/SKILL.md"
is "a checker that finds one of each fault" "$(python3 -I "$T/check.py" "$R" .claude/skills/bad/SKILL.md "$T/features" 2>&1)" "the front matter needs the folder's name and a description
link: #gone
flag: --nope
file: scripts/none.sh
option: sc.nothing.here
name: noSuchFeature
command: frobnicate
checked"

echo "setup-skill: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
