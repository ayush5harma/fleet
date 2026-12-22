#!/usr/bin/env bash
# public-tree-check: how much of this repository still names its owner.
#
#   public-tree-check                 compare the tree with the baseline
#   public-tree-check --update        record a cleaner tree
#   public-tree-check --update --accept PATH
#                                     ...and a file that was renamed, or that code
#                                     moved into with its mentions (repeatable)
#   public-tree-check --init          write a first baseline (refuses to replace one)
#   public-tree-check --list          print "<mentions>\t<path>" for every file that names the owner
#                                     (but one declared in "expected" at its exact count)
#   public-tree-check --tree DIR --expect-zero
#                                     every file under DIR (a published tree) names no one:
#                                     no baseline, no private paths, exit 1 on any mention
#
# WHY (2026-12-03, issue #301). The owner wants this configuration published
# and modular. The part meant to be public must not name a host, a user, an
# account or the employer, and on the day this was written 181 of its 530
# files did (943 mentions). Nothing measured that, so nothing stopped the
# next comment from adding one more. This is the measure and the ratchet.
#
# Two files beside the flake declare it:
#   public-tree.json      "private": paths that never leave this repository (a
#                         trailing "/" is a directory, anything else one file);
#                         "words": identity the host registry cannot supply
#                         (the employer's names, a ticket key, a serial number);
#                         "allowed" (optional): names that may stand in the
#                         public tree although a word is inside them (the
#                         owner's GitHub handle holds their first name, and
#                         so does the bundle identifier of an app they
#                         published elsewhere);
#                         "expected" (optional): "<file>": <mentions> for a
#                         public file that names the owner by decision, which
#                         is then not counted while it holds exactly that many.
#                         "standins" (optional): "<public source>": "<path>",
#                         a public example file (or directory, both sides
#                         ending in "/") that takes the place of <path> in
#                         the published tree, where the private paths are
#                         absent, so the published flake still evaluates.
#                         Its sources are counted like any public file; a
#                         mapping that could not be carried out safely
#                         exits 3.
#   public-tree.baseline  "<mentions>\t<path>" for every public file that
#                         still matches, sorted by path.
# Both are private themselves, like everything they name.
#
# The words are the registry's (scripts/lib/public-tree-words.nix) plus the
# manifest's, matched as fixed strings without regard to case against each
# public file's text and its path. What is counted is every MENTION, leftmost
# and longest first, never overlapping: the first version counted matching
# lines, and a second name added to a line that already had one passed
# (review of PR #303). A file with a NUL in its first 8,000 bytes is binary
# and only its path is read; a symlink is read as the text of its target
# path, never as the file it points at.
# A word cut by a line continuation (a backslash and a line end) is found whole.
#
# --tree DIR scans DIR instead of this checkout, with this checkout's
# manifest and registry: it is how a tree about to be published is proved to
# name no one (an export script until 2026-12-22; since then a maintainer's
# pre-push hook on their clone of the public repository, run from their
# private fork). There every file counts, a private path
# included (a published tree must not hold one, and skipping it would hide it), and
# .git is left out. --expect-zero compares with nothing instead of the
# baseline: any mention fails, and only the count and the path are printed,
# never the line; a word in a file NAME still shows in its path.
#
# Exit status: 0 the tree is exactly the baseline; 1 a file gained a mention
# or a new file has one; 2 the tree is CLEANER than the baseline (run
# --update, so the gain is recorded and cannot be spent again); 3 usage or an
# input the check cannot trust.
#
# --update records a tree in which no file gained a mention. A file that did
# is recorded only when it is named with --accept and the TOTAL has not risen:
# that is a rename, or code that moved with its mentions, and it is a decision
# someone typed. The second version recorded any tree whose total had not
# risen, so a new mention rode in on an unrelated cleanup of the same change
# and was reported as a move (second review of PR #303). It never records a
# higher total.
#
# The counting is one perl pass and nothing else: BSD and GNU grep disagree on
# binary files, on -o with several patterns and on unusual file names, and
# the Mac and the flake's build sandbox must print the same number.
set -u

