# Git (delta pager where modernCli installs it; SSH commit signing where the owner names a key) and the
# GitHub CLI.
{ lib, owner, osConfig, ... }: let
  # Commits are signed only when hosts/owner.nix names a key (`sshKey`). Until
  # 2026-12-12 every Mac signed with ~/.ssh/id_rsa.pub, whether or not it had
  # one: on a Mac without that file every `git commit` failed until the owner
  # found this module (a newcomer's review of the public tree).
  signs = owner ? sshKey;
  # delta is installed by sc.features.modernCli (hosts/common/packages.nix);
  # with that off the pager must not name it, or every `git log` and `git
  # diff` fails with "cannot run delta" (found 2026-12-20, evaluating a host
  # with modernCli off).
  usesDelta = osConfig.sc.features.modernCli;
in {
  programs = {
    git = {
      enable = true;

      # SSH signing. signing.* is the typed source: it renders user.signingKey
      # and gpg.format into the config (format set explicitly to silence the
      # home-manager 25.05 default-change warning; the legacy default was
      # "openpgp"). signByDefault is deliberately unset — it would also turn on
      # tag signing — so commit-only signing stays in settings below.
      signing = lib.mkIf signs {
        format = "ssh";
        key    = "${owner.sshKey}.pub";
      };

      settings = {
        user = {
          name = lib.mkOverride 900 owner.git.name;
          email = lib.mkOverride 900 owner.git.email;
        };

        init.defaultBranch = lib.mkOverride 900 "main";
        core = {
          editor = lib.mkOverride 900 "nvim";
          pager  = lib.mkIf usesDelta (lib.mkOverride 900 "delta");
        };
        delta = lib.mkIf usesDelta {
          navigate = lib.mkOverride 900 true;
          side-by-side = lib.mkOverride 900 true;
        };
        pull.rebase = lib.mkOverride 900 false;
        commit.gpgsign = lib.mkIf signs (lib.mkOverride 900 true);
      };
    };

    gh = {
      enable = true;
      settings = {
        git_protocol = lib.mkOverride 900 "ssh";
        aliases = {
          co = lib.mkOverride 900 "pr checkout";
        };
      };
    };
  };
}
