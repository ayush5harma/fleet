# The identity the host registry supplies to scripts/public-tree-check.sh: one
# word per line.
#
# One definition, three readers (2026-12-13): scripts/lib/public-tree-words-for.nix
# says what is a word (hosts, accounts, local parts, home folders, the owner
# file's work account, label prefix and git email). This file applies it to the
# registry and the owner file beside it, for the script (`nix eval --raw --file
# <repo>/scripts/lib/public-tree-words.nix`: a plain value, because `nix eval`
# does not call a function) and for flake.nix's checks.public-tree, whose build
# sandbox has no nix to ask; hosts/common/fleet-cache.nix applies the same
# function for the cache push filter. The owner's git NAME is not a word (owner's
# decision, 2026-12-03): it is on every commit of the published repository, and
# here it is the GitHub handle that repository lives under.
let
  words = import ./public-tree-words-for.nix;
  ownerFile = ../../hosts/owner.nix;
in
  builtins.concatStringsSep "\n"
    (words { hosts = import ../../hosts/registry.nix; owner = if builtins.pathExists ownerFile then import ownerFile else { }; }) + "\n"
