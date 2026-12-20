#!/usr/bin/env bash
# public-export: write the public tree of this repository into a directory.
#
#   public-export [--rev REV] [--commit] OUT_DIR
#
#   --rev REV   the commit to export (default HEAD); only tracked, committed
#               files leave, so an uncommitted edit is not in the export
#   --commit    make OUT_DIR a git repository with the tree as its one commit
#               (no remote; nothing is pushed)
#   OUT_DIR     must not exist, or be an empty directory
#
# WHY (2026-12-04, issue #301). This repository stays private and keeps its
# history; the public `fleet` repository starts from ONE commit of what this
# writes. Producing it by hand would mean remembering every private path,
# every stand-in and every regenerated line each time, and one slip publishes
# the owner's hosts. So it is one command, and it refuses to finish unless
# the tree it wrote is proved clean.
#
# What it does, in order (public-tree.json, at REV, declares the paths):
#   1. `git archive REV` into OUT_DIR.
#   2. Deletes every "private" path (a trailing "/" is a directory), and the
#      manifest and its baseline, which list the private words.
#   3. Copies each "standins" source onto its target ("<public source>":
#      "<path it stands in for>", a trailing "/" a directory). The source
#      stays: the example is useful in the public tree too. A target that is
#      already in the public tree is refused rather than overwritten.
#   4. Rewrites the repository's own address where a public file names it
#      (REPO_IDENTITY_FILES below; the private and the public address are
#      the two owner files' repoUrl), and refuses if any other file still
#      does.
#   5. Regenerates scripts/bootstrap.sh's host block from the stand-in
#      registry with the export's own flake (packages.<system>.bootstrap,
#      the render checks.bootstrap-block compares the file with), so the
#      block is the flake's and not a second generator that could drift.
#   6. Verifies: no private word left (public-tree-check.sh --tree --expect-zero,
#      this checkout's manifest and registry words), nothing shaped like a
#      credential (CRED_SHAPES below), no private path left
#      but a stand-in's target, each target equal to its source, and the
#      export's flake evaluating every host's system.drvPath and
#      checks.<system>.bootstrap-block (built on a system that can).
#   7. With --commit, `git init -b main` and one commit by the public handle's
#      noreply address, with every git configuration of the caller ignored:
#      the global one holds a private address and may sign or run hooks.
#
# Exit status: 0 written and verified; 1 a verification failed (OUT_DIR is
# left for inspection); 2 usage or an input it cannot use.
set -euo pipefail

usage() { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; }
die()   { echo "public-export: $*" >&2; exit 2; }
fail()  { echo "public-export: FAILED: $*" >&2; exit 1; }

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REV=HEAD COMMIT=0 OUT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --rev)    [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || die "--rev needs a value"; REV="$2"; shift 2 ;;
    --commit) COMMIT=1; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) usage >&2; die "unknown argument '$1'" ;;
    *)  [ -z "$OUT" ] || die "one OUT_DIR only"; OUT="$1"; shift ;;
  esac
done
[ -n "$OUT" ] || { usage >&2; die "OUT_DIR is required"; }
for tool in git jq perl tar nix; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool is not on PATH (nix renders the host block and evaluates the export)"
done

# The repository's own address. Where a public file names this (private)
# repository, the export names the public one. Both are read from the owner
# files' repoUrl, as "<owner>/<repository>": the private one from REV's
# hosts/owner.nix before it is deleted, the public one from the stand-in that
# replaces it, so neither is spelled here (this script is public too). The
# files are listed so a new mention is a decision, not a silent rewrite, and
# a listed file that no longer holds it is reported as a stale entry. The
# bootstrap's REPO_URL_DEFAULT is not among them: step 5 renders it from the
# stand-in's repoUrl. scripts/fresh-mac-vm.sh left the list on 2026-12-13: it
# reads repoUrl from the checkout's owner file when it runs.
REPO_IDENTITY_FILES=(scripts/bootstrap.sh)
COMMIT_MSG="fleet: initial public release

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"

if [ -e "$OUT" ]; then
  [ -d "$OUT" ] || die "$OUT exists and is not a directory"
  [ -z "$(ls -A "$OUT")" ] || die "$OUT is not empty; give a new or empty directory"
