# This Mac's Home Manager settings, for the user the registry names.
{ inputs, ... }: {
  imports = [ inputs.self.homeModules.default ];
}

# Or only some of it:
#
# { inputs, ... }: {
#   imports = with inputs.self.homeModules; [ git shell ssh ];
#   home.stateVersion = "24.05";
# }
