#!/usr/bin/env bash
# The offline contract for scripts/public-tree-check.sh (issue #301).
#
#   bash test/public-tree/run-all.sh
#
# The check is the bar the open-source work is held to, so what it must never
# do is pass when it should not: count a file as public that is declared
# private or the reverse, miss a mention because of its case, accept a new
# mention, or lose its words and report a clean tree. The last one happened
# while it was being written: `nix eval` was not on PATH, the pipeline went on
# with the manifest's words alone, and the first baseline held 76 files where
# 175 named the owner. Case 11 is that failure. Cases 14 to 25 are the two
# reviews of PR #303: each is an input that passed, or hung, before them.
# Cases 26 and 27 are the two ways a public file may name the owner.
#
# Everything is a scratch tree under mktemp with invented words; the real
# tree's own state is checks.public-tree in the flake, not this suite.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SUT="${PUBLIC_TREE_SUT:-$W/scripts/public-tree-check.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()    { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }

R="$T/repo"
fresh() {   # a tree with nothing to find
  rm -rf "$R"; mkdir -p "$R/scripts" "$R/hosts/Wyvern" "$R/docs/notes"
  printf 'echo hello\n' > "$R/scripts/a.sh"
  printf 'echo world\n' > "$R/scripts/b.sh"
  printf 'the host layer\n' > "$R/hosts/Wyvern/default.nix"
  printf 'Wyvern is the personal Mac of drakemaster\n' > "$R/docs/notes/diary.md"
  printf 'Wyvern = { user = "drakemaster"; };\n' > "$R/registry.nix"
  cat > "$R/public-tree.json" <<'JSON'
{ "private": [ "hosts/Wyvern/", "docs/notes/", "registry.nix" ], "words": [ "acmecorp" ] }
JSON
  printf 'Wyvern\ndrakemaster\ndrake@example.test\n' > "$T/words"
  : > "$R/public-tree.baseline"
}
run() { out="$(bash "$SUT" --root "$R" --words "$T/words" "$@" 2>&1)"; rc=$?; }
base() { cat "$R/public-tree.baseline"; }
TAB="$(printf '\t')"

echo "================ 1. a clean tree against an empty baseline"
fresh; run
is     "passes"                         "$rc" "0"
says   "counts the public files"        "$out" "public tree: 2 of 7 files; 0 name the owner"

echo "================ 2. private paths are not the public tree"
# The diary and the host file are full of the words and must not be counted;
# neither may the manifest (it lists the words) or the baseline.
run --list
is     "nothing listed"                 "$out" ""
printf 'Wyvern\n' > "$R/hosts/Wyvernish.nix"
run --list
says   "a directory entry is a prefix of a DIRECTORY only" "$out" "hosts/Wyvernish.nix"
rm "$R/hosts/Wyvernish.nix"
printf 'drakemaster\n' > "$R/registry.nix.bak"
run --list
says   "a file entry is exactly one file" "$out" "registry.nix.bak"

echo "================ 3. a new mention fails, and says where"
fresh; printf 'ok\n# measured on WYVERN in March\n' >> "$R/scripts/a.sh"
run
is     "fails"                          "$rc" "1"
says   "names the file"                 "$out" "NEW   scripts/a.sh: 1 mention(s)"
says   "shows the line, whatever its case" "$out" "measured on WYVERN"
says   "says what to do"                "$out" "the personal Mac"

echo "================ 4. the manifest's words count beside the registry's"
fresh; printf 'ssh hop.AcmeCorp.example\n' >> "$R/scripts/b.sh"
run
is     "fails"                          "$rc" "1"
says   "names the file"                 "$out" "NEW   scripts/b.sh"

echo "================ 5. --init records what is there; the tree then passes"
rm "$R/public-tree.baseline"; run --init
is     "init succeeds"                  "$rc" "0"
is     "one line, count then path"      "$(base)" "1${TAB}scripts/b.sh"
run
is     "the tree is the baseline"       "$rc" "0"

echo "================ 6. one more mention in a recorded file fails"
printf '# drakemaster again\n' >> "$R/scripts/b.sh"
run
is     "fails"                          "$rc" "1"
says   "says it grew"                   "$out" "MORE  scripts/b.sh: 2 mention(s), the baseline has 1"

echo "================ 7. --update never records a regression"
before="$(base)"; run --update
is     "refuses"                        "$rc" "1"
is     "baseline untouched"             "$(base)" "$before"

