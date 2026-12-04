# One Mac's own system settings: the public example host.
#
# The published tree carries this folder as hosts/example/. Rename it to your
# Mac's hostname (the key in hosts/registry.nix), or delete it: a host with no
# folder of its own gets hosts/common/ and its role's defaults, nothing more.
# Keep a folder only for what is true of this one Mac.
#
# Everything a role turns on (hosts/roles/<role>.nix) is a default, so a value
# set here wins. The toggles and their meaning are hosts/common/sc.nix.
_: {
  imports = [ ../common/default.nix ];

  # Examples of per-Mac overrides; uncomment what applies.
  #
  # sc.features.tailscale = false;     # this Mac stays off the tailnet
  # sc.features.remoteShell = false;   # no Remote Login on this one
  # system.defaults.dock.autohide = true;
}
