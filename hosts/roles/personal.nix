# What the label "personal" turns on, on every Mac that carries it.
#
# A role is a label in hosts/registry.nix and, when a file here has its name,
# this: an ordinary module every host with the label imports. The shared
# modules know no label; they read the options a role sets. Everything is a
# default, so a host's own folder still decides for itself.
{ lib, ... }: {
  sc = {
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