echo "================ 8. cleaner than the baseline: asks for --update"
printf 'echo world\n' > "$R/scripts/b.sh"
run
is     "exit 2, not 0"                  "$rc" "2"
says   "says how to record it"          "$out" "public-tree-check --update"
run --update
is     "update succeeds"                "$rc" "0"
is     "the baseline is empty again"    "$(base)" ""
run
is     "and the tree passes"            "$rc" "0"

echo "================ 9. a file whose NAME tells counts, and cannot be cleaned by its text"
fresh; printf 'nothing here\n' > "$R/scripts/wyvern-setup.sh"
run --list
is     "one line for the path"          "$out" "1${TAB}scripts/wyvern-setup.sh"

echo "================ 10. binary files are skipped; a deleted file leaves the baseline"
fresh; printf 'Wyvern\000\001\002binary\n' > "$R/scripts/blob.bin"
run --list
is     "the binary is not counted"      "$out" ""
# ...but its NAME still is, under either grep (BSD prints no count for a
# binary, GNU prints 0): the Mac and the flake's sandbox must agree.
printf 'Wyvern\000\001\002binary\n' > "$R/scripts/Wyvern.icns"
run --list
is     "a binary with a telling name counts once" "$out" "1${TAB}scripts/Wyvern.icns"
rm "$R/scripts/Wyvern.icns"
printf 'Wyvern\n' > "$R/scripts/gone.sh"; rm "$R/public-tree.baseline"; run --init
rm "$R/scripts/gone.sh"; run
is     "a recorded file that is gone is progress" "$rc" "2"

echo "================ 11. no words is an error, never a clean tree"
fresh; printf 'Wyvern\n' >> "$R/scripts/a.sh"
mkdir -p "$T/nonix" "$R/hosts"; printf '#!/bin/sh\necho "error: boom" >&2\nexit 1\n' > "$T/nonix/nix"; chmod +x "$T/nonix/nix"
out="$(PATH="$T/nonix:$PATH" bash "$SUT" --root "$R" 2>&1)"; rc=$?
is     "a failed registry read exits 3" "$rc" "3"
says   "and says so"                    "$out" "could not read hosts/registry.nix"
: > "$T/empty"; out="$(bash "$SUT" --root "$R" --words "$T/empty" 2>&1)"; rc=$?
is     "an empty words file exits 3"    "$rc" "3"
printf 'Wyvern\nabc\n' > "$T/short"; out="$(bash "$SUT" --root "$R" --words "$T/short" 2>&1)"; rc=$?
is     "a three-letter word exits 3"    "$rc" "3"
says   "and names it"                   "$out" "'abc'"

echo "================ 12. missing inputs"
fresh; rm "$R/public-tree.baseline"; run
is     "no baseline exits 3"            "$rc" "3"
says   "and names --init"               "$out" "--init"
rm "$R/public-tree.json"; run
is     "no manifest exits 3"            "$rc" "3"
run --bogus
is     "an unknown argument exits 3"    "$rc" "3"

echo "================ 13. in a git work tree only tracked files count"
fresh
( cd "$R" && git init -q . && git add -A && git -c user.name=t -c user.email=t@example.test commit -q -m init )
printf 'Wyvern\n' > "$R/scripts/untracked.sh"
run
is     "an untracked file is ignored"   "$rc" "0"
( cd "$R" && git add scripts/untracked.sh )
run
is     "once tracked it counts"         "$rc" "1"

echo "================ 14. a second name on a line that already has one is a new mention"
fresh; printf '# host Wyvern\n' >> "$R/scripts/a.sh"; rm "$R/public-tree.baseline"; run --init
printf 'echo hello\n# host drakemaster AcmeCorp Wyvern\n' > "$R/scripts/a.sh"
run
is     "fails"                          "$rc" "1"
says   "counts mentions, not lines"     "$out" "MORE  scripts/a.sh: 3 mention(s), the baseline has 1"
printf 'echo hello\n# wyvern-drakemaster and drake@example.test\n' > "$R/scripts/a.sh"
run --list
is     "three words side by side are three mentions" "$out" "3${TAB}scripts/a.sh"
# A host name that begins with the user's name is ONE mention, as the real
# registry's is: counted shortest first it would be two.
printf 'drakemaster\nWyvern\ndrakemaster-Wyvern\n' > "$T/nested"
printf 'echo hello\n# on drakemaster-wyvern\n' > "$R/scripts/a.sh"
out="$(bash "$SUT" --root "$R" --words "$T/nested" --list 2>&1)"
is     "the longest word at a place, never overlapping" "$out" "1${TAB}scripts/a.sh"

