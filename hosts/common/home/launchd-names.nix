# Every launchd agent under its own name in System Settings > General > Login
# Items & Extensions (../launchd-names.nix says why they were all "sh").
#
# home-manager rewrites an agent's ProgramArguments itself and offers no launcher
# outside the Nix store (its `waitForNixStore = false` puts one in the store,
# which gives up the wait). So the agents stay declared as they are, and
# helpers/launchd-render.py rewrites the plists home-manager rendered, inside
# the generation, before anything reads them: home-manager's own step still
# installs, reloads and removes them. It covers every enabled agent, a host's
# own included, and stops the build if home-manager's layout changes
# (checks.launchd-names builds it).
#
# The name is the agent's attribute name (home-manager's `launcher.name` where
# one is set). An agent with `waitForNixStore = false` already has a name of its
# own and is left alone.
{ config, lib, pkgs, scriptsDir, ... }:
let
  dir = "${config.home.homeDirectory}/Library/Application Support/system-config/launchd-jobs";
  jobName = import ../../../helpers/launchd-job-name.nix lib;
  nameOf = n: a: jobName (if (a.launcher.name or null) != null then a.launcher.name else n);
  # plist file name -> launcher name, or null to leave the plist as rendered.
  jobs = lib.mapAttrs' (n: a: lib.nameValuePair "${a.config.Label}.plist" (if a.waitForNixStore or true then nameOf n a else null))
    (lib.filterAttrs (_: a: a.enable) config.launchd.agents);
  names = lib.filter (j: j != null) (lib.attrValues jobs);
  launchers = mode: args: "bash ${scriptsDir}/launchd-launchers.sh ${mode} --dir ${lib.escapeShellArg dir} ${args} ${lib.escapeShellArgs names}";
in {
  config = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
    # mkAfter: home-manager links $out/LaunchAgents at the default order.
    home.extraBuilderCommands = lib.mkAfter ''
      ${pkgs.python3}/bin/python3 -I ${../../../helpers/launchd-render.py} "$out/LaunchAgents" \
        ${pkgs.writeText "launchd-jobs.json" (builtins.toJSON jobs)} ${lib.escapeShellArg dir}
    '';

    home.activation = {
      # Before home-manager loads the agents. Not an act_run step: going on
      # without the launchers would load jobs whose program is not there, so a
      # failure stops here, with the old jobs still loaded (as a failure in
      # setupLaunchAgents itself stops the switch).
      launchdLaunchers = lib.hm.dag.entryBetween [ "setupLaunchAgents" ] [ "writeBoundary" ] ''
        run ${launchers "install" "--launcher ${../../../helpers/launchd-job.sh}"}
      '';
      # Only once the agents this generation dropped are unloaded. home-manager
      # leaves a dropped agent's plist, still loaded, when it was changed by
      # hand: a job file still installed keeps the launcher it names.
      launchdLaunchersPrune = lib.hm.dag.entryAfter [ "setupLaunchAgents" ] ''
        run ${launchers "prune" "--plists ${lib.escapeShellArg "${config.home.homeDirectory}/Library/LaunchAgents"}"} || echo "warning: an unused launcher in ${dir} could not be removed" >&2
      '';
    };
  };
}
