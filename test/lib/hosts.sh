# shellcheck shell=bash
# Sourced by a test that needs the DECLARED hosts: the registry's names, not
# names spelled in the test.
#
#   . "$W/test/lib/hosts.sh"
#
# The registry read is the one beside this file, wherever the caller keeps
# the repository root: several suites use W for their scratch tree.
#
# WHY (2026-12-03, issue #301). About 470 of the mentions that kept the shared
# tree from being published were tests spelling the two Macs' names, the user
# and the accounts. A test that evaluates the real flake needs the real names,
# but it can ask the registry for them; a test that only needs SOME host name
# for a scratch tree should invent one ("testhost") and not use this at all.
#
# Sets (all exported):
#   REG_HOSTS              every declared host, space separated, sorted
#   REG_ANY                some declared host (the first by name), for a
#                          test that only needs one to evaluate
#   REG_ROLES              every label a declared host carries, sorted
#   REG_PERSONAL           the first host whose role is personal
#   REG_WORK               the first host whose role is work
#                          (the two labels whose modules this tree ships in
#                          hosts/roles/; empty where no host carries one)
#   REG_USER               the first declared host's primary user (REG_ANY's)
#   REG_PERSONAL_ACCOUNT   the personal Google account (every entry names it)
#   REG_WORK_ACCOUNT       the work Google account (hosts/owner.nix)
#   REG_WORK_HOST_ACCOUNT  the account the work host's own data lives in
#   REG_LABEL_PREFIX       the launchd label prefix (hosts/owner.nix)
#   REG_REPO_DIR           the clone path under the home directory
#   REG_PERSONAL_KEY, REG_WORK_KEY
#                          each host name as it appears in a secret's name:
#                          uppercased, every non-alphanumeric character "_"
#
# And three functions, for a label of anybody's choosing (issue #361):
#   reg_hosts_of <label>   the declared hosts of that label, space separated
#   reg_host_of <label>    the first of them
#   reg_role_of <host>     that host's label
# Each prints nothing and returns 1 when there is no such label or host.
#
# Two ways to fail, and they are not the same:
#   - nix or jq is not installed: returns 1 with one line on stderr, and the
#     caller decides whether that is a SKIP;
#   - the registry or the owner file does not evaluate: prints nix's own error
#     and EXITS 1, ending the test that sourced it. A broken registry read as
#     "skipped, all passed" would hide exactly what these suites are for.
_reg_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
_reg_nix="$(command -v nix 2>/dev/null || true)"
[ -n "$_reg_nix" ] || _reg_nix=/nix/var/nix/profiles/default/bin/nix
if [ ! -x "$_reg_nix" ] || ! command -v jq >/dev/null 2>&1; then
  echo "test/lib/hosts.sh: nix and jq are needed to read the host registry" >&2
  unset _reg_root _reg_nix
  return 1 2>/dev/null || exit 1
fi
if ! _reg_json="$("$_reg_nix" eval --json --file "$_reg_root/test/lib/hosts.nix" 2>&1)"; then
  printf 'FAIL  test/lib/hosts.sh: the host registry did not evaluate:\n%s\n' "$(printf '%s\n' "$_reg_json" | grep -v '^warning' | head -n 12)" >&2
  exit 1
fi
eval "$(printf '%s' "$_reg_json" | jq -r '
  def key: ascii_upcase | gsub("[^A-Z0-9]"; "_");
  "REG_HOSTS=\(.hosts | join(" ") | @sh)",
  "REG_ANY=\(.hosts[0] // "" | @sh)",
  "REG_ROLES=\(.roles | keys | join(" ") | @sh)",
  "REG_ROLE_TABLE=\(.roles | to_entries | map("\(.key)=\(.value | join(","))") | join(" ") | @sh)",
  "REG_PERSONAL=\(.personal // "" | @sh)",
  "REG_WORK=\(.work // "" | @sh)",
  "REG_USER=\(.user | @sh)",
  "REG_PERSONAL_ACCOUNT=\(.personalAccount // "" | @sh)",
  "REG_WORK_ACCOUNT=\(.workAccount // "" | @sh)",
  "REG_WORK_HOST_ACCOUNT=\(.workHostAccount // "" | @sh)",
  "REG_LABEL_PREFIX=\(.labelPrefix | @sh)",
  "REG_REPO_DIR=\(.repoDir | @sh)",
  "REG_REPO_OWNER=\(.repoOwner // "" | @sh)",
  "REG_PERSONAL_KEY=\(.personal // "" | key | @sh)",
  "REG_WORK_KEY=\(.work // "" | key | @sh)"')"
# REG_ROLE_TABLE is the functions' own: "label=host,host label=host". A label
# and a host name hold no space, "=" or "," (the registry's own rules). Each
# function splits on a space of its own, whatever IFS its caller has set.
reg_hosts_of() {
  local e IFS=' '
  for e in $REG_ROLE_TABLE; do
    [ "${e%%=*}" = "${1-}" ] || continue
    printf '%s\n' "${e#*=}" | tr ',' ' '
    return 0
  done
  return 1
}
reg_host_of() {
  local hs IFS=' '
  hs="$(reg_hosts_of "${1-}")" || return 1
  printf '%s\n' "${hs%% *}"
}
reg_role_of() {
  local e h IFS=' '
  for e in $REG_ROLE_TABLE; do
    for h in $(printf '%s' "${e#*=}" | tr ',' ' '); do
      [ "$h" = "${1-}" ] || continue
      printf '%s\n' "${e%%=*}"
      return 0
    done
  done
  return 1
}
export REG_HOSTS REG_ANY REG_ROLES REG_ROLE_TABLE REG_PERSONAL REG_WORK REG_USER REG_PERSONAL_ACCOUNT \
       REG_WORK_ACCOUNT REG_WORK_HOST_ACCOUNT REG_LABEL_PREFIX REG_REPO_DIR REG_PERSONAL_KEY REG_WORK_KEY
export -f reg_hosts_of reg_host_of reg_role_of
unset _reg_root _reg_nix _reg_json