echo "================ 15. a renamed file is recorded when it is named; a higher total never is"
fresh; printf '# host Wyvern\n' >> "$R/scripts/a.sh"; rm "$R/public-tree.baseline"; run --init
mv "$R/scripts/a.sh" "$R/scripts/renamed.sh"
run
is     "the plain check still fails"    "$rc" "1"
says   "and says how to record a move"  "$out" "public-tree-check --update --accept <path>"
before="$(base)"; run --update
is     "--update alone does not record it" "$rc" "1"
is     "baseline untouched"             "$(base)" "$before"
run --update --accept scripts/renamed.sh
is     "named, it is recorded"          "$rc" "0"
says   "and reported as accepted"       "$out" "ACCEPTED  scripts/renamed.sh: 1 mention(s), the baseline had 0"
is     "under the new name"             "$(base)" "1${TAB}scripts/renamed.sh"
printf '# Wyvern once more\n' >> "$R/scripts/renamed.sh"; mv "$R/scripts/renamed.sh" "$R/scripts/again.sh"
before="$(base)"; run --update --accept scripts/again.sh
is     "a move with one mention more is refused, accepted or not" "$rc" "1"
says   "because the total rose"         "$out" "the total rose from 1 to 2"
is     "baseline untouched"             "$(base)" "$before"

echo "================ 16. --init never replaces a baseline"
fresh; printf 'Wyvern\n' >> "$R/scripts/a.sh"; run --init
is     "refuses"                        "$rc" "3"
is     "the baseline is as it was"      "$(base)" ""

echo "================ 17. unusual file names: counted the same with and without git"
ODD="scripts/na$(printf '\303\257')ve name.sh"
fresh; printf 'Wyvern\n' > "$R/$ODD"
run --list; plain="$out"
is     "a non-ASCII name with a space counts" "$out" "1${TAB}$ODD"
( cd "$R" && git init -q . && git add -A && git -c user.name=t -c user.email=t@example.test commit -q -m init )
run --list
is     "and the same in a git work tree" "$out" "$plain"
rm -rf "$R/.git"; printf 'x\n' > "$R/scripts/a${TAB}b.sh"; run
is     "a tab in a name is refused, not miscounted" "$rc" "3"

echo "================ 18. a symlink is its target path, never the file it points at"
fresh; ln -s ../hosts/Wyvern/default.nix "$R/scripts/shared.nix"
printf 'drakemaster drakemaster\n' > "$R/hosts/Wyvern/default.nix"
run --list; plain="$out"
is     "one mention: the name in the target path" "$out" "1${TAB}scripts/shared.nix"
( cd "$R" && git init -q . && git add -A && git -c user.name=t -c user.email=t@example.test commit -q -m init )
run --list
is     "and the same in a git work tree" "$out" "$plain"
rm -rf "$R/.git"

echo "================ 19. a manifest in the wrong shape is an error, never an empty list"
fresh; printf 'acmecorp\n' >> "$R/scripts/a.sh"
printf '{ "private": [], "words": "acmecorp" }\n' > "$R/public-tree.json"; run
is     "words as one string exits 3"    "$rc" "3"
printf '{ "words": [ "acmecorp" ] }\n' > "$R/public-tree.json"; run
is     "no private list exits 3"        "$rc" "3"

echo "================ 20. an option with no value ends, with usage"
fresh
out="$(bash "$SUT" --root "$R" --words 2>&1 & pid=$!; ( sleep 5; kill "$pid" 2>/dev/null ) & wait "$pid")"; rc=$?
is     "--words alone exits 3"          "$rc" "3"
out="$(bash "$SUT" --root 2>&1 & pid=$!; ( sleep 5; kill "$pid" 2>/dev/null ) & wait "$pid")"; rc=$?
is     "--root alone exits 3"           "$rc" "3"

echo "================ 21. CRLF line ends and padding are not part of a word"
fresh; printf '# Wyvern\n' >> "$R/scripts/a.sh"
printf 'Wyvern\r\n  drakemaster \r\n\r\n' > "$T/crlf"
out="$(bash "$SUT" --root "$R" --words "$T/crlf" --list 2>&1)"; rc=$?
is     "the word still matches"         "$out" "1${TAB}scripts/a.sh"

echo "================ 22. the registry's words, read by nix from the tree's own copy"
# The real `nix eval`: every other case hands the words in. An account's name
# before the @ is a word of its own when it is long enough to be one.
NIXBIN="$(command -v nix 2>/dev/null || echo /nix/var/nix/profiles/default/bin/nix)"
if [ ! -x "$NIXBIN" ]; then
  bad "no nix to run the registry read with"
