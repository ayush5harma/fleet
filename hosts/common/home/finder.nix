# Finder view defaults the flake owns. The list view's default icon size is
# a nested View Options dict that nix-darwin's system.defaults cannot reach
# without replacing the whole dict (every column width and sort order with
# it), so scripts/finder-view-defaults.sh patches the live dicts through
# cfprefsd on every switch and relaunches Finder only when it changed
# something. Runs as the USER (home-manager activation): the preferences are
# user-owned and Finder is the user's process. Also deployed as
# `finder-view-defaults` for a re-run by hand; the script's header carries
# the measurements and the .DS_Store caveat.
{ lib, osConfig, scriptsDir, ... }: {
  # sc.features.finderDefaults (hosts/common/sc.nix).
  config = lib.mkIf osConfig.sc.features.finderDefaults {
  home = {
    file.".local/bin/finder-view-defaults" = { source = "${scriptsDir}/finder-view-defaults.sh"; executable = true; };

    # The desktop carries no widgets; the script says what it edits and why.
    activation.desktopWidgetsClear = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      $DRY_RUN_CMD /bin/bash ${scriptsDir}/desktop-widgets-clear.sh || true
    '';

    activation.finderViewDefaults = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      $DRY_RUN_CMD bash ${scriptsDir}/finder-view-defaults.sh || echo "finder-view-defaults: failed (left Finder's view defaults as they were)" >&2
      # 2026-09-23: the automatic saved-view reset spent over two minutes
      # traversing Drive during a live switch. Preserve existing folder layouts;
      # the explicit finder-view-defaults --reset-saved command remains available.
    '';
  };
};
}
