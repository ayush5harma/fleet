# What the label "personal" turns on, on every Mac that carries it.
#
# A role is a label in hosts/registry.nix and, when a file here has its name,
# this: an ordinary module every host with the label imports. The shared
# modules know no label; they read the options a role sets. Everything is a
# default, so a host's own folder still decides for itself.
{ lib, ... }: {
  sc = {
    # What this role's Macs build that the fleet cache lacks goes up to it
    # after each switch, so the next Mac like them fetches it (2026-12-05).
    # The push filter (scripts/cache-push.sh) keeps anything unfree or
    # naming a person or a Mac off the public cache.
    cache.push.enable = lib.mkDefault true;
    features = {
      # The owner's own iCloud and Messages live on these Macs, and the
      # copies go to a Drive that is theirs.
      icloudMirror = lib.mkDefault true;
      icloudFiling = lib.mkDefault true;
      # The iOS build of Claude for Safari is handed over through iCloud.
      safariIosExport = lib.mkDefault true;
      messagesBackup = lib.mkDefault true;
      # Third-party agent CLIs, the owner's own accounts.
      codexCli = lib.mkDefault true;
      antigravityCli = lib.mkDefault true;
      tailscale = lib.mkDefault true;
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
    # The hive is in this Mac's Google Drive, so its weekly backup goes to the
    # other provider.
    resilience.destination = lib.mkDefault "icloud";
    # Not awake at night: the weekly pre-fetch runs mid-morning.
    installerRefreshHour = lib.mkDefault 10;
    # The role's own MCP servers (the owner's brokers and photo library).
    # Folded before the layers a host adds as a plain list, so a host's server
    # that says `after` one of the shared file's still lands directly behind
    # it. A host that orders its own layer with mkBefore too takes the order
    # of the module list, and one that forces the option drops this layer:
    # test/host-registry/mcp-registry-layers.sh pins what each Mac ends up with.
    mcp.registryLayers = lib.mkBefore [ ./personal.mcp-registry.json ];
  };
}
