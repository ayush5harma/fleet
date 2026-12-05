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
  # sc.features.claudeCode = true;     # Claude Code, set up
  # sc.features.macosDefaults = true;  # macOS preferences as code
  # sc.apps.skip = [ "Zoom" ];         # an app of app-sources.json not taken
  # system.defaults.dock.autohide = true;
}
