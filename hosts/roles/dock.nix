# The Dock tiles of the maintainer's Macs, imported by both shipped roles
# (personal.nix, work.nix) and not a role itself. It replaces whatever is
# pinned, so it is no part of what a feature toggle gives anyone else.
{ config, lib, paths, userHome, ... }:
lib.mkIf (config.sc.features.macosDefaults && config.sc.features.macosDock) {
  system.defaults.dock = {
    # The Downloads stack, declared: the DRIVE folder every download ends up in
    # (downloads-sweep), addressed by path — the stock tile is an alias to the
    # original ~/Downloads inode and showed a "?" folder from the day that
    # directory was replaced (2026-09-05). Sort/display/fan-out are stock.
    persistent-others = [
      { folder = { path = paths.driveDownloads; arrangement = "date-added"; displayas = "stack"; showas = "fan"; }; }
    ];
    # The pinned apps, declared (2026-09-07), in this order on both Macs; a
    # host appends its own with lib.mkAfter. Finder is the Dock's own first
    # tile and is not listed. Third-party tiles name manifest-installed apps,
    # so a fresh Mac shows a "?" for each until install-apps has run and the
    # Dock next restarts.
    persistent-apps = [
      "/System/Applications/System Settings.app"   # beside Finder, both hosts (2026-09-10)
      # The REAL bundle, not /Applications/Safari.app: that path is a symlink
      # into the App cryptex (Safari ships there since macOS 13) and the Dock
      # badges a symlink tile with the alias arrow (the personal Mac, 2026-09-07).
      "/System/Cryptexes/App/System/Applications/Safari.app"
    ] ++ map (a: "${userHome}/Applications/${a.name}.app") config.sc.safariWebApps ++ [
      "/System/Applications/Siri AI.app"
      "/Applications/Gemini.app"
      "/System/Applications/Notes.app"
      "/System/Applications/Mail.app"
      "/System/Applications/Phone.app"
      "/System/Applications/Messages.app"
      "/System/Applications/FaceTime.app"
      "/Applications/Xcode.app"
      "/Applications/Reveal.app"
      "/System/Applications/Utilities/Terminal.app"
      "/Applications/TablePro.app"
      "/System/Applications/iPhone Mirroring.app"
    ];
  };
}
