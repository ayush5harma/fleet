# sc.cache: the binary caches this Mac substitutes from, and whether its own
# builds are pushed for the next Mac (round 3 of issue #301, contract 3).
#
# Measured 2026-12-05 against cache.nixos.org (closure walk of each host's
# system derivation, ~/.cache/system-config/oss/split/r3/cache-measure.md):
# a first switch builds about 180 derivations locally, the stand-in host and
# both real hosts alike. Most are this Mac's own generated files, which no
# cache can hold; what a shared cache CAN save is the rest: terraform's Go
# build, the overlay's own packages and nix-darwin's documentation. The
# Android SDK (7.9 GB of the 8.0 GB built) may not be redistributed and is
# never pushed (fleet-cache.nix, pushExclude).
#
# Substitution is daemon-side, so it goes into determinateNix.customSettings
# (/etc/nix/nix.custom.conf): the user's ~/.config/nix/nix.conf reaches the
# daemon only for a trusted user, and the user is not one unless
# sc.features.nixTrustedUser is on (hosts/common/default.nix says why). So
# every cache is declared here: the flake's own (sc.cache.substituters),
# third parties' (sc.cache.community) and devenv's behind its toggle. A Mac's
# first switch has no such file yet and fetches from the flake's caches as
# root instead (scripts/nix-switch.sh, "fleet cache").
#
# Pushing: with sc.cache.push.enable, every plain nix-switch hands the new
# system closure (the home-manager generation is inside it) to
# scripts/cache-push.sh, which pushes what no upstream cache has, minus the
# pushExclude names, anything that names a person or a Mac (fleet-cache.nix,
# privateWords) and anything no Mac would substitute (a trivial builder's
# output: every generated config file), to the Cachix cache with the token
# from secrets.env.age. Off by default: a push publishes, so it is a choice.
{ lib, config, pkgs, hostRegistry, owner, ... }: let
  cfg = config.sc.cache;
  fleet = import ./fleet-cache.nix;
  pending = s: lib.hasSuffix ":PLACEHOLDER" s.publicKey;
  # What a Nix public key looks like: name, colon, 32 bytes in base64.
  wellFormed = s: builtins.match "[^:[:space:]]+:[A-Za-z0-9+/]{43}=" s.publicKey != null;
  active = builtins.filter (s: !(pending s)) cfg.substituters;
  # devenv.cachix.org, only with sc.features.devenvCache (review round 2, L5).
  # No flake in this repository uses it, but the work Mac's own repositories
  # do: one takes cachix/devenv-nixpkgs as its nixpkgs and has no nixConfig, so
  # this global setting is its only route to the cache, and two declare it
  # only as a flake nixConfig, which a non-interactive `use flake` ignores. A
  # Mac without the toggle keeps the #207 saving: one narinfo round fewer for
  # every path no cache has.
  devenv = lib.optional config.sc.features.devenvCache {
    url = "https://devenv.cachix.org";
    publicKey = "devenv.cachix.org-1:w1cLUi8dv3hnoSPGAuibQv+f9TZLr6cv/Hm9XgU50cw=";
  };
  # Everything the daemon substitutes from beside cache.nixos.org, in lookup
  # order. `active` stays the flake's own caches alone: it is what the first
  # switch fetches from as root and what a push compares against.
  daemonCaches = active ++ devenv ++ cfg.community;
  # The private repository's leak-check words (public-tree.json, which the
  # export leaves out) are private words here too: what may not be named in
  # the public tree may not go to a public cache either.
  manifest = ../../public-tree.json;
  manifestWords = lib.optionals (builtins.pathExists manifest) ((lib.importJSON manifest).words or [ ]);
  words = lib.unique (fleet.privateWords { hosts = hostRegistry; inherit owner; }
    ++ manifestWords ++ cfg.push.privateWords);
  # A licence entry may be an attrset (nixpkgs lib.licenses), a list of them,
  # or a bare string from an old package; only an attrset says anything.
  redistributable = p: builtins.all (l: !(builtins.isAttrs l) || (l.redistributable or (l.free or true)))
    (lib.toList (p.meta.license or [ ]));
  installed = config.environment.systemPackages
    ++ lib.concatMap (u: u.home.packages or [ ]) (builtins.attrValues (config.home-manager.users or { }));