usage() { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; }
die()   { echo "public-tree-check: $*" >&2; exit 3; }

ROOT="" WORDS_FILE="" MODE=check ACCEPT="" TREE=""
while [ $# -gt 0 ]; do
  case "$1" in
    # `shift 2` with one argument left shifts nothing, and the loop then never
    # ends: a value is checked for before it is taken.
    --root|--words|--accept|--tree)
      [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "public-tree-check: $1 needs a value" >&2; usage >&2; exit 3; }
      case "$1" in
        --root)   ROOT="$2" ;;
        --words)  WORDS_FILE="$2" ;;
        --tree)   TREE="$2" ;;
        --accept) ACCEPT="$ACCEPT$2
" ;;
      esac
      shift 2 ;;
    --update) MODE=update; shift ;;
    --init)   MODE=init; shift ;;
    --list)   MODE=list; shift ;;
    --expect-zero) MODE=zero; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "public-tree-check: unknown argument '$1'" >&2; usage >&2; exit 3 ;;
  esac
done
[ -n "$ROOT" ] || ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [ -n "$TREE" ]; then
  # Only the proof of a published tree: a baseline written or rewritten from
  # another directory would be the wrong tree's.
  [ "$MODE" = zero ] || die "--tree goes with --expect-zero only"
  [ -d "$TREE" ] || die "--tree $TREE is not a directory"
  TREE="$(cd "$TREE" && pwd)"
fi
MANIFEST="$ROOT/public-tree.json"
BASELINE="$ROOT/public-tree.baseline"
[ -f "$MANIFEST" ] || die "no $MANIFEST"
command -v jq >/dev/null 2>&1 || die "jq is not on PATH"
command -v perl >/dev/null 2>&1 || die "perl is not on PATH"
# A list written as one string would be read as no entries at all, and the
# tree would then look clean.
jq -e '(.private | type == "array") and (.words | type == "array")
       and ((.private + .words) | all(type == "string"))' "$MANIFEST" >/dev/null 2>&1 \
  || die "$MANIFEST needs \"private\" and \"words\", each a list of strings"
jq -e '(.allowed // []) | type == "array" and all(.[]; type == "string")' "$MANIFEST" >/dev/null 2>&1 \
  || die "$MANIFEST: \"allowed\" must be a list of strings"
