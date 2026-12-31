# Every root daemon under its own name in System Settings > General > Login
# Items & Extensions. macOS names a row after the basename of the job's
# program, and nix-darwin starts every `command` or `script` daemon as
# /bin/sh, so they were all "sh" (measured 2026-12-31). Each now starts
# through a copy of helpers/launchd-job.sh named after it, which keeps the
# wait for the Nix store; home/launchd-names.nix does the same for agents.
#
# It reaches every daemon declared that way, nix-darwin's activate-system and
# tailscaled included, and leaves one that names its own ProgramArguments (the
# sysctl daemon, listed as "sysctl"). No toggle: it changes what a job is
# called, never what it runs. A module that declares a daemon imports this.
{ config, lib, scriptsDir, ... }:
let
  # root's, outside the store: it has to exist before the store is mounted.
  dir = "/Library/Application Support/system-config/launchd-jobs";
  jobName = import ../../helpers/launchd-job-name.nix lib;
  names = map jobName (lib.attrNames (lib.filterAttrs (_: d: d.command != "") config.launchd.daemons));
  launchers = mode: args: "/bin/bash ${scriptsDir}/launchd-launchers.sh ${mode} --dir ${lib.escapeShellArg dir} ${args} ${lib.escapeShellArgs names}";
in {
  options.launchd.daemons = lib.mkOption {
    type = lib.types.attrsOf (lib.types.submodule ({ name, config, ... }: {
      # 90: over nix-darwin's own /bin/sh line, under a host's mkForce. The
      # command is one argument where it is a plain path, as it was to the
      # shell; a command line with arguments keeps a shell to read it.
      config.serviceConfig.ProgramArguments = lib.mkIf (config.command != "") (lib.mkOverride 90 (
        [ "${dir}/${jobName name}" ]
        ++ (if builtins.match "/[A-Za-z0-9._+/-]+" "${config.command}" != null
            then [ "${config.command}" ]
            else [ "/bin/sh" "-c" "exec ${config.command}" ])
      ));
    }));
  };

  config.system.activationScripts = {
    # preActivation: launchd loads the daemons later in the switch, and this is
    # where a switch may still stop with nothing changed. Under set -e a
    # failure does, rather than load a job whose program is not there.
    preActivation.text = ''
      ${launchers "install" "--launcher ${../../helpers/launchd-job.sh} --owner root:wheel"}
    '';
    # After nix-darwin has unloaded the daemons this generation dropped.
    # A job file still in /Library/LaunchDaemons keeps the launcher it names.
    launchd.text = lib.mkAfter ''
      ${launchers "prune" "--plists /Library/LaunchDaemons"} || echo "warning: an unused launcher in ${dir} could not be removed" >&2
    '';
  };
}
