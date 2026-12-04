#!/usr/bin/env bash
# What git work a Mac holds that no remote does, for the two scripts that
# must agree on it: git-wip-backup (writes the snapshot into Drive) and
# erase-readiness (reports work newer than the last snapshot). Source via
# _LIBDIR like the other libs, after scripts/lib/credentials.sh.
#
# WHY (issue #210). An erase loses every commit on no remote, every stash, every
# uncommitted change and every untracked file under ~/Github; the ops run of
# 2026-10-21 found 31 such artefacts across 20 repos by hand
# (~/.cache/system-config/organise-20261020/git-wip-manifest.tsv). The two
# scripts share ONE definition of "at risk" so the report can never call a
# repo safe that the backup skipped, or the reverse -- the precedent is
# lib/resilience.sh, shared by resilience-backup and pending.
#
# READ-ONLY BY CONSTRUCTION. Every git call here is rev-parse, for-each-ref,
# rev-list, stash list, diff, ls-files, worktree list, or remote and remote
# get-url (the remote URLs as git resolves them, for the side; `ssh -G`
# resolves an SSH host alias and connects to nothing), under
# GIT_OPTIONAL_LOCKS=0 so not even an index stat refresh is written, with the
# repository's hooks and fsmonitor switched off and discovery stopped at the
# root (see _gw). Nothing here may push, fetch, prune, reset, check out,
# stash push/pop or clean.
#
# A TARGET is one line `name<TAB>type<TAB>path`. Names are file-name safe and
# unique (git_wip_targets suffixes every member of a colliding group with a
# hash of its real path), because the name keys both the Drive file and the
# recorded fingerprint: two targets sharing one would overwrite each other.
#   repo   a working repository: directly under the root, anywhere inside a
#          plain folder (named <folder>-<relative path>), or nested inside
#          another repository, untracked or as a checked-out submodule (named
#          <repo>-<relative path>): kinds branches, stashes, worktree,
#          untracked
#   bare   a bare repository: kind branches
#   wt     a linked worktree of a repo, found through `git worktree list`
#          wherever it lives (~/Github/.wt, .worktrees, <repo>/.claude/
#          worktrees, ...), named <repo>@<basename>: kinds worktree, untracked
#          (its branches and stashes are the main repo's, so they go there)
#   dir    a plain folder that is no repository: kind dir
#   loose  the root itself, for files lying directly in it: kind loose
#   broken a directory with a repository's marks that git cannot open: no
#          kind, one FAILED row ("cannot read"), to be checked by hand
#   badname a target whose path holds a tab or newline (its line shows "?"
#          for each): no kind, one FAILED row, "name not supported"
#
# A FINGERPRINT is one sha256 per (target, kind) of exactly what the backup
# would write, "-" when there is nothing at risk for that kind, or
# "!<reason>" when a read failed (review round 2, M4; never recorded, and a
# FAILED row in both the backup's log and the readiness report). The backup
# records the fingerprint of every verified snapshot; a kind whose current
# fingerprint is neither "-" nor the recorded one is work newer than the last
# snapshot. Metadata only for files (size, mtime, ctime, name), never their
# bytes.
#
# SIDES (PR #222 review H1). A target goes only into the Drive of the side
# that owns it: this host's role (SC_ROLE) against the side of the repo's
# GitHub owner(s), from the owner table hosts/common/sc.nix derives from
# repos.json (SC_GIT_OWNERS, one owner list per side; a side is a role's
# label, whatever the labels are). A personal repo is
# never written into the work Drive, nor a work repo into the personal one: on
# 2026-10-25 the work Mac's dry run planned 16 personal artefacts (the whole
# plans.git history, system-config's branches and worktrees) for the
# work Drive. An owner that cannot be determined is never guessed: a
# repo with no GitHub remote of a declared owner, a repo whose remotes sit on
# both sides, a repo with a remote the parser cannot read (round 2, M1: read
# as git resolves it, insteadOf and pushurl included, and an SSH host alias as
# ssh resolves it, before that verdict), a plain folder and the files in the
# root are skipped and reported, unless sc.eraseReady.gitSides
# (SC_GIT_WIP_SIDES) declares their side; see git_wip_side.
#
# SECRETS (GIT_WIP_DENY_GLOBS). A secret-looking untracked file, changed
# tracked file, or file in a plain folder is held back and listed instead of
# written, and so is a whole stash that carries one (a stash is never pushed,
# and `stash -u` captures exactly the untracked files the list is for). The
# unpushed commits inside a branches bundle are sent as they are, credential
# files included: they are what a push would send to that side's GitHub. Each
# secret-looking name they add is named in the log and the readiness report,
# so it is never silent. A test of NAMES only: a secret pasted into an
# ordinary file's contents is not detected.
#
# NOT COVERED, by design: gitignored files (a hand-written local config in an
# ignored path is neither snapshotted nor reported).

GIT_WIP_CAP_DEFAULT=524288000   # 500 MB per artefact (issue #210)
GIT_WIP_KEEP_DEFAULT=4          # runs kept per repo (issue #210)

git_wip_root()  { printf '%s' "${GIT_WIP_ROOT:-$HOME/Github}"; }
git_wip_dest()  { printf '%s' "${GIT_WIP_DIR:-${SC_GIT_WIP_DIR:-}}"; }
git_wip_state() { printf '%s' "${GIT_WIP_STATE_DIR:-$HOME/.local/state/system-config/git-wip}"; }
git_wip_cap()   { printf '%s' "${GIT_WIP_CAP_BYTES:-$GIT_WIP_CAP_DEFAULT}"; }
git_wip_keep()  { printf '%s' "${GIT_WIP_KEEP:-$GIT_WIP_KEEP_DEFAULT}"; }

# _gw <path> <git args...>: git in <path>, never taking an optional lock, and
# never running anything the repository configures to run: its hooks (a
# reference-transaction hook fires on update-ref) and its fsmonitor daemon.
# Discovery stops at the root, so a repository whose .git is broken fails
# instead of falling through to whatever repository holds the root. A partial
# clone's missing objects are never fetched (GIT_NO_LAZY_FETCH, git 2.45+;
# ignored by an older git): this job makes no network call. Clean and process
# filter drivers a repository or the global config declares can still run
# under `git diff HEAD`; none is configured on either Mac (2026-10-25).
_gw() {
  local p="$1"; shift
  GIT_OPTIONAL_LOCKS=0 GIT_NO_LAZY_FETCH=1 GIT_CEILING_DIRECTORIES="${GW_CEILING:-$(git_wip_root)}" \
    git -c core.hooksPath=/dev/null -c core.fsmonitor=false -C "$p" "$@"
}

# The one set of diff options, for the patch the backup writes and for the
# fingerprint of it: binary-safe, and no external diff or textconv driver,
# which a launchd run would otherwise execute with no time limit.
GIT_WIP_DIFF_OPTS=(--binary --no-color --no-ext-diff --no-textconv --src-prefix=a/ --dst-prefix=b/ --submodule=short)

# Directory names that are rebuilt, never authored: dependency trees,
# virtualenvs, build outputs and caches (issue #210: "skip node_modules, venvs
# and build dirs"). Matched as whole path components, and against a plain
# folder's own name in the root: the work Mac's ~/Github/vendor (53 MB, 3,671
# bundler gem files) was planned as a dir tarball until 2026-10-25, because
# "vendor/bundle" only matched below a target.
GIT_WIP_SKIP_RE='(^|/)(node_modules|venv|\.venv|env|__pycache__|\.tox|\.nox|\.mypy_cache|\.pytest_cache|\.ruff_cache|build|dist|target|out|\.gradle|\.build|DerivedData|Pods|\.next|\.nuxt|\.svelte-kit|\.terraform|\.direnv|\.cache|\.parcel-cache|\.turbo|bower_components|vendor)(/|$)'

