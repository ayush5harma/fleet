# User-level Nix client config.
#
# Determinate owns /etc/nix/nix.conf and /etc/nix/nix.custom.conf and rewrites
# them on `determinate-nixd upgrade` — never edit those. User overrides go
# here; daemon-side settings live in `determinateNix.customSettings`
# (hosts/common/default.nix) — see the "two nix.conf files" convention in
# CLAUDE.md. Documented in:
# the employer's wiki, ENG space, page 6163595731.
{ lib, osConfig, ... }:
let
  # devenv.cachix.org, only with sc.features.devenvCache (review round 2, L5). No flake in
  # this repo uses it, but the work Mac's own repos do: mobile takes
  # cachix/devenv-nixpkgs as its nixpkgs and has no nixConfig, so this global
  # setting is its only route to the cache, and two of the work repositories
  # declare it only as a flake nixConfig, which a fresh Mac's
  # non-interactive `use flake` ignores. A Mac without
  # sc.features.devenvCache (the work role's module turns it on) keeps the
  # #207 saving: one narinfo round fewer for every path no cache has.
  devenv = osConfig.sc.features.devenvCache;
  substituters = lib.optional devenv "https://devenv.cachix.org"
    ++ [ "https://nix-community.cachix.org" ];
  publicKeys = lib.optional devenv "devenv.cachix.org-1:w1cLUi8dv3hnoSPGAuibQv+f9TZLr6cv/Hm9XgU50cw="
    ++ [ "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs=" ];
in
{
  home.file.".config/nix/nix.conf".text = ''
    # NOTE: keep-outputs / keep-derivations are NOT here. They are GC-time
    # settings the DAEMON applies, and the scheduled sweep runs as root
    # (hosts/common/nix-gc.nix), which never reads this file — they live in
    # `determinateNix.customSettings` (hosts/common/default.nix) instead.

    # 256 MiB download buffer saturates gigabit on large nars (Ruby, MySQL).
    download-buffer-size = 268435456

    # NOTE: do NOT set `narinfo-cache-negative-ttl = 0` (the Confluence guide's
    # original recommendation). This flake has many overlays / vendored sources
    # that no public substituter caches, and TTL=0 forces an HTTP HEAD against
    # every configured substituter for every uncached path on every eval —
    # measured 1m45s cold eval vs 7s with the default 3600s TTL. The default
    # is fine here.

    # More parallel substituter connections.
    http-connections = 50

    # Fail fast on dead substituters instead of hanging.
    connect-timeout = 5
    stalled-download-timeout = 30

    # If a substituter advertises a path but the download fails, build it
    # locally instead of aborting the whole rebuild. With connect-timeout=5 a
    # dead cache fails fast; fallback turns that failure into a local build
    # rather than a failed nix-switch you have to re-run. Never slower on the
    # happy path (only consulted after substitution already failed).
    fallback = true

    # Extra binary caches (additive — Determinate's defaults stay intact).
    # nix-community serves unfree terraform and vault's 662 MB go-modules;
    # devenv only with sc.features.devenvCache (see the let above). Each substituter is one
    # more narinfo round for every path no cache has.
    extra-substituters = ${lib.concatStringsSep " " substituters}
    extra-trusted-public-keys = ${lib.concatStringsSep " " publicKeys}

    # Upstream's default (#207): Determinate turns it on for FlakeHub Cache,
    # which this fleet does not substitute from, so allowSubstitutes = false
    # derivations only cost lookups that all miss. Narinfo lookups for a new
    # rev's ~17 missing paths: 5.85 s -> 3.52 s (this) -> 2.41 s (+ devenv gone,
    # personal role).
    always-allow-substitutes = false
  '';
}