else
  fresh; mkdir -p "$R/scripts/lib"; cp "$W/scripts/lib/public-tree-words.nix" "$W/scripts/lib/public-tree-words-for.nix" "$R/scripts/lib/"
  cat > "$R/hosts/registry.nix" <<'NIX'
{ Wyvern = { role = "personal"; system = "aarch64-darwin"; user = "drakemaster";
             claudeAccount = "drake.keeper@example.test"; personalAccount = "dk@example.test"; }; }
NIX
  printf '{ "private": [ "hosts/", "docs/notes/", "registry.nix" ], "words": [ "acmecorp" ] }\n' > "$R/public-tree.json"
  printf '# ssh drake.keeper@hop\n# dk was here, on wyvern\n' >> "$R/scripts/a.sh"
  out="$(PATH="$(dirname "$NIXBIN"):$PATH" bash "$SUT" --root "$R" --list 2>&1)"; rc=$?
  is   "host name and a long local part count; a two-letter one does not" "$out" "2${TAB}scripts/a.sh"
  # The owner file is optional (a tree without one still reads); with one, its
  # work account and that account's name are words too. Its git name is not
  # (2026-12-03): it is on every commit of the published repository, and here
  # it is the handle that repository lives under.
  cat > "$R/hosts/owner.nix" <<'NIX'
{ labelPrefix = "org.example"; workAccount = "keeper.d@corp.example"; timeZone = "UTC";
  repoDir = "src/config"; git = { name = "wyrmling"; email = "w@example.test"; }; }
NIX
  printf '# iam user keeper.d\n# signed off by Wyrmling\n' >> "$R/scripts/a.sh"
  out="$(PATH="$(dirname "$NIXBIN"):$PATH" bash "$SUT" --root "$R" --list 2>&1)"; rc=$?
  is   "the owner file's work login counts; its git name does not" "$out" "3${TAB}scripts/a.sh"
fi

echo "================ 23. a new mention cannot ride in on a cleanup of the same change"
fresh; printf '# Wyvern, drakemaster\n' > "$R/scripts/old.sh"; rm "$R/public-tree.baseline"; run --init
printf 'echo clean\n' > "$R/scripts/old.sh"; printf '# acmecorp, drakemaster\n' >> "$R/scripts/b.sh"
before="$(base)"; run --update
is     "--update refuses although the total is level" "$rc" "1"
says   "and names the file that gained"  "$out" "NEW   scripts/b.sh: 2 mention(s)"
is     "baseline untouched"             "$(base)" "$before"
run --update --accept scripts/a.sh
is     "accepting some other file does not help" "$rc" "1"
run --update --accept scripts/b.sh
is     "naming the file that gained is the one way, and it is on the record" "$rc" "0"
says   "reported as accepted"           "$out" "ACCEPTED  scripts/b.sh"

echo "================ 24. a file that cannot be read is an error; one deleted but not staged is gone"
fresh; printf '# Wyvern\n' >> "$R/scripts/a.sh"; rm "$R/public-tree.baseline"; run --init
if [ "$(id -u)" = 0 ]; then
  ok "running as root: nothing is unreadable (skipped)"; ok "skipped"
else
  chmod 000 "$R/scripts/a.sh"; run; chmod 644 "$R/scripts/a.sh"
  is   "unreadable exits 3, not 'cleaner'" "$rc" "3"
  says "and names the file"             "$out" "cannot read scripts/a.sh"
fi
( cd "$R" && git init -q . && git add -A && git -c user.name=t -c user.email=t@example.test commit -q -m init )
rm "$R/scripts/a.sh"; run
is     "a tracked file missing from the work tree is progress" "$rc" "2"
rm -rf "$R/.git"

echo "================ 25. the caller's PERL_UNICODE does not change the count"
fresh; printf '# Wyv\303\251rn\n' >> "$R/scripts/a.sh"; printf 'Wyv\303\251rn\n' > "$T/accented"
out="$(PERL_UNICODE=SDA bash "$SUT" --root "$R" --words "$T/accented" --list 2>&1)"
is     "a non-ASCII word still matches" "$out" "1${TAB}scripts/a.sh"

