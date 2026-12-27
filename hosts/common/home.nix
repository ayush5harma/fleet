# Home Manager entry point — thin by design. Each concern lives in its own
# module under ./home/ (mirrors the system-side split under hosts/common/); what
# each one holds is listed in CLAUDE.md, "Home Manager (hosts/common/home.nix +
# home/)". Two placements are worth knowing here: nix-housekeeping's daemon is
# hosts/common/nix-gc.nix and only its CLI helper is in home/services.nix, and
# terminal.nix is on BOTH hosts (Terminal.app ships with macOS).
{ pkgs, lib, osConfig, ... }: {
  imports = [
    ./home/activation.nix
    ./home/shell.nix
    ./home/git.nix
    ./home/ssh.nix
    ./home/scripts.nix
    ./home/nix-conf.nix
    ./home/services.nix
    ./home/claude.nix
    ./home/claude-dev.nix
    ./home/codex.nix
    ./home/agy.nix
    ./home/fleet.nix
    ./home/terminal.nix
    ./home/remote-shell.nix
    ./home/mail.nix
    ./home/finder.nix
    ./home/window-shortcuts.nix
  ];

  home = {
    stateVersion = lib.mkOverride 900 "24.05";   # as system.stateVersion (default.nix)

    packages = with pkgs; let apps = osConfig.sc.features.appInstallers; in [
      neovim     # $EDITOR/$VISUAL (hosts/common/shell.nix)

      # age and xcodes are ALSO system packages (hosts/common/packages.nix); the
      # copies here are for the FIRST switch of a fresh Mac. Activation's
      # user-side scripts (restore-secrets, generate-mcp-config, xcode-signin)
      # look in /run/current-system/sw/bin, which the activate script links LAST,
      # after every postActivation step -- so on day one they found no age (every
      # MCP config written with placeholder secrets, no kubeconfig) and no xcodes
      # (the Apple sign-in never offered). The per-user profile is linked with
      # /etc, before postActivation, and is already on every script's PATH. Same
      # store paths, no extra closure. Audit 2026-09-07.
      age
    ] ++ lib.optionals apps [
      # Only where the app installers run (the system copy is gated the same
      # way, hosts/common/packages.nix; 2026-12-20).
      xcodes
    ] ++ [

      # icloudpd is NOT here: nixpkgs' build aborts at startup with the same
      # macOS 27 libffi trampoline assertion as gcloud/awscli2 (closures.c:258,
      # SIGABRT before it prints its own --version; NixOS/nixpkgs#541367), so
      # tools-update.sh installed it onto a uv-managed Python while the photo
      # pipeline that needed it existed; nothing installs it now.
      uv         # Python manager; provisions CLOUDSDK_PYTHON (tools-update.sh)
      # vault (HashiCorp's CLI, one of mcp-grafana-launcher's token sources) is
      # NOT here since 2026-10-07: nixpkgs compiled it from Go source on
      # every Mac (BSL, never cached) and lagged HashiCorp's releases.
      # tools-update.sh installs the signed official binary into ~/.local/bin.
    ];
  };

  # home-manager's manual.manpages also routes through the nixosOptionsDoc the
  # overlay stubs out, so disable its docs rather than consume an empty stub.
  manual = {
    manpages.enable = false;
    html.enable     = false;
    json.enable     = false;
  };
}
