# Agent productivity

The flake owns agent settings and one MCP registry. Change `mcp-registry.json`
for servers, host eligibility and approval policy, then run `nix-switch`.
Claude, Codex and agy get client-native configurations from that registry.
Claude, Codex and agy receive approvals for the registered servers; existing
explicit deny/ask rules still take precedence. OAuth consent and macOS privacy
grants remain account/OS state, not Nix configuration.

## Daily workflow

Terminal.app is the terminal on both Macs, with a flake-owned "Warp Dark"
profile and Option sent as Meta. Start `tm` for tmux, whose splits, pane
focus, zoom and window keys sit on Option keys with no prefix (the bindings
are [`hosts/common/home/tmux-keys.conf`](../hosts/common/home/tmux-keys.conf)). Run
`claude-session`, `codex-session` or `agy-session` for a named persistent
session that a phone can attach to as the same process.

Codex defaults to Astra. Bounded searches go to fleet-explorer (Luna), specified
implementation to fleet-implementer (Sol), and review to fleet-reviewer (Terra).
The default unnamed subagent uses Terra; the lead retains integration decisions.
Avoid delegation when its handoff would cost more than doing a trivial edit.
Claude explicitly defaults to Fable, with Sonnet for bounded execution and
Opus for heavier delegated work. These role defaults guide delegation; they
do not guarantee that every task needs a subagent.

Claude uses Auto mode. Codex uses `on-request` with `auto_review` inside its
workspace-write sandbox. Agy uses `proceed-in-sandbox` with its terminal
sandbox enabled. These are different implementations, not a shared bypass
switch: explicit denials, unsupported review requests and host escapes can
still stop for input. Automatic approval review itself may consume model usage.
Codex uses concise reasoning summaries and low output verbosity; errors and
verification evidence must still be reported.

Usage Meter uses three compact groups labeled Cl, Cx and Agy (Claude, Codex and Agy).
Each shows short-window usage above weekly usage, with independent warning
colors. Tooltips use the actual window names: five-hour limits are not called
daily limits, and missing windows are not invented. Exact
percentages stay in the tooltip and the `Quota used` dropdown. Only a stale provider is
dimmed, with a small age dot; collector failures use a warning badge. agy's documented statusline
payload supplies its model quota cache; start an agy CLI session to refresh it.
An unavailable reading is a dash, never an invented zero. The menu provides
provider details and reset information when the provider supplies them.

The official desktop bundle is installed as Codex.app but identifies itself as
ChatGPT in its Info.plist. It supplies the Computer Use runtime; the shared
registry declares its official MCP launcher on both Macs, but only Codex (and
agy, where it is declared) receives it; Claude's configuration never carries it,
and a host without those CLIs generates nothing for it.
Desktop sessions also load app-managed bundled plugins. macOS Accessibility
and Screen Recording consent must be granted locally. Installing the runtime
alone does not prove GUI control.

The Safari panel offers Codex only when the host's hub enables it (a host with `sc.features.codexCli`). It supports
page/tab context and resumed conversations. Its read-only Codex process excludes
user MCP configuration to avoid loading all coding services on each message.
A host without that toggle keeps its Claude-only panel.

## Phone and iPad access

The flake supplies SSH hardening, Mosh and tmux. Connect the phone through
the existing NetBird route and SSH key authentication (any SSH client works;
the key is authorized per device), then run `claude-session`, `codex-session`
or `agy-session` to attach or start the named persistent session. Keep private
keys out of chats and the repository.

Use Mosh + tmux when the phone can reach the host over UDP; SSH + tmux remains
the fallback. If discovery needs an explicit server path, use
`/run/current-system/sw/bin/mosh-server`. Existing tmux mouse support, window
renumbering and 50,000-line history are retained.

## Verification on 2026-09-21

Both host closures and flake lint passed. Agent config tests passed (98
assertions on each supported Bash), as did the 40-check Claude floor and
22-check permission-mode suite. A live strict-config Astra call succeeded.
Skill discovery tests cover fresh hosts, pin updates, user-owned links,
removed managed skills and host gating. Device-side SSH from a phone was not
part of these checks.

## MCP sign-in

Agy uses the registry's stdio OAuth proxy entries for Atlassian, Groww and
INDmoney. They preserve the existing mcp-remote URL spelling and token cache,
so agy bypasses its incompatible native discovery. Claude's
native entries remain unchanged. A proxy can refresh a cached grant; when
consent is missing or revoked it opens the provider's browser flow and captures
the local callback. Do not paste tokens into chats or committed configuration.

Live proxy initialization and tool discovery returned 32 Atlassian tools,
31 Groww tools and 21 INDmoney tools on 2026-09-21. Atlassian and INDmoney
renewed consent through their browser callbacks. Real agy CLI tool calls now
succeed for all three: the Atlassian read-only resource list returned two
resources. Agy sends `server/discover` before MCP initialize;
`scripts/agy-mcp-compat.js` returns the standard method-not-found
response that the proxy omits, then passes the normal stdio exchange through.
A successful config parse alone is not a successful login.

Codex's native Groww discovery rejects the provider's mismatched OAuth issuer
metadata. Its registry entry now uses the same cached proxy as agy;
a real read-only Codex `get_ltp` MCP call completed through that
proxy. Neither client adapter changes Groww's published metadata.

## Research choices

