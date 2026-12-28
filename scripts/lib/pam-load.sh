# shellcheck shell=bash
# pam_refused <load check> <sudo_local>: print the first module <sudo_local>
# names by path that the load check refuses, and return 1; print nothing and
# return 0 when every one loads, or when the file names none or is missing.
#
# One definition for the two readers that must agree on it (PR #215 review
# round 5, M1): the sudo_local load guard in the etc step (hosts/common/
# sudo.nix), which both `activate` and nix-darwin's boot-time activate-system
# run, and `pending` (scripts/pending-setup.sh). A module OpenPAM cannot load
# fails pam_start for every sudo, NOPASSWD included.
#
# The Watch module is called the way OpenPAM would, with SSH_CONNECTION set,
# which it answers PAM_IGNORE before reading anything, and the phone module
# the same way (it ignores a null handle); pam_reattach reads its
# options through the PAM handle, so it is loaded and resolved, never called
# (helpers/pam_watchid_local_load.c, --resolve-only). The load check's own
# reason goes to stderr. With no usable load check (a generation that has
# none), only a missing module is refused.
pam_refused() {
  local load=$1 so
  for so in $(/usr/bin/awk '$1 == "auth" && $3 ~ /^\// { print $3 }' "$2" 2>/dev/null); do
    if [ ! -x "$load" ]; then
      [ -e "$so" ] && continue
    else
      case "$so" in
        */pam_watchid_local.so|*/pam_fleet_approve.so) "$load" "$so" >/dev/null && continue ;;
        *) "$load" --resolve-only "$so" >/dev/null && continue ;;
      esac
    fi
    printf '%s\n' "$so"
    return 1
  done
  return 0
}