echo "================ 26. a file that names the owner on purpose is declared, with its count"
# The licence's copyright line is the owner's name and is published as it is
# (owner's decision, 2026-12-03). Such a file is declared in "expected" with
# the number of mentions it holds: one more is a new mention like any other,
# and fewer is a declaration nobody removed, which would cover the next one.
exp() { printf '{ "private": [ "hosts/Wyvern/", "docs/notes/", "registry.nix" ], "words": [ "acmecorp" ], "expected": %s }\n' "$1" > "$R/public-tree.json"; }
fresh; printf 'Copyright (c) drakemaster\n' > "$R/LICENSE"; run
is     "undeclared, it is a new mention"  "$rc" "1"
exp '{ "LICENSE": 1 }'; run
is     "declared with its count, the tree passes" "$rc" "0"
says   "the summary says how many are declared" "$out" "0 name the owner (0 mentions); 1 named on purpose"
run --list
is     "it is not listed"                 "$out" ""
rm -f "$R/public-tree.baseline"; run --init
is     "nor recorded in a baseline"       "$(base)" ""
printf 'maintained by Drakemaster\n' >> "$R/LICENSE"; run
is     "one more mention in it fails"     "$rc" "1"
says   "it is reported with its whole count" "$out" "LICENSE: 2 mention(s)"
printf 'MIT\n' > "$R/LICENSE"; run
is     "fewer than declared exits 3"      "$rc" "3"
says   "the stale declaration is named"   "$out" "LICENSE has 0"
rm "$R/LICENSE"; run
is     "a declared file that is gone exits 3" "$rc" "3"
fresh; printf 'Copyright (c) drakemaster\n' > "$R/LICENSE"
exp '[ "LICENSE" ]'; run
is     "expected as a list exits 3"       "$rc" "3"
exp '{ "LICENSE": "1" }'; run
is     "a count that is not a number exits 3" "$rc" "3"
exp '{ "LICENSE": 0 }'; run
is     "a count of zero exits 3"          "$rc" "3"
exp '{ "LICENSE": 1.5 }'; run
is     "a fractional count exits 3"       "$rc" "3"
says   "and is told what a count is"      "$out" "a whole number"
exp '{ "LICENSE": 1e300 }'; run
is     "a count no file could hold exits 3" "$rc" "3"
says   "by the same rule, not a shell error" "$out" "a whole number"
exp '{ "LICENSE": 1.0 }'; run
is     "a whole count written with a point is that count" "$rc" "0"
exp '{ "LICENSE": 1, "": 1 }'; run
is     "an empty path cannot be declared" "$rc" "3"
says   "the rule about paths is given"    "$out" "a path"
exp '{ "LICENSE": 1, "nofile\nscripts/a.sh": 1 }'; run
is     "nor a path that holds a line end" "$rc" "3"
exp '{ "LICENSE": 1 }'; rm -f "$R/public-tree.baseline"; run --init; run --update
is     "--update leaves a declared file out too" "$rc" "0"
is     "and the baseline stays without it" "$(base)" ""
exp '{ "LICENSE": 1, "docs/notes/diary.md": 2 }'; run
is     "a private file cannot be declared" "$rc" "3"
says   "it says which"                    "$out" "docs/notes/diary.md"
exp '{ "LICENSE": 1, "scripts/": 1 }'; run
is     "a directory cannot be declared"   "$rc" "3"
exp '{}'; run
is     "an empty declaration covers nothing" "$rc" "1"
exp '{ "LICENSE": 1 }'; printf '# drakemaster\n' >> "$R/scripts/a.sh"; run
is     "a declared file covers no other file" "$rc" "1"
says   "the other file is named"          "$out" "NEW   scripts/a.sh"

