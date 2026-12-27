#!/usr/bin/env bash
# A Mac's own vendor apps live in hosts/<host>/app-sources.json, beside the
# registry entry that declares the Mac, and the root app-sources.json keeps
# what every Mac gets. merge_manifest_layers (scripts/lib/installers.sh) folds
# every host file into one manifest before fetch-installers and install-apps
# read it, so everything after the merge still sees "<host>/<File>" keys and
# an "unmanaged" block per host.
#
# What must hold, and why:
#   - a host file that cannot be read as one FAILS the run. Reading it as "no
#     entries" would make every app it declares look unmanaged, and a host in
#     mode "uninstall" would then trash them;
#   - a key declared twice (root and host file) fails rather than letting one
#     silently win;
#   - the custom file still overrides a host entry by its full key;
#   - a tree with no host files is left exactly as it was (every fixture in
#     the other installer suites is such a tree).
set -u
# Not this Mac's own sc.apps.skip: with one set, the manifest is rewritten and
# "left alone" was never true here, while CI was green (2026-12-27).
export SC_PATHS_ENV=/nonexistent; unset SC_APPS_SKIP
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $(printf '%s' "$2" | head -3))" ;; esac; }

command -v jq >/dev/null 2>&1 || { echo "  SKIP  no jq on PATH"; exit 77; }

# tree <name>: a scratch checkout with a root manifest; prints its path.
tree() {
  local d="$T/$1"; mkdir -p "$d"
  cat > "$d/app-sources.json" <<'EOF'
{
  "_comment": ["kept"],
  "apps": {
    "common/Shared.dmg": { "url": "https://example.com/shared.dmg", "produces": ["Shared.app"] },
    "common/Last.pkg":   { "url": "https://example.com/last.pkg", "produces": ["Last.app"] }
  },
  "unmanaged": { "_comment": ["kept too"], "common": { "leave": ["Shared.app"] } }
}
EOF
  printf '%s' "$d"
}
host_file() { mkdir -p "$1/hosts/$2"; cat > "$1/hosts/$2/app-sources.json"; }

# merge <tree>: runs the function the way both scripts do. Prints the merged
# manifest's path on fd 1 ("-" when the manifest was left alone); the
# function's own messages go to $T/err; the exit status is the function's.
merge() {
  ( # shellcheck disable=SC1091
    . "$W/scripts/lib/installers.sh"
    MANIFEST="$1/app-sources.json"; MERGED_MANIFEST=""
    merge_manifest_layers 2>"$T/err" || exit 1
    if [ "$MANIFEST" = "$1/app-sources.json" ]; then echo -; else cp "$MANIFEST" "$T/merged.json"; rm -f "$MERGED_MANIFEST"; echo "$T/merged.json"; fi )
}
q() { jq -r "$1" "$T/merged.json"; }

echo "== no host files: the manifest is left alone"
D="$(tree plain)"
is "nothing to fold" "$(merge "$D")" "-"
mkdir -p "$D/hosts/empty"
is "a host folder without the file is not a host manifest" "$(merge "$D")" "-"

echo "== two hosts"
D="$(tree two)"
host_file "$D" alpha <<'EOF'
{ "_comment": ["a host's own note"],
  "apps": { "One.dmg": { "url": "https://example.com/one.dmg", "produces": ["One.app"], "sha256": "aa" } },
  "unmanaged": { "mode": "uninstall", "leave": ["Kept.app"] } }
EOF
host_file "$D" beta <<'EOF'
{ "apps": { "Two.pkg": { "url": "https://example.com/two.pkg" } } }
EOF
out="$(merge "$D")"; is "the merge succeeds" "$out" "$T/merged.json"
is "every app, the shared ones first and in their order" "$(q '.apps | keys_unsorted | join(" ")')" "common/Shared.dmg common/Last.pkg alpha/One.dmg beta/Two.pkg"
is "a host entry keeps its fields" "$(q '.apps["alpha/One.dmg"] | [.url, .sha256, .produces[0]] | join(" ")')" "https://example.com/one.dmg aa One.app"
is "the host's unmanaged block lands under its name" "$(q '.unmanaged.alpha | [.mode, .leave[0]] | join(" ")')" "uninstall Kept.app"
is "a host that declares none gets none" "$(q '.unmanaged | has("beta")')" "false"
is "the shared block is kept" "$(q '.unmanaged.common.leave[0]')" "Shared.app"
is "and so are the root's other keys" "$(q '[._comment[0], .unmanaged._comment[0]] | join(" | ")')" "kept | kept too"
is "a host file's own comment does not replace the root's" "$(q '._comment | length')" "1"

