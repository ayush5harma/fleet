#!/usr/bin/env bash
# `pending`'s out-of-flake plugin check, against the two KINDS of plugin.
#
# PR #70 added `marketplacePlugins` to home/claude-dev.nix and installs them
# with claude-plugins-ensure.sh, but shipped no suite -- and `pending` kept
# naming `clangd-lsp@claude-plugins-official` on every switch with a
# remediation that was impossible for that kind (a marketplace plugin has no
# manifest of its own and can never be a skills-dir `packs` entry). This is
# the fixture for both halves: DECLARED is silent, UNDECLARED is named, and
# the line it prints sends the human to the list the plugin can actually go
# in.
#
# The declared set is read from the BUILT generation's activate script rather
# than from the .nix source, so the fixture is a real activate script shaped
# the way home-manager renders that call -- backslash continuations and all,
# because the parser has to span them.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

# run <installed plugin ids, space separated> <declared ids, space separated|none> [quote]
# quote is what wraps each declared id on its line: "'" by default, "" for the
# bare form lib.escapeShellArg renders for an id with no shell metacharacters.
run() {
  local installed="$1" declared="$2" q="'" h="$T/home" p
  [ "$#" -ge 3 ] && q="$3"
  rm -rf "$h"
  mkdir -p "$h/.claude/plugins" "$h/.local/state/home-manager/gcroots/current-home"
  {
    printf '{"version":1,"plugins":{'
    local first=1
    # A token is `id` (one user-scope entry, as claude plugin list records it)
    # or `id=scope[,scope...]` with a scope of `user` or `project:<path>`.
    local id scopes sc entries
    for p in $installed; do
      [ "$first" = 1 ] || printf ','
      id="${p%%=*}"; scopes="user"; [ "$id" = "$p" ] || scopes="${p#*=}"
      entries=""
      for sc in ${scopes//,/ }; do
        case "$sc" in
          project:*) entries="${entries:+$entries,}{\"scope\":\"project\",\"projectPath\":\"${sc#project:}\"}" ;;
          *)         entries="${entries:+$entries,}{\"scope\":\"user\"}" ;;
        esac
      done
      printf '"%s":[%s]' "$id" "$entries"
      first=0
    done
    printf '}}\n'
  } > "$h/.claude/plugins/installed_plugins.json"

  # The shape home-manager renders (claude-dev.nix joins the ids with spaces):
  # the `bash <store>/claude-plugins-ensure.sh` line and the marketplaces JSON
  # line, each ending in a backslash, then every id on one final line.
  {
    printf '#!/usr/bin/env bash\n'
    printf 'echo "some other activation step"\n'
    if [ "$declared" != none ]; then
      printf '    env PATH="$PATH" \\\n'
      printf '      bash /nix/store/zzzz-scripts/claude-plugins-ensure.sh \\\n'
      printf "        '{\"claude-plugins-official\":\"anthropics/claude-plugins-official\"}' \\\\\\n"
      local ids=""
      for p in $declared; do ids="$ids $q$p$q"; done
      if [ -n "${ABSENT_IDS:-}" ]; then
        # claude-dev.nix renders the removal list on a continuation line of its
        # own, after the declared ids (2026-11-30).
        printf '       %s \\\n' "$ids"
        printf '       --absent %s\n' "$ABSENT_IDS"
      else
        printf '       %s\n' "$ids"
      fi
    fi
    printf 'echo "a step after it"\n'
  } > "$h/.local/state/home-manager/gcroots/current-home/activate"

  HOME="$h" SC_PATHS_ENV="$T/no-such-paths.env" \
    PATH="/run/current-system/sw/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    bash "$W/scripts/pending-setup.sh" 2>&1
}

# -- 1. A declared marketplace plugin is SILENT --------------------------------
# The whole point: this fired on every switch for a plugin the flake installs.
out="$(run "clangd-lsp@claude-plugins-official" "clangd-lsp@claude-plugins-official")"
printf '%s' "$out" | grep -q 'clangd-lsp' \
  && bad "a declared marketplace plugin is still named -- $(printf '%s' "$out" | grep -i clangd | head -2)" \
  || ok "a plugin this generation declares at user scope is silent"

# The same, rendered the way the generation actually has it. lib.escapeShellArg
# leaves an id with no shell metacharacters unquoted (the work Mac's generation
# 2026-10-07: `clangd-lsp@claude-plugins-official` on its own line, no quotes),
# and a parser that only matched '...' named every declared plugin anyway.
out="$(run "clangd-lsp@claude-plugins-official example-plugin@example-marketplace" \
  "clangd-lsp@claude-plugins-official example-plugin@example-marketplace" "")"
printf '%s' "$out" | grep -qE 'clangd-lsp|example-plugin@' \
  && bad "a declared plugin rendered without quotes is still named -- $(printf '%s' "$out" | grep -E 'clangd|example-plugin' | head -2)" \
  || ok "declared plugins rendered without quotes are silent too"
out="$(run "clangd-lsp@claude-plugins-official ruby-lsp@claude-plugins-official" \
  "clangd-lsp@claude-plugins-official" "")"
printf '%s' "$out" | grep -q 'outside the flake: ruby-lsp@claude-plugins-official' \
  && ok "beside an unquoted declaration, an undeclared plugin is still named" \
  || bad "an undeclared plugin went unreported beside an unquoted declaration -- $out"

