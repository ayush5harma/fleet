# The owner: what is true of the person, not of one Mac.
#
# This is the public example. The published tree carries it as
# hosts/owner.nix; put your own values here. hosts/registry.nix holds what
# differs per host; these values are the same on every host. flake.nix reads
# the file once, checks it (`validateOwner`, which names a missing, unknown or
# malformed field) and hands it to every module as the `owner` argument, so a
# shared module takes a value from here and never spells one.
#
# Fields (all required, except workAccount, repoUrl, sshKey, cloud and
# claudeFolder):
#   labelPrefix   reverse-DNS prefix of every launchd job the flake declares
#                 ("<prefix>.tmux-server"). Scripts read the same value as
#                 SC_LABEL_PREFIX from /etc/system-config/paths.env. Changing
#                 it later renames every job: the old ones stay loaded until
#                 booted out by hand, so pick one you will keep.
#   workAccount   optional: the Google account that owns your employer's
#                 material, the same on whichever Mac touches it. An email
#                 address. Left out (or null, or ""), there is no work
#                 account: nothing is mounted or filed for one.
#   timeZone      a tz identifier; macOS wants the legacy spelling where one
#                 exists.
#   repoDir       where your clone of this repository lives, relative to the
#                 home directory.
#   repoUrl       optional: the remote a fresh Mac clones this repository
#                 from (scripts/bootstrap.sh; BOOTSTRAP_REPO_URL overrides
#                 it): your fork's URL, or your own flake's. No password in
#                 it. Left out, the flake has no git host and a fresh Mac
#                 clones the bundle sc.features.flakeBundle keeps in iCloud
#                 beside the published bootstrap.sh.
#   git           the commit identity, `name` and `email`, nothing else.
#   sshKey        optional: your SSH private key's path, written with a
#                 leading "~/" ("~/.ssh/id_ed25519"). Named, it is the key
#                 every SSH connection offers (IdentityFile) and commits are
#                 signed with its public half beside it (".pub"). Left out,
#                 ssh keeps its own default keys and commits are not signed.
#   cloud         Optional (2026-12-26). Where this flake's own files live in
#                 iCloud Drive, each a path below the iCloud Drive folder:
#                 `system` (the age key, SSH/, Credentials/, Certificates/,
#                 Flake/, iOS Setup/; default "Documents/[90] System"),
#                 `bootstrap` (the folder bootstrap.sh is published to and the
#                 MDM profile is read from; default
#                 "Documents/[03] Reference Docs") and `apps` (installers
#                 handed over through iCloud, SC_CUSTOM_APPS_DIR; default
#                 "Custom Apps"). The published bootstrap.sh carries the first
#                 two, since it runs before this file can be read.
#                 `config` has no default: it says that the settings
#                 themselves (flake.nix, owner.nix, registry.nix and the
#                 rest) are a folder in iCloud Drive, as plain files with no
#                 git, and every Mac builds from it. It takes the place of
#                 repoDir and repoUrl, and must be a folder of its own: Nix
#                 copies it whole into its store, which every account on the
#                 Mac can read, so nothing secret may be in it unencrypted.
#   claudeFolder  optional (2026-12-27): one folder in your own Google Drive
#                 for Claude's conversations, artifacts and hive, as a path
#                 below My Drive ("[01] Personal/[09] Claude"). Left out, they
#                 are [01] Personal/[08], [09] and [10]. A work account's Drive
#                 (workAccount) keeps its own places. Nothing is moved for you:
#                 move the three folders, then switch.
{
  labelPrefix = "com.example.fleet";
  timeZone    = "Europe/London";
  # What the bootstrap clones into, under the home directory, and from where.
  # In the published tree this file is the tree's own owner file, so repoUrl is
  # the published repository itself. A fork changes both lines to its own.
  repoDir     = "Github/fleet";
  repoUrl     = "https://github.com/ayush5harma/fleet.git";
  git = {
    name  = "You";
    email = "you@example.com";
  };
  # workAccount = "you@employer.example";
  # cloud = { system = "System"; bootstrap = "System"; apps = "System/Custom Apps"; config = "System/Config"; };
  # claudeFolder = "[01] Personal/[09] Claude";
  # sshKey = "~/.ssh/id_ed25519";
}
