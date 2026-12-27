# Evaluated by sshd-networks.sh: for one declared host with the phone route on,
# the sshd drop-in, the paths.env lines, and what is refused, for each way
# sc.remoteShell.networks and .allowFrom can be set. Evaluation only: nothing
# is built or switched. FLAKE (a flake reference) and HOST come from the
# environment.
let
  flake = builtins.getFlake (builtins.getEnv "FLAKE");
  base = flake.darwinConfigurations.${builtins.getEnv "HOST"};
  ours = s: builtins.match "sc\\.remoteShell.*" s != null;
  variant = { features ? { }, remoteShell ? { } }: let
    cfg = (base.extendModules {
      modules = [ ({ lib, ... }: {
        sc.features = lib.mapAttrs (_: lib.mkForce) ({ remoteShell = true; tailscale = true; } // features);
        sc.remoteShell = lib.mapAttrs (_: lib.mkForce) remoteShell;
      }) ];
    }).config;
  in {
    sshd = cfg.environment.etc."ssh/sshd_config.d/100-system-config.conf".text or null;
    paths = cfg.environment.etc."system-config/paths.env".text;
    inherit (cfg.sc.remoteShell) networks;
    refused = map (a: a.message) (builtins.filter (a: !a.assertion && ours a.message) cfg.assertions);
    warnings = builtins.filter ours cfg.warnings;
  };
in {
  withTailscale = variant { };
  tailscale = variant { remoteShell.networks = [ "tailscale" ]; };
  withoutTailscale = variant { features.tailscale = false; };
  emptied = variant { remoteShell.networks = [ ]; };
  both = variant { remoteShell = { networks = [ "tailscale" "netbird" ]; allowFrom = [ "192.0.2.0/24" "2001:db8::/32" ]; }; };
  netbird = variant { features.tailscale = false; remoteShell.networks = [ "netbird" ]; };
  rangesOnly = variant { remoteShell = { networks = [ ]; allowFrom = [ "192.0.2.0/24" ]; }; };
  routeOff = variant { features.remoteShell = false; };
  goodRanges = variant { remoteShell.allowFrom = [
    "0.0.0.0/0" "10.0.0.0/8" "192.0.2.128/25" "203.0.113.7/32" "::/0" "::1/128"
    "fd00::/8" "fe80::/10" "2001:db8:0:0:0:0:0:0/32" "2001:DB8::/32"
  ]; };
  badNetwork = variant { remoteShell.networks = [ "wireguard" ]; };
  badRanges = variant { remoteShell.allowFrom = [
    "192.0.2.1/24" "192.0.2.0" "10.0.0.0/33" "1.2.3/8" "01.2.3.0/24" "256.0.0.0/8"
    "fd00::1/48" "gg::/32" "1::2::/64" "2001:db8::/129" "home.example/24" "192.0.2.0/24 10.0.0.0/8"
  ]; };
}