# A stand-in mapping says which public example takes a private file's place
# in the published tree (the export that carried it out was retired on
# 2026-12-22; test/public-template still builds that tree from it), so a path
# that climbs out of the tree or a file mapped onto a directory would write
# somewhere nobody reviewed.
jq -e 'def rel: type == "string" and length > 0 and (test("[\t\n\r]") | not) and (startswith("/") | not)
         and (rtrimstr("/") | split("/") | all(. != "" and . != "." and . != ".."));
       (.standins // {}) | type == "object"
       and all(to_entries[]; (.key | rel) and (.value | rel)
                             and ((.key | endswith("/")) == (.value | endswith("/"))))' \
  "$MANIFEST" >/dev/null 2>&1 \
  || die "$MANIFEST: \"standins\" must be an object of \"<public source>\": \"<path in the published tree>\", each a relative path inside the tree (no empty, \".\" or \"..\" part), a directory on both sides (a trailing \"/\") or a file on both"
# The count is bounded so that what reaches the shell's arithmetic below is
# always digits (jq prints 1e300 as it was written), and a path is one line of
# text: an empty one, or one with a tab or a line end, would be skipped or
# split by the read loop and so declare nothing while looking declared.
jq -e '(.expected // {}) | type == "object"
       and all(.[]; type == "number" and . >= 1 and . == floor and . < 1000000)
       and all(keys[]; length > 0 and (test("[\t\n\r]") | not))' \
  "$MANIFEST" >/dev/null 2>&1 \
  || die "$MANIFEST: \"expected\" must be an object of \"<file>\": <mentions>, each a path (not empty, on one line) and a whole number from 1"

T="$(mktemp -d)" || exit 3
trap 'rm -rf "$T"' EXIT
TAB="$(printf '\t')"

# ── The words ────────────────────────────────────────────────────────────────
# Each source is read to a file and its status checked on its own: in a
# pipeline a failed `nix eval` left only the manifest's words, and the first
# baseline written that way (2026-12-03) held 76 files where the registry's
# words find over twice as many.
if [ -n "$WORDS_FILE" ]; then
  cat "$WORDS_FILE" > "$T/words.host" || die "cannot read $WORDS_FILE"
else
  NIX="$(command -v nix 2>/dev/null || true)"
  [ -n "$NIX" ] || NIX=/nix/var/nix/profiles/default/bin/nix
  # The tree's own copy of the word list, which reads the registry beside it.
  "$NIX" eval --raw --file "$ROOT/scripts/lib/public-tree-words.nix" > "$T/words.host" 2>"$T/nix.err" \
    || die "could not read hosts/registry.nix or hosts/owner.nix: $(grep -E 'error: .' "$T/nix.err" | tail -1 | sed 's/^ *//')"
fi
jq -r '.words[]' "$MANIFEST" > "$T/words.manifest" || die "cannot parse $MANIFEST"
# A carriage return or a stray space is not part of a word: a words file with
# CRLF line ends matched nothing and read as a clean tree.
clean_words() { sed -e "s/$(printf '\r')\$//" -e "s/^[ $TAB]*//" -e "s/[ $TAB]*\$//" "$1" | awk 'NF'; }
clean_words "$T/words.host" > "$T/words.host.clean"
[ -s "$T/words.host.clean" ] || die "the host registry gave no words"
{ cat "$T/words.host.clean"; clean_words "$T/words.manifest"; } \
  | awk '!seen[tolower($0)]++' > "$T/words"
# A short word matches by accident (a three-letter user name is in half the
# dictionary), and every such hit would be recorded as identity.
short=$(awk 'length($0) < 4' "$T/words" | head -1)
[ -z "$short" ] || die "the word '$short' is under four characters; it would match by accident"

# ── Allowed names ────────────────────────────────────────────────────────────
# A name that may stand in the public tree although a word is inside it (the
# owner's GitHub handle holds their first name). Where it stands, nothing is
# counted; the word anywhere else still is. An entry must hold a word and be
# longer than it: one that holds none allows nothing and is a leftover, and
# one that IS a word would switch that word off without removing it. It is
# one token of letters, digits, "-" and "_": "name." would cover every
# sentence that ends in the word, and "name surname" a full name. Or it is
# a reverse-DNS identifier another project published (an app's bundle id,
# issue #365): three or more such tokens joined by single full stops, the
# first a top-level domain and the last not one. Any other dotted name is a
# host, a domain or a mail name ("www.name.com", "name.co.in",
# "first.middle.last") and would cover every address that holds it; three
# parts alone let those through (the review of #365).
allowed_rule='a name is letters, digits, "-" and "_", or a reverse-DNS identifier of three or more such parts (com.example.tool: a top-level domain first, none last)'
is_tld() { case "$1" in com|org|net|io|dev|app|me) return 0 ;; esac; return 1; }
jq -r '(.allowed // [])[]' "$MANIFEST" > "$T/allowed.raw" || die "cannot parse $MANIFEST"
clean_words "$T/allowed.raw" | awk '!seen[tolower($0)]++' > "$T/allowed"
while IFS= read -r a; do
  [ -n "$a" ] || continue
  case "$a" in *[!A-Za-z0-9._-]*) die "\"allowed\" lists $a: $allowed_rule" ;; esac
  case "$a" in
    *.*)
      # First, last or doubled: ".$a." then holds two in a row.
      case ".$a." in *..*) die "\"allowed\" lists $a: $allowed_rule" ;; esac
      case "$a" in *.*.*) ;; *) die "\"allowed\" lists $a: $allowed_rule" ;; esac
      a_lc=$(printf '%s' "$a" | LC_ALL=C tr 'A-Z' 'a-z')
      if ! is_tld "${a_lc%%.*}" || is_tld "${a_lc##*.}"; then die "\"allowed\" lists $a: $allowed_rule"; fi ;;
  esac
  # Through the environment: awk -v would read a backslash in it as an escape.
  hit=$(A="$a" awk 'BEGIN { a = tolower(ENVIRON["A"]) } { w = tolower($0); if (w == a) { print "same"; exit } if (index(a, w)) found = 1 } END { if (found) print "holds" }' "$T/words" | head -1)
  case "$hit" in
    same)  die "\"allowed\" lists $a, which is itself a word: remove the word instead" ;;
    holds) ;;
    *)     die "\"allowed\" lists $a, which holds no word and so allows nothing: remove it" ;;
  esac
