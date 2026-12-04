# Security policy

## Reporting a vulnerability

Please report security problems privately, through GitHub's private
vulnerability reporting: on
[ayush5harma/fleet](https://github.com/ayush5harma/fleet), open the
**Security** tab and choose **Report a vulnerability**
([direct link](https://github.com/ayush5harma/fleet/security/advisories/new)).
Do not open a public issue or pull request for it.

Include what you found, the file and revision, how to reproduce it, and what
an attacker could do with it. The report stays private between you and the
maintainer until a fix is ready; the advisory is then published, with credit
to you unless you prefer otherwise.

## Scope

In scope: anything in this repository that runs on a Mac it configures, in
particular

- the activation scripts, which run as root during a switch;
- the secrets pipeline (`scripts/lib/secrets.sh`, `secrets-edit`,
  `restore-secrets`, `sync-credentials`, `mcp-secret-launcher`), including
  any path by which plaintext could reach a log, a command line or a
  world-readable file;
- the installers (`scripts/fetch-installers.sh`, `scripts/install-apps.sh`),
  which download and install software, some of it as root;
- generated agent settings and MCP configuration that could grant a tool
  more than it declares;
- the remote-shell hardening (`hosts/common/remote-shell.nix`).

Out of scope: vulnerabilities in the upstream projects fleet uses (nixpkgs,
nix-darwin, Home Manager, the agent CLIs, the vendor apps); report those to
their maintainers. A configuration choice that is documented and deliberate
is not a vulnerability, though a better default is welcome as an ordinary
issue.

## Supported versions

Only the latest commit on `main` is supported.