# The snapshot's ONE deny list (PR #222 review round 1 M1, round 2 M3): what
# never goes into a tar, the patch or a stash bundle. Three shapes in one
# list, all matched case-insensitively against the path inside the target:
#   'secrets.yml', '*.tfstate'   a basename glob: that name at any depth
#   '.ssh/'                      a directory: anything at any depth under a
#                                directory of that name (a basename like
#                                "config" or "id" cannot be listed alone)
#   '.kube/config'               a trailing path: that file in that directory
# Two tables add to it rather than being retyped here, so a credential added
# to either is held without an edit in this file:
#   - the files sync-credentials keeps as secrets (this Mac's declared table,
#     scripts/lib/credential-files.sh CRED_FILES, read below, whether this
#     Mac holds a row or only knows its name): a file directly in the home
#     as a basename, and one in a folder as that folder, a directory entry,
#     because such files carry names like "id" and "vault-token";
#   - the fleet's key-file table (scripts/lib/credentials.sh is_key_file and
#     is_gcp_service_account): .npmrc, .pypirc, .git-credentials, *.jks,
#     *.ovpn, kubeconfig, *.mobileprovision, *.kdbx and the rest.
# Round 1's fixture showed the key-file table alone let .env.local, .envrc,
# terraform state and variables, credentials.json, client_secret_*.json,
# token.json, .aws/credentials and .pgpass through; round 2's let the
# CRED_FILES names themselves through, and secrets.yaml, gcloud's
# application_default_credentials.json and ~/.docker/config.json. A plain
# folder has no .gitignore to keep any of them out.
# .vault-token and .boto (the Vault CLI's and gsutil's default files) came
# from the typed credential rows until 2026-12-03, on every Mac; a tree that
# declares no row must still hold them.
GIT_WIP_DENY_GLOBS=(
  '.env' '.env.*' '*.env' 'secrets.env' '.envrc'
  '*.tfstate' '*.tfstate.*' '*.tfvars' '*.tfvars.json'
  'credentials' 'credentials.json' 'client_secret*.json' 'token.json' '*service[-_]account*.json'
  'application_default_credentials.json'
  'secrets.yml' 'secrets.yaml' 'secrets.json' '.secrets' 'secret.*' '*.secret'
  'vault-token' '.vault-token' '.boto' 'kubeconfig*' '.htpasswd' '.pgpass' '.netrc'
  '*.pem' '*.key' '*.p12' '*.keystore' 'id_rsa*' 'id_ed25519*'
  '.ssh/' '.gnupg/' '.aws/' '.config/gcloud/'
  '.docker/config.json' '.kube/config'
)
# ... and what wins over the basename globs and both tables (never over a
# directory or trailing-path entry): env templates carry names, not values,
# and age ciphertext is safe in any cloud (owner's decision 2026-10-25: the
# encrypted secrets.env.age sits on GitHub already; the identity, age-key*,
# matches no *.age and is still held).
GIT_WIP_ALLOW_GLOBS=('.env.example' '.env.sample' '.env.template' '*.age')
# CRED_FILES: sourced here when the caller has not, so every reader of this
# library (the suites source it on its own) holds the same names. With no
# readable table the rows are empty; git-wip-backup refuses to write then.
if ! declare -F cred_table_load >/dev/null 2>&1; then
  # shellcheck disable=SC1091
  . "$(dirname "${BASH_SOURCE[0]}")/credential-files.sh"
fi
_gw_deny_names=() _gw_deny_dirs=() _gw_deny_paths=()
for _gw_e in "${GIT_WIP_DENY_GLOBS[@]}"; do
  case "$_gw_e" in
    */) _gw_deny_dirs+=("${_gw_e%/}") ;;
    */*) _gw_deny_paths+=("$_gw_e") ;;
    *) _gw_deny_names+=("$_gw_e") ;;
  esac
done
for _gw_e in ${CRED_FILES[@]+"${CRED_FILES[@]}"}; do
  _gw_e="${_gw_e#*|}"; _gw_e="${_gw_e%%|*}"   # the destination under $HOME
  case "$_gw_e" in
    */*) _gw_deny_dirs+=("${_gw_e%%/*}") ;;
    ?*) _gw_deny_names+=("$_gw_e") ;;
  esac
done
# The basename lists as one extglob alternation each, matched once per name:
# a loop over the globs cost 0.4 ms a file under /bin/bash 3.2, one match
# 0.01 ms. The directory and trailing-path entries are literal names, so
# they become one ERE each with the dots escaped.
_gw_glob_alt() { local IFS='|'; printf '@(%s)' "$*"; }
_gw_lit_alt() { local IFS='|' a=() x; for x in "$@"; do a+=("${x//./\\.}"); done; printf '(%s)' "${a[*]}"; }
GIT_WIP_DENY_PAT="$(_gw_glob_alt "${_gw_deny_names[@]}")"
GIT_WIP_ALLOW_PAT="$(_gw_glob_alt "${GIT_WIP_ALLOW_GLOBS[@]}")"
GIT_WIP_DENY_DIR_RE='' GIT_WIP_DENY_PATH_RE=''
[ "${#_gw_deny_dirs[@]}" -gt 0 ] && GIT_WIP_DENY_DIR_RE="(^|/)$(_gw_lit_alt "${_gw_deny_dirs[@]}")/"
[ "${#_gw_deny_paths[@]}" -gt 0 ] && GIT_WIP_DENY_PATH_RE="(^|/)$(_gw_lit_alt "${_gw_deny_paths[@]}")\$"
unset _gw_e _gw_deny_names _gw_deny_dirs _gw_deny_paths

# git_wip_kinds <type>: the kinds of a type. A "broken" target (it looks like
# a repository and git cannot read it) has none: it is one FAILED row.
git_wip_kinds() {
  case "$1" in
    repo) printf '%s\n' branches stashes worktree untracked ;;
    bare) printf '%s\n' branches ;;
    wt)   printf '%s\n' worktree untracked ;;
    dir)  printf '%s\n' dir ;;
    loose) printf '%s\n' loose ;;
  esac
}

# git_wip_safe_name <name>: a file-name token for yyyymmdd_<name>_<kind>.<ext>.
# Kinds never contain "_", which is what lets a reader split a name back into
# repo and kind although repo names do (ios_app_patcher). Two names can map to
# one token ("[01] Foo", "01-Foo"); git_wip_targets makes them unique.
git_wip_safe_name() { printf '%s' "$1" | tr '/ \t' '---' | tr -cd 'A-Za-z0-9._@+-'; }

# _gw_classify <dir>: repo, bare, wt, broken, or "" (not a repository).
# "broken" is a directory that carries a repository's marks (a .git, or HEAD
# and objects/) that git cannot open: until review round 2 (M4) it fell
# through as "", so a corrupt repository was tarred or reported as a plain
# folder; now it is a FAILED row to check by hand.
_gw_classify() {
  local d="$1" bare gd cd up
  [ -e "$d/.git" ] || { [ -f "$d/HEAD" ] && [ -d "$d/objects" ]; } || return 0
  # Discovery may not leave <dir>: a broken .git in a subfolder of a working
  # repository otherwise resolved to the repository above it, and the
  # subfolder became a second target reading the parent's branches
  # (review round 2, L4).
  up="$(dirname "$d")"
  bare="$(GW_CEILING="$up" _gw "$d" rev-parse --is-bare-repository 2>/dev/null)" || { printf broken; return 0; }
  if [ "$bare" = true ]; then printf bare; return 0; fi
  gd="$(GW_CEILING="$up" _gw "$d" rev-parse --absolute-git-dir 2>/dev/null)" || { printf broken; return 0; }
  cd="$(cd "$d" && cd "$(GW_CEILING="$up" _gw "$d" rev-parse --git-common-dir 2>/dev/null)" 2>/dev/null && pwd -P)" \
    || { printf broken; return 0; }
  if [ "$(cd "$gd" && pwd -P)" = "$cd" ]; then printf repo; else printf wt; fi
}

# _gw_worktrees <repo>: NUL-separated paths of its working trees, the main
# one first (`worktree list --porcelain -z`: a newline in a worktree's path
# split it into two lines).
_gw_worktrees() {
  _gw "$1" worktree list --porcelain -z 2>/dev/null \
    | /usr/bin/perl -0 -ne 'chomp; print substr($_, 9), "\0" if /^worktree /'
}

# _gw_main_path <worktree>: the main working tree's path, or nothing.
_gw_main_path() { local m=""; IFS= read -r -d '' m < <(_gw_worktrees "$1"); printf '%s' "$m"; }

# _gw_main_of <worktree>: the main working tree's basename, the <repo> in
# <repo>@<basename>.
_gw_main_of() {
  local main
  main="$(_gw_main_path "$1")"
  basename "${main:-$1}"
}

