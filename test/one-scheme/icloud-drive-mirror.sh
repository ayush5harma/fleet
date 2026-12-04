#!/usr/bin/env bash
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)" || exit 1
trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"; }

mkdir -p "$T/home" "$T/icloud/Documents/[01] Personal" \
  "$T/icloud/Documents/[03] Reference Docs" "$T/drive" "$T/bin"
printf 'ordinary\n' > "$T/icloud/Documents/[01] Personal/notes [draft].txt"
printf 'credential\n' > "$T/icloud/Documents/[01] Personal/key [old].pem"
cat > "$T/paths.env" <<EOF
SC_ICLOUD='$T/icloud'
SC_MY_DRIVE='$T/drive'
SC_DRIVE_ACCOUNT='personal@example.test'
SC_WORK_ACCOUNT='staff@corp.example'
SC_ICLOUD_MIRROR='1'
EOF
export SC_PATHS_ENV="$T/paths.env" HOME="$T/home"
MIRROR="$W/scripts/icloud-drive-mirror.sh"

if bash "$MIRROR" > "$T/preview.out" 2>&1 &&
   [ ! -e "$T/drive/[01] Personal" ] &&
   [ ! -e "$T/drive/[03] Reference Docs" ] &&
   rg -q 'notes.*draft' "$HOME/.cache/system-config/icloud-drive-mirror.log"; then
  ok 'preview lists a bracketed file and leaves the cloud destination absent'
else
  bad 'preview changed the destination or missed the file'
fi

if [ ! -e "$T/drive/[03] Reference Docs" ]; then
  empty_preview_absent=1
else
  empty_preview_absent=0
fi

if bash "$MIRROR" --apply > "$T/apply.out" 2>&1 &&
   cmp -s "$T/icloud/Documents/[01] Personal/notes [draft].txt" "$T/drive/[01] Personal/notes [draft].txt" &&
   [ ! -e "$T/drive/[01] Personal/key [old].pem" ]; then
  ok 'apply copies an ordinary file and excludes a credential name'
else
  bad 'apply copy or credential exclusion failed'
fi

if [ "$empty_preview_absent" -eq 1 ] &&
   [ -d "$T/drive/[03] Reference Docs" ] &&
   rg -q 'ok: \[03\] Reference Docs' "$T/apply.out"; then
  ok 'empty source scan succeeds; preview leaves destination absent and apply creates it'
else
  bad 'empty source folder failed preview or apply'
fi

/usr/bin/python3 -c 'import sys; f = open(sys.argv[1], "wb"); f.truncate(1048576); f.close()' \
  "$T/icloud/Documents/[01] Personal/online only.txt"
if [ "$(/usr/bin/stat -f '%b' "$T/icloud/Documents/[01] Personal/online only.txt")" = 0 ]; then
  if bash "$MIRROR" --apply > "$T/sparse.out" 2>&1 &&
     [ ! -e "$T/drive/[01] Personal/online only.txt" ] &&
     rg -q 'skipping 1 evicted' "$T/sparse.out"; then
    ok 'file without local blocks is excluded without reading its bytes'
  else
    bad 'file without local blocks was copied or not reported'
  fi
else
  printf '  SKIP  scratch filesystem allocated blocks for sparse file\n'
fi

# 2026-10-16: a source scan that exits nonzero previously let rsync copy an
# incomplete selection; this wrapper changes only the metadata find call.
cat > "$T/bin/find" <<'EOF'
#!/usr/bin/env bash
if [ "${2:-}" = -type ] && [ "${3:-}" = f ]; then
  exit 1
fi
exec /usr/bin/find "$@"
EOF
chmod +x "$T/bin/find"
printf 'new\n' > "$T/icloud/Documents/[01] Personal/new file.txt"
mkdir -p "$T/icloud/Documents/[02] Work"
printf 'work\n' > "$T/icloud/Documents/[02] Work/work file.txt"
if PATH="$T/bin:$PATH" bash "$MIRROR" --apply > "$T/find-fail.out" 2>&1; then
  bad 'failed find returned success'
