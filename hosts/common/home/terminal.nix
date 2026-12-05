# Terminal.app is the terminal (replaces Ghostty, 2026-12-01): macOS ships it,
# so there is no app to install, update or remove. What the flake owns is one
# profile, "Warp Dark", made the default and startup profile on both hosts.
#
# The profile's colours and font are NSKeyedArchiver data, so they are built
# here, at build time, from scripts/terminal-profile.py (the palette, its
# source commit and why the profile costs no performance are in that file)
# instead of pasted as blobs. scripts/terminal-defaults.sh applies it through
# `defaults`, which is safe while Terminal is running (the owner runs the
# switch from it): see that script for what it keeps and verifies. The tmux
# keys that go with it are hosts/common/home/tmux-keys.conf, appended to
# tmux.conf in shell.nix; the cheat sheet is the header of tmux-keys.conf.
{ lib, pkgs, osConfig, scriptsDir, ... }:
let
  profileName = "Warp Dark";
  profile = pkgs.runCommand "terminal-warp-dark.plist" { nativeBuildInputs = [ pkgs.python3 ]; } ''
    python3 -I ${../../../scripts/terminal-profile.py} --name ${lib.escapeShellArg profileName} > $out
  '';
in {
  # sc.features.terminalProfile (hosts/common/sc.nix).
  config = lib.mkIf osConfig.sc.features.terminalProfile {
  # A failure here must never abort a switch: report it, the next switch retries.
  home.activation.terminalProfile = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    $DRY_RUN_CMD /bin/bash ${scriptsDir}/terminal-defaults.sh ${profile} ${lib.escapeShellArg profileName} \
      || echo "terminal: the Warp Dark profile was not applied (scripts/terminal-defaults.sh)" >&2
  '';
};
}
