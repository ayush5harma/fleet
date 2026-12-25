# What is true of you on every Mac. fleet's hosts/owner.nix documents each
# field; its checks name a missing or malformed one.
{
  labelPrefix = "com.example.you";      # reverse DNS; prefixes every launchd job
  timeZone    = "Europe/London";    # a name `sudo systemsetup -listtimezones` prints ("Etc/UTC" is not one, and stops the switch)
  repoDir     = "Github/my-macs";        # where you clone THIS repository, under ~
  repoUrl     = "https://github.com/you/my-macs.git";   # leave out to keep this flake without a git host (sc.features.flakeBundle)
  git = {
    name  = "You";
    email = "you@example.com";
  };
  # workAccount = "you@employer.example";  # optional: your employer's Google account
  # sshKey = "~/.ssh/id_ed25519";    # optional: SSH offers this key and commits are signed with its .pub
}
