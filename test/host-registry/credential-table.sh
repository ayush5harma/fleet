#!/usr/bin/env bash
# sc.credentials through the real flake (issue #359): the local-only
# credentials sync-credentials keeps are a declaration, rendered to
# /etc/system-config/credential-table. Until 2026-12-03 seven rows scoped to
# one role's name were typed in scripts/lib/credential-files.sh, so a Mac of
# another label could be given none and nobody could take a row away.
# Scratch copies of this checkout with invented hosts, then what the two
# declared Macs render. Evaluation only; nothing is built or switched.
set -u
# shellcheck source=test/host-registry/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
registry_names

entry() { printf '%s = { role = "%s"; system = "aarch64-darwin"; user = "tester"; claudeAccount = "claude@example.org"; personalAccount = "home@example.org"; };' "$1" "$2"; }
is() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$3', got '$2')"; fi; }
# table <flake> <host>: the rendered table without its comment line, on one
# line. A failed evaluation prints nothing; its last error line is in terr.
table() {
  nix eval --raw "$1#darwinConfigurations.\"$2\".config.environment.etc.\"system-config/credential-table\".text" 2>"$T/nix.err" \
    | grep -v '^#' | tr '\n' ' '
}
terr() { grep -E '^[[:space:]]*error: ' "$T/nix.err" | tail -1; }
# broken <flake> <host>: the messages of the failed assertions about sc.credentials.
broken() {
  nix eval --json "$1#darwinConfigurations.\"$2\".config.assertions" \
    --apply 'as: map (a: a.message) (builtins.filter (a: !a.assertion && builtins.match "sc[.]credentials.*" a.message != null) as)' \
    2>"$T/nix.err" || tail -1 "$T/nix.err"
}

echo "== no row is built in, whatever the role is called"
S="$T/creds"; scratch_flake "$S"
printf '{ %s }\n' "$(entry LabMac lab) $(entry HomeMac personal) $(entry DeskMac work)" > "$S/hosts/registry.nix"
for h in LabMac HomeMac DeskMac; do
  is "$h, from its registry entry and its role alone: an empty table, still rendered" "$(table "path:$S" "$h")" "tablepro|0 "
done

echo "== a role's module, or a host's folder, declares them"
cat > "$S/hosts/roles/lab.nix" <<'EOF'
{ ... }: {
  sc.credentials = {
    files = [
      { name = "lab-key"; path = ".lab/key"; mode = "640"; }
      { name = "notes.token"; path = "Library/Application Support/Notes/token"; held = false; }
    ];
    dirs = [ { path = ".lab"; } ];
    tablePro = true;
  };
}
EOF
is "a label of the user's own: its rows in their order, the defaults filled in" "$(table "path:$S" LabMac)" \
   "file|lab-key|.lab/key|640|1 file|notes.token|Library/Application Support/Notes/token|600|0 dir|.lab|700 tablepro|1 "
is "... and no other role's Mac gets them" "$(table "path:$S" DeskMac)" "tablepro|0 "
is "a healthy declaration fails no assertion" "$(broken "path:$S" LabMac)" "[]"
mkdir -p "$S/hosts/DeskMac"
printf '{ ... }: { imports = [ ../common ]; sc.credentials.files = [ { name = "desk"; path = ".desk"; } ]; }\n' > "$S/hosts/DeskMac/default.nix"
is "a host's own folder declares one for that Mac" "$(table "path:$S" DeskMac)" "file|desk|.desk|600|1 tablepro|0 "

echo "== a row the scripts could not read safely fails evaluation"
bad_row() {   # bad_row <label> <the files list>
  printf '{ ... }: { sc.credentials.files = [ %s ]; }\n' "$2" > "$S/hosts/roles/lab.nix"
  local out; out="$(table "path:$S" LabMac)"
  if [ -z "$out" ]; then expect "$1: refused, by the option's name" "$(terr)" 'sc.credentials.files'
  else fail "$1: rendered as '$out'"; fi
}
bad_row "a name with a capital"        '{ name = "Key"; path = ".k"; }'
bad_row "a name starting with a dot"   '{ name = ".k"; path = ".k"; }'
bad_row "a name with a space"          '{ name = "a b"; path = ".k"; }'
bad_row "an absolute path"             '{ name = "k"; path = "/etc/k"; }'
bad_row "a path climbing out"          '{ name = "k"; path = "../k"; }'
bad_row "a path climbing out midway"   '{ name = "k"; path = "a/../../k"; }'
bad_row "a path ending in a slash"     '{ name = "k"; path = ".k/"; }'
bad_row "a path holding the separator" '{ name = "k"; path = ".k|600|1"; }'
bad_row "a path holding a newline"     '{ name = "k"; path = ".k\nx"; }'
bad_row "a path with a . component"    '{ name = "k"; path = "a/./k"; }'
bad_row "a path with an empty component" '{ name = "k"; path = "a//k"; }'
# The path is pasted into the git snapshot's deny patterns.
bad_row "a path holding )"             '{ name = "k"; path = ".k)"; }'
bad_row "a path holding ["             '{ name = "k"; path = "[x"; }'
bad_row "a path holding +"             '{ name = "k"; path = ".a+b/k"; }'
bad_row "a path holding *"             '{ name = "k"; path = ".k*"; }'
bad_row "a mode of four digits"        '{ name = "k"; path = ".k"; mode = "6000"; }'
bad_row "a mode with an 8"             '{ name = "k"; path = ".k"; mode = "680"; }'
printf '{ ... }: { sc.credentials.dirs = [ { path = "/tmp/k"; } ]; }\n' > "$S/hosts/roles/lab.nix"
out="$(table "path:$S" LabMac)"
if [ -z "$out" ]; then expect "a directory outside the home: refused, by the option's name" "$(terr)" 'sc.credentials.dirs'; else fail "a directory outside the home rendered as '$out'"; fi
printf '{ ... }: { sc.credentials.dirs = [ { path = ".k"; mode = "7x0"; } ]; }\n' > "$S/hosts/roles/lab.nix"
out="$(table "path:$S" LabMac)"
if [ -z "$out" ]; then expect "a directory's mode that is no mode: refused, by the option's name" "$(terr)" 'sc.credentials.dirs'; else fail "a directory's mode that is no mode rendered as '$out'"; fi

