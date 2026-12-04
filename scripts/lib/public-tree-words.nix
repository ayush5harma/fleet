# The identity the host registry supplies to scripts/public-tree-check.sh: one
# word per line.
#
# One definition, two readers: the script evaluates this file when it runs on
# a Mac (`nix eval --raw --file <repo>/scripts/lib/public-tree-words.nix`: a
# plain value, because `nix eval` does not call a function), and flake.nix
# imports it for checks.public-tree, whose build sandbox has no nix to ask.
# Written twice, the two lists would drift the day the registry gained a field.
#
# From the owner file (hosts/owner.nix, when the tree has one): the work
# account with its local part. Its git name was a word until 2026-12-03 and is
# not one now (owner's decision): it is on every commit of the published
# repository, and here it is the GitHub handle that repository lives under and
# the flake's inputs name its sibling repositories by.
#
# Per host: its name, its user, both accounts, and each account's local part.
# The local part is here because a login is written without its domain as
# often as with it (an SSH user, a cloud IAM name), and the full address does
# not match that. One under four characters is left out: the script refuses
# so short a word, since it would match by accident.
let
  registry  = import ../../hosts/registry.nix;
  localPart = account: builtins.head (builtins.split "@" account);
  locals    = h: long [ (localPart h.claudeAccount) (localPart h.personalAccount) ];
  perHost   = name: h: [ name h.user h.claudeAccount h.personalAccount ] ++ locals h;
  long      = builtins.filter (w: builtins.stringLength w >= 4);
  ownerFile = ../../hosts/owner.nix;
  ownerWords =
    if !(builtins.pathExists ownerFile) then [ ]
    else let
      o    = import ownerFile;
      # flake.nix checks the file's shape; this reader runs without it, so it
      # names what is missing instead of failing on an attribute.
      work = o.workAccount or (throw "hosts/owner.nix: missing `workAccount`");
    in [ work ] ++ long [ (localPart work) ];
in
  builtins.concatStringsSep "\n"
    (builtins.concatLists (builtins.attrValues (builtins.mapAttrs perHost registry)) ++ ownerWords) + "\n"
