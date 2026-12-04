{ config, lib, osConfig, userHome, owner, ... }:
let
  enabled = osConfig.sc.features.remoteShell;
  servicePath = lib.concatStringsSep ":" [
    "${userHome}/.local/bin"
    "/run/current-system/sw/bin"
    "/etc/profiles/per-user/${config.home.username}/bin"
    "/nix/var/nix/profiles/default/bin"
    "/usr/bin"
    "/bin"
    "/usr/sbin"
    "/sbin"
  ];
in {
  config = lib.mkIf enabled {
    # The tmux server has to start in the login session, not from ssh: a
    # process an ssh login starts cannot read the login Keychain, and every
    # pane is a child of the server, so Claude Code in a phone-created session
    # said "Not logged in" (measured 2026-10-26; scripts/tmux-gui-server.sh).
    # A gui-domain agent starts it at login and tmux.conf's `exit-empty off`
    # keeps it up with no sessions; `start-server` on a running server is a
    # no-op, so the interval only matters after a `tmux kill-server`.
    launchd.agents.tmux-server = {
      enable = true;
      config = {
        Label = "${owner.labelPrefix}.tmux-server";
        ProgramArguments = [ "/run/current-system/sw/bin/tmux" "start-server" ];
        EnvironmentVariables.PATH = servicePath;
        RunAtLoad = true;
        StartInterval = 300;
        ProcessType = "Interactive";
        StandardOutPath = "/dev/null";
        StandardErrorPath = "${userHome}/.cache/system-config/tmux-server.launchd.log";
      };
    };
  };
}
