{ pkgs, lib, userHome, ... }: {
  environment = {
    # NOTE: the ~/development/flutter/bin entry was cut 2026-08-22 — the
    # directory existed on neither host (a PATH entry to nowhere in every shell).
    systemPath = [ "${userHome}/.local/bin" ];

    variables = {
      EDITOR = "nvim";
      VISUAL = "nvim";
      PAGER  = "less";
      NIXPKGS_ALLOW_UNFREE = "1";

      # Declared here so it survives scripts/etc-preflight.sh discarding the
      # block the employer's MDM agent appends to /etc/zshenv (SC-12285) — see
      # CLAUDE.md, "Two non-Nix writers materialise `/etc/zshenv`, so every
      # rebuild runs a preflight". nix-darwin renders this into set-environment,
      # which /etc/zshenv sources for every shell: the same reach the agent's
      # own export had.
      PMG_DISABLE_TELEMETRY = "true";

      # Build JDK for `gradlew`/`mvn` in a shell. mkDefault so a host can point
      # elsewhere: the personal Mac overrides it with the Amazon Corretto 17 its .pkg
      # installer drops into /Library/Java.
      JAVA_HOME = lib.mkDefault "${pkgs.jdk17.home}";
    };

    # Shell aliases live in home-manager (home/shell.nix), not here:
    # nix-darwin's `environment.shellAliases` writes to /etc/zprofile, which zsh
    # sources only for LOGIN shells — IDE terminals, tmux subshells and other
    # non-login interactive shells would miss them.
  };
}