fi
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd -P)"
# OUT becomes a path: flake reference, which reads "?", "#" and spaces as URL
# syntax.
case "$OUT" in *[!A-Za-z0-9._/+@~-]*) die "$OUT: the path may hold only letters, digits and . _ / + @ ~ -, since nix reads it as a flake URL" ;; esac
NIX=(nix --extra-experimental-features "nix-command flakes")
FLAKE="path:$OUT"

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

# "<owner>/<repository>" of a git remote, ssh or https.
repo_slug() {
  perl -e '$_ = shift; s{/+$}{}; s{\.git$}{}; my @p = split m{[:/]+}; print join("/", @p[-2, -1]) if @p >= 3' "$1"
}
owner_slug() {   # owner_slug <owner.nix>
  local url
  url="$("${NIX[@]}" eval --raw --file "$1" repoUrl 2>"$T/nix.err")" \
    || die "cannot read repoUrl from ${1#"$OUT"/}: $(grep -E 'error' "$T/nix.err" | head -1)"
  repo_slug "$url"
}

# ── 1. The tracked tree at REV ──────────────────────────────────────────────
commit="$(git -C "$REPO" rev-parse --verify --quiet "$REV^{commit}")" || die "$REV is not a commit in $REPO"
git -C "$REPO" archive --format=tar "$commit" | tar -x -C "$OUT" || die "git archive of $REV failed"
[ -f "$OUT/hosts/owner.nix" ] || die "$REV has no hosts/owner.nix to read the repository's address from"
REPO_IDENTITY_FROM="$(owner_slug "$OUT/hosts/owner.nix")"
[ -n "$REPO_IDENTITY_FROM" ] || die "hosts/owner.nix's repoUrl at $REV names no <owner>/<repository>"

# ── 2. The private paths ────────────────────────────────────────────────────
M="$T/manifest.json"
[ -f "$OUT/public-tree.json" ] || die "$REV has no public-tree.json"
cp "$OUT/public-tree.json" "$M"
jq -e '(.private | type == "array") and (.private | all(type == "string"))' "$M" >/dev/null \
  || die "public-tree.json: \"private\" must be a list of strings"
jq -e 'has("standins")' "$M" >/dev/null || die "public-tree.json at $REV has no \"standins\" (the public files that stand in for the private ones)"
jq -e '.standins | type == "object" and all(.[]; type == "string")' "$M" >/dev/null \
  || die "public-tree.json: \"standins\" must be an object of \"<public source>\": \"<private target>\""
# A path is relative and stays inside the tree: an entry such as "../x" or
# "/x" would delete or overwrite outside OUT_DIR.
plain_path() {
  case "$1" in ''|/*|../*|*/../*|*/..|..|./*|*/./*) return 1 ;; esac
  case "$1" in *$'\n'*|*$'\t'*) return 1 ;; esac
  return 0
}
jq -r '.private[]' "$M" > "$T/private"
while IFS= read -r p; do
  plain_path "$p" || die "public-tree.json: private path '$p' is not a plain relative path"
  rm -rf "${OUT:?}/${p%/}"
done < "$T/private"
rm -f "$OUT/public-tree.json" "$OUT/public-tree.baseline"

# ── 3. The stand-ins ────────────────────────────────────────────────────────
jq -r '.standins | to_entries[] | "\(.key)\t\(.value)"' "$M" > "$T/standins"
while IFS=$'\t' read -r src dst; do
  plain_path "$src" || die "standins: source '$src' is not a plain relative path"
  plain_path "$dst" || die "standins: target '$dst' is not a plain relative path"
  case "$src" in */) want_dir=1 ;; *) want_dir=0 ;; esac
  case "$dst" in */) [ "$want_dir" = 1 ] || die "standins: '$src' is a file and its target '$dst' a directory" ;;
                 *)  [ "$want_dir" = 0 ] || die "standins: '$src' is a directory and its target '$dst' a file" ;; esac
  if [ "$want_dir" = 1 ]; then
    [ -d "$OUT/${src%/}" ] || die "standins: source '$src' is not a directory in the public tree at $REV"
  else
    [ -f "$OUT/$src" ] || die "standins: source '$src' is not a file in the public tree at $REV"
  fi
  [ ! -e "$OUT/${dst%/}" ] && [ ! -L "$OUT/${dst%/}" ] \
    || die "standins: target '$dst' is in the public tree already; a stand-in replaces a private path, never a public file"
  mkdir -p "$(dirname "$OUT/${dst%/}")"
  cp -R "$OUT/${src%/}" "$OUT/${dst%/}"