echo "================ 27. an allowed name is not a mention, and nothing else is let through"
# The owner's handle may stay in the public tree (owner's decision,
# 2026-12-03: the flake's inputs name their other repositories by it), but it
# holds their first name, which is a word. "allowed" lists such names: where
# one stands, the word inside it is not counted; the word anywhere else is.
allow() { printf '{ "private": [ "hosts/Wyvern/", "docs/notes/", "registry.nix" ], "words": [ "acmecorp" ], "allowed": %s }\n' "$1" > "$R/public-tree.json"; }
fresh; printf 'url = github:drakemaster9/tool\n' >> "$R/scripts/a.sh"; run
is     "unallowed, the handle counts by the word inside it" "$rc" "1"
allow '[ "drakemaster9" ]'; run
is     "allowed, the tree passes"         "$rc" "0"
run --list
is     "and nothing is listed"            "$out" ""
printf '# ask Drakemaster about it\n' >> "$R/scripts/a.sh"; run
is     "the word on its own still fails"  "$rc" "1"
says   "as one mention"                   "$out" "scripts/a.sh: 1 mention(s)"
fresh; allow '[ "drakemaster9" ]'
printf 'DrakeMaster9, drakemaster9x, drakemaster and Wyvern\n' >> "$R/scripts/a.sh"; run --list
# No boundary is asked on either side of an allowed name: with more behind it
# (drakemaster9x) it is still the name. The 2 are the word alone and the host.
is     "whatever its case, and with more behind it; the word alone counts" "$out" "2${TAB}scripts/a.sh"
# An allowed name covers the words that lie wholly inside it and nothing else.
# A word that starts in its last letter and runs on is a mention of its own:
# taken as one match with the name, it was skipped (review of #338).
fresh; allow '[ "drakemastera" ]'; printf 'see drakemasteracmecorp\n' >> "$R/scripts/a.sh"; run --list
is     "a word that begins inside the name's end and runs past it counts" "$out" "1${TAB}scripts/a.sh"
fresh; allow '[ "drakemaster9" ]'; printf 'acmecorpdrakemaster9 and xdrakemaster9\n' >> "$R/scripts/a.sh"; run --list
is     "a word that ends where the name begins counts, the name does not" "$out" "1${TAB}scripts/a.sh"
fresh; allow '[ "DrakeMaster9" ]'; printf 'url = github:drakemaster9/tool\n' >> "$R/scripts/a.sh"; run
is     "an entry written in another case allows the same name" "$rc" "0"
fresh; allow '[ "acmecorp-labs" ]'; printf 'see acmecorp-labs/tool\n' >> "$R/scripts/a.sh"; run
is     "a name may hold a word of the manifest's" "$rc" "0"
fresh; allow '[ "drakemaster9" ]'; mkdir -p "$R/drakemaster9"; printf 'x\n' > "$R/drakemaster9/readme"; run --list
is     "in a file's path too"             "$out" ""
fresh; printf 'url = github:drakemaster9/tool\n' >> "$R/scripts/a.sh"
allow '"drakemaster9"'; run
is     "allowed as one string exits 3"    "$rc" "3"
allow '[ 7 ]'; run
is     "an entry that is not a string exits 3" "$rc" "3"
allow '{ "handle": "drakemaster9" }'; run
is     "allowed as an object exits 3 (its values would read as the list)" "$rc" "3"
allow '[ "zebra" ]'; run
is     "an entry that holds no word allows nothing and exits 3" "$rc" "3"
says   "it is named"                      "$out" "zebra"
allow '[ "drakemaster" ]'; run
is     "an entry that IS a word would switch the word off: exits 3" "$rc" "3"
# A name is one token (letters, digits, "-" and "_"), or a dotted identifier
# (further down): with a full stop at its end or a space in it, it would cover
# every sentence that ends in the word, or a full name, and read as a handle
# in the manifest.
allow '[ "drakemaster." ]'; run
is     "an entry that ends in a full stop exits 3" "$rc" "3"
says   "the rule is given"                "$out" "letters, digits"
allow '[ "drakemaster smith" ]'; run
is     "an entry with a space exits 3"    "$rc" "3"
allow '[ "zz\\ndrakemaster" ]'; run
is     "an entry with a backslash exits 3" "$rc" "3"
allow '[]'; run
is     "an empty list allows nothing"     "$rc" "1"
# An identifier another project published (an app's bundle id) holds the
# owner's name between full stops. It is allowed by its exact dotted name,
# which must read as a reverse-DNS identifier: three parts or more, a
# top-level domain first and none last. Any other dotted name is a host, a
# domain or a mail name, and would cover every address that holds it (the
# review of #365: "three parts" alone let "www.name.com" through).
fresh; printf 'ID=com.drakemaster.tool\n' >> "$R/scripts/a.sh"; run
is     "unallowed, an identifier counts by the word inside it" "$rc" "1"
allow '[ "com.drakemaster.tool" ]'; run
is     "allowed by its dotted name, the tree passes" "$rc" "0"
printf 'OTHER=com.drakemaster.other and comXdrakemasterXtool\n' >> "$R/scripts/a.sh"; run --list
is     "another identifier of the same owner still counts, and a full stop is no wildcard" "$out" "2${TAB}scripts/a.sh"
fresh; printf 'ID=com.drakemaster.tool.helper\n' >> "$R/scripts/a.sh"
allow '[ "com.drakemaster.tool.helper" ]'; run
is     "four parts are a name too"        "$rc" "0"
fresh; printf 'ID=com.drakemaster.tool\n' >> "$R/scripts/a.sh"
allow '[ "COM.DrakeMaster.Tool" ]'; run
is     "an identifier written in another case is the same name" "$rc" "0"
for bad_name in 'drakemaster.tool' 'com.drakemaster' '.com.drakemaster.tool' 'com.drakemaster.tool.' 'com..drakemaster.tool' 'com.drakemaster..tool' \
                'www.drakemaster.com' 'drakemaster.co.in' 'drakemaster9.github.io' 'first.drakemaster.last' 'wyvern.tail0.ts.net' \
                'com.drakemaster.net' 'COM.drakemaster.ORG' 'tool.drakemaster.com'; do
  allow "[ \"$bad_name\" ]"; run
  is   "the entry $bad_name exits 3"      "$rc" "3"
  says "... with the rule"                "$out" "three or more"
