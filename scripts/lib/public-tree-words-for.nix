# The one definition of "what names a person or a Mac" (2026-12-13): a function
# from the registry's hosts and the owner file to a list of words. Two files
# read it: scripts/lib/public-tree-words.nix (the words scripts/public-tree-check.sh
# and flake.nix's checks.public-tree match against the public tree) and
# hosts/common/fleet-cache.nix (the words that keep a store path out of the
# public cache). Until then the second kept a list of its own, which drifted
# from the first.
#
# Per host: its name, its user, both accounts and each account's local part
# (a login is written without its domain as often as with it: an SSH user, a
# cloud IAM name), and the user's home folder. From the owner file: the work
# account and its local part, the label prefix and the git email with its
# local part. One under four characters is left out: the script refuses so
# short a word, since it would match by accident. An account left out of the
# registry or the owner file ("") names no one.
#
# skipStandins: the cache's reading. A stand-in names no one: an address at a
# reserved documentation domain (RFC 2606/6761: example.com/.net/.org,
# *.example, *.test, *.invalid), its local part, a label prefix under one, and
# a host whose accounts are all stand-ins. Their words are common ones
# ("work", "example") that kept terraform's binary out of the published tree's
# own CI push (2026-12-05; test/cache/words.sh). The public-tree check keeps
# them (false): it reads the owner's own tree, where a stand-in is a word to
# find like any other.
{ hosts, owner, skipStandins ? false }:
let
  localPart = a: builtins.head (builtins.split "@" a);
  domainOf = a: let p = builtins.split "@" a; in if builtins.length p < 3 then "" else builtins.elemAt p 2;
  reservedDomain = d: builtins.match "(.*\\.)?(example\\.(com|net|org)|[^.]+\\.(example|test|invalid|localhost)|example|test|invalid|localhost)" d != null;
  standinAddr = a: a == "" || (skipStandins && reservedDomain (domainOf a));
  standinPrefix = p: skipStandins && builtins.match "(com|net|org)\\.example(\\..*)?|(example|test|invalid)(\\..*)?" p != null;
  long = builtins.filter (w: builtins.stringLength w >= 4);
  addrWords = a: if standinAddr a then [ ] else [ a (localPart a) ];
  perHost = name: h:
    if skipStandins && standinAddr h.claudeAccount && standinAddr h.personalAccount then [ ]
    else long ([ name h.user ] ++ addrWords h.claudeAccount ++ addrWords h.personalAccount)
      ++ [ "/Users/${h.user}" ];
  ownerWords = long (addrWords (owner.workAccount or "")
    ++ (if standinPrefix (owner.labelPrefix or "") then [ ] else [ (owner.labelPrefix or "") ])
    ++ (if owner ? git then addrWords (owner.git.email or "") else [ ]));
in
  builtins.concatLists (builtins.attrValues (builtins.mapAttrs perHost hosts)) ++ ownerWords
