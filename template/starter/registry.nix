# Every Mac this flake builds, one entry each; the key is the Mac's hostname
# (`scutil --get LocalHostName`). fleet's hosts/registry.nix documents each
# field; its checks name a missing or malformed one.
{
  my-mac = {
    role = "mac";                 # a label of your own; with no hosts/roles/mac.nix
                                  # this Mac gets fleet's safe minimal base and the
                                  # toggles its own default.nix turns on (fleet's
                                  # "personal" and "work" are its author's two Macs)
    system = "aarch64-darwin";    # Apple Silicon
    user = "you";                 # your macOS short name (`id -un`)
    claudeAccount = "you@example.com";    # the Google account whose Drive holds this Mac's data
    personalAccount = "you@example.com";  # your personal Google account
  };
}
