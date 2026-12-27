# What the label "work" turns on, on every Mac that carries it. See
# personal.nix for what a role file is.
{ lib, config, ... }: {
  imports = [ ./dock.nix ./android.nix ../common/cache.nix ];

  # This file describes the maintainer's own work Mac, and it is shipped
  # under a label any host may type (2026-12-20). The build says so until the
  # host has read it and set sc.acceptShippedRole; copying the file under a
  # label of your own (and deleting this block) is the better start.
  # An assertion since 2026-12-27: "personal" is what a person with one Mac of
  # their own writes first, and a warning scrolled past while the switch
  # applied all of it.
  assertions = [ { assertion = config.sc.acceptShippedRole; message = ''
    The host "${config.networking.hostName}" carries the shipped role "work"
    (hosts/roles/work.nix), which describes the maintainer's own work Mac and
    turns on, as defaults: the Nix daemon trusting your user (root-equivalent
    for any program you run), a passwordless sudo session for Claude Code
    (one administrator dialog, then an hour), auto-approval of Claude Code's
    actions, Remote Login (sshd) and a firewall hole for mosh, root
    installs and removal of apps from the app manifest, filing and backups
    that move your data, unattended SSH key sync and file-deleting
    migrations, the devenv binary cache, and the expectation of an MDM
    enrolment profile. Read hosts/roles/work.nix, then set
    sc.acceptShippedRole = true in the host's folder, or copy the file under
    a role label of your own and delete its `assertions`.
  ''; } ];
  sc = {
    # The transcripts of work sessions are archived whole, into that Mac's own
    # Drive; a Mac without this keeps to the published artifacts.
    claude.archiveMode = lib.mkDefault "full";
    # The weekly snapshot stays inside this Mac's own account: its Drive, not
    # the iCloud root, which is a personal Apple account.
    resilience.destination = lib.mkDefault "drive";
    features = {
      # The employer's repositories build with devenv and reach its cache only
      # through a global setting.
      devenvCache = lib.mkDefault true;
      # Those repositories also name caches in their own flakes' nixConfig,
      # which the daemon honours only for a trusted user: without this their
      # dev shells build from source. It is root-equivalence for the user
      # (hosts/common/sc.nix says so); this role's Macs had it before it
      # became a choice (2026-12-12), and keep it for that reason alone.
      nixTrustedUser = lib.mkDefault true;
      # The employer manages these Macs: `pending` asks for the enrolment
      # profile until it is installed.
      mdmEnrollment = lib.mkDefault true;
      # Off for a new Mac (hosts/common/sc.nix), on for this role's Macs as
      # they were before each became a toggle (issue #301, round 3).
      claudeHive = lib.mkDefault true;
      cloudClis = lib.mkDefault true;
      androidSdk = lib.mkDefault true;
      menubarApps = lib.mkDefault true;
      safariBridge = lib.mkDefault true;
      mailRules = lib.mkDefault true;
      audioRoute = lib.mkDefault true;
      filing = lib.mkDefault true;
      backups = lib.mkDefault true;
      sudoTouchId = lib.mkDefault true;
      watchIdSudo = lib.mkDefault true;
      appInstallers = lib.mkDefault true;
      remoteShell = lib.mkDefault true;
      claudeCode = lib.mkDefault true;
      skillPacks = lib.mkDefault true;
      fleet = lib.mkDefault true;
      devToolchains = lib.mkDefault true;
      macosDefaults = lib.mkDefault true;
      safariSettings = lib.mkDefault true;
      networkTuning = lib.mkDefault true;
      terminalProfile = lib.mkDefault true;
      terminalTmux = lib.mkDefault true;
      windowShortcuts = lib.mkDefault true;
      finderDefaults = lib.mkDefault true;
      diskCleanup = lib.mkDefault true;
      claudeRouter = lib.mkDefault true;
      claudeSudoSession = lib.mkDefault true;
      claudeAutoApprove = lib.mkDefault true;
      mcpConfigs = lib.mkDefault true;
      downloadsSweep = lib.mkDefault true;
      migrations = lib.mkDefault true;
      toolsUpdate = lib.mkDefault true;
      wblock = lib.mkDefault true;
      safariAutomation = lib.mkDefault true;
      sshKeySync = lib.mkDefault true;
      bootstrapCopy = lib.mkDefault true;
      terraform = lib.mkDefault true;
      isoTools = lib.mkDefault true;
      macosDock = lib.mkDefault true;
      macosTrackpad = lib.mkDefault true;
      macosScreenshots = lib.mkDefault true;
    };
  };
}
