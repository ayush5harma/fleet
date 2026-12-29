# The catalogue a chooser reads (issue #301, round 3; the flake output
# `fleetCatalogue`, `nix eval --json .#fleetCatalogue`): every
# `sc.features.<name>` toggle with what it does, and every shared app of
# app-sources.json, as plain data.
#
# Descriptions and defaults are not written here: they are read from the
# option declarations in ./sc.nix, so the chooser can never show a text or a
# default the module does not have. What only this file knows is how a
# feature is grouped, what it needs, how to tell it is on (`probe`), and
# whether it moves or deletes data or opens access (`caution`).
#
# A probe is a cheap shell test, run as the user, that is true on a switched
# Mac where the feature is on: a file the switch deploys, a launchd plist, a
# preference it writes, or paths.env. `offProbe` is the generic one for a
# toggle with no artefact of its own: paths.env lists in SC_FEATURES_OFF
# every toggle that is off and has no SC_* line of its own
# (hosts/common/paths-env.nix), so "paths.env exists and does not list it"
# is true exactly where the switch rendered it on.
{ lib, appSources }: let
  # Only the declarations are read; sc.nix also defines options of the full
  # system (assertions), which this evaluation does not declare.
  scOptions = (lib.evalModules {
    modules = [ ./sc.nix { _module.check = false; } ];
  }).options.sc;
  featureOptions = lib.filterAttrs (_: o: lib.isOption o) scOptions.features;

  pathsEnv = "/etc/system-config/paths.env";
  offProbe = name:
    "[ -r ${pathsEnv} ] && ! grep -Eq \"^SC_FEATURES_OFF='([^']* )?${name}( [^']*)?'\" ${pathsEnv}";
  lineProbe = var: "grep -q \"^${var}='1'\" ${pathsEnv}";
  bin = p: "[ -x /run/current-system/sw/bin/${p} ]";
  localBin = p: "[ -x \"$HOME/.local/bin/${p}\" ]";
  daemon = label: "ls /Library/LaunchDaemons/*.${label}.plist >/dev/null 2>&1";
  agent = label: "ls \"$HOME\"/Library/LaunchAgents/*.${label}.plist >/dev/null 2>&1";
  pref = domain: key: value:
    "[ \"$(/usr/bin/defaults read ${domain} ${lib.escapeShellArg key} 2>/dev/null)\" = ${lib.escapeShellArg value} ]";

  # group, requires, probe and (where it applies) caution, per toggle.
  meta = {
    # ── Agent CLIs ──
    claudeCode = { group = "agents"; probe = "[ -L \"$HOME/.claude-personal/settings.json\" ]"; };
    claudeHive = { group = "agents"; requires = [ "claudeCode" ]; probe = localBin "claude-hive";
      caution = "Links Claude's memory and rules into a folder of this Mac's Google Drive."; };
    skillPacks = { group = "agents"; requires = [ "claudeCode" ]; probe = "[ -e \"$HOME/.claude/skills/agent-skills\" ]"; };
    fleet = { group = "agents"; probe = lineProbe "SC_FLEET"; };
    claudeRouter = { group = "agents"; requires = [ "claudeCode" ];
      probe = "grep -q claude-launch \"$HOME/.local/share/system-config/aliases.tsv\""; };
    claudeSudoSession = { group = "agents"; requires = [ "claudeCode" ]; probe = daemon "claude-sudo-expire";
      caution = "After one administrator dialog, every program running as you, not only Claude Code, can use sudo without a password for up to an hour."; };
    claudeAutoApprove = { group = "agents"; requires = [ "claudeCode" ];
      probe = "/usr/bin/grep -q '\"defaultMode\": *\"auto\"' \"$HOME/.claude/settings.json\"";
      caution = "Claude Code runs MCP tools and auto-mode actions without asking each time."; };
    mcpConfigs = { group = "agents"; probe = localBin "mcp-auth-warm";
      caution = "Rewrites the agent CLIs' MCP config files on every switch (servers added by hand are dropped) and runs the newest npm or PyPI release of each server it lists: versions are not pinned."; };
    codexCli = { group = "agents"; requires = [ "toolsUpdate" ]; probe = lineProbe "SC_CODEX_CLI"; };
    antigravityCli = { group = "agents"; requires = [ "toolsUpdate" ]; probe = lineProbe "SC_ANTIGRAVITY_CLI";
      caution = "agy is set to run tools without asking and with its terminal sandbox off (agy-settings.base.json)."; };

    # ── Packages ──
    devToolchains = { group = "packages"; probe = bin "go"; };
    iosSetup = { group = "packages"; probe = localBin "ios-setup"; };
    modernCli = { group = "packages"; probe = bin "rg"; };
    cloudClis = { group = "packages"; probe = bin "kubectl"; };
    terraform = { group = "packages"; probe = bin "terraform"; };
    isoTools = { group = "packages"; probe = bin "wimlib-imagex"; };
    androidSdk = { group = "packages"; probe = "[ -n \"$(/usr/bin/env -i /bin/zsh -lc 'echo $ANDROID_HOME' 2>/dev/null)\" ]"; };
    devenvCache = { group = "packages"; probe = "grep -q 'devenv[.]cachix[.]org' /etc/nix/nix.custom.conf"; };
    nixTrustedUser = { group = "packages"; probe = "grep -qE \"^trusted-users = .*[[:space:]]$USER([[:space:]]|$)\" /etc/nix/nix.custom.conf";
      caution = "Makes every program running as you root-equivalent through the Nix daemon, with no password prompt."; };
    toolsUpdate = { group = "packages"; probe = offProbe "toolsUpdate";
      caution = "Downloads and installs software outside Nix (vendors' latest releases) on every switch."; };

    # ── macOS ──
    macosDefaults = { group = "macos"; probe = pref "NSGlobalDomain" "NSAutomaticSpellingCorrectionEnabled" "0"; };
    macosDock = { group = "macos"; requires = [ "macosDefaults" ]; probe = pref "com.apple.dock" "autohide" "1"; };
    macosTrackpad = { group = "macos"; requires = [ "macosDefaults" ]; probe = pref "com.apple.AppleMultitouchTrackpad" "Clicking" "1"; };
    macosScreenshots = { group = "macos"; requires = [ "macosDefaults" ]; probe = pref "com.apple.screencapture" "type" "png"; };
    finderDefaults = { group = "macos"; probe = offProbe "finderDefaults"; };
    windowShortcuts = { group = "macos"; probe = offProbe "windowShortcuts"; };
    terminalProfile = { group = "macos"; probe = pref "com.apple.Terminal" "Default Window Settings" "Warp Dark"; };
    terminalTmux = { group = "macos"; probe = offProbe "terminalTmux"; };
    identities = { group = "macos"; probe = "grep -q \"^SC_IDENTITIES_SRC='/\" ${pathsEnv}";
      caution = "Installs small apps into /Applications/Fleet, signed with a self-signed certificate this Mac makes in your login keychain (macOS may ask for the login password once), and the tmux server and, once their app holds its grants, the scheduled jobs then answer to those apps: each needs its privacy grants made once, by hand. Any program of your user can start the tmux app and use what you grant it, as it can with a terminal that holds the same grant; the app for the scheduled jobs runs only the commands it was built with."; };
    networkTuning = { group = "macos"; probe = daemon "sysctl-net-tuning"; };
    sudoTouchId = { group = "macos"; probe = "grep -q pam_tid /etc/pam.d/sudo_local";
      caution = "Takes over /etc/pam.d/sudo_local (Touch ID and pam_reattach for sudo) and adds a patched third-party PAM module to sudo's authentication; a module that stops loading after a macOS update locks sudo out until the file is removed through an administrator dialog."; };
    watchIdSudo = { group = "macos"; requires = [ "sudoTouchId" ]; probe = "grep -q pam_watchid /etc/pam.d/sudo_local";
      caution = "Adds a PAM module built from this repository to sudo's authentication."; };

    # ── Safari ──
    safariSettings = { group = "safari"; probe = localBin "chrome-ua-update"; };
    # safari.nix writes both of its settings inside the safariSettings block, so
    # without that one this toggle changed nothing and said nothing (2026-12-27).
    safariAutomation = { group = "safari"; requires = [ "safariSettings" ]; probe = "grep -q SAFARI_APPLE_EVENTS_JS=1 /run/current-system/activate";
      caution = "Lets other processes control Safari and run JavaScript in your open pages."; };
    safariBridge = { group = "safari"; requires = [ "safariAutomation" "toolsUpdate" ]; probe = agent "claude-safari-bridge";
      caution = "A local server lets agents read and act in your signed-in Safari tabs; its helper apps are built from source on this Mac and signed with your identity, the screen helper from the newest commit of its repository."; };
    safariIosExport = { group = "safari"; requires = [ "safariBridge" ]; probe = "grep -q '^SC_SAFARI_EXTENSIONS_DIR=' ${pathsEnv}"; };
    wblock = { group = "safari"; requires = [ "toolsUpdate" ]; probe = "[ -d /Applications/wBlock.app ]";
      caution = "Builds the newest tagged source of a third party's Safari content blocker on this Mac, running its build scripts, and signs the result with your development identity."; };

    # ── Cloud folders and backups ──
    filing = { group = "cloud"; probe = localBin "filing-sweep";
      caution = "Renames and moves folders in your Google Drive into the numbered filing tree on every switch."; };
    icloudFiling = { group = "cloud"; requires = [ "filing" ]; probe = lineProbe "SC_ICLOUD_FILING";
      caution = "Renames and moves folders in iCloud Drive's Documents too, and empties iCloud's Downloads into Drive."; };
    downloadsSweep = { group = "cloud"; probe = localBin "downloads-sweep";
      caution = "Moves files out of ~/Downloads and the Desktop into Google Drive."; };
    backups = { group = "cloud"; probe = localBin "resilience-backup";
      caution = "Writes git bundles and archives of agent memory and ~/Github work into iCloud or Google Drive."; };
    icloudMirror = { group = "cloud"; probe = lineProbe "SC_ICLOUD_MIRROR";
      caution = "Copies iCloud documents into Google Drive every night. Needs a workAccount in owner.nix, the account it must never write into: without one it refuses to run."; };
    messagesBackup = { group = "cloud"; probe = lineProbe "SC_MESSAGES_BACKUP";
      caution = "Copies your Messages database and attachments into Google Drive."; };
    sshKeySync = { group = "cloud"; probe = offProbe "sshKeySync";
      caution = "Copies SSH private keys from iCloud into ~/.ssh and rebuilds authorized_keys (lines added there by hand are dropped)."; };
    bootstrapCopy = { group = "cloud"; probe = offProbe "bootstrapCopy"; };
    flakeBundle = { group = "cloud"; probe = offProbe "flakeBundle"; requires = [ "bootstrapCopy" ];
      caution = "Copies your flake, with its encrypted secrets file when it has one, into iCloud Drive at every switch."; };

    # ── Apps and helpers ──
    appInstallers = { group = "apps"; probe = "[ -d \"$HOME/.local/state/nix-app-installer\" ]";
      caution = "Installs apps into /Applications as root and moves apps the manifest stops listing to the Trash."; };
    menubarApps = { group = "apps"; requires = [ "toolsUpdate" ]; probe = "[ -d \"/Applications/Usage Meter.app\" ]"; };
    mailRules = { group = "apps"; probe = localBin "mail-mailboxes"; };
    audioRoute = { group = "apps"; probe = bin "audio-route"; };

    # ── Remote access ──
    remoteShell = { group = "remote"; probe = lineProbe "SC_REMOTE_SHELL";
      caution = "Turns on Remote Login (sshd, keys only) and lets mosh through the firewall: the Mac accepts SSH connections from every network it joins, and the application firewall is not turned on for you."; };
    phoneApproval = { group = "remote"; requires = [ "sudoTouchId" "remoteShell" ]; probe = lineProbe "SC_PHONE_APPROVAL";
      caution = "Adds a PAM module built from this repository to sudo's authentication that lets an enrolled phone approve sudo: whoever can pass Face ID on that phone can authorise a command as root on this Mac."; };
    tailscale = { group = "remote"; probe = daemon "tailscaled";
      caution = "Joins this Mac to a Tailscale network: every device on it can reach this Mac."; };

    # ── Maintenance ──
    nixGc = { group = "maintenance"; probe = daemon "nix-housekeeping"; };
    diskCleanup = { group = "maintenance"; probe = localBin "disk-cleanup";
      caution = "Deletes, daily, files this flake can recreate (old source work copies, installer leftovers)."; };
    migrations = { group = "maintenance"; probe = offProbe "migrations";
      caution = "Deletes files, apps' support folders and launchd agents that tools fleet no longer installs left behind."; };

    # ── Managed Macs ──
    mdmEnrollment = { group = "managed"; probe = "grep -q '^SC_MDM_PROFILE=' ${pathsEnv}"; };
  };

  features = lib.mapAttrs (name: opt: let m = meta.${name} or { }; in {
    inherit (opt) description;
    inherit (opt) default;
    group = m.group or "other";
    requires = m.requires or [ ];
    probe = m.probe or (offProbe name);
  } // lib.optionalAttrs (m ? caution) { inherit (m) caution; }) featureOptions;

  names = lib.attrNames features;
  safe = lib.filter (n: !(features.${n} ? caution)) names;

  # The shared apps of app-sources.json, keyed by the name sc.apps.skip takes
  # (the file name without its extension). A host's own file adds its apps
  # under its own folder, which is the host's choice, not the catalogue's.
  appInfo = {
    ClaudeDuet = { group = "ai"; description = "Anthropic's Claude Duet app, installed where it is missing; its own updater keeps it current."; };
    Gemini = { group = "ai"; description = "Google's Gemini desktop app."; };
    GoogleDrive = { group = "cloud"; default = true; description = "Google Drive for desktop: the Drive mount the filing, backups and agent hive write to."; };
    NetBird = { group = "network"; description = "NetBird, a WireGuard mesh VPN client with its own system daemon."; };
    Zoom = { group = "communication"; description = "Zoom, installed where it is missing; Zoom's own updater keeps it current."; };
    IINA = { group = "media"; default = true; description = "IINA, a modern media player for macOS."; };
    JumpDesktopConnect = { group = "remote"; description = "Jump Desktop Connect, the unattended-access companion for Jump Desktop."; };
    TablePro = { group = "developer"; description = "TablePro, a database client."; };
    AppleConfigurator = { group = "developer"; description = "Apple Configurator, from the App Store (needs an App Store sign-in)."; };
    Xcode_27_beta = { group = "developer"; description = "The latest Xcode, beta or stable, through Apple's developer sign-in; about 30 GB installed."; };
  };
  stem = key: lib.head (lib.splitString "." (lib.last (lib.splitString "/" key)));
  commonKeys = lib.filter (k: lib.hasPrefix "common/" k) (lib.attrNames (appSources.apps or { }));
  apps = lib.listToAttrs (map (k: let n = stem k; i = appInfo.${n} or { }; in lib.nameValuePair n {
    description = i.description or "${n} (app-sources.json `${k}`).";
    group = i.group or "other";
    default = i.default or false;
  }) commonKeys);
in {
  inherit features apps;
  presets = {
    minimal = lib.filter (n: features.${n}.default) names;
    # terminalTmux stays out of this preset (measured 2026-12-10): a command
    # typed by hand in a tmux pane answers to the tmux binary for macOS
    # privacy, not to Terminal, so once every new window is a pane the
    # adopter's next hand-typed `nix-switch` runs without Terminal's Full Disk
    # Access (a switch from a pane produced 21 warnings). The bootstrap's
    # default must not do that unasked; `everything` and an adopter's own
    # choice still turn it on.
    recommended = lib.filter (n: lib.elem n safe) [
      "claudeCode" "skillPacks" "fleet" "claudeRouter" "devToolchains" "modernCli"
      "nixGc" "macosDefaults" "macosDock" "macosTrackpad" "macosScreenshots"
      "finderDefaults" "windowShortcuts" "terminalProfile" "networkTuning"
      "safariSettings"
    ];
    # Everything a single Mac can take: mdmEnrollment marks a Mac an employer
    # manages, which icloudMirror refuses (the two together fail the build).
    everything = lib.filter (n: n != "mdmEnrollment") names;
  };
}