# _gw_badpath <path>: 0 when the path holds a tab or a newline, which no
# target may (review round 2, L5): its target line would split, a repository
# named "evil<newline>repo" was never planned, and the plain folder "evil"
# was processed under the name "evilrepo" in its place. Such a target is
# "badname": FAILED and named, never guessed at.
_gw_badpath() { case "$1" in *$'\n'*|*$'\t'*) return 0 ;; esac; return 1; }

# _gw_nested_scan <repo>: NUL-separated `ls-files --others` paths on stdin ->
# the NUL-separated relative directories, outermost only, that hold a
# repository of their own and are no part of <repo>'s untracked files:
#   - "sub/", git's own entry for a nested working repository (it does not
#     descend into one);
#   - a bare repository: a directory whose HEAD is listed and that has an
#     objects/ directory (git descends into it like any folder);
#   - a directory holding a ".git" that git did not take for a repository (a
#     broken one, or a removed worktree's stale gitlink): git lists the files
#     beside it as the parent's, so each listed file's directories are
#     checked once, and the directory becomes a "broken" target.
# Until review round 2 (L4) only the first was seen: a personal bare repo
# placed untracked at w/scratch/mine.git went into the work repo's untracked
# tar, its config, HEAD and objects included. git never lists a ".git"
# itself, so no git directory's own files reach a tar. Rebuilt trees are no
# targets.
_gw_nested_scan() {
  GW_BASE="$1" GW_RE="$GIT_WIP_SKIP_RE" /usr/bin/perl -0 -lne '
    BEGIN { $re = qr/$ENV{GW_RE}/; $b = $ENV{GW_BASE} }
    next if $_ =~ $re;
    if (m{^(.+)/$}) { $n{$1} = 1 if -e "$b/$1/.git"; next }
    $n{$1} = 1 if m{^(.+)/HEAD$} && -d "$b/$1/objects";
    my $d = $_;
    while ($d =~ s{/[^/]*$}{}) { last if $seen{$d}++; $n{$d} = 1 if -e "$b/$d/.git" }
    END { my @d = sort keys %n;
          for my $x (@d) { print $x unless grep { $_ ne $x && index($x, "$_/") == 0 } @d } }'
}

# _gw_nested <repo>: NUL-separated relative directories of every repository
# inside <repo> that is its own target: an untracked one (_gw_nested_scan)
# and a checked-out submodule (a gitlink in the index; only looked for when
# .gitmodules exists).
_gw_nested() {
  local r="$1" e
  _gw "$r" ls-files --others --exclude-standard -z 2>/dev/null | _gw_nested_scan "$r"
  [ -f "$r/.gitmodules" ] || return 0
  _gw "$r" ls-files -s -z 2>/dev/null \
    | /usr/bin/perl -0 -lne 'print $1 if /^160000 \S+ \d+\t(.*)$/s' \
    | while IFS= read -r -d '' e; do
        [ -e "$r/$e/.git" ] && printf '%s\0' "$e"
      done
}

# _gw_repos_in <dir>: NUL-separated relative paths of every repository inside
# a plain folder, at any depth: the working directory of each .git, and each
# bare repository (a "*.git" directory with HEAD and objects). Rebuilt trees
# are pruned so find does not walk them, and so is every repository's own
# git directory. NUL, not newline (review round 2, M4): a newline in a
# directory name split one path into two, and the files of the repository it
# named then went into the folder's own tar. 1 (GW_ERR) when find fails: the
# caller cannot tell a repository it did not see from one that is not there.
_gw_repos_in() {
  local tmp e
  tmp="$(mktemp "${TMPDIR:-/tmp}/git-wip.XXXXXX")" || { GW_ERR="mktemp failed"; return 1; }
  if ! (cd "$1" && /usr/bin/find . -mindepth 1 \( -name node_modules -o -name .venv -o -name venv \) -prune -o \
          \( -name .git -o -name '*.git' \) -prune -print0) > "$tmp" 2>/dev/null; then
    rm -f "$tmp"; GW_ERR="find failed (a folder it cannot read?)"; return 1
  fi
  while IFS= read -r -d '' e; do
    e="${e#./}"
    case "$e" in
      .git) ;;   # the folder itself, which is no repository by definition
      */.git) printf '%s\0' "${e%/.git}" ;;
      *) if [ -f "$1/$e/HEAD" ] && [ -d "$1/$e/objects" ]; then printf '%s\0' "$e"
         elif [ -e "$1/$e/.git" ]; then printf '%s\0' "$e"; fi ;;   # a working repo named x.git
    esac
  done < "$tmp" | LC_ALL=C sort -zu
  rm -f "$tmp"
}

# _gw_rebuilt <dir>: 0 when the directory's own name is a rebuilt tree's.
_gw_rebuilt() { [[ "/${1##*/}/" =~ $GIT_WIP_SKIP_RE ]]; }

