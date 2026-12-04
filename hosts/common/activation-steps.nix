# scripts/lib/activation-steps.tsv read at evaluation time, so a misnamed
# step fails both host builds instead of a switch half-way (review M1), and a
# required step outside preActivation is refused too (review M2: actRun
# refuses one, and activation.nix asserts no actRunRequired call is rendered
# after preActivation). Not a module; import it where `act_run` calls are
# written:
#   inherit (import ../activation-steps.nix { inherit lib; }) actRun;
{ lib }:
let
  rows = map (lib.splitString "\t")
    (builtins.filter (l: l != "" && !lib.hasPrefix "#" l)
      (lib.splitString "\n" (builtins.readFile ../../scripts/lib/activation-steps.tsv)));
  class = lib.listToAttrs
    (map (f: lib.nameValuePair (builtins.elemAt f 0) (builtins.elemAt f 1)) rows);
  call = allowed: name:
    let c = class.${name} or null; in
    if lib.elem c allowed then "act_run ${name}"
    else throw (if c == null
      then "activation step '${name}' is not in scripts/lib/activation-steps.tsv; classify it there"
      else "activation step '${name}' is ${c}; "
        + (if c == "required"
           then "required steps run only from preActivation, through actRunRequired"
           else "actRun takes essential or optional steps"));
in {
  actRun = call [ "essential" "optional" ];
  actRunRequired = call [ "required" ];
  requiredSteps = lib.attrNames (lib.filterAttrs (_: c: c == "required") class);
}
