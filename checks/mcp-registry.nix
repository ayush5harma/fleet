# What is wrong with mcp-registry.json, as a list of one-line problems (empty
# when it is sound). Evaluated, never built: `nix flake check` fails on any
# platform, CI's Linux runner included, without a darwin builder.
#
# generate-mcp-config.sh runs from root activation under `set -e`, and its own
# gate (`.servers | type == "array"`) exits 1 on a registry it cannot use, which
# aborts the activation half-way (review F6). This is the schema behind that
# gate, checked before anything is built:
#   - the file parses, `servers` is a list and `policy.approval` a string (the
#     default every server without its own `approval` falls back to);
#   - every server has a non-empty string `id`, a `kind` the generator renders
#     (stdio needs `command`, remote and bearer need `url`), string-valued
#     `names` overrides, a `role` that is a label and one some declared
#     host carries, and a `host` that hosts/registry.nix declares. Either gate, or
#     both, may narrow a server: `role` says "Macs of this label only"
#     without naming one, `host` pins it to one Mac (the committed registry
#     uses neither: a role's own servers are a layer its module adds);
#   - on each host, the servers that host gets (no gate, or its own) have
#     unique ids and unique rendered names per client (`names.<client> // id`):
#     every client config is keyed by that name, so a duplicate silently drops
#     a server instead of failing;
#   - what `fleet profile` chooses by (2026-11-30): every server has a one-line
#     `purpose` and `signals` with `keywords` (plain words), `patterns` and
#     `repos` (regular expressions, as strings), at least one entry in all. A
#     server with none can never be chosen, which is a mistake. This check can
#     only see that a pattern is a string: the Python the command runs on
#     compiles each one, and test/fleet/profile.sh compiles every pattern here;
#   - `headless` (a boolean, false when absent) says the server may be attached
#     to a delegated run with nobody present; a task's own words never decide
#     that, so it must be a boolean and not a string that merely looks true;
#   - `links` (a boolean) marks the server that reads web pages as the owner:
#     any link in a task that no server's own pattern claims attaches it
#     (issue #378). A string that merely looks true would never fire;
#   - `agent` (`name`, `description`, `prompt`, optionally `tools` and `model`)
#     is the subagent that carries the server into a session started without
#     it, as `fleet mcp-config --agents-out` writes it for `claude --agents`.
#     The name is the subagent's, so it is a label and unique on each host;
#   - `single_sign_in` (a boolean) is only meaningful on a remote server whose
#     `url` the generator turns into the shared mcp-remote stdio entry;
#   - `oauth` (only `scopes`, a non-empty string) pins what Claude Code asks for
#     when it signs in to a remote server itself, so it means nothing on one
#     that mcp-remote signs in to;
#   - `deny_tools` (a list of non-empty tool names) is the tools the Claude
#     settings floor denies for that server; Codex receives it as
#     `disabled_tools`;
#   - `allow_tools` (a list of non-empty tool names, [] allowed) narrows the
#     auto-approval of that server to those tools (round-3 review H5), and
#     `allow_basis` (a non-empty string) says why; a tool may not be in both
#     `allow_tools` and `deny_tools`;
#   - secrets are never in the registry: a `token` key fails, `secret_profile`
#     must be one scripts/mcp-secret-launcher.sh knows, and a bearer server
#     names the `proxy` entry that carries the launcher;
#   - an entry that starts the dashboards launcher (`command` "$grafana_bin")
#     says which Grafana in `env.GRAFANA_URL`, an http(s) address: the
#     launcher has no address of its own, so without one the server is dead in
#     every client. Like the rest of this file, that is `nix flake check`'s
#     (nix-check, CI) to say; a switch does not run it, and there the launcher
#     itself refuses to start.
# hostRoles maps a host name to its role; a host missing from it is judged
# by the `host` gate alone.
# The flake passes `registry`, a host's folded registry (sc.mcp.registry: the
# shared file plus that host's layers), so a layer's server is held to the
# same schema; `registryFile` reads one file as it is.
{ lib, registryFile ? null, registry ? builtins.fromJSON (builtins.readFile registryFile), hostNames, hostRoles ? { } }:
let
  clients = [ "claude" "codex" "agy" ];
  # The roles are the user's own labels, so there is no list of them here:
  # a gate must name a role some declared host carries. One no host carries
  # is a server no Mac will get, which is what a misspelt label looks like.
  # With no hosts' roles given (a file judged on its own) only the form is.
  roles = lib.unique (lib.attrValues hostRoles);
  isLabel = v: builtins.isString v && builtins.match "[a-z][a-z0-9-]*" v != null;
  # kind -> the launch field it cannot render without
  launchField = { stdio = "command"; remote = "url"; bearer = "url"; };
  # The profiles scripts/mcp-secret-launcher.sh implements; a name outside this
  # list would start a server that exits at once.
  secretProfiles = [ "github" "prometheus" ];
  signalKinds = [ "keywords" "patterns" "repos" ];

  isNonEmptyString = v: builtins.isString v && v != "";
  isStringList = v: builtins.isList v && lib.all builtins.isString v;
  # What scripts/mcp-grafana-launcher.sh accepts as an address.
  isHttpAddress = v: builtins.isString v && builtins.match "https?://.+" v != null;
  # Words, not expressions: letters, digits, and the few joiners that appear in
  # names (context7, up-to-date, a11y, "pull request"). Case-insensitive at use.
  isPlainWord = k: builtins.match "[A-Za-z0-9][A-Za-z0-9 ._+-]*" k != null;
  dupes = xs: lib.unique (lib.filter (x: lib.count (y: y == x) xs > 1) xs);

  topProblems =
    lib.optional (!(builtins.isAttrs registry)) "the top level must be an object"
    ++ lib.optional (!(builtins.isList (registry.servers or null))) "`servers` must be a list"
    ++ lib.optional (!(builtins.isString (registry.policy.approval or null)))
      "`policy.approval` must be a string";

  servers = if builtins.isList (registry.servers or null) then registry.servers else [ ];

  signalProblems = s: let
    sig = s.signals or null;
    stray = lib.filter (k: !(lib.elem k signalKinds)) (lib.attrNames sig);
    wellTyped = builtins.isAttrs sig && lib.all (k: isStringList (sig.${k} or null)) signalKinds;
  in
    if !(builtins.isAttrs sig) then [ "`signals` must be an object with `keywords`, `patterns` and `repos` lists" ]
    else
      lib.concatMap (k: lib.optional (!(isStringList (sig.${k} or null)))
        "`signals.${k}` must be a list of strings") signalKinds
      ++ lib.optional (stray != [ ]) "`signals` has unknown keys: ${lib.concatStringsSep ", " stray}"
      ++ lib.optionals wellTyped (
        lib.optional (!(lib.all isPlainWord sig.keywords))
          "`signals.keywords` must be plain words (letters, digits, space . _ + -); put expressions in `patterns`"
        ++ lib.optional (!(lib.all isNonEmptyString (sig.patterns ++ sig.repos)))
          "`signals.patterns` and `signals.repos` must not hold an empty string, which matches everything"
        ++ lib.optional (sig.keywords ++ sig.patterns ++ sig.repos == [ ])
          "`signals` is empty, so `fleet profile` could never choose this server");

  agentKeys = [ "name" "description" "prompt" "tools" "model" ];
  agentProblems = s: let
    a = s.agent;
    stray = lib.filter (k: !(lib.elem k agentKeys)) (lib.attrNames a);
  in
    if !(s ? agent) then [ ]
    else if !(builtins.isAttrs a) then [ "`agent` must be an object with `name`, `description` and `prompt`" ]
    else
      lib.optional (!(isLabel (a.name or null)))
        "`agent.name` must be a label (lowercase letters, digits and hyphens, starting with a letter): it names the subagent"
      ++ lib.optional (!(isNonEmptyString (a.description or null) && isNonEmptyString (a.prompt or null)))
        "`agent.description` and `agent.prompt` must be non-empty strings"
      ++ lib.optional (a ? tools && !(isStringList a.tools && lib.all isNonEmptyString a.tools))
        "`agent.tools` must be a list of non-empty strings (built-in tool names; the server's own tools are always added)"
      ++ lib.optional (a ? model && !(isNonEmptyString a.model))
        "`agent.model` must be a non-empty string"
      ++ lib.optional (stray != [ ]) "`agent` has unknown keys: ${lib.concatStringsSep ", " stray}";

  launchProblems = s: let kind = s.kind or null; in
    lib.optional (s ? token)
      "`token` must not be in the registry: name a `secret_profile`, which scripts/mcp-secret-launcher.sh resolves when the server starts"
    ++ lib.optional (s ? secret_profile && !(lib.elem s.secret_profile secretProfiles))
      "`secret_profile` must be one of: ${lib.concatStringsSep ", " secretProfiles}"
    ++ lib.optional (kind == "bearer" && !(builtins.isString (s.proxy.command or null) && builtins.isList (s.proxy.args or null)))
      "kind \"bearer\" needs a `proxy` with a string `command` and a list `args` (the launcher entry every client gets)"
    ++ lib.optional (s ? headless && !(builtins.isBool s.headless))
      "`headless` must be a boolean"
    ++ lib.optional (s ? links && !(builtins.isBool s.links))
      "`links` must be a boolean"
    ++ agentProblems s
    ++ lib.optional (s ? deny_tools && !(isStringList s.deny_tools && lib.all isNonEmptyString s.deny_tools))
      "`deny_tools` must be a list of non-empty strings (tool names, without the mcp__server__ prefix)"
    ++ lib.optional (s ? allow_tools && !(isStringList s.allow_tools && lib.all isNonEmptyString s.allow_tools))
      "`allow_tools` must be a list of non-empty strings (the only tools approved without a prompt, without the mcp__server__ prefix; an empty list approves none)"
    ++ lib.optional (s ? allow_tools && s ? deny_tools && lib.any (t: lib.elem t s.deny_tools) (lib.filter builtins.isString s.allow_tools))
      "a tool is in both `allow_tools` and `deny_tools`"
    ++ lib.optional (s ? allow_basis && !(isNonEmptyString s.allow_basis))
      "`allow_basis` must be a non-empty string (why this server's tools are or are not approved)"
    ++ lib.optional (s ? oauth && !(builtins.isAttrs s.oauth && lib.attrNames s.oauth == [ "scopes" ] && isNonEmptyString s.oauth.scopes))
      "`oauth` must be an object holding only `scopes`, a non-empty string (space-separated, as Claude Code takes it)"
    ++ lib.optional (s ? oauth && (kind != "remote" || s ? claude || (s.single_sign_in or false) == true))
      "`oauth` needs kind \"remote\" and a native Claude Code entry (no `claude` block, no `single_sign_in`)"
    ++ lib.optional (s ? single_sign_in && !(builtins.isBool s.single_sign_in))
      "`single_sign_in` must be a boolean"
    ++ lib.optional ((s.single_sign_in or false) == true && !(kind == "remote" && isNonEmptyString (s.url or null)))
      "`single_sign_in` needs kind \"remote\" and a `url`, which becomes the shared mcp-remote entry"
    ++ lib.optional ((s.command or null) == "$grafana_bin" && !(isHttpAddress (s.env.GRAFANA_URL or null)))
      "command \"$grafana_bin\" needs `env.GRAFANA_URL`, an http(s) address: scripts/mcp-grafana-launcher.sh names no Grafana of its own and stops without one";

  serverProblems = i: s: let
    where = "servers[${toString i}]"
      + lib.optionalString (isNonEmptyString (s.id or null)) " (${s.id})";
    kind = s.kind or null;
    names = s.names or { };
  in map (p: "${where}: ${p}") (
    if !(builtins.isAttrs s) then [ "must be an object" ] else
      lib.optional (!(isNonEmptyString (s.id or null))) "`id` must be a non-empty string"
      ++ (if builtins.isString kind && launchField ? ${kind} then
            lib.optional (!(isNonEmptyString (s.${launchField.${kind}} or null)))
              "kind \"${kind}\" needs a string `${launchField.${kind}}`"
          else [ "`kind` must be one of: ${lib.concatStringsSep ", " (lib.attrNames launchField)}" ])
      ++ lib.optional (!(builtins.isAttrs names && lib.all builtins.isString (lib.attrValues names)))
        "`names` must map client names to strings"
      ++ lib.optional (s ? role && !(isLabel s.role))
        "`role` must be a label (lowercase letters, digits and hyphens, starting with a letter)"
      ++ lib.optional (s ? role && isLabel s.role && roles != [ ] && !(lib.elem s.role roles))
        "`role` \"${s.role}\" is not the role of any host in hosts/registry.nix (${lib.concatStringsSep ", " roles})"
      ++ lib.optional (s ? host && !(lib.elem s.host hostNames))
        "`host` \"${toString s.host}\" is not declared in hosts/registry.nix"
      ++ lib.optional (!(isNonEmptyString (s.purpose or null) && !(lib.hasInfix "\n" s.purpose)))
        "`purpose` must be a non-empty one-line string"
      ++ signalProblems s
      ++ launchProblems s);

  # Uniqueness is judged only over servers that are themselves well formed,
  # so one bad entry is reported once, not again as a phantom duplicate.
  wellFormed = lib.filter (s: builtins.isAttrs s && isNonEmptyString (s.id or null)
    && builtins.isAttrs (s.names or { })) servers;
  nameIn = client: s: s.names.${client} or s.id;
  hostProblems = host: let
    role = hostRoles.${host} or null;
    visible = lib.filter (s: (s.host or host) == host
      && (role == null || (s.role or role) == role)) wellFormed;
    report = label: xs: lib.optional (dupes xs != [ ])
      "on ${host}, duplicate ${label}: ${lib.concatStringsSep ", " (dupes xs)}";
  in
    report "ids" (map (s: s.id) visible)
    ++ report "agent names" (lib.concatMap (s: lib.optional (builtins.isString (s.agent.name or null)) s.agent.name) visible)
    ++ lib.concatMap (c: report "${c} names" (map (nameIn c) visible)) clients;
in
  if !(builtins.isAttrs registry) then topProblems
  else topProblems
    ++ lib.concatLists (lib.imap0 serverProblems servers)
    ++ lib.concatMap hostProblems hostNames
