# shellcheck shell=bash
# artifacts.sh: naming and publication primitives for every agent's final
# artifacts, shared by artifact-publish, Claude's SessionEnd hook and
# artifacts-reconcile so the explicit and automatic paths cannot disagree.
#
# The convention is the one the folder's root already carried by hand:
#   "<Title> (<YYYY-MM-DD>).html"  the artifact, Title Case, human-readable
#   "<Title> (<YYYY-MM-DD>).txt"   beside it, one line: the Drive HTML Viewer link
# The title is the artifact's own <title> (a Markdown artifact's first
# heading), which the model that published it chose; explicit publication uses
# today's date and historical Claude imports keep the file's last-modified day.
# A same-day collision is retained under a numbered name. No project subfolders: the same report
# published from two checkouts used to land as two identical terse files in
# two folders ("prod004-storage-plan.html" twice), while the folder's root
# held the hand-named copy.

# artifact_sanitize <text>: a title -> a file stem safe on APFS, Drive and
# iCloud (no path or drive separators, no control characters, single spaces,
# at most 90 characters, no trailing dot or space).
artifact_sanitize() {
  local s
  s="$(printf '%s' "$1" | tr '\n\r\t' '   ' \
      | LC_ALL=C sed -E 's#[/:\\|]+#-#g; s/[[:cntrl:]]//g; s/[[:space:]]+/ /g; s/^ //; s/ $//')"
  # Cut on a CHARACTER boundary whatever the caller's locale (2026-12-13).
  # `${s:0:90}` counts bytes in a C locale (launchd, hooks) and could cut a
  # multi-byte character in half, a name the file system refuses. A fixed UTF-8
  # locale for `cut` and `wc` makes it 90 characters everywhere, and a second
  # cap of 200 bytes keeps the name, with its date and a collision suffix, under
  # the 255 bytes APFS allows when the characters are 3 or 4 bytes each.
  # /usr/bin/cut and /usr/bin/wc by path: under the activation PATH the bare
  # names are GNU's, and GNU `cut -c` counts bytes whatever the locale.
  local n
  s="$(printf '%s' "$s" | LC_ALL=en_US.UTF-8 /usr/bin/cut -c1-90)"
  while [ "$(printf '%s' "$s" | LC_ALL=C /usr/bin/wc -c | tr -d ' ')" -gt 200 ]; do
    n="$(printf '%s' "$s" | LC_ALL=en_US.UTF-8 /usr/bin/wc -m | tr -d ' ')"
    [ "$n" -gt 1 ] || break
    s="$(printf '%s' "$s" | LC_ALL=en_US.UTF-8 /usr/bin/cut -c1-$((n - 1)))"
  done
  printf '%s' "$s" | sed -E 's/[ .]+$//'
}

# artifact_title_from_file <file>: the <title> of an HTML artifact or the first
# heading of a Markdown one, entity-decoded; empty when the file has neither.
artifact_title_from_file() {
  local f="$1" t="" lower
  lower="$(printf '%s' "$f" | LC_ALL=C tr '[:upper:]' '[:lower:]')"
  case "$lower" in
    *.html|*.htm)
      t="$(head -c 16384 "$f" 2>/dev/null | tr '\n\r' '  ' \
          | LC_ALL=C sed -nE 's/.*<title[^>]*>[[:space:]]*([^<]{1,200}[^<[:space:]])[[:space:]]*<\/title>.*/\1/p' | head -1)" ;;
    *.md)
      t="$(grep -m1 -E '^#{1,3} ' "$f" 2>/dev/null | sed -E 's/^#+ *//')" ;;
  esac
  printf '%s' "$t" | sed -E "s/&amp;/\\&/g; s/&lt;/</g; s/&gt;/>/g; s/&quot;/\"/g; s/&#39;/'/g; s/&apos;/'/g; s/&nbsp;/ /g; s/&mdash;|&#8212;/—/g; s/&ndash;|&#8211;/–/g; s/&hellip;/…/g; s/&rarr;/→/g; s/&larr;/←/g; s/&harr;/↔/g; s/&times;/×/g"
}