echo "== the custom file overrides a host entry by its full key"
cat > "$D/app-sources.custom.json" <<'EOF'
{ "apps": { "alpha/One.dmg": { "url": "https://mirror.example/one.dmg" }, "beta/Extra.dmg": { "path": "/tmp/extra.dmg" } } }
EOF
merge "$D" >/dev/null
is "its url wins and is fetched direct" "$(q '.apps["alpha/One.dmg"] | [.url, .resolver] | join(" ")')" "https://mirror.example/one.dmg direct"
is "the host entry's other fields stay" "$(q '.apps["alpha/One.dmg"].produces[0]')" "One.app"
is "a custom entry for a host is added" "$(q '.apps["beta/Extra.dmg"].resolver')" "file"
printf 'not json\n' > "$D/app-sources.custom.json"
out="$(merge "$D")"; is "a broken custom file is ignored, the host files are not" "$out" "$T/merged.json"
is "the host entries are still there" "$(q '.apps | has("alpha/One.dmg") and has("beta/Two.pkg")')" "true"
has "and the warning names the custom file" "$(cat "$T/err")" "app-sources.custom.json"
rm -f "$D/app-sources.custom.json"

echo "== a host file that cannot be trusted fails the run"
refused() {  # refused <title> <tree> <needle in the message>
  local out rc; out="$(merge "$2")"; rc=$?
  if [ "$rc" -ne 0 ] && [ -z "$out" ]; then ok "$1: refused"; else bad "$1: not refused (rc=$rc, out='$out')"; fi
  has "$1: the message says why" "$(cat "$T/err")" "$3"
}
D="$(tree broken)"; host_file "$D" alpha <<<'{ "apps": '
refused "not JSON" "$D" "hosts/alpha/app-sources.json"
D="$(tree notobj)"; host_file "$D" alpha <<<'{ "apps": ["One.dmg"] }'
refused "apps is not an object" "$D" "hosts/alpha/app-sources.json"
D="$(tree entry)"; host_file "$D" alpha <<<'{ "apps": { "One.dmg": "https://example.com/one.dmg" } }'
refused "an entry is not an object" "$D" "hosts/alpha/app-sources.json"
D="$(tree slash)"; host_file "$D" alpha <<<'{ "apps": { "alpha/One.dmg": { "url": "https://example.com/one.dmg" } } }'
refused "a key that carries a folder" "$D" "file name"
D="$(tree unm)"; host_file "$D" alpha <<<'{ "unmanaged": ["Kept.app"] }'
refused "unmanaged is not an object" "$D" "hosts/alpha/app-sources.json"
D="$(tree typo)"; host_file "$D" alpha <<<'{ "app": { "One.dmg": { "url": "https://example.com/one.dmg" } }, "unmanaged": { "mode": "uninstall" } }'
refused "a key it does not know (a typo for apps would read as no apps)" "$D" "hosts/alpha/app-sources.json"
D="$(tree twovals)"; host_file "$D" alpha <<<'{} { "apps": { "One.dmg": { "url": "https://example.com/one.dmg" } } }'
refused "two JSON values in one file" "$D" "hosts/alpha/app-sources.json"
D="$(tree nullapps)"; host_file "$D" alpha <<<'{ "apps": null }'
refused "apps that is null" "$D" "hosts/alpha/app-sources.json"
D="$(tree common)"; host_file "$D" common <<<'{ "apps": { "One.dmg": { "url": "https://example.com/one.dmg" } } }'
refused "a host folder named common" "$D" "common"
D="$(tree twice)"
jq '.apps["alpha/One.dmg"] = { "url": "https://example.com/root.dmg" }' "$D/app-sources.json" > "$D/x" && mv "$D/x" "$D/app-sources.json"
host_file "$D" alpha <<<'{ "apps": { "One.dmg": { "url": "https://example.com/one.dmg" } } }'
refused "an app declared in the root and in the host file" "$D" "alpha/One.dmg"
D="$(tree twiceu)"
jq '.unmanaged.alpha = { "mode": "report" }' "$D/app-sources.json" > "$D/x" && mv "$D/x" "$D/app-sources.json"
host_file "$D" alpha <<<'{ "unmanaged": { "mode": "uninstall" } }'
refused "an unmanaged block declared in both" "$D" "unmanaged"

echo "== a root that still lists a host's apps itself keeps working"
D="$(tree legacy)"
jq '.apps["alpha/Old.dmg"] = { "url": "https://example.com/old.dmg" } | .unmanaged.alpha = { "mode": "report" }' "$D/app-sources.json" > "$D/x" && mv "$D/x" "$D/app-sources.json"
host_file "$D" beta <<<'{ "apps": { "Two.pkg": { "url": "https://example.com/two.pkg" } } }'
merge "$D" >/dev/null
is "both ways of declaring a host's app are read" "$(q '.apps | has("alpha/Old.dmg") and has("beta/Two.pkg")')" "true"

