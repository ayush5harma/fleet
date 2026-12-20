# The fleet's public binary cache, as data (round 3 of issue #301). Plain
# data rather than a module, because three readers need it and only one of
# them is a module: hosts/common/cache.nix (the sc.cache defaults),
# flake.nix (the darwin-rebuild app a starter's first switch runs) and
# .github/workflows/cache.yml (`nix eval --file`).
#
# publicKey: the ONE place the key is written. Until the cache exists it is
# the literal placeholder, and every reader treats a key ending in
# ":PLACEHOLDER" as "no such cache yet" and adds nothing: Nix fails EVERY
# substitution, cache.nixos.org's included, once a malformed key is among
# its trusted-public-keys (measured 2026-12-05 on Determinate Nix 3.24.3:
# "while decoding key ... public key is not valid"), so a placeholder that
# reached a Mac's nix.conf would break its next switch outright.
{
  name = "ayush5harma-fleet";
  url = "https://ayush5harma-fleet.cachix.org";
  publicKey = "ayush5harma-fleet.cachix.org-1:fnTqimtav754t9Mn7i74gegODNp+KDhIk8Ja87W7Yc0=";

  # Store path names (after the hash) that never go to a PUBLIC cache, as
  # POSIX extended regexes. The Android SDK is 7.9 of the 8.0 GB a first
  # switch builds locally (measured 2026-12-05) and its licence forbids
  # redistribution, which is also why cache.nixos.org has none of it;
  # determinate-nixd is proprietary and comes from Determinate's own cache.
  # A path whose closure holds one of these is not pushed either: a Cachix
  # push always carries the whole closure.
  pushExclude = [ "^android-sdk-" "^androidsdk" "^androidenv-" "^determinate-nixd" ];

  # What names a person or a Mac, so a path containing it stays local: the
  # registry's host names, users (bare, as home-manager names its files
  # `hm_Users<user>...` without the slash, and as their home folder, kept
  # when the bare name is too short to stand alone), accounts and their local
  # parts, and the owner file's work account, label prefix and git email.
  # scripts/cache-push.sh matches them in any letter case. A switch built on
  # this Mac embeds its home folder and accounts in launchd plists, scripts
  # and config files; none of that belongs in a public cache. Words under
  # four characters are dropped, as scripts/lib/public-tree-words.nix does.
  #
  # A stand-in names no one: an address at a reserved documentation domain
  # (RFC 2606/6761: example.com/.net/.org, *.example, *.test, *.invalid), its
  # local part, a label prefix under one, and a host whose accounts are all
  # stand-ins (the published example host). Their words are common ones
  # ("work", "example") that kept terraform's binary out of the published
  # tree's own CI push (2026-12-05; test/cache/words.sh).
  #
  # The list itself is scripts/lib/public-tree-words-for.nix, the one
  # definition the public-tree check reads too (2026-12-13: this file kept a
  # copy, and the copy drifted). skipStandins is this file's reading of it.
  privateWords = { hosts, owner }:
    import ../../scripts/lib/public-tree-words-for.nix { inherit hosts owner; skipStandins = true; };
}