# artifact_date <file>: the file's last-modified day, YYYY-MM-DD (today when
# stat fails).
#
# /usr/bin/stat by absolute path, never bare `stat` (2026-09-12). This library
# runs from home-manager's activation (artifacts-reconcile --apply, claude.nix),
# whose PATH is store-only and starts with Nix coreutils; sc_seed_path appends
# the system directories at the END, so bare `stat` still resolves to GNU stat,
# where -f means "filesystem status" and -t means "terse". The call then printed
# a block of filesystem statistics containing slashes and a newline, exited
# non-zero, and the `|| date` fallback appended today's date to it -- so every
# name artifact_flat_name built was unusable and every mv in artifacts-reconcile
# failed (39 FAILED lines, "0 moved", on every switch since 2026-09-08). Same
# absolute-path rule, same reason, as scripts/claude-tcc.sh.
artifact_date() { /usr/bin/stat -f %Sm -t %Y-%m-%d "$1" 2>/dev/null || date +%Y-%m-%d; }

# artifact_flat_name <file> [<title>]: "<Title> (<YYYY-MM-DD>).<ext>". The
# title given wins (the hook passes the model's title for a file without a
# <title>); else the file's own title; else the file name, humanised.
artifact_flat_name() {
  local f="$1" title="${2:-}" stem ext
  [ -n "$title" ] || title="$(artifact_title_from_file "$f")"
  [ -n "$title" ] || title="$(basename "${f%.*}" | sed -E 's/[-_]+/ /g')"
  stem="$(artifact_sanitize "$title")"
  [ -n "$stem" ] || stem="artifact"
  ext="${f##*.}"
  printf '%s (%s).%s' "$stem" "$(artifact_date "$f")" "$ext"
}

# artifact_sidecar_name <flat name>: the ".txt" that carries the viewer link
# beside "<Title> (<date>).html" -> "<Title> (<date>).txt".
artifact_sidecar_name() { printf '%s.txt' "${1%.*}"; }

# artifact_has_local_dependencies <html>: true when a standalone HTML page
# refers to another local file. The Drive viewer grants one file at a time and
# serves it from googleusercontent.com, so relative assets are broken there.
# Fragments, inline data/blob URLs and network URLs are self-contained for this
# check. The intentionally small scanner covers HTML src/href/poster/action and
# CSS url(), including the forms produced by the fleet's artifact generators.
artifact_has_local_dependencies() {
  local f="$1" refs
  refs="$(LC_ALL=C grep -Eio \
    "(src|href|poster|action)[[:space:]]*=[[:space:]]*[\"']?[^\"' >]+|url\\([[:space:]]*[\"']?[^)\"']+" \
    "$f" 2>/dev/null | sed -E \
      "s/^[^=]*=[[:space:]]*[\"']?//; s/^url\\([[:space:]]*[\"']?//; s/[\"']$//" || true)"
  [ -n "$refs" ] || return 1
  while IFS= read -r ref; do
    ref="${ref%%\#*}"; ref="${ref%%\?*}"
    [ -n "$ref" ] || continue
    case "$ref" in
      http://*|https://*|//*|data:*|blob:*|mailto:*|tel:*|javascript:*|about:*) continue ;;
      *) return 0 ;;
    esac
  done <<< "$refs"
  return 1
}