done < "$T/allowed"

# ── The public files ─────────────────────────────────────────────────────────
# Tracked files where there is a git work tree; every file otherwise, which in
# a flake's store copy is the same set. Names are read NUL-separated and
# unquoted: plain `git ls-files` wraps a non-ASCII name in quotes and escapes,
# which then names no file, so it counted on one path and not the other.
if [ -n "$TREE" ]; then
  ( cd "$TREE" && find . -name .git -prune -o \( -type f -o -type l \) -print0 ) > "$T/all.z" || die "cannot list $TREE"
elif [ -e "$ROOT/.git" ]; then
  git -C "$ROOT" -c core.quotePath=false ls-files -z > "$T/all.z" 2>"$T/git.err" \
    || die "git cannot list $ROOT: $(head -1 "$T/git.err")"
else
  ( cd "$ROOT" && find . \( -type f -o -type l \) -print0 ) > "$T/all.z" || die "cannot list $ROOT"
fi
tr '\0' '\n' < "$T/all.z" | sed 's|^\./||' > "$T/all"
# The lists and the baseline are one path per line with a tab before it.
[ "$(tr -cd '\0' < "$T/all.z" | wc -c | tr -d ' ')" = "$(wc -l < "$T/all" | tr -d ' ')" ] \
  || die "a file name holds a newline; the check cannot list it"
if grep -q "$TAB" "$T/all"; then die "a file name holds a tab: $(grep "$TAB" "$T/all" | head -1)"; fi
if [ -n "$TREE" ]; then
  : > "$T/private"
else
  { jq -r '.private[]' "$MANIFEST"; echo "public-tree.json"; echo "public-tree.baseline"; } > "$T/private"
fi
awk '
  FILENAME == ARGV[1] { if ($0 ~ /\/$/) dir[$0] = 1; else file[$0] = 1; next }
  { p = $0
    if (p in file) next
    for (d in dir) if (index(p, d) == 1) next
    print p }' "$T/private" "$T/all" | LC_ALL=C sort > "$T/public"

# ── Stand-ins ────────────────────────────────────────────────────────────────
# A source is published as it is, so it must be a public file (or a directory
# holding some); a target must not be public already, or building the
# published tree would replace published content with no diff to show it.
# A published tree (--tree) has its stand-ins in place by design
# (test/public-template checks each against its example there); the rules
# are for the source tree.
if [ -n "$TREE" ]; then
  : > "$T/standins"
else
  jq -r '(.standins // {}) | to_entries[] | "\(.key)\t\(.value)"' "$MANIFEST" > "$T/standins" \
    || die "cannot parse $MANIFEST"
