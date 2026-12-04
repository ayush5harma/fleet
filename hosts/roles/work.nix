# What the label "work" turns on, on every Mac that carries it. See
# personal.nix for what a role file is.
{ lib, ... }: {
  sc = {
    # The transcripts of work sessions are archived whole, into that Mac's own
    # Drive; a Mac without this keeps to the published artifacts.
    claude.archiveMode = lib.mkDefault "full";
    # The weekly snapshot stays inside this Mac's own account: its Drive, not
    # the iCloud root, which is a personal Apple account.
    resilience.destination = lib.mkDefault "drive";
    features = {
      # The employer's repositories build with devenv and reach its cache only
      # through the user's nix.conf.
      devenvCache = lib.mkDefault true;
      # The employer manages these Macs: `pending` asks for the enrolment
      # profile until it is installed.
      mdmEnrollment = lib.mkDefault true;
    };
  };
}