_ARTIFACT_COPY_HELPER="$(dirname "${BASH_SOURCE[0]}")/artifact-copy.py"
artifact_digest() { python3 "$_ARTIFACT_COPY_HELPER" digest "$1" 2>/dev/null; }
artifact_digest_at_root() { python3 "$_ARTIFACT_COPY_HELPER" digest-root "$1" "$2" 2>/dev/null; }
artifact_copy_exclusive() {
  python3 "$_ARTIFACT_COPY_HELPER" copy "$1" "$2" "$3" "$4" "$5" 2>/dev/null
}
artifact_unlink_matching() {
  python3 "$_ARTIFACT_COPY_HELPER" unlink-matching "$1" "$2" 2>/dev/null
}
artifact_write_sidecar_exclusive() {
  local root="$1" page="$2" link="$3" tmp digest base candidate n=1 rc
  [[ "$link" =~ ^https://[^[:space:]]+$ ]] || return 1
  tmp="$(mktemp "/private/tmp/artifact-sidecar.XXXXXX")" || return 1
  chmod 0600 "$tmp" || { rm -f "$tmp"; return 1; }
  printf '%s\n' "$link" > "$tmp" || { rm -f "$tmp"; return 1; }
  digest="$(artifact_digest "$tmp")" || { rm -f "$tmp"; return 1; }
  base="$(artifact_sidecar_name "$page")"
  candidate="$root/$base"
  while :; do
    if [ -e "$candidate" ] || [ -L "$candidate" ]; then
      if [ -f "$candidate" ] && [ ! -L "$candidate" ] && [ "$(artifact_digest_at_root "$candidate" "$root")" = "$digest" ]; then
        rm -f "$tmp"; printf '%s' "$candidate"; return 0
      fi
      n=$((n + 1)); candidate="$root/${base%.txt} ($n).txt"
      continue
    fi
    artifact_copy_exclusive "$tmp" "$root" "$(basename "$candidate")" "$digest" 0600
    rc=$?
    case "$rc" in
      0) rm -f "$tmp"; printf '%s' "$candidate"; return 0 ;;
      3) continue ;;
      *) rm -f "$tmp"; return "$rc" ;;
    esac
  done
}

artifact_supported_type() {
  local ext
  ext="$(printf '%s' "${1##*.}" | LC_ALL=C tr '[:upper:]' '[:lower:]')"
  case "$ext" in
    html|htm|md|pdf|txt|rtf|csv|tsv|json|yaml|yml|doc|docx|xls|xlsx|ppt|pptx|pages|numbers|key|png|jpg|jpeg|gif|webp|svg|tif|tiff) return 0 ;;
    *) return 1 ;;
  esac
}

artifact_html_type() {
  case "$(printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]')" in *.html|*.htm) return 0 ;; *) return 1 ;; esac
}
artifact_viewer_type() {
  case "$(printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]')" in *.html|*.htm|*.md) return 0 ;; *) return 1 ;; esac
}

