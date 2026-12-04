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
      # A generation records THIS repository's revision, not fleet's.
      rev = self.rev or self.dirtyRev or "dirty";
      shortRev = self.shortRev or "dirty";
    }) darwinConfigurations;
  };
}
