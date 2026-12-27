# This Mac's system settings. `inputs` are fleet's inputs, and `inputs.self`
# is fleet: its darwinModules are what you choose from. fleet also passes
# `username`, `userHome`, `hostname`, `owner` and `paths` to every module.
#
# Everything fleet's Macs share:
{ inputs, ... }: {
  imports = [ inputs.self.darwinModules.default ];

  # sc.features.tailscale = false;   # the toggles: fleet's hosts/common/sc.nix

  # Binary caches are trust: each one's signing key is accepted by your Nix
  # daemon for ANY store path, so none is added until you name it. fleet's own
  # public cache saves a first switch most of its builds; trusting it means
  # trusting whoever pushes to it. Uncomment to opt in:
  # sc.cache.substituters = [ { inherit (import "${inputs.self}/hosts/common/fleet-cache.nix") url publicKey; } ];
}

# Or only some of it (`nix flake show github:ayush5harma/fleet` lists the slices). `sc` and
# `mcp-registry` are always needed: every other slice and fleet's roles read
# the options they declare. `default` also makes the few settings below, so a
# slice list makes them itself:
#
# { inputs, username, userHome, hostname, ... }: {
#   imports = with inputs.self.darwinModules; [ sc mcp-registry packages shell safari ];
#   system.stateVersion = 5;
#   system.primaryUser = username;
#   networking.hostName = hostname;
#   users.users.${username}.home = userHome;
#   nix.enable = false;   # fleet runs Determinate's daemon
# }
