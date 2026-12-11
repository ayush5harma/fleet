# What the label "work" turns on, on every Mac that carries it. See
# personal.nix for what a role file is.
{ lib, ... }: {
  sc = {
    # The transcripts of work sessions are archived whole, into that Mac's own
    # Drive; a Mac without this keeps to the published artifacts.
    claude.archiveMode = lib.mkDefault "full";
    # The weekly snapshot stays inside this Mac's own account: its Drive, not
    # the iCloud root, which is a personal Apple account.
    resilience.destination = lib.mkDefault "drive";
    features = {
      # The employer's repositories build with devenv and reach its cache only
      # through the user's nix.conf.
      devenvCache = lib.mkDefault true;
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