elif [ ! -e "$T/drive/[01] Personal/new file.txt" ] &&
     [ ! -e "$T/drive/[02] Work" ] &&
     rg -q 'source metadata scan failed.*skipping area' "$T/find-fail.out"; then
  ok 'failed metadata enumeration skips the whole area'
else
  bad 'failed metadata enumeration copied a file or lacked a warning'
fi

# A successful enumeration can still race a failed stat. Its path must not
# enter rsync even when find itself reports success.
cat > "$T/bin/find" <<'EOF'
#!/usr/bin/env bash
if [ "${2:-}" = -type ] && [ "${3:-}" = f ]; then
  printf '%s\0' "$1/missing-after-find.txt"
  exit 0
fi
exec /usr/bin/find "$@"
EOF
if PATH="$T/bin:$PATH" bash "$MIRROR" --apply > "$T/stat-fail.out" 2>&1; then
  bad 'failed stat returned success'
elif [ ! -e "$T/drive/[01] Personal/new file.txt" ] &&
     [ ! -e "$T/drive/[02] Work" ] &&
     rg -q 'source metadata scan failed.*skipping area' "$T/stat-fail.out"; then
  ok 'failed metadata stat skips the whole area'
else
  bad 'failed metadata stat copied a file or lacked a warning'
fi

# The account-safety gate. The work account is the one declared
# (SC_WORK_ACCOUNT, from hosts/owner.nix), never a domain the script knows:
# a gate that matched one employer's name let any other work account through.
# Three independent refusals, because the declared address alone is one typo
# from mirroring personal files into an employer's Drive: whether this Mac
# declares the mirror at all (SC_ICLOUD_MIRROR, sc.features.icloudMirror; its
# label says nothing either way), the account paths.env names, and the
# account of the mount the destination really is in.
gate() {  # gate <drive account> <work account, or "" for undeclared> [declared: 1, 0, "" for unsaid] [destination] [role label]
  local dest="${4:-$T/gdrive}"
  rm -rf "$T/gdrive" "$T/Library"; mkdir -p "$dest"
  { printf "SC_ICLOUD='%s'\nSC_MY_DRIVE='%s'\nSC_DRIVE_ACCOUNT='%s'\n" "$T/icloud" "$dest" "$1"
    [ -z "$2" ] || printf "SC_WORK_ACCOUNT='%s'\n" "$2"
    [ -z "${3-1}" ] || printf "SC_ICLOUD_MIRROR='%s'\n" "${3-1}"
    [ -z "${5-}" ] || printf "SC_ROLE='%s'\n" "$5"
    [ -z "${GATE_MDM-}" ] || printf "SC_MDM_PROFILE='%s'\n" "$T/icloud/enrolment.mobileconfig"; } > "$T/gate.env"
  : > "$HOME/.cache/system-config/icloud-drive-mirror.log"
  SC_PATHS_ENV="$T/gate.env" bash "$MIRROR" --apply > "$T/gate.out" 2>&1
  [ -z "$(ls -A "$dest")" ] && rg -q 'refusing to mirror' "$T/gate.out" "$HOME/.cache/system-config/icloud-drive-mirror.log"
}
if gate 'staff@corp.example' 'staff@corp.example'; then ok 'the declared work account is refused'; else bad 'the declared work account was mirrored into'; fi
if gate 'Staff@Corp.Example' 'staff@corp.example'; then ok '... whatever its case'; else bad 'a work account in another case was mirrored into'; fi
if gate 'personal@example.test' ''; then ok 'with no work account declared the answer is no'; else bad 'mirrored with no work account declared'; fi
if gate '' 'staff@corp.example'; then ok 'with no Drive account known the answer is no'; else bad 'mirrored with no Drive account known'; fi
# A second address at the employer is not the declared one, so the account
# comparison lets it through; a Mac that does not declare the mirror does not.
if gate 'other@corp.example' 'staff@corp.example' 0; then ok 'a Mac that does not declare the mirror is refused whatever its account'; else bad 'a Mac without the mirror mirrored into an account that is not the declared one'; fi
if gate 'personal@example.test' 'staff@corp.example' 0; then ok '... even with a personal account named'; else bad 'a Mac without the mirror, a personal account named, was mirrored into'; fi
rg -q 'does not declare the mirror' "$T/gate.out" "$HOME/.cache/system-config/icloud-drive-mirror.log" && ok '... and the refusal says which declaration is off' || bad 'the refusal does not name the declaration'
if gate 'personal@example.test' 'staff@corp.example' ''; then ok 'a paths.env that does not say is a no'; else bad 'mirrored with the mirror undeclared'; fi
# An installed paths.env older than the variable is not "off": the personal
# Mac between a pull and its switch would be told something false.
rg -q 'does not say whether' "$T/gate.out" "$HOME/.cache/system-config/icloud-drive-mirror.log" && ok '... and the refusal says the file does not say, not that the mirror is off' || bad 'an unsaid declaration is reported as off'
# The label is not the declaration, in either direction.
if gate 'personal@example.test' 'staff@corp.example' 0 '' personal; then ok 'the label personal does not stand in for the declaration'; else bad 'a Mac labelled personal mirrored with the mirror off'; fi
if gate 'personal@example.test' 'staff@corp.example' '' '' personal; then ok '... nor when paths.env does not say'; else bad 'a Mac labelled personal mirrored with the mirror undeclared'; fi
if gate 'personal@example.test' 'staff@corp.example' 1 '' lab7; then bad 'a label of its own that declares the mirror was refused'; else
  [ -e "$T/gdrive/[01] Personal/notes [draft].txt" ] && ok 'a Mac of any label that declares the mirror is mirrored' || bad 'the declared mirror copied nothing'; fi
