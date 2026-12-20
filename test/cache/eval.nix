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
  # mkForce: since 2026-12-13 the option's default is empty and a shipped host
  # names the cache in its own folder, so a plain definition here would be
  # merged with the host's instead of replacing it.
  placeholder = with' ({ lib, ... }: {
    sc.cache.substituters = lib.mkForce [ { inherit (fleet) url; publicKey = "ayush5harma-fleet.cachix.org-1:PLACEHOLDER"; } ];
    sc.cache.push.enable = false;
  });
  # A host that names the fleet's cache, as the starter's comment says to
  # (hosts/example/default.nix): the state the owner's hosts are in and the
  # example host is not. mkForce for the same reason as above.
  optedInCfg = with' ({ lib, ... }: { sc.cache.substituters = lib.mkForce [ { inherit (fleet) url publicKey; } ]; });
  filled = with' ({ lib, ... }: { sc.cache.substituters = lib.mkForce [ { url = "https://ayush5harma-fleet.cachix.org"; publicKey = fake; } ]; });
  bad = with' ({ lib, ... }: { sc.cache.substituters = lib.mkForce [ { url = "https://example.invalid"; publicKey = "nope"; } ]; });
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
  # The option's own default, read from its declaration, not from any host:
  # a host that opts in (the owner's two do) cannot hide a non-empty default.
  defaultSubstituters = base.options.sc.cache.substituters.default;
  optedIn = {
    active = map (s: s.url) optedInCfg.config.sc.cache.active;
    hasFleetSubst = hasSubst optedInCfg fleet.url fleet.publicKey;
    customHasSubst = builtins.match ".*extra-substituters = [^\n]*${lit fleet.url}.*" (custom optedInCfg) != null;
  };
  placeholder = {
    active = builtins.length placeholder.config.sc.cache.active;
    customHasSubst = builtins.match ".*extra-substituters = [^\n]*${lit fleet.url}.*" (custom placeholder) != null;
    customHasKey = builtins.match ".*PLACEHOLDER.*" (custom placeholder) != null;
    pushEnv = (etc placeholder) ? "system-config/cache-push.env";
  };
  filled = {
    hasSubst = hasSubst filled "https://ayush5harma-fleet.cachix.org" fake;
    keepsTrustedUsers = builtins.match ".*trusted-users = root.*" (custom filled) != null;
  };
  # The primary user is a trusted user of the daemon only where the toggle
  # says so, and the settings its nix.conf used to carry are the daemon's.
  trust = let
    line = c: builtins.head (builtins.filter (l: builtins.isString l && builtins.match "trusted-users = .*" l != null) (builtins.split "\n" (custom c)));
    off = with' ({ lib, ... }: { sc.features.nixTrustedUser = lib.mkForce false; sc.features.devenvCache = lib.mkForce false; });
    on = with' ({ lib, ... }: { sc.features.nixTrustedUser = lib.mkForce true; sc.features.devenvCache = lib.mkForce true; });
    none = with' ({ lib, ... }: { sc = { cache.substituters = lib.mkForce [ ]; cache.community = lib.mkForce [ ]; features.devenvCache = lib.mkForce false; }; });
    has = re: c: builtins.match ".*${re}.*" (custom c) != null;
    userConf = c: c.config.home-manager.users.${user}.home.file.".config/nix/nix.conf".text;
  in {
    offLine = line off == "trusted-users = root";
    onLine = line on == "trusted-users = root ${user}";
    offCommunity = has "extra-substituters = [^\n]*https://nix-community\\.cachix\\.org" off;
    offCommunityKey = has "extra-trusted-public-keys = [^\n]*nix-community\\.cachix\\.org-1:" off;
    offDevenv = has "devenv\\.cachix\\.org" off;
    onDevenv = has "extra-substituters = [^\n]*https://devenv\\.cachix\\.org" on && has "extra-trusted-public-keys = [^\n]*devenv\\.cachix\\.org-1:" on;
    daemonHasFallback = has "fallback = true" off && has "download-buffer-size = 268435456" off && has "always-allow-substitutes = false" off;
    userConfHasNoSetting = builtins.filter (l: builtins.isString l && builtins.match "[[:space:]]*[a-z][a-z-]* = .*" l != null) (builtins.split "\n" (userConf off)) == [ ];
    noneHasSubst = has "extra-substituters" none;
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
