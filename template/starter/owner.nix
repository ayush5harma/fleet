# What is true of you on every Mac. fleet's hosts/owner.nix documents each
# field; its checks name a missing or malformed one.
{
  labelPrefix = "com.example.you";      # reverse DNS; prefixes every launchd job
  workAccount = "work@example.com";     # your employer's Google account
  timeZone    = "Europe/London";
  repoDir     = "Github/my-macs";        # where you clone THIS repository, under ~
  repoUrl     = "https://github.com/you/my-macs.git";
  git = {
    name  = "You";
    email = "you@example.com";
  };
}
