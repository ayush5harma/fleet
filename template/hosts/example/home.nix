# One Mac's own Home Manager settings: the public example host.
#
# The companion of ./default.nix. Delete both to give the host the shared
# hosts/common/home.nix alone; keep this file for user-level settings that
# belong to this one Mac (an app's preferences, an extra package).
_: {
  imports = [ ../common/home.nix ];

  # home.packages = [ pkgs.htop ];   # with `{ pkgs, ... }:` in place of `_:`
}
