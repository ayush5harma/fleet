# What a flake built on this one (lib.mkFleet) gets by default, evaluated for
# test/catalogue/adopter.sh: nothing trusted, nothing pushed, nothing forced
# that the adopter did not choose. @SRC@ is the tree under test, @HOSTS@ a
# scratch hostsDir with one host folder that opts in, @REPOS@ a scratch
# repos.json. Every name here is invented.
let
  flake = builtins.getFlake "path:@SRC@";
  ownerT = import "@SRC@/template/owner.nix";
  mk = registry: owner: extra: flake.lib.mkFleet ({ inherit registry owner; } // extra);
  host = user: {
    role = "mac";
    system = "aarch64-darwin";
    inherit user;
    claudeAccount = "owner@example.com";
  };
  # Two users: the published bootstrap.sh cannot render that.
  reg2 = { testhost-a = host "alpha"; testhost-b = host "beta"; };
  reg1 = { testhost-a = host "alpha"; };
  fleet2 = mk reg2 ownerT { };
  fleet1 = mk reg1 ownerT { };
  cfg = f: n: f.darwinConfigurations.${n};
  on = c: modules: (c.extendModules { inherit modules; });
  post = c: c.config.system.activationScripts.postActivation.text;
  has = needle: hay: builtins.match ".*${needle}.*" (builtins.replaceStrings [ "\n" ] [ " " ] hay) != null;
  pathsEnv = c: c.config.environment.etc."system-config/paths.env".text;
  force = x: builtins.tryEval (builtins.deepSeq x x);
  failing = c: map (a: a.message) (builtins.filter (a: !a.assertion) c.config.assertions);
  a2 = cfg fleet2 "testhost-a";
  opted = mk reg1 ownerT { hostsDir = "@HOSTS@"; };
  oa = cfg opted "testhost-a";
  withRepos = mk reg1 ownerT { reposFile = "@REPOS@"; };
  program = f: f.apps.aarch64-darwin.darwin-rebuild.program;
in {
  # 1. two users, bootstrapCopy at its default (off): the whole host evaluates
  twoUsersOff = {
    drv = a2.system.drvPath;
    publishes = has "act_publish_bootstrap" (post a2);
    users = builtins.length fleet2.bootstrapUsers;
  };
  # ... and on: refused, which the shell side reads for the message
  twoUsersOn = (force (post (on a2 [ { sc.features.bootstrapCopy = true; } ]))).success;
  # one user, on: the step is still there
  oneUserOn = has "act_publish_bootstrap" (post (on (cfg fleet1 "testhost-a") [ { sc.features.bootstrapCopy = true; } ]));
  # 6. no work account, no personal account
  noAccounts = let e = pathsEnv a2; in {
    work = has "SC_WORK_ACCOUNT=''" e;
    workDrive = has "SC_WORK_MY_DRIVE=''" e;
    personal = has "SC_PERSONAL_ACCOUNT=''" e;
    personalDrive = has "SC_PERSONAL_MY_DRIVE=''" e;
    ownerHasNone = !(ownerT ? workAccount);
  };
  nullWork = (force (cfg (mk reg1 (ownerT // { workAccount = null; }) { }) "testhost-a").config.time.timeZone).success;
  badWork = (force (cfg (mk reg1 (ownerT // { workAccount = "nonsense"; }) { }) "testhost-a").config.time.timeZone).success;
  # 2. the cache: nothing trusted until a host says so
  cache = {
    declared = a2.config.sc.cache.substituters;
    daemon = a2.config.determinateNix.customSettings.extra-substituters;
    app = program fleet1;
    optedDeclared = map (s: s.url) oa.config.sc.cache.substituters;
    optedDaemon = oa.config.determinateNix.customSettings.extra-substituters;
    optedApp = program opted;
    # the placeholder-free key the app would name
    fleetUrl = (import "@SRC@/hosts/common/fleet-cache.nix").url;
  };
  # 3. the relock push, rendered
  relock = {
    default = has "SC_RELOCK_PUSH='0'" (pathsEnv a2);
    optedIn = has "SC_RELOCK_PUSH='1'" (pathsEnv oa);
  };
  # 7. the locale
  locale = {
    default = a2.config.sc.locale.lang;
    opted = oa.config.sc.locale.lang;
    # mosh needs a UTF-8 locale: remoteShell brings a default, a host's own wins
    remote = (on a2 [ { sc.features.remoteShell = true; } ]).config.sc.locale.lang;
    remoteOwn = (on a2 [ { sc.features.remoteShell = true; sc.locale.lang = "de_DE.UTF-8"; } ]).config.sc.locale.lang;
  };
  # 4. a toggle that needs another
  requires = {
    alone = failing (on a2 [ { sc.features.skillPacks = true; } ]);
    both = failing (on a2 [ { sc.features.skillPacks = true; sc.features.claudeCode = true; } ]);
    hive = failing (on a2 [ { sc.features.claudeHive = true; } ]);
    none = failing a2;
  };
  # 9. sudo's PAM stack is managed only where sudoTouchId says so
  sudo = let
    etc = c: c.config.environment.etc."pam.d/sudo_local";
    touch = on a2 [ { sc.features.sudoTouchId = true; } ];
    both = on a2 [ { sc.features.sudoTouchId = true; sc.features.watchIdSudo = true; } ];
  in {
    drv = a2.system.drvPath;
    managedByDefault = (etc a2).enable;
    touchManaged = (etc touch).enable;
    touchText = (etc touch).text;
    bothText = (etc both).text;
    watchAlone = failing (on a2 [ { sc.features.watchIdSudo = true; } ]);
    nativeFlag = (etc (on a2 [ { security.pam.services.sudo_local.touchIdAuth = true; } ])).enable;
    nativeFlagFails = failing (on a2 [ { security.pam.services.sudo_local.touchIdAuth = true; } ]);
    flagWithTouch = failing (on a2 [ { sc.features.sudoTouchId = true; security.pam.services.sudo_local.touchIdAuth = true; } ]);
  };
  # 11. git's pager is delta only where modernCli installs it
  git = let
    settings = c: (builtins.head (builtins.attrValues c.config.home-manager.users)).programs.git.settings;
    off = settings (on a2 [ { sc.features.modernCli = false; } ]);
    dflt = settings a2;
  in {
    defaultPager = dflt.core.pager or null;
    defaultDelta = dflt ? delta;
    offPager = off.core.pager or null;
    offDelta = off ? delta;
    offEditor = off.core.editor or null;
  };
  # 13. a step the toggle gates leaves no trace in the activation script, and a
  # host cannot take a name the flake's own checks use
  mcpStep = {
    offSays = has "Generating MCP configs" (post a2);
    onSays = has "Generating MCP configs" (post (on a2 [ { sc.features.mcpConfigs = true; } ]));
  };
  reserved = (force (cfg (mk { lint = host "alpha"; } ownerT { }) "lint").config.time.timeZone).success;
  # 12. the iCloud mirror names the work account it must never write into
  mirror = let
    withWork = cfg (mk reg1 (ownerT // { workAccount = "staff@corp.example"; }) { }) "testhost-a";
    m = [ { sc.features.icloudMirror = true; } ];
  in {
    noWork = failing (on a2 m);
    # A warning since 2026-12-20: as an assertion it stopped the everything
    # preset from evaluating for an owner with no work account.
    noWorkWarns = builtins.filter (w: builtins.match ".*icloudMirror.*" w != null) (on a2 m).config.warnings;
    withWorkWarns = builtins.filter (w: builtins.match ".*icloudMirror.*" w != null) (on withWork m).config.warnings;
    withWork = failing (on withWork m);
    off = failing a2;
  };
  # 8. the caller's own repos.json
  repos = (cfg withRepos "testhost-a").config.sc.eraseReady.gitOwners.sides;
}