# git_wip_targets: every target under the root, one line each, deduplicated by
# real path (a worktree that sits directly under ~/Github is listed once, as a
# worktree of its repo). Hidden top-level entries and symlinks are not walked:
# a symlink holds nothing, and the hidden ones (.wt, .worktrees) hold only
# worktrees, which each repo's own worktree list reaches.
git_wip_targets() {
  local root d t real seen=$'\n' out=() strays=() line tmp dups safe name type path
  root="$(git_wip_root)"
  [ -d "$root" ] || return 0
  _seen() { case "$seen" in *$'\n'"$1"$'\n'*) return 0 ;; esac; seen+="$1"$'\n'; return 1; }
  # _add_repo <name> <dir> <type>: the repository, its linked worktrees and,
  # recursively, the repositories nested inside it.
  # _add_bad <name> <path>: a target whose path no line can hold, shown with
  # "?" for the tab or newline.
  _add_bad() { out+=("$(_gw_shown "$1")	badname	$(_gw_shown "$2")"); }
  _add_repo() {
    local name="$1" dir="$2" type="$3" r wt rel nt main=1
    if _gw_badpath "$dir"; then _add_bad "$name" "$dir"; return 0; fi
    r="$(cd "$dir" && pwd -P)"; _seen "$r" && return 0
    out+=("$name	$type	$dir")
    [ "$type" = repo ] || return 0
    while IFS= read -r -d '' wt; do
      if [ "$main" -eq 1 ]; then main=0; continue; fi
      [ -n "$wt" ] && [ -d "$wt" ] || continue
      if _gw_badpath "$wt"; then _add_bad "$name@$(basename "$wt")" "$wt"; continue; fi
      r="$(cd "$wt" && pwd -P)"; _seen "$r" && continue
      out+=("$name@$(basename "$wt")	wt	$wt")
    done < <(_gw_worktrees "$dir")
    while IFS= read -r -d '' rel; do
      [ -n "$rel" ] || continue
      nt="$(_gw_classify "$dir/$rel")"
      case "$nt" in
        repo|bare|broken) _add_repo "$name-${rel//\//-}" "$dir/$rel" "$nt" ;;
        wt) strays+=("$dir/$rel") ;;   # its main repository may not be a target
      esac
    done < <(_gw_nested "$dir")
  }
  for d in "$root"/*; do
    [ -d "$d" ] && [ ! -L "$d" ] || continue
    t="$(_gw_classify "$d")"
    case "$t" in
      repo|bare|broken) _add_repo "$(basename "$d")" "$d" "$t" ;;
      wt) : ;;   # reached through its repo below; a stray one is handled after
      *)
        # A plain folder: every repository inside it, at any depth, is a
        # target in its own right, and the folder's other files are one "dir"
        # target. Rebuilt trees are pruned so find does not walk them, and a
        # folder that is one itself (~/Github/vendor) is no target at all.
        _gw_rebuilt "$d" && continue
        while IFS= read -r -d '' real; do
          t="$(_gw_classify "$d/$real")"
          case "$t" in
            repo|bare|broken) _add_repo "$(basename "$d")-${real//\//-}" "$d/$real" "$t" ;;
            wt) strays+=("$d/$real") ;;
          esac
        done < <(_gw_repos_in "$d")
        ;;
    esac
  done
  # Worktrees whose repo is not under the root, or not a target at all: at the
  # top level, or inside a plain folder. After every repo, so a worktree its
  # own repo lists keeps that repo's name for it.
  for d in "$root"/*; do
    [ -d "$d" ] && [ ! -L "$d" ] || continue
    [ "$(_gw_classify "$d")" = wt ] && strays+=("$d")
  done
  for d in ${strays[@]+"${strays[@]}"}; do
    if _gw_badpath "$d"; then _add_bad "$(basename "$d")" "$d"; continue; fi
    real="$(cd "$d" && pwd -P)"; _seen "$real" && continue
    out+=("$(_gw_main_of "$d")@$(basename "$d")	wt	$d")
  done
  for d in "$root"/*; do
    [ -d "$d" ] && [ ! -L "$d" ] || continue
    [ -z "$(_gw_classify "$d")" ] || continue
    _gw_rebuilt "$d" && continue
    if _gw_badpath "$d"; then _add_bad "$(basename "$d")" "$d"; continue; fi
    real="$(cd "$d" && pwd -P)"; _seen "$real" && continue
    out+=("$(basename "$d")	dir	$d")
  done
  out+=("$(basename "$root")	loose	$root")
  # Safe, unique names. Every member of a colliding group gets the hash, not
  # only the second one met, so a name does not depend on walk order.
  tmp="$(mktemp "${TMPDIR:-/tmp}/git-wip-targets.XXXXXX")" || return 0
  for line in "${out[@]}"; do
    safe="$(git_wip_safe_name "${line%%	*}")"
    printf '%s\t%s\n' "${safe:-target}" "${line#*	}"
  done > "$tmp"
  dups="$(cut -f1 "$tmp" | LC_ALL=C sort | uniq -d)"
  while IFS=$'\t' read -r name type path; do
    if [ -n "$dups" ] && printf '%s\n' "$dups" | grep -qxF -- "$name"; then
      name="$name+$( (cd "$path" && pwd -P) | /usr/bin/shasum -a 256 | cut -c1-6)"
    fi
    printf '%s\t%s\t%s\n' "$name" "$type" "$path"
  done < "$tmp"
  rm -f "$tmp"
}

# ── Sides ────────────────────────────────────────────────────────────────────
# See SIDES in the header. All three settings are DATA rendered into
# paths.env by hosts/common/paths-env.nix, read here and never evaluated:
#   SC_GIT_OWNERS     "side:owner owner" entries joined by "|": the GitHub
#                     owners of each side (sc.eraseReady.gitOwners.sides). A
#                     side is a role's label; until 2026-12-03 there were two
#                     variables, one for each of two built-in names
#   SC_GIT_WIP_SIDES  "side:relative path" entries joined by "|", the owner's
#                     declarations (sc.eraseReady.gitSides) for targets whose
#                     owner is unknown, plus "none" for any target
# git_wip_role: this host's role when it can name a side, else nothing. A
# role that is one of this file's own answers ("unknown", "none", ...) must
# never be compared with one: every repository whose owner is unknown would
# read as this Mac's own and be written (PR #349 review; until 2026-12-03
# the callers passed only two names, which refused such a role by accident).
git_wip_role() { if _gw_is_side "${SC_ROLE:-}"; then printf '%s' "$SC_ROLE"; fi; }

# The remote URL forms, from the table hosts/common/sc.nix reads as well
# (scripts/lib/git-remote-forms.tsv). A missing table leaves every regex
# empty, which reads no URL, so every repository is "owner unknown": the
# failure is loud in the report and sends nothing to the wrong Drive.
GW_URL_RE='' GW_SCP_RE='' GW_OWNER_RE='' GW_GITHUB_HOSTS=''
if [ -f "$(dirname "${BASH_SOURCE[0]}")/git-remote-forms.tsv" ]; then
  while IFS=$'\t' read -r _gw_k _gw_v; do
    case "$_gw_k" in
      url) GW_URL_RE="$_gw_v" ;;
      scp) GW_SCP_RE="$_gw_v" ;;
      owner) GW_OWNER_RE="$_gw_v" ;;
      hosts) GW_GITHUB_HOSTS=" $_gw_v " ;;
    esac
  done < "$(dirname "${BASH_SOURCE[0]}")/git-remote-forms.tsv"
  unset _gw_k _gw_v
fi

_gw_lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

# _gw_ssh_hostname <host>: the host ssh would connect to for <host>, an alias
# in ~/.ssh/config included (`ssh -G` prints the configuration and connects
# to nothing), lowercased; nothing when ssh cannot say. The host is passed in
# the case the URL spells it, because that is what git hands ssh, and ssh
# matches Host patterns case-sensitively (measured 2026-10-25: "Host
# github-work" does not apply to GitHub-Work). A host starting with "-" is
# refused, as git refuses it. GIT_WIP_SSH_CONFIG (tests) replaces the config.
_gw_ssh_hostname() {
  local cfg=()
  case "$1" in ''|-*) return 0 ;; esac
  [ -n "${GIT_WIP_SSH_CONFIG:-}" ] && cfg=(-F "$GIT_WIP_SSH_CONFIG")
  /usr/bin/ssh ${cfg[@]+"${cfg[@]}"} -G -- "$1" </dev/null 2>/dev/null \
    | awk '$1 == "hostname" { print tolower($2); exit }'
}

# _gw_is_side <word>: whether the word can name a side: a label, and none of
# the words that already mean an answer in this file. flake.nix refuses the
# same words as a role and hosts/common/sc.nix as a side, so this only
# matters for a paths.env written by hand: such an entry is read as
# unreadable, never as a side.
_gw_is_side() {
  case "$1" in ''|none|unknown|failed|other|both|unreadable|common) return 1 ;; esac
  # The letters are spelled out: the system bash (3.2) under a UTF-8 locale
  # reads [a-z] by collation, capitals and accented letters included
  # (measured 2026-12-03, /bin/bash 3.2.57, en_US.UTF-8: "Work" passed).
  case "$1" in [!abcdefghijklmnopqrstuvwxyz]*|*[!abcdefghijklmnopqrstuvwxyz0123456789-]*) return 1 ;; esac
  return 0
}

# _gw_owner_side <owner>: the side whose list in SC_GIT_OWNERS holds the
# owner, "both" for an owner on more than one side's list, or nothing (an
# owner of no list). An owner on two sides' lists is ambiguous;
# hosts/common/sc.nix asserts the lists are disjoint, and this reader never
# guesses either.
_gw_owner_side() {
  local o="$1" rest="${SC_GIT_OWNERS:-}" entry side hit=""
  while [ -n "$rest" ]; do
    entry="${rest%%|*}"
    case "$rest" in *"|"*) rest="${rest#*|}" ;; *) rest="" ;; esac
    case "$entry" in ?*:*) ;; *) continue ;; esac
    side="${entry%%:*}"
    case " $(_gw_lower "${entry#*:}") " in *" $o "*) ;; *) continue ;; esac
    if [ -n "$hit" ] && [ "$hit" != "$side" ]; then printf both; return 0; fi
    hit="$side"
  done
  printf '%s' "$hit"
}

# _gw_url_class <url>: what one remote URL says about the repository's side,
# the URL being git's own resolution of it (insteadOf applied):
#   <a side>        a GitHub host whose owner is on that side's list (the
#                   side's label)
#   other           a GitHub host whose owner is on no side's list (a fork's
#                   upstream, a third-party project): it says nothing
#   unreadable      anything else: a URL neither form reads (a local path, a
#                   file:// URL), a host that is not GitHub even after the SSH
#                   config resolves it (a work repo can live on any host), a
#                   GitHub path with no owner, an owner on two sides' lists
# PR #222 review round 2, M1: an unreadable remote was skipped like an
# upstream, so an employer remote spelled through an SSH alias, insteadOf
# or ssh.github.com:443 left the personal remote beside it to decide.
_gw_url_class() {
  local url="$1" scheme="" host="" path="" h o s nc=0
  shopt -q nocasematch && nc=1
  shopt -s nocasematch
  if [ -n "$GW_URL_RE" ] && [[ $url =~ $GW_URL_RE ]]; then
    scheme="${BASH_REMATCH[1]}"; host="${BASH_REMATCH[3]}"; path="${BASH_REMATCH[5]}"
  elif [[ $url != *://* ]] && [ -n "$GW_SCP_RE" ] && [[ $url =~ $GW_SCP_RE ]]; then
    scheme=ssh; host="${BASH_REMATCH[2]}"; path="${BASH_REMATCH[3]}"
  fi
  [ "$nc" -eq 1 ] || shopt -u nocasematch
  if [ -z "$host" ]; then printf unreadable; return 0; fi
  h="$(_gw_lower "$host")"
  case "$GW_GITHUB_HOSTS" in
    *" $h "*) ;;
    *)
      # Not GitHub by name: an SSH alias may still be, when ssh would go there.
      case "$(_gw_lower "$scheme")" in ssh|git+ssh|ssh+git) h="$(_gw_ssh_hostname "$host")" ;; *) h="" ;; esac
      case "$GW_GITHUB_HOSTS" in *" ${h:-.} "*) ;; *) printf unreadable; return 0 ;; esac ;;
  esac
  path="$(_gw_lower "$path")"
  if [ -z "$GW_OWNER_RE" ] || ! [[ $path =~ $GW_OWNER_RE ]]; then printf unreadable; return 0; fi
  o="${BASH_REMATCH[1]}"
  s="$(_gw_owner_side "$o")"
  case "$s" in
    '') printf other ;;
    both) printf unreadable ;;
    *) if _gw_is_side "$s"; then printf '%s' "$s"; else printf unreadable; fi ;;
  esac
}

# _gw_declared <relative path>: the side SC_GIT_WIP_SIDES declares for exactly
# that path ("." is the root's own files), or nothing. Keys are normalised
# ("./x/" is "x") here as in hosts/common/sc.nix (review round 2, L6).
_gw_declared() {
  [ -n "${SC_GIT_WIP_SIDES:-}" ] || return 0
  printf '%s' "$SC_GIT_WIP_SIDES" | GW_WANT="$1" awk 'BEGIN { RS = "|" }
    { sub(/\n$/, ""); i = index($0, ":"); if (i < 2) next
      k = substr($0, i + 1); while (sub(/^\.\//, "", k)) ; while (k ~ /.\/$/) sub(/\/$/, "", k); if (k == "") k = "."
      if (k == ENVIRON["GW_WANT"]) s = substr($0, 1, i - 1) }
    END { printf "%s", s }'
}

# git_wip_unmatched_sides <targets-file>: each declared key (normalised) that
# names no target in the file, one per line. A mistyped key changes nothing
# and fails closed (its target stays "owner unknown"), but silently; the
# backup names it (review round 2, L6).
git_wip_unmatched_sides() {
  local rels
  [ -n "${SC_GIT_WIP_SIDES:-}" ] || return 0
  rels="$(while IFS=$'\t' read -r _ type path; do [ "$type" = wt ] || { _gw_rel "$path"; printf '\n'; }; done < "$1")"
  printf '%s' "$SC_GIT_WIP_SIDES" | GW_RELS="$rels" awk 'BEGIN { RS = "|"; n = split(ENVIRON["GW_RELS"], r, "\n"); for (i = 1; i <= n; i++) have[r[i]] = 1 }
    { sub(/\n$/, ""); i = index($0, ":"); if (i < 2) next
      k = substr($0, i + 1); while (sub(/^\.\//, "", k)) ; while (k ~ /.\/$/) sub(/\/$/, "", k); if (k == "") k = "."
      if (!(k in have)) print k }'
}

# _gw_rel <path>: the path relative to the root ("." for the root itself), or
# the path unchanged when it lies outside the root. Both spellings of the root
# are tried, because `git worktree list` prints physical paths.
_gw_rel() {
  local root rootp
  root="$(git_wip_root)"; rootp="$(cd "$root" 2>/dev/null && pwd -P)"
  case "$1" in
    "$root"|"$rootp") printf . ;;
    "$root"/*) printf '%s' "${1#"$root"/}" ;;
    "$rootp"/*) printf '%s' "${1#"$rootp"/}" ;;
    *) printf '%s' "$1" ;;
  esac
}

# git_wip_side <type> <path>: whose Drive may hold the target -- a side's
# label, none (declared: never snapshotted, never reported), unknown, or
# failed (a broken repository, or git could not list its remotes: a FAILED
# row, never a guess; _gw_fail_why says which).
#   1. A "none" declaration wins: the owner has decided it needs no copy.
#   2. Every URL of every remote (a linked worktree reads its main
#      repository's), fetch and push alike, as git resolves it -- `git remote
#      get-url --all` and `--push --all` apply insteadOf, pushInsteadOf and
#      pushurl -- classed by _gw_url_class. Remotes on BOTH sides are
#      unknown, and no declaration overrides that.
#   3. Any unreadable remote: unknown, unless the declaration for the path
#      names a side that every readable remote agrees with (or there is no
#      readable one): the owner can settle a repository with, say, a mirror on
#      another host, but cannot move one whose GitHub remote says otherwise.
#   4. One side among the readable remotes is the answer, whatever others
#      point at owners of no list (a fork's upstream).
#   5. No remote of a listed owner: the declaration (for a linked worktree,
#      its main repository's path), else unknown.
# A declaration never moves a repository whose owner is known: a typo in it
# must not be able to send a personal repo to the work Drive.
git_wip_side() {
  local type="$1" path="$2" key decl names name urls url c sides="" bad=0
  key="$path"
  if [ "$type" = wt ]; then
    key="$(_gw_main_path "$path")"
    [ -n "$key" ] || key="$path"
  fi
  decl="$(_gw_declared "$(_gw_rel "$key")")"
  if [ "$decl" = none ]; then printf none; return 0; fi
  case "$type" in
    broken|badname) printf failed; return 0 ;;
    repo|bare|wt)
      if ! names="$(_gw "$path" remote 2>/dev/null)"; then printf failed; return 0; fi
      while IFS= read -r name; do
        [ -n "$name" ] || continue
        # A remote with no URL git can name is unreadable, not a reason to
        # stop reading the others.
        if ! urls="$( { _gw "$path" remote get-url --all -- "$name" \
                         && _gw "$path" remote get-url --push --all -- "$name"; } 2>/dev/null)"; then
          bad=1; continue
        fi
        while IFS= read -r url; do
          [ -n "$url" ] || continue
          c="$(_gw_url_class "$url")"
          # _gw_url_class answers other, unreadable or a side's label.
          case "$c" in
            other) ;;
            ''|unreadable) bad=1 ;;
            *) case " $sides " in *" $c "*) ;; *) sides="${sides:+$sides }$c" ;; esac ;;
          esac
        done <<< "$urls"
      done <<< "$names"
      ;;
  esac
  case "$sides" in *" "*) printf unknown; return 0 ;; esac
  if [ "$bad" -eq 1 ]; then
    if _gw_is_side "$decl" && { [ -z "$sides" ] || [ "$sides" = "$decl" ]; }; then printf '%s' "$decl"; return 0; fi
    printf unknown; return 0
  fi
  if [ -n "$sides" ]; then printf '%s' "$sides"; return 0; fi
  if _gw_is_side "$decl"; then printf '%s' "$decl"; else printf unknown; fi
}

# _gw_fail_why <type>: the reason for a target whose side is "failed".
_gw_fail_why() {
  case "$1" in
    broken) printf 'git cannot open it as a repository' ;;
    badname) printf 'name not supported: its path holds a newline or tab (rename it)' ;;
    *) printf 'git remote failed' ;;
  esac
}

# _gw_held <text>: one line in $GIT_WIP_HELD, when set. A tab or newline in a
# name is shown as "?", so the TSV erase-readiness reads keeps its shape.
_gw_held() {
  [ -n "${GIT_WIP_HELD:-}" ] || return 0
  local s="${1//$'\t'/?}"
  printf '%s\n' "${s//$'\n'/?}" >> "$GIT_WIP_HELD"
}

# _gw_filter <base> [<nested-file>]: NUL-separated relative paths on stdin ->
# the ones to back up on stdout. Drops rebuilt trees (GIT_WIP_SKIP_RE), a
# nested repository (`git ls-files --others` lists one as "sub/", and a tar
# would descend into it; it is its own target), the paths under the
# directories listed in <nested-file> (NUL-separated, relative: the
# repositories inside a plain folder), and anything secret-looking
# (_gw_is_credential: GIT_WIP_DENY_GLOBS and both credential tables -- no
# credential file goes to Google in a tar; for the commits in a bundle see
# SECRETS in the header). Held names are
# appended, relative, to $GIT_WIP_HELD when set. 1 (GW_ERR) when the filter
# itself fails.
_gw_filter() {
  local base="$1" p rc
  # The rebuilt-tree and <nested> tests are ONE perl pass over the whole
  # stream: a grep per path made a real ~/Github walk take over ten minutes (a
  # repo with tens of thousands of untracked, unignored dependency files is
  # not unusual), and a here-string per path is a temp file each under bash
  # 3.2. What reaches the loop below is what will be backed up, so its
  # per-path work is shell builtins only (the credential tests read bytes only
  # for a "*.key" or GCP-key-shaped name).
  GW_RE="$GIT_WIP_SKIP_RE" GW_NESTED_FILE="${2:-}" /usr/bin/perl -0 -lne '
    BEGIN { $re = qr/$ENV{GW_RE}/; @n = ();
            if (length $ENV{GW_NESTED_FILE}) {
              open(my $f, "<", $ENV{GW_NESTED_FILE}) or die "nested list: $!\n";
              @n = grep { length } map { chomp; $_ } <$f>; close $f } }
    s{^\./}{}; next unless length; next if m{^\.claude/worktrees/}; next if $_ =~ $re;
    my $p = $_; next if grep { index($p, "$_/") == 0 } @n; print' |
  while IFS= read -r -d '' p; do
    case "$p" in */) [ -e "$base/$p.git" ] && continue ;; esac
    if _gw_is_credential "$base" "${p%/}"; then
      _gw_held "$p"
      continue
    fi
    printf '%s\0' "$p"
  done
  rc="${PIPESTATUS[0]}"
  [ "$rc" -eq 0 ] || { GW_ERR="the path filter failed"; return 1; }
}

