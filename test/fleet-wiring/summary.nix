let
  flake = builtins.getFlake "git+file://@REPO@";
  # The hosts are the registry's, picked by role: this file names none.
  registry = import "${flake}/hosts/registry.nix";
  # A role no host carries gives null (the public tree's stand-in registry
  # has no work Mac); run-all.sh skips that half and says so.
  ofRole = role: let hs = builtins.filter (n: registry.${n}.role == role) (builtins.attrNames registry);
    in if hs == [ ] then null else builtins.head hs;
  half = role: let h = ofRole role; in if h == null then null else { on = summary h true; off = summary h false; };
  summary = host: on: let
    cfg = flake.darwinConfigurations.${host}.extendModules {
      modules = [ ({ lib, ... }: { sc.fleet.enable = lib.mkForce on; }) ];
    };
    hm = cfg.config.home-manager.users.${registry.${host}.user};
    files = hm.home.file;
    has = n: builtins.hasAttr n files;
    agents = hm.launchd.agents;
    prog = n: if builtins.hasAttr n agents then agents.${n}.config.ProgramArguments else null;
    al = hm.programs.zsh.shellAliases;
    alias = n: al.${n} or null;
    plain = builtins.unsafeDiscardStringContext;
    act = n: if builtins.hasAttr n hm.home.activation then hm.home.activation.${n}.data else null;
    contains = needle: hay: hay != null && builtins.match (".*" + needle + ".*") (builtins.replaceStrings [ "\n" ] [ " " ] hay) != null;
  in {
    home = hm.home.homeDirectory;
    inherit (registry.${host}) user role;
    name = host;
    aliases = {
      claude = alias "claude"; claude-personal = alias "claude-personal";
      claude-extended = alias "claude-extended"; claude-remote = alias "claude-remote";
      mcp-refresh = alias "mcp-refresh";
      agy = builtins.filter (n: builtins.match "agy-.*" n != null) (builtins.attrNames al);
      agy-secondary = alias "agy-secondary";
    };
    scripts = builtins.filter has [ ".local/bin/fleet" ".local/bin/fleet-hook" ".local/bin/fleet-session-end" ".local/bin/mcp-secret-launcher" ".local/bin/agy-profile" ];
    fleetWrapper = if has ".local/bin/fleet" then toString files.".local/bin/fleet".source else null;
    # The same expression the modules use, from the same evaluation: the test
    # builds this derivation, so no edit to the tree can fall between the two.
    fleetBin = let b = import "${flake}/hosts/common/home/fleet-bin.nix" {
      inherit (cfg) pkgs; scriptsDir = "${flake}/scripts"; }; in { drv = b.drvPath; out = "${b}/bin/fleet"; };
    rendered = builtins.filter has (map (n: ".config/system-config/fleet/" + n) [ "accounts.json" "policy.json" "roles.json" "ranking.seed.json" "mcp-registry.json" "upkeep.json" ]);
    agents = builtins.filter (n: builtins.match "fleet-.*" n != null) (builtins.attrNames agents);
    agentArgs = { quota = prog "fleet-quota"; spare = prog "fleet-spare"; inventory = prog "fleet-inventory"; rank = prog "fleet-rank"; hive = prog "claude-hive"; };
    agentPath = if on then agents.fleet-spare.config.EnvironmentVariables.PATH else null;
    agentSched = if on then { quota = { start = agents.fleet-quota.config.StartInterval; run = agents.fleet-quota.config.RunAtLoad; throttle = agents.fleet-quota.config.ThrottleInterval; }; spare = { start = agents.fleet-spare.config.StartInterval; run = agents.fleet-spare.config.RunAtLoad or false; }; } else null;
    driveJobs = hm.sc.driveJobs;
    activation = {
      fleetInventory = act "fleetInventory" != null;
      codexAgents = act "codexAgents" != null;
      settingsFleetArg = contains "--argjson fleet true" (act "claudeSettingsBase");
      settingsFleetOff = contains "--argjson fleet false" (act "claudeSettingsBase");
      settingsSessionEnd = contains "local/bin/fleet-session-end" (act "claudeSettingsBase");
      settingsBrainFleet = contains "MODEL_BRAIN_FLEET=" (act "claudeSettingsBase");
      agyProfiles = act "agyProfiles" != null;
    };
    codexAgentFiles = builtins.filter has [ ".codex/agents/fleet-explorer.toml" ".codex/agents/fleet-implementer.toml" ".codex/agents/fleet-reviewer.toml" ];
    agyRule = has ".gemini/config/rules/fleet-ledger.md";
    agyAccounts = map (a: a.name) cfg.config.sc.agy.accounts;
    rootActivation = contains "MODEL_BRAIN_FLEET=" cfg.config.system.activationScripts.postActivation.text;
    # The switch tells the generator which Mac and which role it renders for.
    activationNamesRole = contains "generate-mcp-config.sh \"${host}\" \"${registry.${host}.role}\" \"${plain "${cfg.config.sc.mcp.registryFile}"}\"" cfg.config.system.activationScripts.postActivation.text;
    # The host's folded MCP registry (sc.mcp), and the copy of it home-manager
    # links for a generator run that is handed no registry.
    # `plain`: a store path as text. These are compared and matched, never built.
    registryFile = plain "${cfg.config.sc.mcp.registryFile}";
    homeRegistry = plain "${hm.home.file.".config/system-config/mcp-registry.json".source}";
    pathsEnv = builtins.match ".*(SC_FLEET='[01]').*" (builtins.replaceStrings [ "\n" ] [ " " ] cfg.config.environment.etc."system-config/paths.env".text);
  };
in builtins.toJSON {
  personal = half "personal";
  work = half "work";
}