done
allow '[ "com.zebra.tool" ]'; run
is     "a dotted entry that holds no word allows nothing and exits 3" "$rc" "3"
allow '[ "com.drakemaster.tool/x" ]'; run
is     "a dotted entry with any other character exits 3" "$rc" "3"

echo "================ 28. stand-ins: a public file the export puts where a private one was"
# "standins" maps a public source to the path it takes in the exported tree
# (the export that copied it there was retired on 2026-12-22; the mapping
# still says which example stands for which private file). The sources are public files like any other and are counted; what
# the check refuses is a mapping the export could not carry out safely: a
# source that is private or missing (the export would publish nothing, or a
# private file), a file standing in for a directory or the reverse, a target
# outside the tree, or a target that is already public (the export would
# overwrite published content without anyone seeing it in the diff).
stand() { printf '{ "private": [ "hosts/Wyvern/", "docs/notes/", "registry.nix" ], "words": [ "acmecorp" ], "standins": %s }\n' "$1" > "$R/public-tree.json"; }
fresh; mkdir -p "$R/template/hosts/example"
printf 'example = { user = "you"; };\n' > "$R/template/registry.nix"
printf '{ }\n' > "$R/template/hosts/example/default.nix"
stand '{ "template/registry.nix": "registry.nix", "template/hosts/example/": "hosts/example/" }'; run
is     "a file and a directory stand in, the tree passes" "$rc" "0"
says   "the sources are public files"     "$out" "public tree: 4 of 9 files"
printf 'drakemaster\n' >> "$R/template/registry.nix"; run
is     "a source is counted like any public file" "$rc" "1"
printf 'example = { user = "you"; };\n' > "$R/template/registry.nix"
stand '{}'; run
is     "an empty object is no stand-in at all" "$rc" "0"
for bad_map in '[ "template/registry.nix" ]' '"template/registry.nix"' '{ "template/registry.nix": 1 }' \
               '{ "": "registry.nix" }' '{ "template/registry.nix": "" }' \
               '{ "template/registry.nix": "/etc/registry.nix" }' '{ "template/registry.nix": "a/../registry.nix" }' \
               '{ "../registry.nix": "registry.nix" }'; do
  stand "$bad_map"; run
  is   "standins $bad_map exits 3"        "$rc" "3"
  says "... and says standins"            "$out" "standins"