# _gw_secret_path <relative path>: 0 when the deny list holds it (a directory
# or trailing-path entry, or its basename), 2 when the allow list clears the
# basename (the fleet table is then not asked), 1 when neither speaks.
_gw_secret_path() {
  local p="$1" n="${1##*/}" rc=1 ext=0 nc=0
  shopt -q extglob && ext=1
  shopt -q nocasematch && nc=1
  shopt -s extglob nocasematch
  # shellcheck disable=SC2053  # the patterns are globs on purpose
  if [ -n "$GIT_WIP_DENY_DIR_RE" ] && [[ $p =~ $GIT_WIP_DENY_DIR_RE ]]; then rc=0
  elif [ -n "$GIT_WIP_DENY_PATH_RE" ] && [[ $p =~ $GIT_WIP_DENY_PATH_RE ]]; then rc=0
  elif [[ $n == $GIT_WIP_ALLOW_PAT ]]; then rc=2
  elif [[ $n == $GIT_WIP_DENY_PAT ]]; then rc=0
  fi
  [ "$ext" -eq 1 ] || shopt -u extglob
  [ "$nc" -eq 1 ] || shopt -u nocasematch
  return "$rc"
}

# _gw_is_credential <base> <relative path>: a file in a working tree that
# must stay off Drive. The fleet table reads a few bytes for the shapes a
# name alone cannot settle (a Keynote deck named *.key, a GCP key's JSON).
_gw_is_credential() {
  local rc
  _gw_secret_path "$2"; rc=$?
  [ "$rc" -eq 0 ] && return 0
  [ "$rc" -eq 2 ] && return 1
  declare -F is_key_file >/dev/null && is_key_file "$1/$2" && return 0
  declare -F is_gcp_service_account >/dev/null && is_gcp_service_account "$1/$2" && return 0
  return 1
}

