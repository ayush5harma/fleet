# The owner: what is true of the person, not of one Mac.
#
# This is the public example. The published tree carries it as
# hosts/owner.nix; put your own values here. hosts/registry.nix holds what
# differs per host; these values are the same on every host. flake.nix reads
# the file once, checks it (`validateOwner`, which names a missing, unknown or
# malformed field) and hands it to every module as the `owner` argument, so a
# shared module takes a value from here and never spells one.
#
# Fields (all required):
#   labelPrefix   reverse-DNS prefix of every launchd job the flake declares
#                 ("<prefix>.tmux-server"). Scripts read the same value as
#                 SC_LABEL_PREFIX from /etc/system-config/paths.env. Changing
#                 it later renames every job: the old ones stay loaded until
#                 booted out by hand, so pick one you will keep.
#   workAccount   the Google account that owns your employer's material, the
#                 same on whichever Mac touches it. It must be an email
#                 address; with no employer, any address of yours that no
#                 host uses as its personalAccount will do.
#   timeZone      a tz identifier; macOS wants the legacy spelling where one
#                 exists.
#   repoDir       where your clone of this repository lives, relative to the
#                 home directory.
#   repoUrl       the remote a fresh Mac clones this repository from
#                 (scripts/bootstrap.sh; BOOTSTRAP_REPO_URL overrides it):
#                 your fork's URL. No password in it.
#   git           the commit identity, `name` and `email`, nothing else.
{
  labelPrefix = "com.example.fleet";
  workAccount = "work@example.com";
  timeZone    = "Europe/London";
  repoDir     = "Github/fleet";
  repoUrl     = "https://github.com/ayush5harma/fleet.git";
  git = {
    name  = "You";
    email = "you@example.com";
  };
}