fi
under() {   # under PATH LIST: LIST has PATH itself, or a path below PATH/
  case "$1" in
    */) awk -v d="$1" 'index($0, d) == 1 { f = 1; exit } END { exit !f }' "$2" ;;
    *)  grep -qxF -- "$1" "$2" ;;
  esac
}
: > "$T/targets"
while IFS="$TAB" read -r src dst; do
  if ! under "$src" "$T/public"; then
    if under "$src" "$T/all"; then die "standins: $src is private; a stand-in is published, so its source must be a public file"; fi
    case "$src" in */) die "standins: no directory $src in the tree" ;; esac
    if [ -d "$ROOT/$src" ]; then die "standins: $src is a directory; write it as $src/ and its target with a trailing / too"; fi
    die "standins: $src is not in the tree"
  fi
  if under "$dst" "$T/public"; then die "standins: $dst is already public; $src would overwrite it in the published tree"; fi
  # A file target that is a directory here would take the file INTO it.
  case "$dst" in */) ;; *) if [ -d "$ROOT/$dst" ]; then die "standins: $dst is a directory; a file cannot stand in for it"; fi ;; esac
  # A target strictly under a private folder would publish a path of it
  # (the folder's own name), which only the private side may hold.
  while IFS= read -r pd; do
    case "$pd" in */) ;; *) continue ;; esac
    [ "$dst" = "$pd" ] && continue
    case "$dst" in "$pd"*) die "standins: $dst is inside the private $pd" ;; esac
  done < "$T/private"
  # A target is a published path: it may hold no word, as a file name may not.
  lc_dst=$(printf '%s' "$dst" | LC_ALL=C tr 'A-Z' 'a-z')
  if awk -v p="$lc_dst" '{ if (index(p, tolower($0))) { f = 1; exit } } END { exit !f }' "$T/words"; then
    die "standins: the target $dst names the owner"
  fi
  printf '%s\n' "$dst" >> "$T/targets"
done < "$T/standins"
if [ -s "$T/targets" ] && [ -n "$(sort "$T/targets" | uniq -d)" ]; then
  die "standins: two sources stand in for $(sort "$T/targets" | uniq -d | head -1)"