# _gw_is_secret_name <relative path>: the same deny test for a name that may
# not exist on disk (a file inside a stash or an unpushed commit). The shapes
# the fleet table settles by reading bytes (a "*.key" that may be a Keynote
# deck, a GCP-key-shaped JSON name) count as secret here: there are no bytes
# to read, and the safe side is to hold.
_gw_is_secret_name() {
  local rc
  _gw_secret_path "$1"; rc=$?
  [ "$rc" -eq 0 ] && return 0
  [ "$rc" -eq 2 ] && return 1
  declare -F _cred_match >/dev/null || return 1
  _cred_match "${1##*/}" ${CREDENTIAL_KEY_GLOBS[@]+"${CREDENTIAL_KEY_GLOBS[@]}"} '*.key' \
    ${CREDENTIAL_GCP_NAME_GLOBS[@]+"${CREDENTIAL_GCP_NAME_GLOBS[@]}"}
}

# _gw_shown <name>: a name for one line of a log or a TSV (tab and newline as
# "?"); never the file's contents.
_gw_shown() { local s="${1//$'\t'/?}"; printf '%s' "${s//$'\n'/?}"; }

# The listing producers below share one contract (review round 2, M4): the
# list on stdout and status 0, or status 1 with GW_ERR naming what failed.
# Every git and find call's status is checked, because a failed read printed
# nothing, and nothing is exactly what "no work at risk" looks like.

# git_wip_untracked_list <worktree>: NUL-separated untracked, not-ignored paths
# to back up, relative to the worktree.
git_wip_untracked_list() {
  local tmp rc
  tmp="$(mktemp "${TMPDIR:-/tmp}/git-wip.XXXXXX")" || { GW_ERR="mktemp failed"; return 1; }
  if ! _gw "$1" ls-files --others --exclude-standard -z > "$tmp" 2>/dev/null; then
    rm -f "$tmp"; GW_ERR="git ls-files failed"; return 1
  fi
  # The repositories nested in the untracked tree are their own targets
  # (git_wip_targets finds the same ones), so none of their files is tarred.
  if ! _gw_nested_scan "$1" < "$tmp" > "$tmp.nested"; then
    rm -f "$tmp" "$tmp.nested"; GW_ERR="the nested-repository scan failed"; return 1
  fi
  _gw_filter "$1" "$tmp.nested" < "$tmp"; rc=$?
  rm -f "$tmp" "$tmp.nested"; return "$rc"
}

# git_wip_dir_list <dir>: NUL-separated files under a plain folder, relative,
# with the same exclusions; nested repositories are their own targets. A
# folder find cannot read fails the whole list rather than leaving its files
# out of it.
git_wip_dir_list() {
  local tmp rc
  tmp="$(mktemp "${TMPDIR:-/tmp}/git-wip.XXXXXX")" || { GW_ERR="mktemp failed"; return 1; }
  if ! _gw_repos_in "$1" > "$tmp.nested"; then rm -f "$tmp" "$tmp.nested"; return 1; fi
  # The commonest rebuilt trees are pruned here only so find does not walk
  # them; _gw_filter's GIT_WIP_SKIP_RE is what decides.
  if ! (cd "$1" && /usr/bin/find . \( -name .git -o -name node_modules -o -name .venv -o -name venv \) -prune -o \
        \( -type f -o -type l \) -print0) > "$tmp" 2>/dev/null; then
    rm -f "$tmp" "$tmp.nested"; GW_ERR="find failed (a folder it cannot read?)"; return 1
  fi
  _gw_filter "$1" "$tmp.nested" < "$tmp"; rc=$?
  rm -f "$tmp" "$tmp.nested"; return "$rc"
}

# git_wip_loose_list <root>: NUL-separated files lying directly in the root
# (Finder's .DS_Store aside), with the same secret test.
git_wip_loose_list() {
  local tmp rc
  tmp="$(mktemp "${TMPDIR:-/tmp}/git-wip.XXXXXX")" || { GW_ERR="mktemp failed"; return 1; }
  if ! (cd "$1" && /usr/bin/find . -mindepth 1 -maxdepth 1 \( -type f -o -type l \) \
        ! -name .DS_Store ! -name .localized -print0) > "$tmp" 2>/dev/null; then
    rm -f "$tmp"; GW_ERR="find failed"; return 1
  fi
  _gw_filter "$1" < "$tmp"; rc=$?
  rm -f "$tmp"; return "$rc"
}

# git_wip_diff <worktree>: the patch the backup writes -- `git diff --binary
# HEAD` (staged and unstaged), or the staged changes on an unborn branch --
# without any secret-looking file, whose name is appended to $GIT_WIP_HELD
# instead: a changed tracked .pem or .envrc would otherwise reach Drive in the
# patch. "--" ends the revision: a file named HEAD made `git diff HEAD` fail
# as ambiguous. A HEAD whose commit is missing fails here (rev-parse still
# resolves the ref).
git_wip_diff() {
  local p="$1" base=HEAD f ex=() tmp
  _gw "$p" rev-parse -q --verify HEAD >/dev/null 2>&1 || base=--cached
  tmp="$(mktemp "${TMPDIR:-/tmp}/git-wip.XXXXXX")" || { GW_ERR="mktemp failed"; return 1; }
  if ! _gw "$p" diff --name-only --no-renames -z "$base" -- > "$tmp" 2>/dev/null; then
    rm -f "$tmp"; GW_ERR="git diff failed"; return 1
  fi
  while IFS= read -r -d '' f; do
    _gw_is_credential "$p" "$f" || continue
    ex+=(":(exclude,literal)$f")
    _gw_held "$f"
  done < "$tmp"
  rm -f "$tmp"
  _gw "$p" diff "${GIT_WIP_DIFF_OPTS[@]}" "$base" -- ${ex[@]+"${ex[@]}"} || { GW_ERR="git diff failed"; return 1; }
}

