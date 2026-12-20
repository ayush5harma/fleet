#!/usr/bin/env bash
# fleetCatalogue (issue #301, round 3, contract 1): what a chooser reads to
# let someone pick the parts of this flake a Mac takes.
#
# What must hold, and why:
#   - every sc.features toggle a real host evaluates is in the catalogue, and
#     nothing else is: the catalogue is read from the option declarations,
#     so this also catches the catalogue's own evaluation drifting from the
#     one a host gets (it evaluates sc.nix on its own);
#   - every feature has a non-empty description, group, probe and a boolean
#     default; a probe parses as shell; no feature falls into the "other"
#     group, which is where one lands that hosts/common/catalogue.nix has not
#     classified yet (a new toggle without a group, requires or probe of its
#     own fails here rather than reaching a chooser unexplained);
#   - `requires` names only real features and closes over every preset: a
#     preset that turns a feature on also turns on what it needs;
#   - presets name only real features; minimal is exactly the toggles that
#     default to true (what a Mac with no role gets), minimal is inside
#     recommended, and neither carries a feature marked `caution`;
#   - every shared app of app-sources.json is there under the name
#     sc.apps.skip takes, with a description, group and boolean default.
# Evaluation only: nothing is built or switched.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
. "$W/test/lib/hosts.sh"
cd "$W" || exit 1

if ! nix eval --json .#fleetCatalogue > "$T/cat.json" 2> "$T/err"; then
  echo "  FAIL  nix eval .#fleetCatalogue"; tail -20 "$T/err"; exit 1
fi
if ! nix eval --json ".#darwinConfigurations.\"$REG_ANY\".options.sc.features" \
     --apply builtins.attrNames > "$T/host.json" 2> "$T/err"; then
  echo "  FAIL  evaluating a declared host's sc.features"; tail -20 "$T/err"; exit 1
fi
jq '.apps | keys' app-sources.json > "$T/apps.json"

python3 - "$T/cat.json" "$T/host.json" "$T/apps.json" <<'PY'
import json, subprocess, sys
cat = json.load(open(sys.argv[1]))
host = set(json.load(open(sys.argv[2])))
keys = json.load(open(sys.argv[3]))
F, P, A = cat["features"], cat["presets"], cat["apps"]
passed = failed = 0
def check(name, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1; print(f"  PASS  {name}")
    else:
        failed += 1; print(f"  FAIL  {name}" + (f" ({detail})" if detail else ""))

names = set(F)
check("every toggle a host evaluates is in the catalogue", host <= names, sorted(host - names))
check("the catalogue names no toggle a host lacks", names <= host, sorted(names - host))
for n, f in sorted(F.items()):
    ok = (isinstance(f.get("description"), str) and f["description"].strip()
          and isinstance(f.get("group"), str) and f["group"] and f["group"] != "other"
          and isinstance(f.get("probe"), str) and f["probe"].strip()
          and isinstance(f.get("default"), bool)
          and isinstance(f.get("requires"), list)
          and ("caution" not in f or (isinstance(f["caution"], str) and f["caution"].strip())))
    check(f"{n}: description, group, probe, default, requires", ok)
    parse = subprocess.run(["bash", "-n", "-c", f.get("probe", "")], capture_output=True)
    check(f"{n}: probe parses as shell", parse.returncode == 0, parse.stderr.decode().strip())
    unknown = [r for r in f.get("requires", []) if r not in names]
    check(f"{n}: requires names real features", not unknown, unknown)

for p in ("minimal", "recommended", "everything"):
    check(f"preset {p} exists", p in P)
for p, members in P.items():
    bad = [m for m in members if m not in names]
    check(f"preset {p} names only real features", not bad, bad)
    s = set(members)
    missing = sorted({r for m in members if m in F for r in F[m]["requires"]} - s)
    check(f"preset {p}: requires closes", not missing, missing)
defaults = sorted(n for n, f in F.items() if f["default"])
check("minimal is exactly what a Mac with no role gets", sorted(P["minimal"]) == defaults,
      f"minimal {sorted(P['minimal'])} defaults {defaults}")
check("minimal is inside recommended", set(P["minimal"]) <= set(P["recommended"]))
check("recommended is inside everything", set(P["recommended"]) <= set(P["everything"]))
for p in ("minimal", "recommended"):
    risky = sorted(m for m in P[p] if "caution" in F.get(m, {}))
    check(f"preset {p} carries no caution feature", not risky, risky)

# terminalTmux is not in the default preset (2026-12-11): once every Terminal
# window is a tmux pane, a hand-typed `nix-switch` answers to tmux and runs
# without Terminal's Full Disk Access (21 warnings measured on 2026-12-10).
check("everything carries terminalTmux", "terminalTmux" in P["everything"])
check("recommended does not carry terminalTmux", "terminalTmux" not in P["recommended"])
check("recommended still carries terminalProfile", "terminalProfile" in P["recommended"])
check("terminalTmux does not require terminalProfile (an adopter may use their own profile)",
      "terminalProfile" not in F.get("terminalTmux", {}).get("requires", []))

stems = {k.split("/")[-1].split(".")[0] for k in keys if k.startswith("common/")}
check("every shared app is in the catalogue", stems <= set(A), sorted(stems - set(A)))
for n, a in sorted(A.items()):
    check(f"app {n}: description, group, default",
          isinstance(a.get("description"), str) and a["description"].strip()
          and isinstance(a.get("group"), str) and a["group"]
          and isinstance(a.get("default"), bool))

print(f"catalogue: {passed} passed, {failed} failed")
sys.exit(1 if failed else 0)
PY
rc=$?
# What a flake built on this one gets by default (2026-12-13): its own file.
bash "$W/test/catalogue/adopter.sh"; st=$?
if [ "$st" -eq 77 ]; then [ "$rc" -ne 0 ] || rc=77; elif [ "$st" -ne 0 ]; then rc=1; fi
exit "$rc"