done < "$T/standins"

# ── 4. The repository's own address ─────────────────────────────────────────
[ -f "$OUT/hosts/owner.nix" ] || fail "the export has no hosts/owner.nix: no stand-in replaces the private owner file"
REPO_IDENTITY_TO="$(owner_slug "$OUT/hosts/owner.nix")"
[ -n "$REPO_IDENTITY_TO" ] || fail "the stand-in hosts/owner.nix's repoUrl names no <owner>/<repository>"
[ "$REPO_IDENTITY_TO" != "$REPO_IDENTITY_FROM" ] \
  || fail "the stand-in hosts/owner.nix names the private repository's address; give it the public one"
for f in "${REPO_IDENTITY_FILES[@]}"; do
  [ -f "$OUT/$f" ] || die "REPO_IDENTITY_FILES lists $f, which is not in the export"
  grep -q -F "$REPO_IDENTITY_FROM" "$OUT/$f" \
    || die "REPO_IDENTITY_FILES lists $f, which no longer names $REPO_IDENTITY_FROM: remove the entry"
  FROM="$REPO_IDENTITY_FROM" TO="$REPO_IDENTITY_TO" perl -pi -e 's/\Q$ENV{FROM}\E/$ENV{TO}/g' "$OUT/$f"
done

# ── 5. The bootstrap host block, from the stand-in registry ─────────────────
[ -f "$OUT/hosts/registry.nix" ] || fail "the export has no hosts/registry.nix: no stand-in replaces the private registry"
BOOT="$OUT/scripts/bootstrap.sh"
[ -f "$BOOT" ] || die "the export has no scripts/bootstrap.sh"
render_system="$("${NIX[@]}" eval --no-write-lock-file --raw "$FLAKE#packages" \
  --apply 'p: builtins.head (builtins.filter (s: p.${s} ? bootstrap) (builtins.attrNames p) ++ [ "" ])' 2>"$T/nix.err")" \
  || fail "the export's flake does not evaluate packages: $(grep -E 'error' "$T/nix.err" | head -3)"
[ -n "$render_system" ] || fail "the export's flake has no packages.<system>.bootstrap to render the host block with"
"${NIX[@]}" eval --no-write-lock-file --raw "$FLAKE#packages.$render_system.bootstrap.text" > "$T/bootstrap.sh" 2>"$T/nix.err" \
  || fail "rendering the bootstrap host block failed: $(grep -E 'error' "$T/nix.err" | head -3)"
[ -s "$T/bootstrap.sh" ] || fail "the rendered bootstrap.sh is empty"
# cat into the file, not mv: the archive's mode (executable) is kept.
cat "$T/bootstrap.sh" > "$BOOT"

# ── 6. Verification ─────────────────────────────────────────────────────────
problems=0
# (a) No private word, by this checkout's own manifest and registry.
if ! bash "$REPO/scripts/public-tree-check.sh" --root "$REPO" --tree "$OUT" --expect-zero > "$T/check.out" 2>&1; then
  sed 's/^/  /' "$T/check.out" >&2
  echo "public-export: the export names a host, a user, an account or the employer" >&2
  problems=$((problems + 1))
fi
mentions_line="$(head -1 "$T/check.out")"

# (b) No private path but a stand-in's target, and each target is its source.
cut -f2 "$T/standins" | sed 's|/$||' > "$T/targets"
while IFS= read -r p; do
  q="${p%/}"
  [ -e "$OUT/$q" ] || [ -L "$OUT/$q" ] || continue
  grep -qxF "$q" "$T/targets" && continue
  echo "public-export: the private path $p is in the export" >&2
  problems=$((problems + 1))
done < "$T/private"
while IFS=$'\t' read -r src dst; do
  if ! diff -r "$OUT/${src%/}" "$OUT/${dst%/}" >/dev/null 2>&1; then
    echo "public-export: the stand-in target $dst differs from its source $src" >&2
    problems=$((problems + 1))
  fi
done < "$T/standins"

# The private address, anywhere.
# Case-folded, since a URL is matched by hosts that way; a read error (2)
# fails the export instead of passing as "not found".
id_rc=0; grep -r -l -i -F "$REPO_IDENTITY_FROM" "$OUT" > "$T/identity" 2>/dev/null || id_rc=$?
if [ "$id_rc" -ge 2 ]; then
  echo "public-export: could not search $OUT for the private address" >&2
  problems=$((problems + 1))