# _gw_sum: sha256 of stdin, or "-" when stdin is empty.
_gw_sum() {
  local tmp sum
  tmp="$(mktemp "${TMPDIR:-/tmp}/git-wip-fp.XXXXXX")" || { printf '!mktemp failed'; return 0; }
  cat > "$tmp"
  if [ -s "$tmp" ]; then sum="$(/usr/bin/shasum -a 256 < "$tmp" | cut -d' ' -f1)"; else sum=-; fi
  rm -f "$tmp"; printf '%s' "$sum"
}

# _gw_stat_list <base>: NUL-separated relative paths on stdin -> one
# "size mtime ctime path" line each (metadata only, one batched stat). ctime
# because a copy that keeps its original mtime (cp -p, rsync -a, AirDrop) and
# its size would otherwise read as unchanged; ctime cannot be backdated.
_gw_stat_list() {
  local tmp
  tmp="$(mktemp "${TMPDIR:-/tmp}/git-wip.XXXXXX")" || { GW_ERR="mktemp failed"; return 1; }
  # /usr/bin/xargs by path: GNU xargs (first on an activation PATH) runs its
  # command once on empty input, and BSD stat with no operand stats stdin.
  # "--" before the names: a file named "-C" or "--help" was a usage error
  # that emptied the whole list, and one named "-L" a flag that dropped out of
  # it (review round 2, M4).
  if ! (cd "$1" && /usr/bin/xargs -0 /usr/bin/stat -f '%z %m %c %N' --) > "$tmp" 2>/dev/null; then
    rm -f "$tmp"; GW_ERR="stat failed (a file vanished or cannot be read)"; return 1
  fi
  LC_ALL=C sort "$tmp"; rm -f "$tmp"
}

# git_wip_unpushed <repo>: "<sha> <refname>" for every local branch with a
# commit reachable from no remote-tracking ref -- what `git bundle create
# <branches> --not --remotes` would carry. A repo with no remote at all has
# every branch here. The remote-tracking refs are trusted as of the last
# fetch; this never fetches.
#
# Two git calls whatever the branch count: a branch has a commit on no remote
# exactly when its TIP is on no remote (a tip reachable from a remote takes
# every ancestor with it), so the tips that appear in `rev-list --branches
# --not --remotes` are the unpushed branches. A missing commit object fails
# the walk, and so this.
git_wip_unpushed() {
  local tmp rc=0
  tmp="$(mktemp "${TMPDIR:-/tmp}/git-wip.XXXXXX")" || { GW_ERR="mktemp failed"; return 1; }
  if ! _gw "$1" rev-list --branches --not --remotes -- > "$tmp" 2>/dev/null; then
    rm -f "$tmp"; GW_ERR="git rev-list failed (a missing object?)"; return 1
  fi
  if [ -s "$tmp" ]; then
    if _gw "$1" for-each-ref --format='%(objectname) %(refname)' refs/heads > "$tmp.refs" 2>/dev/null; then
      awk 'NR == FNR { u[$1] = 1; next } ($1 in u)' "$tmp" "$tmp.refs"
    else
      rc=1; GW_ERR="git for-each-ref failed"
    fi
  fi
  rm -f "$tmp" "$tmp.refs"; return "$rc"
}

# git_wip_stashes <repo>: "<n> <sha>" per line, newest first, for every stash
# that may be bundled: stash@{n} and its commit. A stash is never pushed, and
# `stash -u` / `stash -a` capture exactly the untracked and ignored files the
# deny list exists for, so each stash's names are read first -- the changes
# of its worktree commit and of its index commit against its base, and every
# file of its untracked commit (^3) -- and a stash holding a secret-looking
# one is left out whole, named in $GIT_WIP_HELD as "stash@{n}: <name>" for
# every such name (review round 2, M2: a .env stashed with -u reached Drive
# inside the stash bundle). 1 (GW_ERR) on any failed read.
git_wip_stashes() {
  local r="$1" tmp names n=0 sha np pa=() hit f rc=0
  tmp="$(mktemp "${TMPDIR:-/tmp}/git-wip.XXXXXX")" || { GW_ERR="mktemp failed"; return 1; }
  names="$tmp.names"
  if ! _gw "$r" stash list --format=%H > "$tmp" 2>/dev/null; then
    rm -f "$tmp"; GW_ERR="git stash list failed"; return 1
  fi
  while IFS= read -r sha; do
    [ -n "$sha" ] || continue
    # The parent count, read rather than guessed: a stash has two (base and
    # index) or three (with -u or -a, the untracked commit).
    if ! np="$(_gw "$r" rev-list --parents -n 1 "$sha" -- 2>/dev/null)"; then
      rc=1; GW_ERR="git rev-list of stash@{$n} failed (a missing object?)"; break
    fi
    read -r -a pa <<< "$np"; np=$(( ${#pa[@]} - 1 ))
    if ! { _gw "$r" diff --name-only --no-renames -z "$sha^1" "$sha" -- \
           && { [ "$np" -lt 2 ] || _gw "$r" diff --name-only --no-renames -z "$sha^1" "$sha^2" --; } \
           && { [ "$np" -lt 3 ] || _gw "$r" ls-tree -r --name-only -z "$sha^3"; }; } > "$names" 2>/dev/null; then
      rc=1; GW_ERR="git diff of stash@{$n} failed"; break
    fi
    hit=0
    # Sorted and unique: a staged file is in both the index and the worktree
    # commit's changes.
    while IFS= read -r -d '' f; do
      _gw_is_secret_name "$f" || continue
      hit=1; _gw_held "stash@{$n}: $f"
    done < <(LC_ALL=C sort -zu "$names")
    [ "$hit" -eq 1 ] || printf '%s %s\n' "$n" "$sha"
    n=$((n + 1))
  done < "$tmp"
  rm -f "$tmp" "$names"; return "$rc"
}

# git_wip_history_secrets <repo> <revs...>: the secret-looking names that the
# commits reachable from <revs> and from no remote-tracking ref add, change or
# delete (merges against each parent), one per line, shown with _gw_shown,
# sorted and unique. Those commits are in the bundle by the nature of a
# bundle, and kept there: it is the owner's own history, the same trust
# domain as pushing it to that side's GitHub. But never silently (review
# round 2, M2): the backup names each one, so the owner can rewrite the
# branch before it is ever pushed. 1 (GW_ERR) on a failed read.
git_wip_history_secrets() {
  local r="$1" tmp f; shift
  [ $# -gt 0 ] || return 0
  tmp="$(mktemp "${TMPDIR:-/tmp}/git-wip.XXXXXX")" || { GW_ERR="mktemp failed"; return 1; }
  if ! _gw "$r" log -m --no-renames --format= --name-only -z "$@" --not --remotes -- > "$tmp" 2>/dev/null; then
    rm -f "$tmp"; GW_ERR="git log failed (a missing object?)"; return 1
  fi
  while IFS= read -r -d '' f; do
    f="${f#$'\n'}"
    [ -n "$f" ] || continue
    _gw_is_secret_name "$f" && { _gw_shown "$f"; printf '\n'; }
  done < "$tmp" | LC_ALL=C sort -u
  rm -f "$tmp"
}

# _gw_on_no_remote <repo> <rev-list args...>: the sorted commits those revs
# reach that no remote-tracking ref does -- exactly what a thin bundle of them
# carries, so a fingerprint over it changes whenever the bundle's content
# would, including when a base branch's remote ref is pruned and its commits
# fall out of every remote (the tips alone would not change then).
_gw_on_no_remote() {
  local r="$1" tmp; shift
  tmp="$(mktemp "${TMPDIR:-/tmp}/git-wip.XXXXXX")" || { GW_ERR="mktemp failed"; return 1; }
  if ! _gw "$r" rev-list "$@" --not --remotes -- > "$tmp" 2>/dev/null; then
    rm -f "$tmp"; GW_ERR="git rev-list failed (a missing object?)"; return 1
  fi
  LC_ALL=C sort "$tmp"; rm -f "$tmp"
}

# git_wip_fingerprint <type> <path> <kind>: see the header; "!<reason>" when a
# read failed. Never "-" for a failure, which means nothing at risk: until
# review round 2 (M4) a failed stat or rev-list printed nothing, which hashed
# to "-", and a corrupt or unlistable repository was recorded and reported
# as safe.
git_wip_fingerprint() {
  local t
  GW_ERR=""
  t="$(mktemp "${TMPDIR:-/tmp}/git-wip-fp.XXXXXX")" || { printf '!mktemp failed'; return 0; }
  if _gw_fp_bytes "$1" "$2" "$3" "$t"; then _gw_sum < "$t"; else printf '!%s' "${GW_ERR:-a read failed}"; fi
  rm -f "$t" "$t".*
}

# _gw_fp_bytes <type> <path> <kind> <file>: what the fingerprint hashes, into
# <file> (empty: nothing at risk); 1 (GW_ERR) when a read failed. The bytes are
# those of the first version, so no recorded snapshot reads as changed after
# an upgrade.
_gw_fp_bytes() {
  local path="$2" kind="$3" fp="$4" head shas
  : > "$fp"
  case "$kind" in
    branches)
      git_wip_unpushed "$path" > "$fp.u" || return 1
      _gw_on_no_remote "$path" --branches > "$fp.c" || return 1
      { LC_ALL=C sort "$fp.u"; cat "$fp.c"; } > "$fp" ;;
    stashes)
      git_wip_stashes "$path" > "$fp.s" || return 1
      shas="$(cut -d' ' -f2 "$fp.s")"
      [ -n "$shas" ] || return 0
      # shellcheck disable=SC2086  # one sha per word
      _gw_on_no_remote "$path" $shas > "$fp.c" || return 1
      { printf '%s\n' "$shas"; cat "$fp.c"; } > "$fp" ;;
    worktree)
      # The base commit is part of it: the same patch on a new HEAD is a
      # different snapshot, since the patch only restores onto its own base.
      head="$(_gw "$path" rev-parse -q --verify HEAD 2>/dev/null || echo unborn)"
      git_wip_diff "$path" > "$fp.d" 2>/dev/null || return 1
      if [ -s "$fp.d" ]; then { printf '%s\n' "$head"; cat "$fp.d"; } > "$fp"; fi ;;
    untracked)
      git_wip_untracked_list "$path" > "$fp.l" || return 1
      _gw_stat_list "$path" < "$fp.l" > "$fp" || return 1 ;;
    dir)
      git_wip_dir_list "$path" > "$fp.l" || return 1
      _gw_stat_list "$path" < "$fp.l" > "$fp" || return 1 ;;
    loose)
      git_wip_loose_list "$path" > "$fp.l" || return 1
      _gw_stat_list "$path" < "$fp.l" > "$fp" || return 1 ;;
  esac
  return 0
}