done
stand '{ "template/hosts/example/": "registry.nix" }'; run
is     "a directory standing in for a file exits 3" "$rc" "3"
says   "... and says why"                 "$out" "directory"
stand '{ "template/registry.nix": "hosts/example/" }'; run
is     "a file standing in for a directory exits 3" "$rc" "3"
stand '{ "template/missing.nix": "registry.nix" }'; run
is     "a source that is not in the tree exits 3" "$rc" "3"
says   "... and names it"                 "$out" "template/missing.nix"
stand '{ "hosts/Wyvern/default.nix": "hosts/example/default.nix" }'; run
is     "a private source exits 3"         "$rc" "3"
says   "... and says it is private"       "$out" "private"
stand '{ "template/registry.nix": "scripts/a.sh" }'; run
is     "a target that is a public file exits 3" "$rc" "3"
says   "... and names it"                 "$out" "scripts/a.sh"
stand '{ "template/hosts/example/": "scripts/" }'; run
is     "a target directory holding public files exits 3" "$rc" "3"
mkdir -p "$R/emptydir"
stand '{ "template/registry.nix": "emptydir" }'; run
is     "a file target that is a directory here exits 3" "$rc" "3"
stand '{ "template/registry.nix": "hosts/Wyvern/x.nix" }'; run
is     "a target inside a private folder exits 3" "$rc" "3"
says   "... and says so"                  "$out" "inside the private"
stand '{ "template/registry.nix": "acmecorp.nix" }'; run
is     "a target naming the owner exits 3" "$rc" "3"
says   "... and says so"                  "$out" "names the owner"
printf 'x\n' > "$R/template/other.nix"
stand '{ "template/registry.nix": "registry.nix", "template/other.nix": "registry.nix" }'; run
is     "two stand-ins for one target exit 3" "$rc" "3"
rm -rf "$R/template/other.nix" "$R/emptydir"
stand '{ "template/registry.nix": "registry.nix" }'; run
is     "a stand-in for a private file still passes" "$rc" "0"
echo "================ 29. --tree DIR --expect-zero: an exported tree names no one"
# A tree about to be published is scanned with this checkout's manifest and
# words (a maintainer's pre-push hook does it). There is no baseline to compare with and no private
# path to skip: every file under DIR counts, .git aside.
fresh; X="$T/export"; rm -rf "$X"; mkdir -p "$X/scripts" "$X/.git"
printf 'echo hello\n' > "$X/scripts/a.sh"
printf 'Wyvern in the object store\n' > "$X/.git/config"
run --tree "$X" --expect-zero
is     "a clean tree passes"              "$rc" "0"
says   "counts DIR's files, not the checkout's" "$out" "public tree: 1 of 1 files; 0 name the owner"
mkdir -p "$X/hosts/Wyvern"; printf 'drakemaster\n' > "$X/hosts/Wyvern/default.nix"
run --tree "$X" --expect-zero
is     "a private path left in the tree is counted, not skipped" "$rc" "1"
says   "names it, its path counted too" "$out" "MENTION  2${TAB}hosts/Wyvern/default.nix"
saysnt "never prints the line"            "$out" "drakemaster"
rm -rf "$X/hosts"; printf 'ACMECORP\n' > "$X/scripts/b.sh"
run --tree "$X" --expect-zero
is     "a manifest word fails"            "$rc" "1"
says   "says none was expected"           "$out" "expected none"
rm "$X/scripts/b.sh"; printf 'x\n' > "$X/README-acmecorp.md"
run --tree "$X" --expect-zero
is     "a word in a file name fails"      "$rc" "1"
rm "$X/README-acmecorp.md"
run --tree "$X" --expect-zero
is     "and passes again once it is gone" "$rc" "0"
is     "the checkout's baseline is untouched" "$(base)" ""
mkdir -p "$R/template"; printf 'x\n' > "$R/template/registry.nix"
stand '{ "template/registry.nix": "registry.nix" }'
printf 'x\n' > "$X/registry.nix"; mkdir -p "$X/template"; printf 'x\n' > "$X/template/registry.nix"
run --tree "$X" --expect-zero
is     "a stand-in in place in the exported tree is no error" "$rc" "0"
rm -rf "$X/registry.nix" "$X/template" "$R/template"
printf 'ab\0cd\n' > "$X/scripts/icon.bin"
run --tree "$X" --expect-zero
is     "a binary file in an exported tree fails" "$rc" "1"
says   "... and is named"                 "$out" "BINARY  scripts/icon.bin"
rm "$X/scripts/icon.bin"
run --tree "$X" --update
is     "--tree with --update is refused"  "$rc" "3"
run --tree "$X"
is     "--tree with the plain check is refused" "$rc" "3"
run --tree "$T/nonexistent" --expect-zero
is     "a missing tree exits 3"           "$rc" "3"
fresh; printf 'Wyvern\n' >> "$R/scripts/a.sh"; run --expect-zero
is     "without --tree it reads the checkout, and expects zero there too" "$rc" "1"

echo "================ 29. a word cut by a line continuation, or written in another case (2026-12-13)"
fresh; printf 'echo Wy\\\nvern\n' >> "$R/scripts/a.sh"
run --list
is     "a word split by backslash and a line end is found"  "$out" "1${TAB}scripts/a.sh"
fresh; printf 'echo Wy\\\r\nvern\n' >> "$R/scripts/a.sh"
run --list
is     "and with a CRLF line end"                           "$out" "1${TAB}scripts/a.sh"
fresh; printf 'echo DRAKE\\\nMASTER and wyvern\n' >> "$R/scripts/a.sh"
run --list
is     "another case, split, counts beside a whole one"     "$out" "2${TAB}scripts/a.sh"
fresh; printf 'echo Wy \\\n vern\necho wy\\vern\n' >> "$R/scripts/a.sh"
run --list
is     "a space beside the cut, or a backslash inside a line, is no word" "$out" ""
fresh; printf 'WYVERN\nwyvern\nWyVeRn\n' >> "$R/scripts/a.sh"
run --list
is     "case alone never hides a word"                      "$out" "3${TAB}scripts/a.sh"
fresh; printf 'x\\\ny\n' >> "$R/scripts/a.sh"
run --expect-zero
is     "an unrelated continuation changes nothing"          "$rc" "0"

echo "================ 31. the shared word definition (words.sh)"
bash "$W/test/public-tree/words.sh"; wrc=$?
case "$wrc" in 0) ok "words.sh passed" ;; 77) ok "words.sh skipped (no nix)" ;; *) bad "words.sh failed ($wrc)" ;; esac

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
