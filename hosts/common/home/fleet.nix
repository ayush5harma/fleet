{ lib, osConfig, pkgs, scriptsDir, userHome, ... }: let
  # What `fleet` reads at run time: the
  # flake declares the accounts, the policy numbers and the role table, and
  # this module renders them where scripts/lib/fleetlib/common.py looks
  # (~/.config/system-config/fleet/). One writer, so a hand edit is overwritten
  # at the next switch, which is the point of declaring it. Rendered only while
  # sc.fleet.enable is on: with it off nothing here exists, and `fleet` itself
  # is not installed (scripts.nix).
  #
  # Both Claude logins are on both Macs and both may take automatic work. Their
  # config dirs are for READING each login's files: the extended login is
  # reached by unsetting CLAUDE_CONFIG_DIR, never by setting it to ~/.claude
  # (two identities, one shared brain).
  accounts = {
    claude = [
      { name = "personal"; config_dir = "~/.claude-personal"; alias = "claude-personal"; automatic = true; }
      { name = "extended"; config_dir = "~/.claude"; alias = "claude-extended"; automatic = true; }
    ];
    # Empty on a host that does not declare agy, whatever
    # sc.agy.accounts holds: an assertion in sc.nix refuses that combination.
    agy = lib.optionals osConfig.sc.features.antigravityCli (map
      (a: {
        inherit (a) name home automatic expect;
        alias = "agy-${a.name}";
      })
      osConfig.sc.agy.accounts);
    # Codex signs in against one account per CODEX_HOME, so one entry.
    codex = lib.optionals osConfig.sc.features.codexCli [
      { name = "default"; automatic = true; }
    ];
  };

  dir = ".config/system-config/fleet";
  # A repo file rendered as is. force: the flake is the only writer.
  copy = source: { inherit source; force = true; };
  fleetBin = import ./fleet-bin.nix { inherit pkgs scriptsDir; };
in {
  imports = [ ./activation.nix ];   # sc.driveJobs, for a host that picks slices

  config = {
    home.file = lib.mkIf osConfig.sc.fleet.enable {
      "${dir}/accounts.json" = { text = builtins.toJSON accounts + "\n"; force = true; };
      "${dir}/policy.json" = copy ../../../fleet-policy.json;
      "${dir}/roles.json" = copy ../../../fleet-roles.json;
      "${dir}/ranking.seed.json" = copy ../../../fleet-ranking.seed.json;
      # The folded registry (sc.mcp), so `fleet` and `pending` see a host's own
      # servers too.
      "${dir}/mcp-registry.json" = copy osConfig.sc.mcp.registryFile;
      # The standing upkeep list `fleet spare` works through.
      "${dir}/upkeep.json" = copy ../../../fleet-upkeep.json;
    };

    # `fleet export` then `fleet doctor`, after the hive tar, from the switch's
    # drive jobs (scripts/switch-drive-jobs.sh says why: only a process forked
    # from the switch's terminal holds the grant that lists the hive).
    sc.driveJobs = lib.optional osConfig.sc.fleet.enable "--fleet-durable";

    # The model inventory, once per switch and before generate-mcp-config.sh (the
    # root half of the switch, which runs after this user half): Codex's and
    # agy's lead models are no longer declared anywhere, `model-brain` asks
    # `fleet rank show --tool <cli>`, and that reads cache/inventory.json. With
    # no inventory agy has no brain and keeps the model it holds, so the first
    # switch on a Mac that never ran the inventory writes agy's model one switch
    # late. `agy models` is the one network call, free and about three seconds;
    # the bound is a wedged one. The store-only activation PATH has neither
    # ~/.local/bin (agy, codex, claude) nor /usr/bin. Nothing here fails a switch.
    home.activation.fleetInventory = lib.mkIf osConfig.sc.fleet.enable
      (lib.hm.dag.entryAfter [ "linkGeneration" ] ''
        if [ -z "''${DRY_RUN_CMD:-}" ]; then
          . ${scriptsDir}/lib/proc.sh
          _fleet_rc=0
          run_bounded 60 env PATH="$PATH:${userHome}/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
            ${fleetBin}/bin/fleet inventory collect || _fleet_rc=$?
          if [ "$_fleet_rc" -eq 124 ]; then
            echo "fleet: inventory collect still running after 60 s -- killed; the daily agent retries" >&2
          elif [ "$_fleet_rc" -ne 0 ]; then
            echo "fleet: inventory collect exited $_fleet_rc; models are ranked from the last inventory" >&2
          fi
          unset _fleet_rc
        fi
      '');
  };
}
