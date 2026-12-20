#!/usr/bin/env bash
# drive-viewer-keys against a SCRATCH secrets.env.age and age identity
# (SECRETS_ENC, AGE_KEY_FILE), a scratch HOME and paths.env, and stubbed
# clipboard tools -- the real secrets file, the real key and the real
# clipboard are never touched. secrets-edit is the real one, behind a stub
# that records the argv it was given, which is how "a key never reaches
# argv" is checked rather than assumed.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$W/scripts/drive-viewer-keys.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
command -v age >/dev/null 2>&1 && command -v age-keygen >/dev/null 2>&1 || { printf '  SKIP  age is not on PATH\n'; exit 77; }

export HOME="$T/home"; mkdir -p "$HOME"
export SC_PATHS_ENV="$T/paths.env"; : > "$SC_PATHS_ENV"
export AGE_KEY_FILE="$T/identity.txt"
export SECRETS_ENC="$T/repo/secrets.env.age"
mkdir -p "$T/repo"
age-keygen -o "$AGE_KEY_FILE" >/dev/null 2>&1
printf 'DRIVE_VIEWER_URL_PERSONAL=https://script.google.com/macros/s/AKfycbTEST/exec\n' \
  | age --encrypt --recipient "$(age-keygen -y "$AGE_KEY_FILE")" -o "$SECRETS_ENC"
plain() { age --decrypt --identity "$AGE_KEY_FILE" "$SECRETS_ENC"; }
val() { plain | awk -F= -v k="$1" '$1 == k { sub(/^[^=]*=/, ""); print }'; }

# secrets-edit behind a recorder: its argv goes to a log, stdin passes through.
cat > "$T/secrets-edit" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$T/argv.log"
exec bash "$W/scripts/secrets-edit.sh" "\$@"
EOF
chmod +x "$T/secrets-edit"
export DRIVE_VIEWER_SECRETS_EDIT="$T/secrets-edit"
# The clipboard, as two files.
printf '#!/bin/sh\ncat > "%s/clip"\n' "$T" > "$T/pbcopy"; printf '#!/bin/sh\ncat "%s/clip" 2>/dev/null\n' "$T" > "$T/pbpaste"
chmod +x "$T/pbcopy" "$T/pbpaste"
export DRIVE_VIEWER_PBCOPY="$T/pbcopy" DRIVE_VIEWER_PBPASTE="$T/pbpaste" DRIVE_VIEWER_CLIP_SECS=2

hexish() { grep -Eo '[0-9a-f]{32,}' <<< "$1" | head -1; }

echo "================ status and generate ================"
out="$(bash "$S" --personal status 2>&1)"; rc=$?
case "$out" in *"DRIVE_VIEWER_SIGNING_KEY absent, DRIVE_VIEWER_OWNER_KEY absent"*) ok "status names both as absent" ;; *) bad "status: $out" ;; esac
is "... and exits 1" "$rc" 1
out="$(bash "$S" --personal generate 2>&1)"; rc=$?
is "generate exits 0" "$rc" 0
sk="$(val DRIVE_VIEWER_SIGNING_KEY)"; okey="$(val DRIVE_VIEWER_OWNER_KEY)"
[[ "$sk" =~ ^[0-9a-f]{64}$ ]] && ok "the signing key is 64 hex characters, in secrets.env.age" || bad "signing key shape: ${#sk} chars"
[[ "$okey" =~ ^[0-9a-f]{48}$ ]] && ok "the owner key is 48 hex characters" || bad "owner key shape: ${#okey} chars"
[ "$sk" != "$okey" ] && ok "two different keys" || bad "the two keys are the same"
is "the viewer URL beside them is kept" "$(val DRIVE_VIEWER_URL_PERSONAL)" 'https://script.google.com/macros/s/AKfycbTEST/exec'
[ -z "$(hexish "$out")" ] && ok "generate printed no key" || bad "generate printed something key-shaped"
case "$(cat "$T/argv.log")" in *"$sk"*|*"$okey"*) bad "a key reached secrets-edit's argv" ;; *) ok "no key ever reached secrets-edit's argv" ;; esac
is "... which was only ever given --set-stdin and a name" "$(sort -u "$T/argv.log" | tr '\n' '|')" "--set-stdin DRIVE_VIEWER_OWNER_KEY|--set-stdin DRIVE_VIEWER_SIGNING_KEY|"
out="$(bash "$S" --personal status 2>&1)"; rc=$?
is "status after generate: both present, exit 0" "$rc:$out" "0:drive-viewer-keys (personal): DRIVE_VIEWER_SIGNING_KEY present, DRIVE_VIEWER_OWNER_KEY present"

