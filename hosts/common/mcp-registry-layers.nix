# The one fold of a host's MCP registry: the shared mcp-registry.json plus the
# layer files the host declares (sc.mcp.registryLayers, ./mcp-registry.nix).
#
#   import ./mcp-registry-layers.nix { inherit lib; } base [ layerFile ... ]
#
# A layer is `{ "_comment": ..., "servers": [ ... ], "signals": { ... } }`
# (`signals` optional). Each server is a
# registry entry like any other, plus an optional `"after": "<id>"`: it is
# placed directly behind that server (one already in the list when it is
# reached: the shared file's, an earlier layer's, or one higher up in the same
# layer) instead of at the end. Clients list servers in registry order, so
# this is what lets a server move into a layer without moving on screen.
# `after` is this fold's word alone and is dropped from the result.
#
# `signals` adds to the words that attach a server already in the list:
# `{ "<server id>": { "keywords" | "patterns" | "repos": [ ... ] } }`, each
# entry appended behind the server's own. Which words mean "this task needs
# the tracker" is an owner's (a team's ticket keys), while the tracker's
# server is shared, so the server stays in the shared file and its owner's
# words come from the layer. Applied after the layer's servers, so a layer may
# add to a server of its own. Its keys are server ids and nothing else: a
# comment goes at the layer's top.
#
# A layer adds and does nothing else: it cannot restate the policy, redeclare
# an id under any gate, or restate a signal. Anything that cannot be read as a layer
# THROWS, which fails the build of the host that names it. Skipping it would
# hand every reader a registry that silently lacks those servers, and the next
# switch would remove them from every client's config.
{ lib }:
base: layers:
let
  place = file: servers: s:
    let
      ids = map (x: x.id) servers;
      where = "mcp registry layer ${baseNameOf (toString file)}: server ${s.id}";
      anchor = s.after;
      at = lib.lists.findFirstIndex (x: x.id == anchor) null servers;
      clean = removeAttrs s [ "after" ];
    in
      if lib.elem s.id ids then throw "${where} is declared twice (a layer adds servers; it cannot redeclare one)"
      else if !(s ? after) then servers ++ [ clean ]
      else if !(builtins.isString anchor) then throw "${where}: `after` must be the id of a server, as a string"
      else if at == null then throw "${where}: `after` names ${anchor}, which is not a server above it"
      else lib.take (at + 1) servers ++ [ clean ] ++ lib.drop (at + 1) servers;

  signalKinds = [ "keywords" "patterns" "repos" ];
  # The lists are forced here (deepSeq): a reader that only walks the ids
  # would otherwise never reach a refusal waiting inside one.
  extend = file: servers: id: add:
    let
      what = "mcp registry layer ${baseNameOf (toString file)}: signals for ${id}";
      at = lib.lists.findFirstIndex (x: x.id == id) null servers;
      target = builtins.elemAt servers at;
      stray = lib.filter (k: !(lib.elem k signalKinds)) (lib.attrNames add);
      untyped = lib.filter (k: !(builtins.isList add.${k} && lib.all builtins.isString add.${k})) (lib.attrNames add);
      append = kind: have: v:
        if lib.elem v have then throw "${what}: ${v} is already one of its ${kind} (a layer adds signals; it cannot restate one)"
        else have ++ [ v ];
      grown = lib.mapAttrs (kind: lib.foldl' (append kind) (target.signals.${kind} or [ ])) add;
    in
      if at == null then throw "${what}: no such server above it"
      else if !(builtins.isAttrs add) then throw "${what} must be an object of keywords, patterns and repos lists"
      else if stray != [ ] then throw "${what}: unknown key ${lib.concatStringsSep ", " stray} (keywords, patterns, repos)"
      else if untyped != [ ] then throw "${what}: `${builtins.head untyped}` must be a list of strings"
      else builtins.deepSeq grown
        (lib.take at servers ++ [ (target // { signals = (target.signals or { }) // grown; }) ] ++ lib.drop (at + 1) servers);

  fold = servers: file:
    let
      what = "mcp registry layer ${baseNameOf (toString file)}";
      doc = builtins.addErrorContext "while reading the ${what}" (builtins.fromJSON (builtins.readFile file));
      stray = lib.filter (k: !(lib.elem k [ "_comment" "servers" "signals" ])) (lib.attrNames doc);
      sigs = doc.signals or { };
      bad = lib.filter (s: !(builtins.isAttrs s && builtins.isString (s.id or null) && s.id != "")) doc.servers;
    in
      if !(builtins.isAttrs doc) then throw "${what} must be an object: { \"servers\": [ ... ] }"
      else if !(builtins.isList (doc.servers or null)) then throw "${what}: `servers` must be a list"
      else if stray != [ ] then throw "${what}: unknown key ${lib.concatStringsSep ", " stray} (a layer holds `servers`, `signals` and `_comment`, nothing else)"
      else if bad != [ ] then throw "${what}: every server must be an object with an `id`"
      else if !(builtins.isAttrs sigs) then throw "${what}: `signals` must be an object: { \"<server id>\": { \"patterns\": [ ... ] } }"
      else if sigs ? _comment then throw "${what}: `signals` holds server ids only; a comment goes at the layer's top"
      else lib.foldl' (acc: id: extend file acc id sigs.${id})
        (lib.foldl' (place file) servers doc.servers) (lib.attrNames sigs);
in
  if !(builtins.isList (base.servers or null))
  then throw "mcp-registry.json: `servers` is not a list, so no layer can be folded into it"
  else base // { servers = lib.foldl' fold base.servers layers; }