elif [ "$id_rc" -eq 0 ]; then
  sed "s|^$OUT/|  |" "$T/identity" >&2
  echo "public-export: the files above still name $REPO_IDENTITY_FROM; add them to REPO_IDENTITY_FILES or make them read owner.nix's repoUrl" >&2
  problems=$((problems + 1))
fi

# Nothing shaped like a credential (2026-12-20, security review). The word
# list knows names, not secrets: a token pasted into a public file passed
# every check above. The shapes are the ones scripts/claude-guard.sh refuses
# to write to disk, searched in every file (binaries too: -a), .git left out.
# Only the file and the shape's name are printed, never the match. There is
# no allow list: a test that needs such a string builds it from two pieces at
# run time, so no file in this tree holds one whole.
CRED_SHAPES='AWS access key id	(^|[^A-Z0-9])(AKIA|ASIA)[0-9A-Z]{16}([^A-Z0-9]|$)
GitHub token	gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{22,}
Slack token	xox[abprs]-[0-9A-Za-z-]{10,}
Google API key	AIza[0-9A-Za-z_-]{35}
Anthropic API key	sk-ant-[A-Za-z0-9_-]{20,}
Atlassian API token	ATATT3x[A-Za-z0-9_-]{20,}
age secret key	AGE-SECRET-KEY-1[A-Z0-9]{50,}
JSON web token	eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}
Grafana service token	glsa_[A-Za-z0-9]{32}_[0-9a-f]{8}
Tailscale key	tskey-[a-z]+-[A-Za-z0-9]{10,}
npm token	npm_[A-Za-z0-9]{36}
GitLab token	glpat-[A-Za-z0-9_-]{20,}
OpenAI API key	sk-proj-[A-Za-z0-9_-]{20,}|(^|[^A-Za-z0-9-])sk-[A-Za-z0-9]{48}([^A-Za-z0-9]|$)
private key block	-----BEGIN [A-Z ]*PRIVATE KEY-----'
cred_hits=0
while IFS=$'\t' read -r shape_name shape_re; do
  [ -n "$shape_re" ] || continue
  sh_rc=0
  LC_ALL=C grep -r -l -a -E --exclude-dir=.git -e "$shape_re" "$OUT" > "$T/cred" 2>/dev/null || sh_rc=$?
  if [ "$sh_rc" -ge 2 ]; then
    echo "public-export: could not search $OUT for the shape of a credential ($shape_name)" >&2
    problems=$((problems + 1))
  elif [ "$sh_rc" -eq 0 ]; then
    while IFS= read -r f; do
      echo "public-export: ${f#"$OUT"/} holds what looks like a credential ($shape_name)" >&2
      cred_hits=$((cred_hits + 1))
    done < "$T/cred"
  fi
done <<< "$CRED_SHAPES"
[ "$cred_hits" -eq 0 ] || problems=$((problems + cred_hits))

# Activation-table rows whose steps live under private/ go with those paths:
# in the exported tree nothing would run them.
tsv="$OUT/scripts/lib/activation-steps.tsv"
if [ -f "$tsv" ] && grep -q '^# BEGIN private rows' "$tsv"; then
  awk '/^# BEGIN private rows/ { skip = 1 } !skip { print } /^# END private rows/ { skip = 0 }' "$tsv" > "$T/tsv" \
    && cat "$T/tsv" > "$tsv" || { echo "public-export: could not drop the private activation rows" >&2; problems=$((problems + 1)); }
fi

# (c) The export's flake: every host, and the block it was just given.
hosts_evaluated=0 block_state="not checked"
if "${NIX[@]}" eval --no-write-lock-file --json "$FLAKE#darwinConfigurations" \
     --apply 'cs: builtins.mapAttrs (_: c: c.system.drvPath) cs' > "$T/hosts.json" 2>"$T/nix.err"; then
  hosts_evaluated="$(jq 'length' "$T/hosts.json")"
  [ "$hosts_evaluated" -gt 0 ] || { echo "public-export: the export declares no host" >&2; problems=$((problems + 1)); }
else
  # The error may quote a host's name; only the error lines are shown, and a
  # stand-in host is the only kind the export can hold.
  grep -E 'error' "$T/nix.err" | head -5 >&2
  echo "public-export: the export's darwinConfigurations do not evaluate" >&2
  problems=$((problems + 1))
