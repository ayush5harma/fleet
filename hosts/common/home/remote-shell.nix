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
  imports = [ ./launchd-names.nix ];

  config = lib.mkIf enabled {
    # The tmux server has to start in the login session, not from ssh: a
    # process an ssh login starts cannot read the login Keychain, and every
    # pane is a child of the server, so Claude Code in a phone-created session
    # said "Not logged in" (measured 2026-10-26; scripts/tmux-gui-server.sh).
    # A gui-domain agent starts it at login and tmux.conf's `exit-empty off`
    # keeps it up with no sessions; `start-server` on a running server is a
    # no-op, so the interval only matters after a `tmux kill-server`.
    #
    # With sc.features.identities the agent runs a starter instead
    # (scripts/tmux-server-start.sh): it ends at once when a server answers,
    # and otherwise starts one inside the tmux identity app, detached into a
    # session of its own, so a reload of this agent cannot end it. Still one
    # shot: the agent never keeps the server alive and never restarts one.
    # A server that was already running when the app arrived keeps answering
    # to the tmux binary until it next starts.
    launchd.agents.tmux-server = {
      enable = true;
      config = {
        Label = "${owner.labelPrefix}.tmux-server";
        ProgramArguments =
          if osConfig.sc.features.identities then [ "${userHome}/.local/bin/tmux-server-start" ]
          else [ "/run/current-system/sw/bin/tmux" "start-server" ];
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