# ── Recorded state ───────────────────────────────────────────────────────────
# fingerprints.tsv: `name<TAB>kind<TAB>fingerprint<TAB>yyyymmdd`, the last
# VERIFIED snapshot per (target, kind), "-" recorded too once a kind empties.
# DATA, read with awk and never sourced. A (target, kind) with no row counts
# as "-": a new repo with work in it is "never snapshotted".
git_wip_fp_file() { printf '%s/fingerprints.tsv' "$(git_wip_state)"; }

git_wip_recorded() {   # git_wip_recorded <name> <kind> -> fingerprint or "-"
  local f; f="$(git_wip_fp_file)"
  [ -f "$f" ] || { printf -- '-'; return 0; }
  awk -F'\t' -v n="$1" -v k="$2" '$1 == n && $2 == k { fp = $3 } END { printf "%s", (fp == "" ? "-" : fp) }' "$f"
}

git_wip_recorded_date() {   # git_wip_recorded_date <name> <kind> -> yyyymmdd or ""
  local f; f="$(git_wip_fp_file)"
  [ -f "$f" ] || return 0
  awk -F'\t' -v n="$1" -v k="$2" '$1 == n && $2 == k { d = $4 } END { printf "%s", d }' "$f"
}

git_wip_record() {   # git_wip_record <name> <kind> <fingerprint> <yyyymmdd>
  local f tmp; f="$(git_wip_fp_file)"
  mkdir -p "$(dirname "$f")" 2>/dev/null || return 1
  tmp="$(mktemp "$f.XXXXXX")" || return 1
  { [ -f "$f" ] && awk -F'\t' -v n="$1" -v k="$2" '!($1 == n && $2 == k)' "$f"
    printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4"; } > "$tmp" && mv -f "$tmp" "$f"
}

# _gw_no_upstream <repo>: 0 when the repository has a remote but no
# remote-tracking ref -- a bare clone (no fetch refspec) or a remote never
# fetched -- so what the remote holds cannot be told and every branch counts
# as unpushed. Measured on the work Mac (review round 2, M5): ~/Github/plans.git
# is such a bare clone, so all 13 of its commits read as unpushed whatever
# GitHub holds, and "git push" could never clear the report's row.
_gw_no_upstream() {
  [ -n "$(_gw "$1" remote 2>/dev/null)" ] || return 1
  [ -z "$(_gw "$1" for-each-ref --count=1 --format=x refs/remotes 2>/dev/null)" ]
}

# git_wip_at_risk: one line `name<TAB>kind<TAB>path<TAB>why<TAB>side` for every
# (target, kind) whose current fingerprint is work no snapshot holds. For a
# target of this host's side (git_wip_role): "never snapshotted" or "changed
# since <yyyymmdd>" -- what a backup run would write. For any other side the
# backup never writes it, so anything at risk is named: "not backed up: owner
# unknown", or "not backed up: <side> repo" -- or, for the other side's
# bare repository with no remote-tracking ref, "no upstream to compare
# against", whose remedy is a fetch refspec or a declaration: a push from a
# bare clone creates no remote-tracking ref, so it could never clear the row
# (a working clone never fetched gains one with its first push or fetch). A "none" target is left out. Whatever could not be read is "cannot read: <reason>", on any side: one row
# with kind "-" and side "failed" for a target whose side could not be
# judged, one per kind otherwise (review round 2, M4: never "nothing at
# risk").
git_wip_at_risk() {
  local name type path kind cur rec day side role
  role="$(git_wip_role)"
  while IFS=$'\t' read -r name type path; do
    side="$(git_wip_side "$type" "$path")"
    [ "$side" = none ] && continue
    if [ "$side" = failed ]; then
      printf '%s\t-\t%s\tcannot read: %s\tfailed\n' "$name" "$path" "$(_gw_fail_why "$type")"
      continue
    fi
    while IFS= read -r kind; do
      cur="$(git_wip_fingerprint "$type" "$path" "$kind")"
      [ "$cur" = - ] && continue
      case "$cur" in
        '!'*) printf '%s\t%s\t%s\tcannot read: %s\t%s\n' "$name" "$kind" "$path" "${cur#!}" "$side"; continue ;;
      esac
      if [ "$side" != "$role" ]; then
        if [ "$side" != unknown ] && [ "$type" = bare ] && _gw_no_upstream "$path"; then
          printf '%s\t%s\t%s\tno upstream to compare against\t%s\n' "$name" "$kind" "$path" "$side"
        elif [ "$side" = unknown ]; then
          printf '%s\t%s\t%s\tnot backed up: owner unknown\t%s\n' "$name" "$kind" "$path" "$side"
        else
          printf '%s\t%s\t%s\tnot backed up: %s repo\t%s\n' "$name" "$kind" "$path" "$side" "$side"
        fi
        continue
      fi
      rec="$(git_wip_recorded "$name" "$kind")"
      [ "$cur" = "$rec" ] && continue
      day="$(git_wip_recorded_date "$name" "$kind")"
      if [ -n "$day" ] && [ "$rec" != - ]; then
        printf '%s\t%s\t%s\tchanged since %s\t%s\n' "$name" "$kind" "$path" "$day" "$side"
      else
        printf '%s\t%s\t%s\tnever snapshotted\t%s\n' "$name" "$kind" "$path" "$side"
      fi
    done < <(git_wip_kinds "$type")
  done < <(git_wip_targets)
}