in {
  options.sc.cache = {
    substituters = lib.mkOption {
      type = lib.types.listOf (lib.types.submodule {
        options = {
          url = lib.mkOption { type = lib.types.str; description = "The binary cache's URL."; };
          publicKey = lib.mkOption { type = lib.types.str; description = "Its signing key's public half, `name-1:<base64>`."; };
        };
      });
      # Empty since 2026-12-13: the default was the flake author's own Cachix
      # cache, so every adopter's Nix daemon trusted its key for any store
      # path without having chosen to (review of the public tree). A host
      # opts in by naming a cache; the two shipped host folders do.
      default = [ ];
      description = ''
        Binary caches substituted from before building, after cache.nixos.org.
        None by default: each entry is a signing key this Mac's Nix daemon
        trusts for any store path, so a cache is something you choose. The
        fleet's own public Cachix cache is
        `{ inherit (import ./hosts/common/fleet-cache.nix) url publicKey; }`
        in the fleet's tree; trusting it means trusting its owner. An entry
        whose key still ends in ":PLACEHOLDER" is skipped (the cache is not
        created yet).
      '';
    };
    community = lib.mkOption {
      type = lib.types.listOf (lib.types.submodule {
        options = {
          url = lib.mkOption { type = lib.types.str; description = "The binary cache's URL."; };
          publicKey = lib.mkOption { type = lib.types.str; description = "Its signing key's public half, `name-1:<base64>`."; };
        };
      });
      default = [ {
        url = "https://nix-community.cachix.org";
        publicKey = "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs=";
      } ];
      description = ''
        Third parties' binary caches substituted from as well: this is trust
        in a third party, not in this flake. The default is nix-community's,
        which serves the unfree terraform and vault's 662 MB of Go modules.
        Each one is a key this Mac's Nix daemon trusts for any store path,
        and one more lookup for every path no cache has; `[ ]` trusts none.
      '';
    };
    active = lib.mkOption {
      type = lib.types.listOf lib.types.attrs;
      readOnly = true;
      default = active;
      description = "The substituters actually configured (placeholders dropped); what the first switch fetches from as root.";
    };
    push = {
      enable = lib.mkEnableOption "pushing this Mac's builds to a Cachix cache after every plain nix-switch";
      cache = lib.mkOption {
        type = lib.types.str;
        default = fleet.name;
        description = "The Cachix cache name pushed to.";
      };
      tokenSecret = lib.mkOption {
        type = lib.types.strMatching "[A-Z_][A-Z0-9_]*";
        default = "CACHIX_AUTH_TOKEN";
        description = "The secrets.env.age key holding the Cachix auth token.";
      };
      exclude = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = fleet.pushExclude;
        description = "Extended regexes on store path names (after the hash) never pushed, nor anything whose closure holds one.";
      };
      public = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Whether the cache pushed to is public. A public cache gets nothing
          that may not be redistributed and nothing naming a person or a
          Mac; a private one gets every path no upstream has.
        '';
      };
      unredistributable = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        readOnly = true;
        default = map (p: p.outPath) (builtins.filter (p: !(redistributable p)) installed);
        description = "Installed packages whose meta.license forbids redistribution (never pushed to a public cache), as store paths.";
      };
      privateWords = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "More words that keep a path local (an employer's name, a domain), beside those derived from the registry and the owner file.";
      };
    };
  };

  config = lib.mkMerge [
    {
      assertions = map (s: {
        assertion = pending s || wellFormed s;
        message = "sc.cache.substituters: ${s.url} has a malformed publicKey; Nix would refuse every substitution with it.";
      }) (cfg.substituters ++ cfg.community);
    }
    (lib.mkIf (daemonCaches != [ ]) {
      determinateNix.customSettings = {
        extra-substituters = map (s: s.url) daemonCaches;
        extra-trusted-public-keys = map (s: s.publicKey) daemonCaches;
      };
    })
    (lib.mkIf cfg.push.enable {
      # Read by scripts/cache-push.sh. Names and store paths, never the
      # token: that is read from secrets.env.age at push time.
      environment.etc = {
        "system-config/cache-push.env".text = ''
          # Generated by nix-darwin from sc.cache.push (hosts/common/cache.nix) -- do not edit.
          SC_CACHE_PUSH_CACHE='${cfg.push.cache}'
          SC_CACHE_PUSH_TOKEN_SECRET='${cfg.push.tokenSecret}'
          SC_CACHE_CACHIX='${pkgs.cachix}/bin/cachix'
          SC_CACHE_PUSH_EXCLUDE='${lib.concatStringsSep "|" cfg.push.exclude}'
          SC_CACHE_PUSH_WORDS='/etc/system-config/cache-push.words'
          SC_CACHE_PUSH_EXCLUDE_PATHS='/etc/system-config/cache-push.exclude-paths'
          SC_CACHE_PUSH_PUBLIC='${if cfg.push.public then "1" else "0"}'
          SC_CACHE_UPSTREAMS='${lib.concatStringsSep " " ([ "https://cache.nixos.org" ] ++ map (s: s.url) active)}'
        '';
        # Itself private by construction (it lists the words), so it is one
        # of the paths the filter keeps local.
        "system-config/cache-push.words".text = lib.concatMapStrings (w: w + "\n") words;
        "system-config/cache-push.exclude-paths".text =
          lib.concatMapStrings (p: p + "\n") cfg.push.unredistributable;
      };
    })
  ];
}
