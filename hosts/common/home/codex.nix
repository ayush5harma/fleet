{ lib, osConfig, pkgs, scriptsDir, userHome, ... }: let
  agentRules = import ../../../agent-rules { inherit pkgs scriptsDir; };
  fleetOn = osConfig.sc.fleet.enable;
  fleetBin = import ./fleet-bin.nix { inherit pkgs scriptsDir; };
  codexAgents = ../../../codex-agents;
in {
  home = {
    # Gated on sc.features.codexCli (off unless a role or host turns it on). The
    # agent files are separate from config.toml, which generate-mcp-config.sh
    # owns; Home Manager can update them without racing Codex's auth state.
    file = lib.mkIf osConfig.sc.features.codexCli ({
      # codex-instructions.md plus the rules every agent CLI shares (the Safari
      # block), rendered by agent-rules/default.nix so the three cannot drift.
      ".codex/AGENTS.md" = { source = "${agentRules}/codex/AGENTS.md"; force = true; };
    } // lib.optionalAttrs (!fleetOn) {
      # With the fleet feature off the three agent files are the repo's, with
      # the model they name. With it on they are rendered by codexAgents below,
      # because a store file cannot carry a model that differs per host.
      ".codex/agents/fleet-explorer.toml".source = codexAgents + "/fleet-explorer.toml";
      ".codex/agents/fleet-implementer.toml".source = codexAgents + "/fleet-implementer.toml";
      ".codex/agents/fleet-reviewer.toml".source = codexAgents + "/fleet-reviewer.toml";
    });

    activation = {
      # The three agent files with their `model` and `model_reasoning_effort`
      # taken from the role's tier (`model-brain codex-agent`, which asks `fleet
      # rank` for the models Codex can reach), so the repo names roles and the
      # inventory names models. A role with no tier, or no answer from `fleet`,
      # leaves the file as the repo has it. Written, not linked: a regular file
      # replaces the store link an earlier generation made (home-manager removes
      # that link when its entry goes, and a rename replaces a link it did not
      # remove without writing through it). Unchanged content is not rewritten.
      # Nothing here fails the switch: home-manager runs this under `set -e`, so
      # each mkdir, mktemp, mv and chmod is tested, and a failure skips that file
      # (or, for the folder, all three) with one line on stderr.
      codexAgents = lib.mkIf (osConfig.sc.features.codexCli && fleetOn)
        (lib.hm.dag.entryAfter [ "linkGeneration" ] ''
          if [ -z "''${DRY_RUN_CMD:-}" ]; then
            _agents="${userHome}/.codex/agents"
            if ! mkdir -p "$_agents"; then
              echo "codex-agents: could not create $_agents; agent files left as they were" >&2
            else
              for _pair in explorer:explore implementer:implement reviewer:review; do
                _name="fleet-''${_pair%%:*}.toml"
                _role="''${_pair##*:}"
                if ! _tmp="$(mktemp "$_agents/.$_name.XXXXXX")"; then
                  echo "codex-agents: could not make a temporary file for $_name; left as it was" >&2
                  continue
                fi
                if env PATH="$PATH:${userHome}/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
                     MODEL_BRAIN_FLEET=${fleetBin}/bin/fleet \
                     bash ${scriptsDir}/model-brain.sh codex-agent ${codexAgents}/"$_name" "$_role" </dev/null >"$_tmp" 2>/dev/null \
                   && [ -s "$_tmp" ]; then
                  :
                else
                  # No answer: the repo's own file, so the agent exists either way.
                  cp ${codexAgents}/"$_name" "$_tmp" 2>/dev/null || true
                fi
                if [ -s "$_tmp" ]; then
                  if [ -L "$_agents/$_name" ] || ! cmp -s "$_tmp" "$_agents/$_name"; then
                    if mv -f "$_tmp" "$_agents/$_name"; then
                      chmod 644 "$_agents/$_name" || echo "codex-agents: could not set the mode of $_name" >&2
                    else
                      rm -f "$_tmp"
                      echo "codex-agents: could not write $_name; left as it was" >&2
                    fi
                  else
                    rm -f "$_tmp"
                  fi
                else
                  rm -f "$_tmp"
                  echo "codex-agents: could not render $_name; left as it was" >&2
                fi
              done
            fi
            unset _agents _pair _name _role _tmp
          fi
        '');

      # The force-linked hooks.json was replaced by another tool during
      # activation (observed 2026-09-23); one merge writer retains every
      # other owner's hooks.
      #
      # The sync no longer removes the moshi-hook entries an earlier generation
      # wrote, so retire-removed-tools.sh runs first: it used to run only from
      # tools-update, which not every switch runs (a 24-hour stamp holds it back,
      # on --no-update too), and Codex would keep calling a deleted binary until
      # then. It never
      # fails the switch. Its PATH is the activation one (store-only: jq, cmp,
      # grep, mktemp, chmod, mv and rm all resolve there; launchctl, tccutil, stat,
      # dscl and awk are called by absolute path inside the script).
      codexHooks = lib.mkIf osConfig.sc.features.codexCli (
        lib.hm.dag.entryAfter [ "linkGeneration" ] ''
          ${lib.optionalString (!osConfig.sc.features.migrations) "# sc.features.migrations is off: "}$DRY_RUN_CMD ${pkgs.bash}/bin/bash ${scriptsDir}/retire-removed-tools.sh || true
          $DRY_RUN_CMD ${pkgs.bash}/bin/bash ${scriptsDir}/codex-hooks-sync.sh || true
        ''
      );
    };
  };
}