echo "== two files never share a secret"
printf '{ ... }: { sc.credentials.files = [ { name = "a.b"; path = ".x"; } { name = "a-b"; path = ".y"; } ]; }\n' > "$S/hosts/roles/lab.nix"
out="$(broken "path:$S" LabMac)"
is "two names that become one secret: one failed assertion" "$(jq 'length' <<<"$out" 2>/dev/null)" "1"
expect "... naming the secret" "$out" 'CRED_A_B_B64'
for n in tablepro tablepro-support.zip tablepro-support.prev.zip; do
  printf '{ ... }: { sc.credentials.files = [ { name = "%s"; path = ".x"; } ]; }\n' "$n" > "$S/hosts/roles/lab.nix"
  out="$(broken "path:$S" LabMac)"
  expect "the name $n is TablePro's own: a failed assertion" "$out" "which is TablePro's own"
done

echo "== the two declared Macs: the rows they always had, held on the work role alone"
# The suites' fixture is those rows, typed from the table that stood in
# scripts/lib/credential-files.sh; the Macs' declaration must render the same
# lines, in the same order, on both (the personal Mac needs the names for its
# snapshot deny list and holds none of them).
# shellcheck disable=SC1091
. "$W/test/lib/cred-table.sh"
cred_table_fixture "$T/fx-held" 1; cred_table_fixture "$T/fx-unheld" 0
want_held="$(grep -v '^#' "$T/fx-held" | tr '\n' ' ')"; want_unheld="$(grep -v '^#' "$T/fx-unheld" | tr '\n' ' ')"
# tool_neutral <table on one line>: the name of the table's one directory row
# (".<tool>") written as TOOL wherever it stands.
tool_neutral() {
  local t="$1" d
  d="$(printf '%s' "$t" | tr ' ' '\n' | sed -n 's/^dir|\.\([A-Za-z0-9_-]*\)|.*/\1/p' | head -n 1)"
  [ -z "$d" ] || t="${t//$d/TOOL}"
  printf '%s' "$t"
}
i=0
for h in $REG_HOSTS; do
  i=$((i + 1))
  r="$(nix eval --raw "$W#darwinConfigurations.\"$h\".config.sc.role" 2>/dev/null)"
  # The rows are the private work layer's declaration (private/work), which
  # the public tree does not have: there only the rule below that holds for
  # any host runs (2026-12-04, issue #301).
  if [ ! -d "$W/private/work" ]; then
    skip "declared Mac $i (role $r): the pinned rows are the private work layer's, absent from this tree"
    is "declared Mac $i: no failed assertion about its credentials" "$(broken "$W" "$h")" "[]"
    continue
  fi
  got="$(table "$W" "$h")"
  if [ "$r" = work ]; then want="$want_held"; what="every row held, TablePro on"; else want="$want_unheld"; what="every name known, none held, TablePro off"; fi
  # Compared by digest: a host's declaration is private to its tree. The
  # fixture names an invented tool where the declaration names a real one
  # (2026-12-20: the real name left the public files), so both sides are read
  # with the tool's name, taken from each table's own `dir` row, replaced by
  # one word. Rows, order, modes and held flags are still pinned.
  got="$(tool_neutral "$got")"; want="$(tool_neutral "$want")"
  if [ -n "$got" ] && [ "$(printf '%s' "$got" | shasum -a 256)" = "$(printf '%s' "$want" | shasum -a 256)" ]; then pass "declared Mac $i (role $r): $what"
  else fail "declared Mac $i (role $r): its table is not the expected one ($(printf '%s' "$got" | tr ' ' '\n' | grep -c '^file') file rows)"; fi
  is "declared Mac $i: no failed assertion about its credentials" "$(broken "$W" "$h")" "[]"
done

finish
