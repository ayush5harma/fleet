#!/usr/bin/env bash
# hosts/owner.nix's optional `sshKey`, through the real flake in scratch
# copies of this checkout. Until 2026-12-12 every Mac signed commits with
# ~/.ssh/id_rsa.pub and offered ~/.ssh/id_rsa alone, whether or not it had
# them: a Mac whose key is id_ed25519 could neither commit nor connect. Now
# both follow the owner file: named, the key is the identity file and signs;
# left out, ssh keeps its own defaults and nothing is signed.
# Evaluation only; nothing is built or switched.
set -u
# shellcheck source=test/host-registry/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
command -v nix >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || { echo "SKIP nix and jq are needed"; echo "all passed"; exit 77; }

# An invented owner and one invented host: nothing of a real one is evaluated.
owner_file() {
  cat > "$1/hosts/owner.nix" <<EOF
{
  labelPrefix = "org.example.fleet";
  workAccount = "staff@corp.example";
  timeZone    = "Europe/London";
  repoDir     = "Github/fleet";
  repoUrl     = "https://example.org/fleet.git";
  git = { name = "Tester"; email = "owner@example.com"; };
  $2
}
EOF
  printf '{ testhost = { role = "mac"; system = "aarch64-darwin"; user = "tester"; claudeAccount = "owner@example.com"; personalAccount = "owner@example.com"; }; }\n' > "$1/hosts/registry.nix"
}
# rendered <dir>: what git and ssh would be told, as JSON.
rendered() {
  nix eval --json "path:$1#darwinConfigurations.testhost.config.home-manager.users.tester" --apply 'u: {
    gpgsign = u.programs.git.settings.commit.gpgsign or null;
    signingKey = u.programs.git.signing.key or null;
    format = u.programs.git.signing.format or null;
    identity = (u.programs.ssh.settings."*".data or u.programs.ssh.settings."*").IdentityFile or null;
    agent = (u.programs.ssh.settings."*".data or u.programs.ssh.settings."*").AddKeysToAgent or null;
    email = u.programs.git.settings.user.email;
  }' 2>"$T/nix.err" || tail -3 "$T/nix.err"
}
is_json() { local got; got=$(jq -cS "$3" <<<"$2" 2>/dev/null); if [ "$got" = "$4" ]; then pass "$1"; else fail "$1"; printf '     wanted: %s\n     got:    %s\n' "$4" "${got:-$2}"; fi; }

echo "== no sshKey: ssh keeps its own keys and commits are not signed"
S="$T/none"; scratch_flake "$S"; owner_file "$S" ""
out=$(rendered "$S")
is_json "no identity file is set"            "$out" '.identity'   'null'
is_json "commits are not signed"             "$out" '.gpgsign'    'null'
is_json "no signing key is named"            "$out" '.signingKey' 'null'
is_json "the rest of the ssh defaults stay"  "$out" '.agent'      '"yes"'
is_json "the commit identity is the owner's" "$out" '.email'      '"owner@example.com"'

echo "== sshKey named: it is the identity file and its public half signs"
S="$T/key"; scratch_flake "$S"; owner_file "$S" 'sshKey = "~/.ssh/id_ed25519";'
out=$(rendered "$S")
is_json "the identity file"   "$out" '.identity'   '"~/.ssh/id_ed25519"'
is_json "commits are signed"  "$out" '.gpgsign'    'true'
is_json "with the public key" "$out" '.signingKey' '"~/.ssh/id_ed25519.pub"'
is_json "as an SSH signature" "$out" '.format'     '"ssh"'

echo "== a malformed sshKey is one named error"
# The tilde is the literal text Nix is handed, not a path for the shell.
# shellcheck disable=SC2088
for bad in '/Users/tester/.ssh/id_ed25519' '~/.ssh/id_ed25519.pub' '~/.ssh/../id' '~/.ssh/my key'; do
  S="$T/bad"; rm -rf "$S"; scratch_flake "$S"; owner_file "$S" "sshKey = \"$bad\";"
  out=$(nix eval --raw "path:$S#darwinConfigurations.testhost.config.sc.role" 2>&1)
  expect "refused: $bad" "$out" 'hosts/owner.nix: sshKey must be a private key'
done
S="$T/unknown"; scratch_flake "$S"; owner_file "$S" 'sshkey = "~/.ssh/id_ed25519";'
out=$(nix eval --raw "path:$S#darwinConfigurations.testhost.config.sc.role" 2>&1)
expect "a misspelt field is still unknown" "$out" 'unknown field `sshkey`'

finish
