# What sc.cache renders for a declared host, in each state the suite proves,
# as one JSON value test/cache/options.sh reads. Evaluated with --impure:
#   CACHE_TEST_ROOT=<checkout> CACHE_TEST_HOST=<name> nix eval --impure --json --file test/cache/eval.nix
# Values only, never a host name (the caller masks nothing).
#
# The states do not depend on what the tree happens to carry: the placeholder
# key and push off are set here by a module, so the guarantees for a cache
# not yet created hold in a tree whose key is real (and whose role turns the
# push on), and the tree's own state is reported beside them as `asIs`.
let
  root = builtins.getEnv "CACHE_TEST_ROOT";
  host = builtins.getEnv "CACHE_TEST_HOST";
  flake = builtins.getFlake ("git+file://" + root);
  fleet = import (root + "/hosts/common/fleet-cache.nix");
  registry = import (root + "/hosts/registry.nix");
  base = flake.darwinConfigurations.${host};
  with' = m: base.extendModules { modules = [ m ]; };
  keyed = builtins.match ".*:PLACEHOLDER" fleet.publicKey == null;
  fake = "ayush5harma-fleet.cachix.org-1:" + builtins.substring 0 43 "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789AbCdEfGhIjKl" + "=";
  placeholder = with' {
    sc.cache.substituters = [ { inherit (fleet) url; publicKey = "ayush5harma-fleet.cachix.org-1:PLACEHOLDER"; } ];
    sc.cache.push.enable = false;
  };
  filled = with' { sc.cache.substituters = [ { url = "https://ayush5harma-fleet.cachix.org"; publicKey = fake; } ]; };
  bad = with' { sc.cache.substituters = [ { url = "https://example.invalid"; publicKey = "nope"; } ]; };
  push = with' { sc.cache.push.enable = true; };
  noPush = with' { sc.cache.push.enable = false; };
  etc = c: c.config.environment.etc;
  custom = c: (etc c)."nix/nix.custom.conf".text or "";
  # The literal text in a regex: a key's base64 holds +, and a URL dots.
  lit = builtins.replaceStrings [ "+" "." ] [ "\\+" "\\." ];
  hasSubst = c: url: key:
    builtins.match ".*extra-substituters = ${lit url}.*" (custom c) != null
    && builtins.match ".*extra-trusted-public-keys = ${lit key}.*" (custom c) != null;
  user = base.config.system.primaryUser;
  failed = c: builtins.filter (a: !a.assertion) c.config.assertions;
  # hosts/common/fleet-cache.nix: a host whose accounts are all at reserved
  # documentation domains is a stand-in and gives no private words.
  standinAddr = a: builtins.match ".*@((.*\\.)?example\\.(com|net|org)|[^.]+\\.(example|test|invalid|localhost)|example|test|invalid|localhost)" a != null;
  h = registry.${host};
  words = builtins.filter (w: builtins.isString w && w != "")
    (builtins.split "\n" (etc push)."system-config/cache-push.words".text);
in {
  inherit keyed;
  asIs = {
    active = map (s: s.url) base.config.sc.cache.active;
    hasFleetSubst = hasSubst base fleet.url fleet.publicKey;
    customHasSubst = builtins.match ".*extra-substituters.*" (custom base) != null;
    pushEnable = base.config.sc.cache.push.enable;
  };
  placeholder = {
    active = builtins.length placeholder.config.sc.cache.active;
    customHasSubst = builtins.match ".*extra-substituters.*" (custom placeholder) != null;
    pushEnv = (etc placeholder) ? "system-config/cache-push.env";
  };
  filled = {
    hasSubst = hasSubst filled "https://ayush5harma-fleet.cachix.org" fake;
    keepsTrustedUsers = builtins.match ".*trusted-users = root.*" (custom filled) != null;
  };
  bad = map (a: builtins.substring 0 60 a.message) (failed bad);
  noPushEnv = (etc noPush) ? "system-config/cache-push.env";
  push = {
    env = (etc push)."system-config/cache-push.env".text;
    hostIsStandin = standinAddr h.claudeAccount && standinAddr h.personalAccount;
    wordsHaveHome = builtins.elem "/Users/${user}" words;
    wordsHaveAccount = builtins.elem h.claudeAccount words;
    androidInstalled = builtins.any (p: (p.name or "") == "androidsdk") base.config.environment.systemPackages;
    unredistributable = map (p: builtins.unsafeDiscardStringContext (baseNameOf p)) push.config.sc.cache.push.unredistributable;
  };
}
