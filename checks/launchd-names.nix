# home-manager's rendered agent plists start through a launcher named after the
# job (hosts/common/home/launchd-names.nix). That step rewrites what
# home-manager renders, so this builds a generation from the locked
# home-manager, small enough for a runner, and fails when its layout moves:
# the directory activation installs from, the wrapper it renders, or the set of
# plists.
{ pkgs, home-manager, scriptsDir }:
let
  declared = [ "/bin/echo" "two words" "it's" ];
  generation = (home-manager.lib.homeManagerConfiguration {
    inherit pkgs;
    extraSpecialArgs = { inherit scriptsDir; };
    modules = [
      ../hosts/common/home/launchd-names.nix
      {
        home = { username = "tester"; homeDirectory = "/Users/tester"; stateVersion = "24.05"; };
        manual = { manpages.enable = false; html.enable = false; json.enable = false; };
        launchd.agents = {
          a-job = { enable = true; config.ProgramArguments = declared; };
          waits-not = { enable = true; waitForNixStore = false; config.ProgramArguments = declared; };
          off = { enable = false; config.ProgramArguments = declared; };
        };
      }
    ];
  }).activationPackage;
  test = pkgs.writeText "launchd-names-check.py" ''
    import json, os, plistlib, sys

    generation, declared = sys.argv[1], json.loads(sys.argv[2])
    agents = os.path.join(generation, "LaunchAgents")
    labels = ["org.nix-community.home.a-job.plist", "org.nix-community.home.waits-not.plist"]
    assert sorted(os.listdir(agents)) == labels, os.listdir(agents)
    program = lambda name: plistlib.load(open(os.path.join(agents, name), "rb"))["ProgramArguments"]

    named = program(labels[0])
    assert named[0] == "/Users/tester/Library/Application Support/system-config/launchd-jobs/a-job", named
    # What home-manager adds (its certificate wrapper) stays, ahead of the job's own.
    assert named[-len(declared):] == declared, named
    assert "/bin/wait4path" not in " ".join(named), named
    own = program(labels[1])
    assert own[0].startswith("/nix/store/") and os.path.basename(own[0]) == "waits-not", own

    activate = open(os.path.join(generation, "activate"), encoding="utf-8").read()
    assert '"$newGenPath/LaunchAgents"' in activate, "home-manager no longer installs agents from $newGenPath/LaunchAgents"
    install, load, prune = (activate.index(s) for s in (
        "launchd-launchers.sh install", "setupLaunchAgents()", "launchd-launchers.sh prune"))
    assert install < load < prune, "launchers are not installed before, and removed after, the agents are loaded"
  '';
in pkgs.runCommand "launchd-names" { nativeBuildInputs = [ pkgs.python3 ]; } ''
  python3 -I ${test} ${generation} ${pkgs.lib.escapeShellArg (builtins.toJSON declared)}
  touch $out
''