fi
# An exported tree may hold no binary file: the count below reads a file with
# a NUL as its path only, and UTF-16 text, an image's text chunk or a
# compressed file would carry a word past it.
if [ -n "$TREE" ]; then
  ( cd "$TREE" && tr '\n' '\0' < "$T/public" | xargs -0 perl -e '
      for my $f (@ARGV) { next if -l $f; open my $h, "<:raw", $f or die "cannot read $f: $!\n";
        local $/; my $t = <$h>; print "$f\n" if defined $t && index($t, "\0") >= 0 }' ) > "$T/binary" \
    || die "cannot read every file under $TREE"
  if [ -s "$T/binary" ]; then
    sed 's/^/  BINARY  /' "$T/binary"
    echo "public-tree-check: a published tree holds no binary file; its words could not be checked" >&2
    exit 1
  fi
fi
n_all=$(wc -l < "$T/all" | tr -d ' ')
n_public=$(wc -l < "$T/public" | tr -d ' ')

# ── What matches now: "<mentions>\t<path>" ───────────────────────────────────
# Bytes, not characters: lc on a byte string folds ASCII only, on every perl.
cat > "$T/count.pl" <<'PERL'
use strict; use warnings;
my ($root, $wordsf, $listf, $allowedf) = @ARGV;
open my $w, '<:raw', $wordsf or die "words: $!\n";
my @words = map { chomp; lc } <$w>; close $w;
open my $al, '<:raw', $allowedf or die "allowed: $!\n";
my @allowed = map { chomp; lc } <$al>; close $al;
# Longest first, so the alternation takes the longest word at a position.
my $alt = join '|', map { quotemeta } sort { length($b) <=> length($a) || $a cmp $b } @words;
my $re = qr/$alt/;
open my $l, '<:raw', $listf or die "list: $!\n";
while (my $p = <$l>) {
  chomp $p;
  my $f = "$root/$p"; my $text = '';
  if (-l $f) { $text = readlink($f); $text = '' unless defined $text; }
  # Tracked but deleted and not yet staged: gone, as the flake's copy has it.
  elsif (!-e $f) { next; }
  else {
    # A file that cannot be read is not a clean file: counted as 0 it read as
    # progress, and --update would have recorded the loss.
    open my $fh, '<:raw', $f or die "cannot read $p: $!\n";
    local $/; $text = <$fh>; close $fh; $text = '' unless defined $text;
    $text = '' if index(substr($text, 0, 8000), "\0") >= 0;
  }
  # A word split by a line continuation (a backslash at the end of a line, as
  # in shell, Python and Nix strings) is the word: the backslash and the line
  # end are taken out before matching, so "Wy\<newline>vern" is found
  # (2026-12-13). A word that stood whole on a line is still there afterwards,
  # so nothing that matched before stops matching.
  $text =~ s/\\\r?\n//g;
  my $hay = lc($text) . "\n" . lc($p);
  # Where an allowed name stands, every occurrence of it, overlapping ones too.
  my @spans;
  for my $name (@allowed) {
    next unless length $name;
    for (my $i = index($hay, $name); $i >= 0; $i = index($hay, $name, $i + 1)) {
      push @spans, [$i, $i + length $name];
    }
  }
  # Words are matched as if nothing were allowed, and a match is dropped only
  # when it lies wholly inside an allowed name. With the names in the
  # alternation instead, a name was taken as one match and a word that began in
  # its last letter and ran on was never seen (review of #338).
  my $n = 0;
  while ($hay =~ /$re/g) {
    my ($s, $e) = ($-[0], $+[0]);
    $n++ unless grep { $_->[0] <= $s && $e <= $_->[1] } @spans;
  }
  print "$n\t$p\n" if $n;
}
PERL
# -C0: PERL_UNICODE in the caller's environment would decode the words and the
# text differently, and a non-ASCII word then matched nothing.
perl -C0 "$T/count.pl" "${TREE:-$ROOT}" "$T/words" "$T/public" "$T/allowed" > "$T/now" 2>"$T/perl.err" \
  || die "the count failed: $(head -1 "$T/perl.err")"
# ── Named on purpose ─────────────────────────────────────────────────────────
# A public file may name the owner by decision (the licence's copyright line).
# It is declared with the number of mentions it holds and then left out of the
# result. With more it stays in, whole, and is a new mention like any other.
# With fewer the declaration is stale and the check stops: left alone, it would
# cover the next mention to arrive in that file.
jq -r '(.expected // {}) | to_entries[] | "\(.value | floor)\t\(.key)"' "$MANIFEST" > "$T/expected" \
  || die "cannot parse $MANIFEST"
n_expected=0
while IFS="$TAB" read -r want path; do
  [ -n "$path" ] || continue
  have=$(awk -F'\t' -v p="$path" '$2 == p { print $1 }' "$T/now"); have=${have:-0}
  [ "$have" -ge "$want" ] \
    || die "$path has $have mention(s) and \"expected\" declares $want (a private path, a directory or a file that is gone counts none): correct or remove the declaration in $MANIFEST"
  [ "$have" -eq "$want" ] || continue
  awk -F'\t' -v p="$path" '$2 != p' "$T/now" > "$T/now.kept" && mv "$T/now.kept" "$T/now" || exit 3
  n_expected=$((n_expected + 1))
done < "$T/expected"

n_now=$(wc -l < "$T/now" | tr -d ' ')
t_now=$(awk -F'\t' '{ s += $1 } END { print s + 0 }' "$T/now")
summary="public tree: $n_public of $n_all files; $n_now name the owner ($t_now mentions)"
[ "$n_expected" -eq 0 ] || summary="$summary; $n_expected named on purpose"

if [ "$MODE" = list ]; then cat "$T/now"; exit 0; fi
if [ "$MODE" = zero ]; then
  echo "$summary"
  [ "$n_now" -eq 0 ] && exit 0
  sed 's/^/  MENTION  /' "$T/now"
  echo "public-tree-check: $n_now file(s) name a host, a user, an account or the employer ($t_now mentions); expected none."
  exit 1
fi
if [ "$MODE" = init ]; then
  # --update is the way to move a baseline; this one would record anything.
  [ ! -e "$BASELINE" ] || die "$BASELINE exists; --update records progress, and only a deleted baseline is written afresh"
  cp "$T/now" "$BASELINE" || exit 3
  echo "$summary"; echo "baseline written: $BASELINE"; exit 0
fi
[ -f "$BASELINE" ] || die "no $BASELINE (public-tree-check --init writes the first one)"

# ── Against the baseline ─────────────────────────────────────────────────────
# The joins test FILENAME, not NR == FNR: with an EMPTY first file that idiom
# reads the second file as the first, and an empty baseline then compared
# nothing and passed.
awk -F'\t' '
  FILENAME == ARGV[1] { base[$2] = $1; next }
  { seen[$2] = 1
    if (!($2 in base))       print "new\t" $1 "\t0\t" $2
    else if ($1 > base[$2])  print "grew\t" $1 "\t" base[$2] "\t" $2
    else if ($1 < base[$2])  print "shrank\t" $1 "\t" base[$2] "\t" $2 }
  END { for (p in base) if (!(p in seen)) print "clean\t0\t" base[p] "\t" p }' \
  "$BASELINE" "$T/now" | LC_ALL=C sort > "$T/diff"
t_base=$(awk -F'\t' '{ s += $1 } END { print s + 0 }' "$BASELINE")
worse=$(grep -c -E '^(new|grew)' "$T/diff" || true)
better=$(grep -c -E '^(shrank|clean)' "$T/diff" || true)

report_worse() {   # report_worse <rows of "$T/diff">
  while IFS="$TAB" read -r kind now was path; do
    case "$kind" in
      new)  echo "  NEW   $path: $now mention(s) of the owner" ;;
      grew) echo "  MORE  $path: $now mention(s), the baseline has $was" ;;
      *)    continue ;;
    esac
    ( cd "$ROOT" && grep -I -i -n -F -f "$T/words" -- "$path" 2>/dev/null | head -3 | cut -c1-160 | sed 's/^/          /' )
  done < "$1"
}
how_to_fix() {
  echo "  Say 'the personal Mac' or 'the work Mac', take the value from the host layer, or, for a"
  echo "  file that is the owner's alone, add its path to \"private\" in public-tree.json."
  echo "  A file that was only renamed, or that code moved into with its mentions:"
  echo "    public-tree-check --update --accept <path>"
  echo "  records it while the total ($t_base) has not risen (now $t_now)."
}