# The declaration is the same setting that creates the agent, so it cannot be
# the only thing between one wrong option and an employer's Drive: a Mac
# declared as one an employer manages (SC_MDM_PROFILE is rendered there) is
# refused whatever else it declares. The second case is the one the account
# comparison cannot see: another address at the employer, not the declared one.
if GATE_MDM=1 gate 'personal@example.test' 'staff@corp.example' 1 '' lab7; then ok 'a Mac an employer manages is refused though it declares the mirror'; else bad 'a managed Mac that declares the mirror was mirrored into'; fi
rg -q 'an employer manages' "$T/gate.out" "$HOME/.cache/system-config/icloud-drive-mirror.log" && ok '... and the refusal says so' || bad 'the managed-Mac refusal does not say why'
if GATE_MDM=1 gate 'other@corp.example' 'staff@corp.example' 1 '' work; then ok '... also with an employer address that is not the declared one'; else bad 'a managed Mac mirrored into an undeclared employer address'; fi
# A declaration does not open the account refusals either.
if gate 'staff@corp.example' 'staff@corp.example' 1 '' lab7; then ok 'declared, the work account is still refused'; else bad 'a declared mirror wrote into the work account'; fi
# paths.env names a personal account but the destination is the work
# account's mount: the folder decides, not the name beside it.
if gate 'personal@example.test' 'staff@corp.example' 1 "$T/Library/CloudStorage/GoogleDrive-staff@corp.example/My Drive"; then
  ok "a destination inside the work account's mount is refused, whatever paths.env calls it"; else bad "mirrored into the work account's mount"; fi
if gate 'personal@example.test' 'staff@corp.example' 1 "$T/Library/CloudStorage/GoogleDrive-personal@example.test/My Drive"; then bad "a personal account's own mount was refused"; else
  [ -e "$T/Library/CloudStorage/GoogleDrive-personal@example.test/My Drive/[01] Personal/notes [draft].txt" ] && ok "a personal account's own mount is mirrored into" || bad "the personal mount was not mirrored into"; fi
if gate 'personal@example.test' 'staff@corp.example'; then bad 'a personal account was refused'; else
  [ -e "$T/gdrive/[01] Personal/notes [draft].txt" ] && ok 'a personal account beside a declared work account is mirrored' || bad 'the personal account was not mirrored'; fi

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