echo "================ generate is once ================"
out="$(bash "$S" --personal generate 2>&1)"
is "a second generate changes nothing" "$(val DRIVE_VIEWER_SIGNING_KEY):$(val DRIVE_VIEWER_OWNER_KEY)" "$sk:$okey"
case "$out" in *"already there -- left alone"*) ok "... and says so" ;; *) bad "second generate: $out" ;; esac

echo "================ copy ================"
out="$(bash "$S" --personal copy signing 2>&1)"; rc=$?
is "copy exits 0" "$rc" 0
is "the clipboard holds the signing key" "$(cat "$T/clip")" "$sk"
[ -z "$(hexish "$out")" ] && ok "copy printed no key" || bad "copy printed something key-shaped"
sleep 3
is "the clipboard is cleared after its delay" "$(cat "$T/clip")" ""
printf 'something else\n' > "$T/clip"
bash "$S" --personal copy owner >/dev/null 2>&1
is "copy owner puts the owner key there" "$(cat "$T/clip")" "$okey"
printf 'the owner copied this since\n' > "$T/clip"
sleep 3
is "a clipboard the owner has used since is left alone" "$(cat "$T/clip")" "the owner copied this since"
out="$(bash "$S" --work copy signing 2>&1)"; rc=$?
case "$rc:$out" in 1:*"DRIVE_VIEWER_SIGNING_KEY_WORK is not in secrets.env.age"*) ok "the work account's names are separate, and absent" ;; *) bad "work copy: $rc $out" ;; esac

echo "================ rotate ================"
out="$(bash "$S" --personal rotate 2>&1)"; rc=$?
is "rotate exits 0" "$rc" 0
sk2="$(val DRIVE_VIEWER_SIGNING_KEY)"
[[ "$sk2" =~ ^[0-9a-f]{64}$ ]] && [ "$sk2" != "$sk" ] && ok "rotate replaces the signing key" || bad "rotate did not replace the signing key"
is "... and leaves the owner key" "$(val DRIVE_VIEWER_OWNER_KEY)" "$okey"
[ -z "$(hexish "$out")" ] && ok "rotate printed no key" || bad "rotate printed something key-shaped"
case "$out" in *"html-sidecars --apply"*"rewrites"*) ok "rotate names the relink" ;; *) bad "rotate output: $out" ;; esac
bash "$S" --personal rotate sideways >/dev/null 2>&1; is "rotate of an unknown key is a usage error" "$?" 2

echo "================ a malformed stored key ================"
bash "$W/scripts/secrets-edit.sh" --set DRIVE_VIEWER_OWNER_KEY=short >/dev/null 2>&1
out="$(bash "$S" --personal status 2>&1)"
case "$out" in *"DRIVE_VIEWER_OWNER_KEY malformed"*) ok "status calls a key of the wrong shape malformed" ;; *) bad "status: $out" ;; esac
out="$(bash "$S" --personal generate 2>&1)"; rc=$?
case "$rc:$out" in 1:*"not a key of the accepted shape"*) ok "generate will not overwrite it silently" ;; *) bad "generate over malformed: $rc $out" ;; esac

echo "================ steps ================"
out="$(bash "$S" steps 2>&1)"
case "$out" in *"1. drive-viewer-deploy --login --personal"*"2. drive-viewer-keys --personal generate"*"3. drive-viewer-deploy --personal --redeploy"*"4. nix-switch"*"5. git add secrets.env.age"*) ok "steps lists the owner's order: login, generate, redeploy, switch, commit" ;; *) bad "steps: $out" ;; esac
case "$(printf '%s\n' "$out" | grep -E '^ +[0-9]+\. ')" in *copy*|*"Script properties"*) bad "a numbered step still asks for a paste" ;; *) ok "... and no numbered step is a copy or a paste" ;; esac
out="$(bash "$S" --personal generate 2>&1)"
case "$out" in *"copy signing"*) bad "generate still points at the paste" ;; *) ok "generate points at the redeploy, not the paste" ;; esac
bash "$W/scripts/secrets-edit.sh" --set DRIVE_VIEWER_OWNER_KEY_WORK="$(printf 'w%.0s' $(seq 1 40))" >/dev/null 2>&1
out="$(bash "$S" --work copy owner 2>&1)"
case "$out" in *"script property named DRIVE_VIEWER_OWNER_KEY "*) ok "copy names the property the viewer reads, not the _WORK secret name" ;; *) bad "work copy names: $out" ;; esac

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
