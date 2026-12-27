# Evaluated by run-all.sh: for one declared host, with a handful of
# sc.features overridden, what the home-manager module set puts in place.
# Evaluation only: nothing is built or switched. FLAKE (a flake reference),
# HOST and USER_NAME come from the environment; SETS is a JSON object of
# feature = bool.
let
  flake = builtins.getFlake (builtins.getEnv "FLAKE");
  host = builtins.getEnv "HOST";
  user = builtins.getEnv "USER_NAME";
  sets = builtins.fromJSON (builtins.getEnv "SETS");
  cfg = flake.darwinConfigurations.${host}.extendModules {
    modules = [ ({ lib, ... }: { sc.features = lib.mapAttrs (_: lib.mkForce) sets; }) ];
  };
  hm = cfg.config.home-manager.users.${user};
  theme = hm.home.file.".claude/themes/warp-dark.json" or null;
in {
  files = builtins.attrNames hm.home.file;
  packages = map (p: p.pname or p.name or "") (cfg.config.environment.systemPackages ++ hm.home.packages);
  inherit (hm.sc) driveJobs;
  # What each launchd agent runs, the home folder written as ~, and the two
  # other places sc.features.identities shows: the activation step that
  # installs the apps and the line paths.env carries for the scripts.
  agents = builtins.mapAttrs
    (_: a: map (builtins.replaceStrings [ hm.home.homeDirectory ] [ "~" ]) (a.config.ProgramArguments or [ ]))
    hm.launchd.agents;
  identityStep = hm.home.activation ? identityApps;
  # For the comparison with another commit: the steps a switch runs, and
  # paths.env with the one thing every commit changes (where its own source is
  # in the store) written the same.
  activation = builtins.attrNames hm.home.activation;
  pathsEnv = builtins.replaceStrings [ (toString flake) ] [ "SOURCE" ] cfg.config.environment.etc."system-config/paths.env".text;
  identityLine = builtins.match ".*SC_IDENTITIES_SRC='/nix/store/[^']*'.*" cfg.config.environment.etc."system-config/paths.env".text != null;
  # A derivation (an out-of-store symlink is one) or a plain store path.
  theme = if theme == null then null else {
    # Interpolated, not toString: a path literal is only copied to the store
    # (and so only exists on disk) when it is interpolated.
    source = "${theme.source}";
    drv = theme.source.drvPath or null;
  };
}
