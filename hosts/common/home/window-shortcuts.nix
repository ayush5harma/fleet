# Window tiling on any keyboard (2026-09-26). macOS binds its tiling actions
# to Globe (fn) combinations, and an external keyboard without a Globe key
# cannot type them. Every tiling action is also a Window menu item, and the
# global NSUserKeyEquivalents dict binds a menu item BY PATH (ESC-separated,
# leading ESC) in every app, so Control-Option shortcuts reach them without a
# helper or a remapped key. Measured on the personal Mac with TextEdit: each binding
# below produced its tile (left half 0,31 1281x1410; top-left quarter
# 1281x706; Fill 2560x1410; Return to Previous Size restored).
#
# Written with `defaults write -dict-add` from activation, not system.defaults:
# nix-darwin serialises CustomUserPreferences as XML plist, and XML 1.0 cannot
# carry the ESC character the menu path needs. -dict-add also keeps any
# per-menu shortcut the owner adds in System Settings. Apps read the dict at
# launch, so an app already open picks a change up after a relaunch.
#
#   ^~ arrows        halves          ^~ U I J K     quarters
#   ^~ Return        Fill            ^~ C           Center
#   ^~ Delete        previous size   ^~$ arrows     arrange two windows
{ lib, osConfig, ... }: {
  # sc.features.windowShortcuts (hosts/common/sc.nix).
  config = lib.mkIf osConfig.sc.features.windowShortcuts {
  home.activation.windowTilingShortcuts = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    E=$'\033'; W="''${E}Window''${E}"; M="''${W}Move & Resize''${E}"
    $DRY_RUN_CMD /usr/bin/defaults write -g NSUserKeyEquivalents -dict-add \
      "''${M}Left" $'^~\uf702' "''${M}Right" $'^~\uf703' \
      "''${M}Top" $'^~\uf700' "''${M}Bottom" $'^~\uf701' \
      "''${M}Top Left" '^~u' "''${M}Top Right" '^~i' \
      "''${M}Bottom Left" '^~j' "''${M}Bottom Right" '^~k' \
      "''${W}Fill" $'^~\u21a9' "''${W}Center" '^~c' \
      "''${M}Return to Previous Size" $'^~\u232b' \
      "''${M}Left & Right" $'^~$\uf702' "''${M}Right & Left" $'^~$\uf703' \
      "''${M}Top & Bottom" $'^~$\uf700' "''${M}Bottom & Top" $'^~$\uf701' \
      || echo "window-shortcuts: could not write NSUserKeyEquivalents" >&2
  '';
};
}
