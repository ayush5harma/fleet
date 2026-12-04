# agy's standing instructions: the rules every agent CLI shares (the Safari
# block and the keep-a-plan block), rendered by agent-rules/default.nix from the same source as
# Claude Code's and Codex's copies. ~/.gemini/config/ is agy's global
# customization root and rules/ under it is where a global rule lives (agy
# 1.2.7's bundled customization docs and binary strings, read 2026-09-26);
# the file is a store link, like ~/.codex/AGENTS.md, since nothing else writes
# that directory. The other files under ~/.gemini/config are merged by their
# own scripts (mcp_config.json, skills.json, hooks.json) and are not touched.
#
# It also prepares the folder of every agy account that is not the real home
# (sc.agy.accounts, scripts/agy-profile.sh; while sc.fleet.enable is on): the link set that shares this
# module's files, and the rest of the flake's, with each profile. Linking is
# idempotent and local, so a switch repeats it; the bound only guards a folder
# on a wedged mount, and nothing here fails the switch.
{ lib, osConfig, pkgs, scriptsDir, userHome, ... }: let
  agentRules = import ../../../agent-rules { inherit pkgs scriptsDir; };
  profiles = lib.filter (a: a.home != null) osConfig.sc.agy.accounts;
in {
  home.file = lib.mkIf osConfig.sc.features.antigravityCli ({
    ".gemini/config/rules/safari-background.md" = { source = "${agentRules}/agy/safari-background.md"; force = true; };
    # Keep task.md current: agy-statusline and agent-board draw the bar from it.
    ".gemini/config/rules/agent-progress.md" = { source = "${agentRules}/agy/agent-progress.md"; force = true; };
    ".gemini/config/rules/agent-delegation.md" = { source = "${agentRules}/agy/agent-delegation.md"; force = true; };
    ".gemini/config/rules/artifact-publication.md" = { source = "${agentRules}/agy/artifact-publication.md"; force = true; };
  } // lib.optionalAttrs osConfig.sc.fleet.enable {
    # `fleet up`, `fleet find`, `fleet memory`: what the ledger gives a session
    # of any tool. Claude's and Codex's copies come with the rest of their
    # rendered rules; agy links each rule by name.
    ".gemini/config/rules/fleet-ledger.md" = { source = "${agentRules}/agy/fleet-ledger.md"; force = true; };
  });

  # After linkGeneration: the profiles link the files home.file just wrote.
  home.activation.agyProfiles = lib.mkIf (osConfig.sc.fleet.enable && osConfig.sc.features.antigravityCli && profiles != [ ])
    (lib.hm.dag.entryAfter [ "linkGeneration" ] ''
      . ${scriptsDir}/lib/proc.sh
      _agy_out="$(mktemp)"
      ${lib.concatMapStrings (a: ''
        if ! $DRY_RUN_CMD bounded_capture 30 1 "$_agy_out" env AGY_PROFILE_REAL_HOME=${lib.escapeShellArg userHome} ${pkgs.bash}/bin/bash ${scriptsDir}/agy-profile.sh init ${lib.escapeShellArg a.name} --home ${lib.escapeShellArg a.home} --quiet; then
          echo "agy-profile: init ${a.name} failed or timed out; run: agy-profile doctor ${a.name}" >&2
        fi
        cat "$_agy_out" >&2
      '') profiles}
      rm -f "$_agy_out"
      unset _agy_out
    '');
}