if [ "$MODE" = update ]; then
  echo "$summary"
  printf '%s' "$ACCEPT" > "$T/accept"
  awk -F'\t' '
    FILENAME == ARGV[1] { ok[$0] = 1; next }
    ($1 == "new" || $1 == "grew") && !($4 in ok)' "$T/accept" "$T/diff" > "$T/refused"
  if [ -s "$T/refused" ]; then
    report_worse "$T/refused"
    echo "public-tree-check: $(wc -l < "$T/refused" | tr -d ' ') file(s) gained a mention; not recorded."
    how_to_fix
    exit 1
  fi
  if [ "$t_now" -gt "$t_base" ]; then
    report_worse "$T/diff"
    echo "public-tree-check: the total rose from $t_base to $t_now mentions; not recorded, whatever is accepted."
    exit 1
  fi
  cp "$T/now" "$BASELINE" || exit 3
  if [ $((worse + better)) -gt 0 ]; then
    echo "baseline updated: $t_base -> $t_now mentions ($better file(s) cleaner, $worse accepted)"
    awk -F'\t' '$1 == "new" || $1 == "grew" { print "  ACCEPTED  " $4 ": " $2 " mention(s), the baseline had " $3 }' "$T/diff"
  else
    echo "baseline already current"
  fi
  exit 0
fi

if [ "$worse" -gt 0 ]; then
  echo "$summary"
  report_worse "$T/diff"
  echo "public-tree-check: $worse file(s) gained a mention of a host, a user, an account or the employer."
  how_to_fix
  exit 1
fi
if [ "$better" -gt 0 ]; then
  echo "$summary"
  echo "public-tree-check: $better file(s) are cleaner than the baseline; record it with: public-tree-check --update"
  exit 2
fi
echo "$summary"
exit 0
