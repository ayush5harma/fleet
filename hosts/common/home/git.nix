# Git (SSH signing, delta pager) and the GitHub CLI.
{ owner, ... }: {
  programs = {
    git = {
      enable = true;

      # SSH signing. signing.* is the typed source: it renders user.signingKey
      # and gpg.format into the config (format set explicitly to silence the
      # home-manager 25.05 default-change warning; the legacy default was
      # "openpgp"). signByDefault is deliberately unset — it would also turn on
      # tag signing — so commit-only signing stays in settings below.
      signing = {
        format = "ssh";
        key    = "~/.ssh/id_rsa.pub";
      };

      settings = {
        user = {
          inherit (owner.git) name email;
        };

        init.defaultBranch = "main";
        core = {
          editor = "nvim";
          pager  = "delta";
        };
        delta = {
          navigate = true;
          side-by-side = true;
        };
        pull.rebase = false;
        commit.gpgsign = true;
      };
    };

    gh = {
      enable = true;
      settings = {
        git_protocol = "ssh";
        aliases = {
          co = "pr checkout";
        };
      };
    };
  };
}