The [video](https://www.youtube.com/watch?v=Ua0APTMVcb8&t=166s) supplies
candidates, not a measured savings guarantee for this fleet. The direct video
page could not be fetched during this audit; its indexed tool list was checked
against the projects' own current repositories on 2026-09-21.

| Tool | Flake decision | Reason |
|---|---|---|
| [Agent Skills](https://github.com/addyosmani/agent-skills) | Deploy all 25 skills to Claude, Codex and Agy (2026-09-27) | Owner asked that everything the flake installs stay active in every agent by default; the pack had been Claude-only with nothing recording that as a decision. Skills only -- the pack's nine slash commands, four persona agents and SessionStart hook have no Codex/agy analogue and stay Claude-only. |
| [ECC](https://github.com/affaan-m/ECC) | Deploy whole as `ecc@skills-dir` without hooks or MCP; rules `common`, `python`, `swift`, `typescript`, `web` (2026-10-02) | Owner's choice of scope. The flake loads a keep-list copy (skills, commands, agents, rules, scripts; about 11 MB), so its roughly 25 node hooks (gateguard edit blocking, Stop-time formatters, per-call observe writes) and its npx chrome-devtools MCP never load, and inline hooks, monitors or `!`-commands fail evaluation; `claude plugin details` reports Hooks (0), MCP servers (0) and about 44.8k always-on tokens per session uncapped. Measured with `/context`: the skill listing is capped at 1% of the window, so it costs +5.9k tokens on Opus 5.5 and turns 340 of 441 listed skills (agent-skills' and the claude.ai ones among them) into names only; the owner kept the default cap. Skills reach Codex and agy like every other pack. |
| [Chisle](https://github.com/JayPokale/Chisle) | Pin and deploy `chisle-review` to Claude, Codex and Agy | On-demand simplification review; no startup injection, settings-writing installer or output-compression hook. Its published savings are upstream results, not this fleet's benchmark. |
| [UI Skills](https://github.com/ibelick/ui-skills) | Pin and deploy `fixing-accessibility` and `fixing-motion-performance` to all three | Focused web UI checks load when relevant. The previous evaluation had missed the actual project. |
| [FWC SwiftUI Skills](https://github.com/FloWritesCode/fwc-swiftui-skills) | Retain the pinned shared pack | Native SwiftUI guidance for the fleet's apps. |
| [Caliper](https://github.com/edonadei/caliper) | Retain CLI and example evaluation | Compare skill-enabled and ablated runs with the same model, task and judge. The materialized example passes `caliper validate`; no end-to-end savings percentage is claimed. |
| [Reticle](https://github.com/reticlehq/reticle) | Project-specific adoption | Needs an instrumented development app and a verified journey. A global install alone cannot prove behavior. |
| [Anti-Slop](https://github.com/dmmulroy/anti-slop) | Project-specific Oxlint rules | Requires a JavaScript/TypeScript lint setup; adding it globally does not check Nix or Swift. |
| [Ouroboros](https://github.com/Q00/ouroboros) | Keep out of the default workflow | Its interview and evaluation pipeline overlaps the existing task workflow and adds model calls. |
| [img2threejs](https://github.com/img2threejs/img2threejs) | Install for a 3D project when needed | Specialized capability, unrelated to ordinary agent sessions. |

Only selected skill directories are deployed, not each repository's installers
or global hooks. Codex symlinks and Agy discovery entries are created on fresh
eligible hosts. Agy pack upgrades replace paths recorded as flake-owned while
preserving unrelated user entries. Claude keeps the existing declarative skill
and plugin deployment. Restart sessions to refresh their skill catalog.
Caliper comparisons consume real model usage and are never automatic hooks.

Agent Skills needed one addition the other cross-CLI packs did not: 8 of its
25 SKILL.md files link a shared `references/<file>.md` outside their own
folder (`../../references/...`, resolved against the pack root), and codex's
fixed one-level `$CODEX_HOME/skills/<name>` discovery flattens each skill out
of that root, so the same relative link that resolves for Claude Code (which
deploys the whole pack tree as one plugin) and for agy (whose one `skills.json`
entry is the pack's real, unflattened `skills/` directory) missed on codex
alone. `scripts/agent-skills-crosscli.sh` now also symlinks
`$CODEX_HOME/references` to the pack's own `references/` directory whenever
one exists beside the linked skills, tracked in the same managed-link state as
the per-skill symlinks and left alone for any other pack or a human's own
directory of that name. Proved against the pinned checkout (`test/agent-skills/
reference-resolution.sh`, plus a one-off run against the real 25-skill pack):
all 17 relative reference links across both codex's and agy's deployments
resolve to a real file. No skill name collides with codex's bundled `.system`
skills, agy's builtin skills, or the other two cross-CLI packs (FWC SwiftUI
Skills, the curated fleet set). Added always-on cost per session for codex and
agy, previously zero for this pack: the 25 skills' `name` + `description`
frontmatter totals about 9.8 KB, roughly 2,450 tokens at four bytes per token
-- Claude Code already carries this cost today.

The largest measured context reduction was shrinking the root CLAUDE.md from
115,881 to 3,709 bytes, preserving the old reference under docs/archive and
routing to subsystem rules on demand. This is a byte reduction, not a claimed
end-to-end token or latency benchmark. Imported Claude-only Codex hooks were
backed up and replaced with an empty native hook floor to remove invalid tool
matchers and repeated trust prompts.

References: [Astra prompt and skill guidance](https://developers.openai.com/blog/rethinking-skills-and-prompts-for-gpt-6-astra),
[Codex subagents](https://learn.chatgpt.com/docs/agent-configuration/subagents),
[agy permissions](https://www.antigravity.google/docs/permissions),
[agy statusline](https://antigravity.google/docs/cli/statusline/),
[Computer Use](https://learn.chatgpt.com/docs/computer-use).

Approval references: [Claude permissions](https://code.claude.com/docs/en/permissions),
[Claude model configuration](https://code.claude.com/docs/en/model-config),
[Codex configuration](https://learn.chatgpt.com/docs/config-file/config-reference),
[Agy CLI permissions](https://www.antigravity.google/docs/cli-permissions).
