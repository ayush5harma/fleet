{ pkgs, lib, config, userHome, ... }: {
  environment = {
    # NOTE: the ~/development/flutter/bin entry was cut 2026-08-22 — the
    # directory existed on neither host (a PATH entry to nowhere in every shell).
    systemPath = [ "${userHome}/.local/bin" ];

    variables = {
      # 900: over nix-darwin's own mkDefault for the same names, under a host.
      EDITOR = lib.mkOverride 900 "nvim";
      VISUAL = lib.mkOverride 900 "nvim";
      PAGER  = lib.mkOverride 900 "less";
      NIXPKGS_ALLOW_UNFREE = "1";

      # Declared here so it survives scripts/etc-preflight.sh discarding the
      # block an MDM agent appends to /etc/zshenv (on a managed Mac) — see
      # CLAUDE.md, "Two non-Nix writers materialise `/etc/zshenv`, so every
      # rebuild runs a preflight". nix-darwin renders this into set-environment,
      # which /etc/zshenv sources for every shell: the same reach the agent's
      # own export had.
      PMG_DISABLE_TELEMETRY = "true";

      # Build JDK for `gradlew`/`mvn` in a shell. mkDefault so a host can point
      # elsewhere: the personal Mac overrides it with the Amazon Corretto 17 its .pkg
      # installer drops into /Library/Java.
      # The JDK is a devToolchains package (packages.nix); off, nothing
      # pulls it in for this alone.
      JAVA_HOME = lib.mkIf config.sc.features.devToolchains (lib.mkDefault "${pkgs.jdk17.home}");

      # A .NET tool's own launcher (`dotnet tool install`) finds its runtime
      # through DOTNET_ROOT and otherwise tries /usr/local/share/dotnet, which
      # holds no .NET 9 here. Same gate as the SDK (packages.nix).
      DOTNET_ROOT = lib.mkIf config.sc.features.devToolchains (lib.mkDefault "${pkgs.dotnet-sdk_9}/share/dotnet");
    };

    # Shell aliases live in home-manager (home/shell.nix), not here:
    # nix-darwin's `environment.shellAliases` writes to /etc/zprofile, which zsh
    # sources only for LOGIN shells — IDE terminals, tmux subshells and other
    # non-login interactive shells would miss them.
  };
}
