# The host registry: every Mac this flake configures, one entry each.
#
# This is the public example. The published tree carries it as
# hosts/registry.nix; replace the entry below with your own Mac (or add one
# entry per Mac). flake.nix maps its host builder over this set, so an entry
# is what creates `darwinConfigurations.<name>`, its `nix flake check` check
# and the host list the published bootstrap.sh offers. Nothing else keeps a
# host list of its own.
#
# The key IS the machine's hostname (`networking.hostName`, what `scutil
# --get LocalHostName` prints), which is how a bare `nix-switch` resolves
# `.#<hostname>`. A `hosts/<name>/` directory is optional: when it exists its
# default.nix and home.nix hold that one Mac's overrides; without it the host
# gets `hosts/common/` and the defaults of its role, nothing more.
#
# Fields (flake.nix `validateHost` rejects a missing or unknown one):
#   role             a label of your own (lowercase letters, digits,
#                    hyphens). Sets `sc.role`; the host imports
#                    hosts/roles/<role>.nix when that file exists ("personal"
#                    and "work" ship with the flake), and the shared modules
#                    read the toggles it sets, never a hostname.
#   system           the Nix system: "aarch64-darwin" for Apple Silicon.
#   user             the primary user's macOS short name
#                    (`system.primaryUser`); every path the flake computes
#                    starts at /Users/<user>.
#   claudeAccount    the Google account whose Drive holds THIS Mac's own
#                    data: the agent memory hive, the conversation archive,
#                    the published artifacts. Declared, never discovered: a
#                    glob over ~/Library/CloudStorage resolves in alphabetical
#                    order, which once picked the wrong account's Drive.
#   personalAccount  optional: your personal Google account, named on every
#                    host so a Mac can act for it. On a personal Mac it is
#                    usually the same as claudeAccount. Left out, the Mac
#                    acts for none. It must not be the work account
#                    (hosts/owner.nix `workAccount`).
{
  example = {
    # No hosts/roles/mac.nix: the safe minimal base, plus what
    # hosts/example/default.nix turns on.
    role = "mac";
    system = "aarch64-darwin";
    user = "you";
    claudeAccount = "you@example.com";
    personalAccount = "you@example.com";
  };
}
