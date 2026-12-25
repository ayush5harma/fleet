{
  description = "My Macs, built from fleet's modules";

  # fleet pins nixpkgs, nix-darwin and home-manager in its own flake.lock;
  # `nix flake update fleet` moves all of them at once.
  inputs.fleet.url = "github:ayush5harma/fleet";
  # To move one of them on your own schedule instead, declare it here and
  # make fleet follow it; `nix flake update` (and so `nix-switch`) then moves
  # it whether or not fleet's lock has:
  #   inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
  #   inputs.fleet.inputs.nixpkgs.follows = "nixpkgs";

  outputs = { self, fleet, ... }: let
    mine = fleet.lib.mkFleet {
      registry = import ./registry.nix;
      owner = import ./owner.nix;
      # What an error message calls them (fleet's own are hosts/registry.nix
      # and hosts/owner.nix).
      registryName = "registry.nix";
      ownerName = "owner.nix";
      hostsDir = ./hosts;
      # ./roles/<role>.nix, when you write one, is what that role turns on
      # (it replaces fleet's module of the same name).
      rolesDir = ./roles;
      # ./app-sources.json, when you write one, adds to or changes fleet's
      # app list; ./hosts/<name>/app-sources.json is one Mac's own.
      appSources = ./app-sources.json;
      # ./repos.json, when you write one, is the repository list clone-repos
      # and the modules read (fleet's own until then).
      reposFile = ./repos.json;
      # A generation records THIS repository's revision, not fleet's.
      rev = self.rev or self.dirtyRev or "dirty";
      shortRev = self.shortRev or "dirty";
    };
  in {
    # One darwinConfigurations.<name> per entry in ./registry.nix. A host's
    # overrides are ./hosts/<name>/default.nix and home.nix; a host without
    # them gets everything fleet's two shared module trees hold.
    inherit (mine) darwinConfigurations;

    # fleet's commands at the revision THIS flake.lock pins:
    #   sudo nix run .#darwin-rebuild -- switch --flake .#<hostname>
    #   nix run .#init    (choose features again: fleet-init)
    # darwin-rebuild is YOURS (it names only the binary caches your hosts
    # declare, so fleet's is trusted only if one of them says so); the rest are
    # fleet's.
    apps = builtins.mapAttrs (system: ours: (fleet.apps.${system} or { }) // ours) mine.apps;
  };
}
