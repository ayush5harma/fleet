# The `fleet` command as one executable that runs anywhere it is called from.
#
# scripts/fleet.py starts with `#!/usr/bin/env python3`, which resolves nothing
# in three of the four places `fleet` is called: home-manager's activation PATH
# is nine store directories with no python3 (model-brain.sh asks `fleet rank`
# there, at switch time), a launchd agent's PATH has whatever the plist names,
# and a Claude Code hook inherits the session's. The flake ships no Python of
# its own (the scripts that use one take Apple's /usr/bin/python3, which the
# Command Line Tools install and which is 3.9), so this names the interpreter
# by store path and the script by store path: `lib/fleetlib` then resolves
# beside fleet.py, as fleet.py's own realpath lookup expects.
#
# Imported by fleet.nix, scripts.nix and claude.nix, so the activation step
# that must not wait for ~/.local/bin to be linked (the settings merge asks
# model-brain, which asks `fleet`) can name this store path through
# MODEL_BRAIN_FLEET.
{ pkgs, scriptsDir }:
pkgs.writeTextFile {
  name = "fleet";
  destination = "/bin/fleet";
  executable = true;
  text = ''
    #!/bin/sh
    exec ${pkgs.python3}/bin/python3 ${scriptsDir}/fleet.py "$@"
  '';
}
