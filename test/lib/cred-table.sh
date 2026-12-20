#!/usr/bin/env bash
# A rendered credential table for the suites, in the shape a switch writes to
# /etc/system-config/credential-table (scripts/lib/credential-files.sh reads
# it; SC_CRED_TABLE points a script at a scratch one). Sourced, defines one
# function and runs nothing.
#
# cred_table_fixture <file> [<held: 1|0>] [<tablepro: 1|0>]: the seven files,
# one directory and one folder the credential suites were written around,
# every row held or none. A suite about credentials exports SC_CRED_TABLE
# before its first run; one that leaves it unset reads the table beside its
# SC_PATHS_ENV, which a scratch rendering does not have ("no table"), and
# the Mac's own only where it reads the Mac's own paths.env too.
cred_table_fixture() {
  local f=$1 h=${2:-1} tp=${3:-${2:-1}}
  {
    printf '# a suite fixture, in the shape sc.credentials renders\n'
    printf 'file|%s|%s|600|%s\n' \
      workssh-id .workssh/id "$h" \
      workssh-id.pub .workssh/id.pub "$h" \
      workssh-vault-token .workssh/vault-token "$h" \
      workssh-vault-token.addr .workssh/vault-token.addr "$h" \
      boto .boto "$h" \
      npmrc .npmrc "$h" \
      vault-token .vault-token "$h"
    printf 'dir|.workssh|700\n'
    printf 'tablepro|%s\n' "$tp"
  } > "$f"
}
