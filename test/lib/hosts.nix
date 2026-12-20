# What a test may know about the declared hosts, read from the registry and
# the owner file so that no test spells a host, a user or an account.
# test/lib/hosts.sh evaluates this (`nix eval --json --file`) into REG_*
# variables. A role no host has gives null (an empty REG_PERSONAL or
# REG_WORK): the helper still loads, and a test that needs that host says so.
# `roles` is every label a declared host carries with its hosts, so a test
# can ask for a label of the user's own (issue #361).
let
  registry = import ../../hosts/registry.nix;
  owner    = import ../../hosts/owner.nix;
  names    = builtins.attrNames registry;
  ofRole   = role: builtins.filter (n: registry.${n}.role == role) names;
  first    = role: let hs = ofRole role; in if hs == [ ] then null else builtins.head hs;
  roles    = builtins.listToAttrs (map (n: { name = registry.${n}.role; value = ofRole registry.${n}.role; }) names);
  personal = first "personal";
  work     = first "work";
  of       = host: field: if host == null then null else registry.${host}.${field};
in {
  hosts           = names;
  inherit personal work roles;
  inherit (builtins.head (builtins.attrValues registry)) user;
  # Every entry names the personal account (hosts/registry.nix), so a registry
  # with no host of role personal (the public tree's stand-in is role "mac")
  # still has one: the first host's (null for a hand-written test registry
  # whose entries leave it out).
  personalAccount = if personal != null then registry.${personal}.personalAccount or null
    else if names == [ ] then null
    else registry.${builtins.head names}.personalAccount or null;
  workHostAccount = of work "claudeAccount";
  # An owner file may leave the work account out (2026-12-13; the public
  # tree's stand-in does): null here, an empty REG_WORK_ACCOUNT in the shell.
  workAccount = owner.workAccount or null;
  inherit (owner) labelPrefix repoDir;
  # Who the declared remote belongs to ("host:OWNER/name.git" or a URL ending
  # "/OWNER/name"): what a test compares a script's default repository with.
  repoOwner       = let m = builtins.match ".*[:/]([^/:]+)/[^/]+" owner.repoUrl; in if m == null then null else builtins.head m;
}
