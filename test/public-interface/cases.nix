# Evaluated by run-all.sh: lib.mkFleet as another flake calls it, with an
# invented owner and Mac. Evaluation only. FLAKE is a flake reference, PART
# which attribute to return ("slices.home.git"), SCRATCH a folder with a hosts/ tree.
let
  flake = builtins.getFlake (builtins.getEnv "FLAKE");
  inherit (flake.inputs.nixpkgs) lib;
  scratch = /. + builtins.getEnv "SCRATCH";

  owner = {
    labelPrefix = "com.example.test";
    timeZone = "Europe/London";
    repoDir = "my-macs";
    git = { name = "Test Owner"; email = "owner@example.com"; };
  };
  mac = role: { inherit role; system = "aarch64-darwin"; user = "tester"; claudeAccount = "owner@example.com"; personalAccount = "owner@example.com"; };
  fleetWith = args: flake.lib.mkFleet ({ inherit owner; registry.testhost = mac "mac"; } // args);
  host = args: module: (fleetWith args).darwinConfigurations.testhost.extendModules { modules = [ module ]; };
  home = c: c.home-manager.users.tester;
  unmet = c: map (a: a.message) (lib.filter (a: !a.assertion) c.assertions);

  # What a switch needs of a host, short of building it: every option the
  # activation, the launchd jobs and the home files read is forced.
  forced = c: let h = home c; in builtins.deepSeq [
    c.system.activationScripts.postActivation.text c.system.activationScripts.preActivation.text
    (lib.mapAttrs (_: d: d.serviceConfig) c.launchd.daemons)
    (lib.mapAttrs (_: f: f.source.outPath or f.source) h.home.file)
    (lib.mapAttrs (_: a: a.config) h.launchd.agents)
    (lib.mapAttrs (_: a: a.data) h.home.activation)
    (lib.mapAttrs (_: e: e.text) (lib.filterAttrs (_: e: e.text != null) c.environment.etc))
  ] (unmet c);

  # A host of slices: hosts/testhost/ in SCRATCH reads the two lists from here.
  sliced = role: system: homes: features: let
    fleet = flake.lib.mkFleet {
      inherit owner;
      registry.testhost = mac role;
      hostsDir = scratch + "/sliced";
      specialArgs.slices = { inherit system homes; };
    };
  in forced (fleet.darwinConfigurations.testhost.extendModules {
    modules = [ { sc.features = features; } (lib.optionalAttrs (role != "mac") { sc.acceptShippedRole = true; }) ];
  }).config;
  part = lib.splitString "." (builtins.getEnv "PART");
  names = set: lib.remove "default" (lib.attrNames set);
in lib.getAttrFromPath part {
  slices = {
    system = lib.genAttrs (names flake.darwinModules) (n: sliced "mac" [ n ] [ ] { });
    home = lib.genAttrs (names flake.homeModules) (n: sliced "mac" [ ] [ n ] { });
    # The template's own example, and a home slice with the toggle that reads
    # another slice's option.
    template = sliced "mac" [ "packages" "shell" "safari" ] [ "default" ] { };
    sweep = sliced "mac" [ ] [ "services" ] { downloadsSweep = true; };
    role = sliced "personal" [ "packages" ] [ "git" ] { };
  };

  # A host that sets what fleet sets as well: its value, not an error.
  overrides = let
    c = (host { } {
      sc.features.macosDefaults = true;
      sc.features.macosDock = true;
      system.stateVersion = 6;
      time.timeZone = "Asia/Tokyo";
      environment.variables.EDITOR = "hx";
      documentation.doc.enable = true;
      documentation.man.enable = true;
      determinateNix.customSettings = { http-connections = 8; connect-timeout = 9; };
      system.defaults = {
        WindowManager.GloballyEnabled = false;
        SoftwareUpdate.AutomaticallyInstallMacOSUpdates = false;
        NSGlobalDomain.KeyRepeat = 5;
        dock.autohide = false;
        universalaccess.reduceMotion = false;
        loginwindow.GuestEnabled = true;
      };
      home-manager.users.tester = {
        home.stateVersion = "25.05";
        home.sessionVariables.FZF_DEFAULT_OPTS = "--reverse";
        programs.git.settings = { pull.rebase = true; user.email = "other@example.com"; core.pager = "less"; delta.side-by-side = false; };
        programs.zsh.shellAliases.plans = "ls";
      };
    }).config;
    d = c.system.defaults;
    h = home c;
  in [
    c.system.stateVersion c.time.timeZone c.environment.variables.EDITOR c.documentation.doc.enable
    c.documentation.man.enable
    c.determinateNix.customSettings.http-connections c.determinateNix.customSettings.connect-timeout
    d.WindowManager.GloballyEnabled d.SoftwareUpdate.AutomaticallyInstallMacOSUpdates d.NSGlobalDomain.KeyRepeat
    d.dock.autohide d.universalaccess.reduceMotion d.loginwindow.GuestEnabled
    h.home.stateVersion h.home.sessionVariables.FZF_DEFAULT_OPTS
    h.programs.git.settings.pull.rebase h.programs.git.settings.user.email h.programs.git.settings.core.pager
    h.programs.git.settings.delta.side-by-side h.programs.zsh.shellAliases.plans
  ];

  # A default of the consumer's loses to fleet's value, as it did when that was
  # a plain one; it must not be a conflict.
  theirDefaults = let c = (host { } {
    sc.features.macosDefaults = true; sc.features.macosDock = true;
    system.defaults.dock.autohide = lib.mkDefault false;
    home-manager.users.tester.programs.git.settings.pull.rebase = lib.mkDefault true;
  }).config; in [ c.system.defaults.dock.autohide (home c).programs.git.settings.pull.rebase ];

  aliases = lib.attrNames (home (host { } { }).config).programs.zsh.shellAliases;
  shipped = lib.genAttrs [ "personal" "work" ] (role: let
    c = accept: (host { registry.testhost = mac role; } { sc.acceptShippedRole = accept; }).config;
  in { refused = unmet (c false); accepted = unmet (c true); });
  android = let
    of = role: (host { registry.testhost = mac role; } { sc.acceptShippedRole = true; }).config.mobile.android;
  in { mac = (of "mac").extraNdks; personal = (of "personal").extraNdks; };

  specialArgs = (host { specialArgs.mine = "yours"; } ({ mine, ... }: { environment.variables.MINE = mine; })).config.environment.variables.MINE;
  specialArgsTaken = (host { specialArgs.inputs = { }; } { }).config.networking.hostName;
  nixpkgsConfig = (host { nixpkgsConfig.permittedInsecurePackages = [ "example-1.0" ]; } { }).pkgs.config.permittedInsecurePackages;
  badEntry = (fleetWith { registry.testhost = "mac"; }).darwinConfigurations.testhost.config.networking.hostName;
  # hosts/my-mac/ and Macs with (sliced) and without a folder of their own.
  stray = let of = dir: lib.filter (lib.hasInfix "has no folder in hosts/") (host { hostsDir = scratch + dir; specialArgs.slices = { system = [ ]; homes = [ ]; }; } { }).config.warnings;
  in { renamed = of "/stray"; shared = of "/shared"; };
}
