{
  description = "My Macs, built from fleet's modules";

  # fleet pins nixpkgs, nix-darwin and home-manager in its own flake.lock;
  # `nix flake update fleet` moves all of them at once.
  inputs.fleet.url = "github:ayush5harma/fleet";

  outputs = { self, fleet, ... }: {
    # One darwinConfigurations.<name> per entry in ./registry.nix. A host's
    # overrides are ./hosts/<name>/default.nix and home.nix; a host without
    # them gets everything fleet's two shared module trees hold.
    inherit (fleet.lib.mkFleet {
      registry = import ./registry.nix;
      owner = import ./owner.nix;
      hostsDir = ./hosts;
      # ./roles/<role>.nix, when you write one, is what that role turns on
      # (it replaces fleet's module of the same name).
      rolesDir = ./roles;
      # ./app-sources.json, when you write one, adds to or changes fleet's
      # app list; ./hosts/<name>/app-sources.json is one Mac's own.
      appSources = ./app-sources.json;
      # A generation records THIS repository's revision, not fleet's.
      rev = self.rev or self.dirtyRev or "dirty";
      shortRev = self.shortRev or "dirty";
    }) darwinConfigurations;

    # fleet's commands at the revision THIS flake.lock pins:
    #   sudo nix run .#darwin-rebuild -- switch --flake .#<hostname>
    #   nix run .#init    (choose features again: fleet-init)
    inherit (fleet) apps;
  };
}