# artifact_publish_into_root <source> <root> [title] [date]
#
# Publishes one allowlisted final document or image at the root under the title/date
# convention. Existing files are never replaced. A byte-identical publication
# returns the existing copy; a different same-name page gets the first free,
# stable " (2)", " (3)", ... suffix. A viewer-link sidecar is written only
# when artifact-url returns a real URL; the URL is never printed or logged.
# Results are returned in ARTIFACT_PUBLISH_{OUTCOME,PATH,SIDECAR,LINK_STATUS}.
artifact_publish_into_root() {
  local src="$1" root="$2" title="${3:-}" day="${4:-}" ext name base target n=1
  local candidate side link="" link_rc=0 tmp digest candidate_digest size copy_rc
  # Exported as the function's result record for sourced callers.
  export ARTIFACT_PUBLISH_OUTCOME="failed"
  export ARTIFACT_PUBLISH_PATH=""
  export ARTIFACT_PUBLISH_SIDECAR=""
  export ARTIFACT_PUBLISH_LINK_STATUS="deferred"

  [ -f "$src" ] && [ ! -L "$src" ] || return 10
  artifact_supported_type "$src" || return 11
  if declare -F is_credential_top >/dev/null 2>&1 && is_credential_top "$src"; then return 12; fi
  if artifact_html_type "$src" && artifact_has_local_dependencies "$src"; then return 13; fi
  [ -d "$root" ] && [ ! -L "$root" ] || return 14
  size="$(/usr/bin/stat -f %z "$src" 2>/dev/null || true)"
  [[ "$size" =~ ^[0-9]+$ ]] || return 16
  if artifact_html_type "$src" && [ "$size" -gt 10485760 ]; then return 18; fi
  digest="$(artifact_digest "$src")"
  [[ "$digest" =~ ^[0-9a-f]{64}$ ]] || return 16

  [ -n "$title" ] || title="$(artifact_title_from_file "$src")"
  [ -n "$title" ] || title="$(basename "${src%.*}" | sed -E 's/[-_]+/ /g')"
  title="$(artifact_sanitize "$title")"; [ -n "$title" ] || title="Artifact"
  [ -n "$day" ] || day="$(date +%Y-%m-%d)"
  [[ "$day" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || return 15
  ext="${src##*.}"
  base="$title ($day)"
  name="$base.$ext"

  # Search every member of this collision family first. This makes a retry of
  # content that previously received " (2)" idempotent without replacing the
  # original file or creating " (3)".
  for candidate in "$root/$name" "$root/$base ("*".$ext"; do
    [ -f "$candidate" ] && [ ! -L "$candidate" ] || continue
    candidate_digest="$(artifact_digest_at_root "$candidate" "$root")"
    if [ "$digest" = "$candidate_digest" ]; then
      target="$candidate"; ARTIFACT_PUBLISH_OUTCOME="unchanged"; break
    fi
  done
  if [ -z "${target:-}" ]; then
    target="$root/$name"
    while [ -e "$target" ] || [ -L "$target" ]; do
      n=$((n + 1)); target="$root/$base ($n).$ext"
    done
    artifact_copy_exclusive "$src" "$root" "$(basename "$target")" "$digest" 0644
    copy_rc=$?
    case "$copy_rc" in
      0) ;;
      3) artifact_publish_into_root "$src" "$root" "$title" "$day"; return $? ;;
      5) return 17 ;;
      *) return 16 ;;
    esac
    ARTIFACT_PUBLISH_OUTCOME="published"
  fi
  ARTIFACT_PUBLISH_PATH="$target"

  if ! artifact_viewer_type "$target"; then
    ARTIFACT_PUBLISH_LINK_STATUS="unsupported"
    return 0
  fi
  if command -v "${ARTIFACT_URL_BIN:-artifact-url}" >/dev/null 2>&1; then
    link="$("${ARTIFACT_URL_BIN:-artifact-url}" "$target" 2>/dev/null)"; link_rc=$?
  else
    link_rc=127
  fi
  if [ "$link_rc" -eq 0 ] && [[ "$link" =~ ^https://[^[:space:]]+$ ]]; then
    if [ "$(artifact_digest_at_root "$target" "$root")" != "$digest" ]; then
      artifact_publish_into_root "$src" "$root" "$title" "$day"
      return $?
    fi
    tmp="$(mktemp "/private/tmp/artifact-sidecar.XXXXXX")" || return 0
    chmod 0600 "$tmp"
    printf '%s\n' "$link" > "$tmp"
    digest="$(artifact_digest "$tmp")"
    side="$root/$(artifact_sidecar_name "$(basename "$target")")"
    if [ -f "$side" ] && [ ! -L "$side" ] && [ "$(artifact_digest_at_root "$side" "$root")" = "$digest" ]; then
      rm -f "$tmp"
      ARTIFACT_PUBLISH_SIDECAR="$side"; ARTIFACT_PUBLISH_LINK_STATUS="existing"; return 0
    fi
    if [ -e "$side" ] || [ -L "$side" ]; then side="$target.url.txt"; fi
    n=1
    while [ -e "$side" ] || [ -L "$side" ]; do
      if [ -f "$side" ] && [ ! -L "$side" ] && [ "$(artifact_digest_at_root "$side" "$root")" = "$digest" ]; then
        rm -f "$tmp"
        ARTIFACT_PUBLISH_SIDECAR="$side"; ARTIFACT_PUBLISH_LINK_STATUS="existing"; return 0
      fi
      n=$((n + 1)); side="$target.url ($n).txt"
    done
    artifact_copy_exclusive "$tmp" "$root" "$(basename "$side")" "$digest" 0600
    copy_rc=$?
    rm -f "$tmp"
    if [ "$copy_rc" -eq 0 ]; then
      ARTIFACT_PUBLISH_SIDECAR="$side"; ARTIFACT_PUBLISH_LINK_STATUS="written"
    elif [ "$copy_rc" -eq 3 ]; then
      artifact_publish_into_root "$src" "$root" "$title" "$day"; return $?
    fi
  fi
  return 0
}