# -- 2. An undeclared one is named, with the line for ITS kind -----------------
out="$(run "example-plugin@example-marketplace" "clangd-lsp@claude-plugins-official")"
printf '%s' "$out" | grep -q 'marketplace plugin installed outside the flake: example-plugin@example-marketplace' \
  && ok "an undeclared marketplace plugin is still named" \
  || bad "an undeclared plugin went unreported -- $out"
printf '%s' "$out" | grep -q 'marketplaces + marketplacePlugins in home/claude-dev.nix' \
  && ok "and it names marketplacePlugins, the list it can actually go in" \
  || bad "the remediation does not name marketplacePlugins -- $out"
printf '%s' "$out" | grep -q 'example-plugin@example-marketplace.*packs list' \
  && bad "a marketplace plugin is still told to become a skills-dir pack, which it cannot" \
  || ok "a marketplace plugin is no longer sent to the packs list"

# Both at once: one declared, one not. Only the undeclared one is named.
out="$(run "clangd-lsp@claude-plugins-official example-plugin@example-marketplace" "clangd-lsp@claude-plugins-official")"
printf '%s' "$out" | grep -q 'example-plugin@example-marketplace' \
  && ok "with both installed, the undeclared one is named" \
  || bad "the undeclared one was lost -- $out"
printf '%s' "$out" | grep -q 'clangd-lsp' \
  && bad "with both installed, the declared one is named too -- $out" \
  || ok "and the declared one stays silent beside it"

# -- 2b. The removal list is not a declaration --------------------------------
# claude-plugins-ensure's `--absent` ids ride on the same call. A plugin that is
# only on that list and still installed is outside the flake until the switch
# uninstalls it, so `pending` must keep naming it rather than read the list as
# a declaration.
out="$(ABSENT_IDS="example-plugin@example-marketplace" run "clangd-lsp@claude-plugins-official example-plugin@example-marketplace" "clangd-lsp@claude-plugins-official")"
printf '%s' "$out" | grep -q 'marketplace plugin installed outside the flake: example-plugin@example-marketplace' \
  && ok "a plugin only on the --absent list is still named while installed" \
  || bad "an --absent id was read as a declaration -- $out"
printf '%s' "$out" | grep -q 'clangd-lsp' \
  && bad "the declared plugin is named beside an --absent list -- $out" \
  || ok "and the declared one before it stays silent"

# -- 2c. The suggested uninstall names the scope the plugin is installed at ----
# A project-scope copy (a hand install from ~ or from a repo) is not removed by
# the default `--scope user`, and acts on the project of its cwd.
out="$(run "example-plugin@example-marketplace=user" "none")"
printf '%s' "$out" | grep -q 'claude plugin uninstall example-plugin@example-marketplace    #' \
  && ok "a user-scope copy gets the plain uninstall" \
  || bad "a user-scope copy lost its plain uninstall -- $out"
out="$(run "example-plugin@example-marketplace=user,project:/home/me" "none")"
printf '%s' "$out" | grep -qF "claude plugin uninstall example-plugin@example-marketplace; (cd '/home/me' && claude plugin uninstall example-plugin@example-marketplace --scope project)" \
  && ok "a user copy plus a project copy gets both commands, the project one run from its path" \
  || bad "the project-scope copy is not named with its scope -- $out"
out="$(run "example-plugin@example-marketplace=project:/home/me" "none")"
printf '%s' "$out" | grep -qF "(cd '/home/me' && claude plugin uninstall example-plugin@example-marketplace --scope project)" \
  && ok "a project-only copy is told to uninstall with --scope project from its path" \
  || bad "a project-only copy got the wrong command -- $out"
printf '%s' "$out" | grep -qF "claude plugin uninstall example-plugin@example-marketplace    #" \
  && bad "a project-only copy was also given the user-scope command -- $out" \
  || ok "and not the user-scope one"

# -- 3. A pack-shaped id (no marketplace) keeps the original advice ------------
# Nothing in installed_plugins.json should look like this, so it is the
# defensive branch rather than a case anyone has seen.
out="$(run "somepack" none)"
printf '%s' "$out" | grep -q 'packs list in home/claude-dev.nix' \
  && ok "an id with no marketplace still points at the packs list" \
  || bad "the pack branch lost its advice -- $out"

# -- 4. A generation that predates the mechanism reports everything -----------
# The declared set is empty rather than unknown, which is the safe direction:
# it under-declares and over-reports, never the reverse.
out="$(run "clangd-lsp@claude-plugins-official" none)"
printf '%s' "$out" | grep -q 'clangd-lsp@claude-plugins-official' \
  && ok "a generation with no claude-plugins-ensure call reports every plugin" \
  || bad "an undeclared plugin was treated as declared -- $out"

# -- 5. The parser reads the BUILT generation, not the .nix source ------------
# A check that grepped claude-dev.nix would answer for the checkout rather
# than for the generation that is installed, which is what `pending` reports
# on. Comments stripped: the block explains this at length in prose.
awk '/^# ── Claude Code plugins outside the flake/,/^# ── Claude Code.s resume-from-summary/' \
  "$W/scripts/pending-setup.sh" | grep -vE '^[[:space:]]*#' > "$T/block.sh"
# The remediation TEXT names claude-dev.nix on purpose (it is where a human
# adds the declaration), so the assertion is about reading a source PATH --
# `hosts/...` -- not about the string appearing at all.
grep -q 'hosts/' "$T/block.sh" \
  && bad "the check reads a path under hosts/ -- that is the checkout, not the installed generation" \
  || ok "the check never reads the .nix source tree"
grep -q 'gcroots/current-home/activate' "$T/block.sh" \
  && ok "it reads the built generation's own activate script" \
  || bad "it does not read the built generation"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
