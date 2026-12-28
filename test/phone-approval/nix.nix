# Evaluated by nix.sh: for one declared host, what sc.features.phoneApproval
# changes. Evaluation only: nothing is built or switched. FLAKE (a flake
# reference) and HOST come from the environment.
let
  flake = builtins.getFlake (builtins.getEnv "FLAKE");
  base = flake.darwinConfigurations.${builtins.getEnv "HOST"};
  ours = a: !a.assertion && builtins.match ".*sc\\.features\\.phoneApproval is on.*" a.message != null;
  variant = features: variantWith features false;
  variantWith = features: remembers: let
    cfg = (base.extendModules {
      modules = [ ({ lib, ... }: {
        sc.features = lib.mapAttrs (_: lib.mkForce) ({ sudoTouchId = true; remoteShell = true; watchIdSudo = true; } // features);
        sc.phoneApproval.sudoRemembers = lib.mkForce remembers;
      }) ];
    }).config;
  in {
    sudoLocal = cfg.environment.etc."pam.d/sudo_local".text or "";
    sshd = cfg.environment.etc."ssh/sshd_config.d/100-system-config.conf".text or "";
    paths = cfg.environment.etc."system-config/paths.env".text;
    activation = cfg.system.activationScripts.postActivation.text;
    approver = builtins.any (p: (p.pname or p.name or "") == "fleet-approver") cfg.environment.systemPackages;
    refused = map (a: a.message) (builtins.filter ours cfg.assertions);
  };
in {
  off = variant { phoneApproval = false; };
  on = variant { phoneApproval = true; };
  remembers = variantWith { phoneApproval = true; } true;
  noWatch = variant { phoneApproval = true; watchIdSudo = false; };
  noTouch = variant { phoneApproval = true; sudoTouchId = false; watchIdSudo = false; };
  noRemote = variant { phoneApproval = true; remoteShell = false; };
}