fi
current_system="$("${NIX[@]}" eval --impure --raw --expr builtins.currentSystem)"
block_systems="$("${NIX[@]}" eval --no-write-lock-file --json "$FLAKE#checks" \
  --apply 'c: builtins.filter (s: c.${s} ? bootstrap-block) (builtins.attrNames c)' 2>"$T/nix.err" | jq -r '.[]')" || true
if [ -z "$block_systems" ]; then
  echo "public-export: the export's flake has no checks.<system>.bootstrap-block" >&2
  problems=$((problems + 1))
else
  block_system="$(printf '%s\n' "$block_systems" | grep -xF "$current_system" || printf '%s\n' "$block_systems" | head -1)"
  # The check throws at evaluation when the block is stale, so its drvPath
  # proves it on any system; it is built where it can be.
  if [ "$block_system" = "$current_system" ]; then
    if "${NIX[@]}" build --no-write-lock-file --no-link "$FLAKE#checks.$block_system.bootstrap-block" 2>"$T/nix.err"; then
      block_state="built ($block_system)"
    else
      block_state="FAILED"
    fi
  elif "${NIX[@]}" eval --no-write-lock-file --raw "$FLAKE#checks.$block_system.bootstrap-block.drvPath" >/dev/null 2>"$T/nix.err"; then
    block_state="evaluated ($block_system)"
  else
    block_state="FAILED"
  fi
  if [ "$block_state" = FAILED ]; then
    grep -E 'error|bootstrap' "$T/nix.err" | head -5 >&2
    echo "public-export: checks.$block_system.bootstrap-block fails in the export" >&2
    problems=$((problems + 1))
  fi
fi

files="$(cd "$OUT" && find . -name .git -prune -o \( -type f -o -type l \) -print | wc -l | tr -d ' ')"
echo "export: $OUT"
echo "  from:      $REV ($commit)"
echo "  address:   $REPO_IDENTITY_TO (was the private repository's in ${#REPO_IDENTITY_FILES[@]} file(s))"
echo "  files:     $files"
echo "  mentions:  ${mentions_line:-unknown}"
echo "  hosts:     $hosts_evaluated evaluated"
echo "  bootstrap: block regenerated; checks.bootstrap-block $block_state"
[ "$problems" -eq 0 ] || fail "$problems problem(s); the export is in $OUT for inspection, and nothing was committed"

# ── 7. The one commit ───────────────────────────────────────────────────────
if [ "$COMMIT" = 1 ]; then
  # The public handle: PUBLIC_COMMIT_NAME, else the owner part of the stand-in
  # owner file's repoUrl (<owner>/<repository>); no account is written into this
  # script (2026-12-13). Its plain noreply form: the <id>+<login> one would
  # publish the account's number, which the leak check counts as the owner's.
  COMMIT_NAME="${PUBLIC_COMMIT_NAME:-${REPO_IDENTITY_TO%%/*}}"
  [ -n "$COMMIT_NAME" ] || fail "no public handle to commit as (the stand-in owner file's repoUrl names no owner; set PUBLIC_COMMIT_NAME)"
  COMMIT_EMAIL="$COMMIT_NAME@users.noreply.github.com"
  # No configuration but these flags: the caller's global file carries a
  # private address, and may sign commits or name a hooks directory.
  g() {
    env -u GIT_AUTHOR_NAME -u GIT_AUTHOR_EMAIL -u GIT_COMMITTER_NAME -u GIT_COMMITTER_EMAIL \
        -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE \
        GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_COUNT=0 \
      git -C "$OUT" -c user.name="$COMMIT_NAME" -c user.email="$COMMIT_EMAIL" \
          -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"
  }
  g init -q -b main
  # -f: the checked tree, every file of it, whatever its own .gitignore says.
  g add -A -f
  # UTC: the caller's offset would publish the owner's time zone.
  TZ=UTC g commit -q --no-verify -m "$COMMIT_MSG"
  n_committed="$(g ls-files | wc -l | tr -d ' ')"
  [ "$n_committed" = "$files" ] || { echo "public-export: committed $n_committed files of $files checked" >&2; exit 1; }
  echo "  commit:    $(g log -1 --format='%h %an <%ae>: %s')"
fi