echo "== the two scripts read the folded manifest"
D="$(tree e2e)"
host_file "$D" alpha <<<'{ "apps": { "One.dmg": { "url": "https://example.com/one.dmg", "produces": ["One.app"] } }, "unmanaged": { "mode": "report", "leave": [] } }'
host_file "$D" beta <<<'{ "apps": { "Two.pkg": { "url": "https://example.com/two.pkg", "produces": ["Two.app"] } } }'
mkdir -p "$T/home" "$T/cache/common" "$T/cache/alpha" "$T/apps" "$T/tmp"
if bash -c '[ "${BASH_VERSINFO[0]}" -ge 4 ]'; then
  out="$(HOME="$T/home" APPS_ROOT="$T/apps" TMPDIR="$T/tmp" bash "$W/scripts/fetch-installers.sh" --dry-run --no-manual --host alpha "$D/app-sources.json" "$T/cache" 2>&1)"
  has "fetch-installers sees this host's entry" "$out" "alpha/One.dmg"
  has "and the shared one" "$out" "common/Shared.dmg"
  case "$out" in *"beta/Two.pkg:"*) bad "fetch-installers would fetch another host's entry" ;; *) ok "another host's entry is not fetched" ;; esac
  has "it is counted as another host's" "$out" "1 for other hosts skipped"
  # install-apps reads the host's unmanaged block: its reconcile walks the real
  # /Applications (a dry run changes nothing), and the wording of an unmanaged
  # app's line differs by mode. "uninstall" is declared only in the host file,
  # so that wording proves the fold reached the script. A Mac with no
  # unmanaged app at all prints no such line and cannot show it.
  mkdir -p "$T/home/.local/state/nix-app-installer/installed"
  host_file "$D" alpha <<<'{ "apps": { "One.dmg": { "url": "https://example.com/one.dmg", "produces": ["One.app"] } }, "unmanaged": { "mode": "uninstall", "leave": [] } }'
  out="$(HOME="$T/home" bash "$W/scripts/install-apps.sh" --dry-run --manifest "$D/app-sources.json" --host alpha "$T/cache" 2>&1)"
  case "$out" in
    *"not installed by this flake"*) has "install-apps takes the mode from the host file" "$out" "unmanaged.alpha.leave" ;;
    *) echo "  SKIP  install-apps and the host's mode (no unmanaged app on this Mac to show it)" ;;
  esac
  host_file "$D" gamma <<<'{ "apps": '
  out="$(HOME="$T/home" APPS_ROOT="$T/apps" TMPDIR="$T/tmp" bash "$W/scripts/fetch-installers.sh" --dry-run --no-manual --host alpha "$D/app-sources.json" "$T/cache" 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ]; then ok "fetch-installers stops on a broken host file"; else bad "fetch-installers ran past a broken host file"; fi
  has "naming it" "$out" "hosts/gamma/app-sources.json"
  out="$(HOME="$T/home" bash "$W/scripts/install-apps.sh" --dry-run --manifest "$D/app-sources.json" --host alpha "$T/cache" 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ]; then ok "install-apps stops on a broken host file"; else bad "install-apps ran past a broken host file"; fi
  has "naming it too" "$out" "hosts/gamma/app-sources.json"
  rm -rf "$D/hosts/gamma"
else
  echo "  SKIP  the two scripts need bash 4 or newer on PATH"
fi

echo "== the committed manifests"
ROOT_KEYS="$(jq -r '[.apps | keys[] | split("/")[0]] | unique | join(" ")' "$W/app-sources.json")"
is "the root manifest holds shared apps only" "$ROOT_KEYS" "common"
is "and a shared unmanaged block only" "$(jq -r '.unmanaged | del(._comment) | keys | join(" ")' "$W/app-sources.json")" "common"
# The committed tree without the owner's custom file: this test must not read it.
mkdir -p "$T/real"; cp "$W/app-sources.json" "$T/real/"
n=0
for f in "$W"/hosts/*/app-sources.json; do
  [ -f "$f" ] || continue
  h="$(basename "$(dirname "$f")")"; mkdir -p "$T/real/hosts/$h"; cp "$f" "$T/real/hosts/$h/"; n=$((n+1))
done
if [ "$n" -gt 0 ]; then
  out="$(merge "$T/real")"; is "the committed host files fold ($n)" "$out" "$T/merged.json"
  is "every folded key is a shared one or a host folder's" "$(q '[.apps | keys[] | split("/") | length] | unique | join(" ")')" "2"
else
  ok "no host declares apps of its own"
fi

printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
