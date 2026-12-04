#!/usr/bin/env bash
# scripts/lib/credentials.sh: which file names count as credential material.
# Added after the IAM console's own downloads slipped past the list: a new
# access key saves as `<user>_accessKeys.csv` and the root key as
# `rootkey.csv`, neither of which any glob matched, so a sweep would have
# carried the secret into Drive as an ordinary document. Every name here is a
# scratch file; nothing outside the scratch tree is read.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

# shellcheck disable=SC1091
. "$W/scripts/lib/credentials.sh"

top_is()    { : > "$T/$1"; if is_credential_top "$T/$1"; then ok "credential: $1"; else bad "should be a credential: $1"; fi; rm -f "$T/$1"; }
# with content: <name> <body>
top_is_c()   { printf '%s' "$2" > "$T/$1"; if is_credential_top "$T/$1"; then ok "credential (by content): $1"; else bad "should be a credential: $1"; fi; rm -f "$T/$1"; }
top_isnt_c() { printf '%s' "$2" > "$T/$1"; if is_credential_top "$T/$1"; then bad "should be an ordinary file: $1"; else ok "ordinary (by content): $1"; fi; rm -f "$T/$1"; }
top_isnt()  { : > "$T/$1"; if is_credential_top "$T/$1"; then bad "should be an ordinary file: $1"; else ok "ordinary: $1"; fi; rm -f "$T/$1"; }

echo "================ AWS console downloads, top level ================"
top_is   'iam.user_accessKeys.csv'      # the IAM console's new-access-key download
top_is   'IAM.USER_ACCESSKEYS.CSV'      # matching is case-insensitive
top_is   'iam.user_accessKeys (1).csv'  # the browser's dedupe suffix
top_is   'rootkey.csv'                      # the root-account key download
top_is   'rootkey (1).csv'
top_is   'my_access_key.txt'                # a person's own note naming one
top_is   'AccessKey-prod.json'
top_is   'access-key_backup.txt'
top_is   'access key.txt'
top_is   'iam.user_credentials.csv'     # the console password download
top_is   'credentials.csv'
# the browser's dedupe suffix starts with a space, so each loose form needs its own
top_is   'access key (1).txt'
top_is   'my_access_key (1).txt'
top_is   'aws accesskey (1).txt'
top_is   'aws-access-keys (1).txt'

echo
echo "================ other exports and service-account keys, top level ================"
top_is   'my-proj-firebase-adminsdk-abcde-0a1b2c3d4e.json'
top_is   'bitwarden_export_20261007.json'
top_is   'bitwarden_export_20261007.csv'
top_is   'logins.csv'                                  # Firefox password export
top_is   'logins (1).csv'
top_is   'logins-1.csv'
SA='{
  "type": "service_account",
  "project_id": "my-proj-123456"
}'
top_is_c 'my-proj-123456-0a1b2c3d4e5f.json' "$SA"        # GCP service-account key
top_is_c 'my-proj-123456-0a1b2c3d4e5f (1).json' "$SA"    # ... downloaded twice
top_is_c 'my-proj-123456-0a1b2c3d4e5f-2.json' "$SA"
top_is_c 'my-proj-123456-0A1B2C3D4E5F.json' '{"type":"service_account"}'

echo
echo "================ near misses stay ordinary ================"
top_isnt 'access.csv'
top_isnt 'accessibility-report.csv'         # "access" without "key"
top_isnt 'keys.csv'
top_isnt 'rootkeys-of-trees.pdf'            # rootkey* only as a .csv
top_isnt 'quarterly-report.csv'
top_isnt 'Remote Access Keynote.pdf'        # prose that happens to say "access key"
top_isnt 'Access keyboard shortcuts.pdf'
top_isnt 'Data Access Keys policy.docx'
top_isnt 'AccessKeyHelper.swift'
top_isnt 'app-bundle-1.2.3.json'            # a dash and a json, but not 12 hex
top_isnt 'build-0a1b2c3d4e5f.js'            # 12 hex, but not a .json
top_isnt 'logins-per-day.csv'               # analytics exports, not Firefox's logins.csv
top_isnt 'logins_by_country_2026.csv'
top_isnt 'Logins Report Q3.csv'
top_isnt 'bitwarden-json-export-types.ts'   # a source file, not a vault export
top_isnt_c 'export-202610071230.json' '{"type":"report"}'              # a timestamp is 12 hex digits too
top_isnt_c 'dash-0A1B2C3D4E5F.json' '{"panels":[],"type":"dashboard"}' # upper-case hex id, not a key
top_isnt_c 'my-proj-123456-0a1b2c3d4e5f_x.json' '{"type": "service_account"}'  # not a name shape the console writes

echo
echo "================ inside a plain folder: key-file names apply, word names do not ================"
# Word names are for a person's own top-level file; at depth they would hold
# back source trees and build output. The key-file names, which end in a
# distinctive extension or name, do apply at depth.
mkdir -p "$T/export/src" "$T/export/aws" "$T/export/dist" "$T/export/deep/er"
: > "$T/export/src/AccessKeyHelper.swift"
: > "$T/export/src/AccessKeysWithSDKNudges.jsx"
: > "$T/export/src/accesskeys.json"
: > "$T/export/dist/app-0a1b2c3d4e5f.json"       # 12-hex build artifact
: > "$T/export/aws/iam.user_accessKeys.csv"
: > "$T/export/deep/er/credentials.csv"
: > "$T/export/deep/er/alice_credentials.csv"
: > "$T/export/deep/er/access_keys.csv"
: > "$T/export/deep/er/AccessKey.csv"
: > "$T/export/deep/er/my-proj-firebase-adminsdk-abcde-0a1b2c3d4e.json"
: > "$T/export/deep/er/bitwarden_export_1.json"
: > "$T/export/deep/er/logins.csv"
hits="$(credential_paths "$T/export" | LC_ALL=C sort | tr '\n' ' ')"
want="aws/iam.user_accessKeys.csv deep/er/AccessKey.csv deep/er/access_keys.csv deep/er/alice_credentials.csv deep/er/bitwarden_export_1.json deep/er/credentials.csv deep/er/logins.csv deep/er/my-proj-firebase-adminsdk-abcde-0a1b2c3d4e.json "
if [ "$hits" = "$want" ]; then ok "nested console downloads are flagged; source files and 12-hex build output are not"
else bad "credential_paths said '$hits' (want '$want')"; fi

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
