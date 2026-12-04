# The MCP registry this host gets: the shared mcp-registry.json and whatever
# layers the host adds. One fold (./mcp-registry-layers.nix), two forms of its
# result, and every reader takes one of them, never the shared file directly:
#
#   sc.mcp.registry      the value: the Claude allow rules (home/claude.nix)
#                        and the flake's schema check (checks.mcp-registry)
#   sc.mcp.registryFile  the file: generate-mcp-config.sh ($3 from the
#                        activation and the mcp-refresh alias; for a run
#                        handed none, the copy home/scripts.nix links at
#                        ~/.config/system-config/mcp-registry.json, which
#                        `pending` reads too) and fleet's rendered copy
#                        (home/fleet.nix), which `fleet` reads
#
# A layer is a file in the host's own or a private folder; this module never
# names one. See ./mcp-registry-layers.nix for what a layer may say.
{ lib, config, pkgs, ... }:
let
  shared = ../../mcp-registry.json;
  cfg = config.sc.mcp;
  merge = import ./mcp-registry-layers.nix { inherit lib; };
in {
  options.sc.mcp = {
    registryLayers = lib.mkOption {
      type = lib.types.listOf lib.types.path;
      default = [ ];
      description = ''
        Files of MCP servers this host gets on top of the shared
        mcp-registry.json, folded in this order. Each is
        `{ "servers": [ ... ] }`; a server may say `"after": "<id>"` to be
        listed directly behind that one instead of last. A layer may also add
        to the words that attach a server already listed:
        `"signals": { "<id>": { "patterns": [ ... ] } }` (keywords, patterns,
        repos), appended behind the server's own. A file that cannot be read
        as a layer fails the build.
      '';
    };
    registry = lib.mkOption {
      type = lib.types.attrs;
      readOnly = true;
      internal = true;
      description = "The shared registry with this host's layers folded in.";
    };
    registryFile = lib.mkOption {
      type = lib.types.path;
      readOnly = true;
      internal = true;
      description = "sc.mcp.registry as a JSON file, for the scripts.";
    };
  };

  config.sc.mcp = {
    registry = merge (builtins.fromJSON (builtins.readFile shared)) cfg.registryLayers;
    # With no layer the scripts read the committed file itself, key order
    # and all. With one, the file is the fold's result as Nix writes JSON:
    # keys sorted at every depth. The generator copies a server's `env`
    # block into each client's entry as it finds it, so on a host with a
    # layer a multi-key `env` is emitted in sorted order whatever order its
    # file has. Harmless (the keys are a set), and invisible today: the only
    # multi-key `env` is already sorted, which is why every generated file
    # was identical for both Macs when this was measured (2026-12-03).
    registryFile =
      if cfg.registryLayers == [ ] then shared
      else pkgs.writeText "mcp-registry.json" (builtins.toJSON cfg.registry + "\n");
  };
}
