# Contributing to fleet

Thank you for looking. fleet started as one person's working Mac
configuration and is developed here, in the open: the maintainer's own Macs
build from this repository's `main`, with a private settings folder that adds
their hosts, secrets and work material (since December 2026; a private fork
did that before). So the bar for a change is that it keeps
working on real Macs: prove it, keep it small, and keep it free of anything
personal.

## Before you start

- Everyone taking part follows the [code of conduct](CODE_OF_CONDUCT.md).

- **Open an issue first** for anything beyond a typo: what is wrong or
  missing, how you noticed, and what you propose. A change that has been
  agreed in an issue is much easier to review.
- One issue, one branch, one pull request. Keep the diff to the task;
  refactors, renames and drive-by cleanups are their own pull requests.
- Read the module you are changing and its tests before you edit. Comments in
  this repository record why a decision was made and what was measured;
  keep them true when you change the code.

Until 22 December 2026 fleet was developed in a private repository and
exported here. A bare issue or pull request number in a code comment (for
example "issue #301", "PR #213") is from that repository and cannot be
followed; the comment beside it carries the reasoning. Refer to this
repository's own issues and pull requests as `ayush5harma/fleet#12`, so the two cannot be
confused.

## Running the checks

You do not need a Mac to send a change: every pull request, from a fork too,
gets the `ci` workflow (a first-time contributor's run waits for the
maintainer to approve it). Its Linux job lints and evaluates every host; its
macOS jobs build the checks a Linux runner cannot and run the offline suites.
It uses no secret. To run the same things yourself you need Nix, and an Apple-silicon
Mac for the `aarch64-darwin` builds (no switch needed):

```sh
nix flake check --no-build                  # every host and check evaluates
nix flake check                             # evaluate and build every check
nix build --no-link .#checks.aarch64-darwin.lint          # statix, deadnix, shellcheck
nix build --no-link .#checks.aarch64-darwin.mcp-registry  # the MCP registry is well formed
nix build --no-link .#checks.aarch64-darwin.bootstrap-block
nix build --no-link .#checks.aarch64-darwin.launchd-names
nix build --no-link .#checks.aarch64-darwin.local-bin-libs
```

A machine that has never built fleet can stop that first command with
`path ... is not valid`: it evaluates read-only, and one filtered source is
not in the store yet. Evaluate the way CI's `eval` job does instead:

```sh
nix eval --json .#checks --apply 'builtins.mapAttrs (_: builtins.mapAttrs (_: c: c.drvPath))'
```

On a Mac that has switched, `nix-check` runs the evaluation and the lint and
leak checks in one go.

For a changed file:

```sh
bash -n path/to/script.sh
shellcheck -S warning -x path/to/script.sh
nix shell --inputs-from . nixpkgs#statix nixpkgs#deadnix -c sh -c 'statix check . && deadnix --fail .'
```

## Tests

Most folders under `test/` are one area's offline suite with a `run-all.sh`
(a few hold single scripts, which `.github/workflows/ci.yml` runs by name):

```sh
bash test/fleet/run-all.sh
bash test/host-registry/run-all.sh
```

Run the suite for every area your change touches, and add to it: where there
is logic, write the test that fails without your change first. Tests run
against scratch directories and stub tools, never your real home, launchd,
keychain, `/Applications`, iCloud or Drive. A test never spells a real
hostname, user or account; invent one (`testhost`, `owner@example.com`), or,
for a test that evaluates the real flake, source `test/lib/hosts.sh` and use
its `REG_*` variables. CI runs the host-independent suites listed in
`.github/workflows/ci.yml`.

The suites were written on the maintainer's own two Macs, and in this
repository they run against the template registry: one host, `example`, and no
work account. A case that is only meaningful on a declared work Mac, or on the
maintainer's private work layer, prints `SKIP` with its reason (a skip is not a
pass, and a suite that cannot run at all exits 77, which CI treats as a
failure); a case about the work account itself invents one
(`staff@corp.example`) in a scratch owner file. A test that fails here and
passes on the maintainer's Macs, or the other way round, is a bug in the test:
say so in the issue.

Then prove the change by its effect, not by an exit status: build the host
(`nix build --no-link .#darwinConfigurations.<host>.system`), and when you
can, switch a Mac you can afford to and look at the result. Say plainly in
the pull request what you verified and what you could not.

## Pull requests

Opening one fills in the [pull request template](.github/PULL_REQUEST_TEMPLATE.md):
what changed, how you verified it and which suites ran. Bugs and ideas have
templates too ([bug report](.github/ISSUE_TEMPLATE/bug_report.md), [feature
request](.github/ISSUE_TEMPLATE/feature_request.md)).

- Base the branch on `main`; never force-push a branch under review.
- Commit messages say why the change is needed, not only what it does.
- The pull request description carries the issue it closes, what changed,
  the commands you ran with their results, and what was not verified.
- A change meant for one role should leave every other role's hosts as they
  were; build one before and after and compare them with `nvd diff` when in
  doubt (`system.drvPath` changes with every commit).
- Read "What must not come back" in [CLAUDE.md](CLAUDE.md), whether or not you
  work with an agent: it lists the failures this repository has had and the
  suite that catches each.
- No emoji in code, comments, documentation or commits.

## No secrets, no personal details

- Never commit a secret, a key, a token or a plaintext credential file, and
  never put one in a command line, a log or a test fixture. Credentials go
  through `secrets.env.age` ([docs/secrets.md](docs/secrets.md)).
- Shared modules and scripts never name a host, a person, an account or an
  employer. A value that differs between people belongs in
  `hosts/owner.nix`, `hosts/registry.nix` or a host's own folder, and code
  reads it from there (modules take the `owner` and `paths` arguments;
  scripts read `/etc/system-config/paths.env`). A behaviour that differs
  between Macs is a toggle in `hosts/common/sc.nix`, never a test of a
  hostname or a role name.

### The leak check

`scripts/public-tree-check.sh` counts every mention, in a tree, of the words
that identify a person: the host names, users and accounts of their registry
and owner file, plus a list in a `public-tree.json` beside the flake for what
those cannot supply (an employer's name, say). That file lives in a private
fork, never here, so in this repository `checks.public-tree` passes
trivially. The maintainer's clone runs the check from a pre-push hook
on everything it sends here, and their fork runs it on every merge of this
repository's `main`. It cannot know your names: keep your own hosts, users
and accounts out of what you send, and say so in the pull request if a
fixture needs a real-looking one.

If you keep such a fork, mind six paths when you merge `main` into it: the
registry (`hosts/registry.nix`), the owner file (`hosts/owner.nix`),
`repos.json`, `CLAUDE.md`, `AGENTS.md` and `hosts/example/` are examples
here and your real files there. git merges a change to an example into your
real file without a conflict whenever the two edits touch different lines,
so put those paths back to your side after every merge and take over by hand
what applies; the same examples are kept under `template/`, where
`test/public-template` holds the two copies equal.

## Security issues

Do not open a public issue for a vulnerability; see [SECURITY.md](SECURITY.md).

## Licence

By contributing you agree that your contribution is licensed under the
[MIT licence](LICENSE) of this repository.
