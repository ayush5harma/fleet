#!/usr/bin/env bash
# test/lib/hosts.sh itself: what it tells a test about the declared hosts,
# for labels of anybody's choosing (issue #361). Until 2026-12-04 it could
# name a host only as "the personal one" or "the work one", so a registry
# with other labels left both empty and two hosts sharing a role were
# reduced to the first without a word.
#
#   bash test/host-registry/hosts-helper.sh
# shellcheck source=test/host-registry/lib.sh
. "$(dirname "$0")/lib.sh"
command -v nix >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || { echo "SKIP hosts-helper: nix and jq are needed"; exit 77; }

is() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$3', got '$2')"; fi; }

# A scratch tree holding only what the helper reads: itself, its Nix file, a
# registry and an owner file. Labels of its own, two hosts sharing one.
S="$T/tree"; mkdir -p "$S/test/lib" "$S/hosts"
cp "$W/test/lib/hosts.sh" "$W/test/lib/hosts.nix" "$S/test/lib/"
cat > "$S/hosts/registry.nix" <<'EOF'
{
  gamma = { role = "studio"; system = "aarch64-darwin"; user = "tester"; claudeAccount = "studio@example.com"; };
  alpha = { role = "lab"; system = "aarch64-darwin"; user = "tester"; claudeAccount = "lab@example.com"; };
  beta  = { role = "lab"; system = "aarch64-darwin"; user = "tester"; claudeAccount = "lab@example.com"; };
}
EOF
cat > "$S/hosts/owner.nix" <<'EOF'
{ workAccount = "staff@corp.example"; labelPrefix = "com.example"; repoDir = "Github/config"; repoUrl = "git@example.com:someone/config.git"; }
EOF
# ask <tree> <shell text>: run the text under the system bash with the
# tree's helper sourced; prints what the text prints, then "rc=<status>".
ask() { /bin/bash -c '. "$1/test/lib/hosts.sh" || { echo "helper rc=$?"; exit 0; }; eval "$2"; echo "rc=$?"' _ "$1" "$2" 2>&1 | tr '\n' ' ' | sed 's/ $//'; }

echo "== labels of anybody's choosing"
is "every label a declared host carries, sorted" "$(ask "$S" 'printf "%s\n" "$REG_ROLES"')" "lab studio rc=0"
is "the hosts of a label two Macs share: both" "$(ask "$S" 'reg_hosts_of lab')" "alpha beta rc=0"
is "the hosts of a label one Mac has" "$(ask "$S" 'reg_hosts_of studio')" "gamma rc=0"
is "a label no host carries: nothing, and a status that says so" "$(ask "$S" 'reg_hosts_of personal')" "rc=1"
is "a label that is the start of another is not that label" "$(ask "$S" 'reg_hosts_of la')" "rc=1"
is "no label at all: nothing" "$(ask "$S" 'reg_hosts_of ""')" "rc=1"
is "one host of a label: the first, by name" "$(ask "$S" 'reg_host_of lab')" "alpha rc=0"
is "... and none where no host carries it" "$(ask "$S" 'reg_host_of work')" "rc=1"
is "the label of a host" "$(ask "$S" 'reg_role_of beta; reg_role_of gamma')" "lab studio rc=0"
is "... and none for a host nobody declared" "$(ask "$S" 'reg_role_of delta')" "rc=1"
is "a host whose name starts another's is not that host" "$(ask "$S" 'reg_role_of alph')" "rc=1"
is "some declared host: the first, by name" "$(ask "$S" 'printf "%s\n" "$REG_ANY"')" "alpha rc=0"
is "every declared host, as before" "$(ask "$S" 'printf "%s\n" "$REG_HOSTS"')" "alpha beta gamma rc=0"
is "with neither shipped label declared the helper still loads, both names empty" \
   "$(ask "$S" 'printf "[%s][%s]\n" "$REG_PERSONAL" "$REG_WORK"')" "[][] rc=0"
is "the functions reach a child shell" "$(ask "$S" '/bin/bash -c "reg_hosts_of lab"')" "alpha beta rc=0"
is "a caller that changed IFS gets the same answers" \
   "$(ask "$S" 'IFS=,; reg_hosts_of lab; reg_host_of lab; reg_role_of beta; reg_hosts_of studio')" "alpha beta alpha lab gamma rc=0"

echo "== the declared registry"
# What the registry itself says, read here without the helper, so neither
# side of a comparison comes from the code under test. A name is never
# printed: the comparison says only same or differs.
ROLES_JSON="$(nix eval --json --file "$W/hosts/registry.nix" --apply 'r: builtins.mapAttrs (_: h: h.role) r' 2>"$T/nix.err")" \
  || { fail "the registry does not evaluate: $(tail -1 "$T/nix.err")"; finish; }
want_first() { jq -r --arg r "$1" '[to_entries[] | select(.value == $r) | .key] | sort | .[0] // ""' <<<"$ROLES_JSON"; }
for pair in personal:REG_PERSONAL work:REG_WORK; do
  label="${pair%%:*}"; var="${pair#*:}"
  is "the $label name is the registry's first host of that label (or empty where there is none)" \
     "$(WANT="$(want_first "$label")" ask "$W" "[ \"\$$var\" = \"\$WANT\" ] && echo same || echo differs")" "same rc=0"
done
is "the label of every declared host is the registry's" \
   "$(WANT="$(jq -r 'to_entries | sort_by(.key) | map(.value) | join(" ")' <<<"$ROLES_JSON")" ask "$W" 'got=""; for h in $REG_HOSTS; do got="$got $(reg_role_of "$h")"; done; [ "${got# }" = "$WANT" ] && echo same || echo differs')" "same rc=0"
is "every declared host has a label the helper lists, and the labels' hosts are the declared hosts" \
   "$(ask "$W" 'all=""; for r in $REG_ROLES; do all="$all $(reg_hosts_of "$r")"; done; [ "$(printf "%s\n" $all | LC_ALL=C sort | tr "\n" " ")" = "$(printf "%s\n" $REG_HOSTS | LC_ALL=C sort | tr "\n" " ")" ] && echo same')" "same rc=0"
is "some declared host is a declared host" \
   "$(ask "$W" 'case " $REG_HOSTS " in *" $REG_ANY "*) echo yes ;; esac')" "yes rc=0"

finish
