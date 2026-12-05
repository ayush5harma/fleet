#!/usr/bin/env bash
# Atlassian, Groww and INDmoney remain declared for manual session use but are
# dormant by default. Claude's project-scope ~/.claude/.mcp.json omits them
# (its user-scope .claude.json lists them disabled per project since
# 2026-09-27: off-servers-listed.sh).
#
# Offline and side-effect-free: the generator runs against a scratch HOME with
# SECRETS_ENC pointed at the repo's ciphertext, so no real config is touched
# and no secret is needed (it falls back to PLACEHOLDER values, which is fine
# -- this suite asserts SHAPE, never a value). Nothing here reaches the
# network or Safari.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GEN="$W/scripts/generate-mcp-config.sh"
# The host names here are invented: no registry reads them. Each Mac renders
# its own fold of the registry: the personal one the shared file and the layer
# its role's module adds (hosts/roles/personal.mcp-registry.json: the brokers
# and the photo library), the work one the shared file alone.
PERSONAL_HOST=testhost
WORK_HOST=workhost
role_of() { if [ "$1" = "$PERSONAL_HOST" ]; then echo personal; else echo work; fi; }
# shellcheck source=test/lib/mcp-registry.sh
. "$W/test/lib/mcp-registry.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
REG="$T/registry-personal.json"; layered_registry "$REG" "$W/hosts/roles/personal.mcp-registry.json"
reg_of() { if [ "$1" = "$PERSONAL_HOST" ]; then echo "$REG"; else echo "$W/mcp-registry.json"; fi; }
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

# The three servers this change is about, under the names the generated Claude
# Code config gives them.
OAUTH_NAMES="atlassian-mcp-server indmoney growwmcp"

# gen <host>: run the generator against a fresh scratch HOME, echo that HOME.
gen() {
  local host="$1" h="$T/home-$1"
  mkdir -p "$h/.claude"
  printf '{}\n' > "$h/.claude.json"
  HOME="$h" SECRETS_ENC="$W/secrets.env.age" bash "$GEN" "$host" "$(role_of "$host")" "$(reg_of "$host")" >"$T/gen-$host.log" 2>&1
  printf '%s' "$h"
}

for host in "$PERSONAL_HOST" "$WORK_HOST"; do
  H="$(gen "$host")"
  CC="$H/.claude/.mcp.json"

  if [ ! -f "$CC" ]; then
    bad "$host: no Claude Code config was written"; continue
  fi
  jq -e . "$CC" >/dev/null 2>&1 && ok "$host: Claude Code config is valid JSON" \
    || bad "$host: Claude Code config is not valid JSON"

  for name in $OAUTH_NAMES; do
    if jq -e --arg n "$name" '.mcpServers | has($n)' "$CC" >/dev/null 2>&1; then
      bad "$host/$name: disabled server is present in Claude Code config"
    else
      ok "$host/$name: disabled server is absent from Claude Code config"
    fi
  done

  # The finance pair must NOT be on the work host at all.
  if [ "$host" != "$PERSONAL_HOST" ]; then
    for name in indmoney growwmcp; do
      if jq -e --arg n "$name" '.mcpServers | has($n)' "$CC" >/dev/null 2>&1; then
        bad "$host/$name: a personal finance server is configured on the work host"
      else
        ok "$host/$name: correctly absent from the work host"
      fi
    done
  fi

done

# The local/remote split (owner decision on PR #108, 2026-09-26): only local
# stdio servers with no env block stay on (Safari, Apple, context7); every
# remote, bearer or env-configured server is off and enabled per session.
H="$T/home-$PERSONAL_HOST"
jq -e '.mcpServers | keys == ["apple","apple-events","claude-safari","context7","safari-cleanroom"]' "$H/.claude/.mcp.json" >/dev/null 2>&1 \
  && ok "the personal Mac: Claude Code default config holds exactly the local servers" \
  || bad "the personal Mac: Claude Code default config is not exactly the local set"
CAT="$H/.config/system-config/mcp/claude"
[ -f "$CAT/claude-safari.json" ] && [ -f "$CAT/indmoney.json" ] \
  && jq -e '.mcpServers | keys == ["claude-safari"]' "$CAT/claude-safari.json" >/dev/null 2>&1 \
  && ok "the personal Mac: per-session Claude catalog holds one server per file" \
  || bad "the personal Mac: per-session Claude catalog is missing or malformed"

# A host switch in the same HOME must drop the finance servers' catalog files:
# a stale copy would keep a server (and any inlined token) outside rotation.
HOME="$H" SECRETS_ENC="$W/secrets.env.age" bash "$GEN" "$WORK_HOST" work >"$T/gen-switch.log" 2>&1
[ ! -e "$CAT/indmoney.json" ] && [ ! -e "$CAT/growwmcp.json" ] && [ -f "$CAT/atlassian.json" ] \
  && jq -e '.mcpServers | has("indmoney") | not' "$CAT/all.json" >/dev/null 2>&1 \
  && ok "host switch: finance catalog files removed, Atlassian kept" \
  || bad "host switch: stale finance catalog files survived"

# ── Secrets are read when a server starts, never written (2026-11-30) ───────
# GitHub's token and Prometheus's login used to be decrypted by the generator
# and written into every client's file. Plant a READABLE secrets file full of
# credential-shaped values, run the generator for each host with both agent
# tools declared (so every output file exists), and require that not one value,
# credential shape or credential variable name lands under HOME. The scan covers
# Claude's two logins, the codex and agy configs and every catalog file.
# shellcheck source=plant-secrets.sh
. "$W/test/mcp/plant-secrets.sh"
if plant_secrets "$T/plant"; then
  for host in "$PERSONAL_HOST" "$WORK_HOST"; do
    PH="$T/plant-home-$host"
    mkdir -p "$PH/.claude"; printf '{}\n' > "$PH/.claude.json"
    HOME="$PH" SECRETS_ENC="$T/plant/secrets.env.age" AGE_KEY_FILE="$T/plant/key.txt" \
      SC_PATHS_ENV="$T/no-such-paths.env" SC_CODEX_CLI=1 SC_ANTIGRAVITY_CLI=1 \
      bash "$GEN" "$host" "$(role_of "$host")" >"$T/gen-plant-$host.log" 2>&1
    [ -s "$PH/.claude/.mcp.json" ] && [ -d "$PH/.config/system-config/mcp/claude" ] \
      || bad "$host: the generator wrote nothing under the planted-secrets HOME"
    leaks="$(credential_leaks "$PH")"
    [ -z "$leaks" ] \
      && ok "$host: no generated file holds a credential, though a readable secrets file held them all" \
      || bad "$host: a credential reached a generated file: $(printf '%s' "$leaks" | tr '\n' ';')"
  done
  # What it replaced: the generator must not even try to decrypt now.
  grep -qE '^secrets:|WARNING: secrets' "$T/gen-plant-$PERSONAL_HOST.log" "$T/gen-$PERSONAL_HOST.log" \
    && bad "the generator still talks to the secrets machinery" \
    || ok "the generator reads no secret at all (no secrets warning, with the key readable or not)"
else
  printf '  SKIP  age is not on PATH, so no credential could be planted\n'
fi

# A stale marker from the days of PLACEHOLDER configs is removed, since nothing
# writes it any more and `pending` would otherwise report it for ever.
SH="$T/home-stale-marker"; mkdir -p "$SH/.claude" "$SH/.cache/system-config"
printf '{}\n' > "$SH/.claude.json"; : > "$SH/.cache/system-config/mcp-config.secrets-missing"
HOME="$SH" SECRETS_ENC="$W/secrets.env.age" SC_PATHS_ENV="$T/no-such-paths.env" bash "$GEN" "$PERSONAL_HOST" personal >"$T/gen-stale.log" 2>&1
[ ! -e "$SH/.cache/system-config/mcp-config.secrets-missing" ] \
  && ok "a leftover secrets-missing marker is cleared" || bad "a leftover secrets-missing marker survived"

# ── Single sign-in, on both hosts (details: test/agentic-clis/generated-configs.sh) ──
# Atlassian exists on both Macs, so both logins of both Macs get the shared
# mcp-remote entry, under the name the permission rules already match, and the
# sign-in folder is the absolute path of THAT home's .mcp-auth.
for host in "$PERSONAL_HOST" "$WORK_HOST"; do
  H="$T/home-$host"
  for f in "$H/.claude.json" "$H/.claude-personal/.claude.json"; do
    [ -f "$f" ] || { bad "$host: $f was not written"; continue; }
    jq -e --arg d "$H/.mcp-auth" '.mcpServers["atlassian-mcp-server"]
        | .type == "stdio" and (.args | any(startswith("mcp-remote@"))) and .env.MCP_REMOTE_CONFIG_DIR == $d and (.env.MCP_REMOTE_CONFIG_DIR | startswith("/"))' "$f" >/dev/null 2>&1 \
      && ok "$host: $(basename "$(dirname "$f")") signs Atlassian in through the shared folder" \
      || bad "$host: $(basename "$(dirname "$f")") has no shared mcp-remote entry for Atlassian"
  done
  jq -e '.mcpServers | has("atlassian-mcp-server") | not' "$H/.claude/.mcp.json" >/dev/null 2>&1 \
    && ok "$host: Atlassian stays off by default (absent from the project-scope file)" \
    || bad "$host: Atlassian reached the always-on file"
  grep -qx 'atlassian-mcp-server' "$H/.config/system-config/mcp/claude/off.txt" \
    && ok "$host: Atlassian is still on the off list, so it is disabled per project" \
    || bad "$host: Atlassian is not on the off list"
done

# ── Where the role comes from, and what happens without one ─────────────────
# Every run above names the role as the second argument, as the activation and
# the mcp-refresh alias do. mcp-remote-latest.sh and a run by hand pass the host
# alone: the role is then SC_ROLE from paths.env, and a Mac that has neither
# must get no role-gated server at all. No shipped server carries a `role` gate
# since the personal role's moved to its layer (2026-12-03), so the gate is put
# on three servers of a copy; the run finds it where a run with one argument
# looks first, the file the last switch linked into the home.
GATED="growwmcp indmoney google-photos"
GATED_REG="$T/registry-gated.json"
jq '(.servers[] | select(.id == "growwmcp" or .id == "indmoney" or .id == "google-photos")).role = "personal"' "$REG" > "$GATED_REG"
# role_run <tag> <paths.env line or ""> [generator]: one argument, a scratch HOME.
role_run() {
  local h="$T/home-role-$1"; mkdir -p "$h/.claude"; printf '{}\n' > "$h/.claude.json"
  local pe="$T/no-such-paths.env"
  [ -z "$2" ] || { pe="$T/paths-$1.env"; printf '%s\n' "$2" > "$pe"; }
  mkdir -p "$h/.config/system-config"; cp "${ROLE_REG:-$GATED_REG}" "$h/.config/system-config/mcp-registry.json"
  HOME="$h" SECRETS_ENC="$W/secrets.env.age" SC_PATHS_ENV="$pe" bash "${3:-$GEN}" "$PERSONAL_HOST" >"$T/gen-role-$1.log" 2>&1
  printf '%s' "$h/.config/system-config/mcp/claude"
}
have() { local n=0 id; for id in $GATED; do [ -f "$1/$id.json" ] && n=$((n+1)); done; printf '%s' "$n"; }
C="$(role_run env-personal "SC_ROLE='personal'")"
[ "$(have "$C")" = 3 ] && ok "host argument only, paths.env says personal: the three personal servers are rendered" \
  || bad "host argument only, paths.env says personal: $(have "$C") of 3 personal servers rendered"
C="$(role_run env-work "SC_ROLE='work'")"
[ "$(have "$C")" = 0 ] && [ -f "$C/context7.json" ] && ok "host argument only, paths.env says work: none of them, the ungated ones still there" \
  || bad "host argument only, paths.env says work: $(have "$C") personal servers rendered (or nothing was)"
C="$(role_run none "")"
[ "$(have "$C")" = 0 ] && [ -f "$C/context7.json" ] && ok "no role anywhere: no role-gated server, the ungated ones still there" \
  || bad "no role anywhere: $(have "$C") personal servers rendered (or nothing was)"

# A gate is judged by its PRESENCE: a role that is null, false or empty is a
# typo, and a typo must close the server on every Mac rather than open it.
for bad_role in null false '""'; do
  D="$T/doctored-$bad_role"; mkdir -p "$D"
  cp -R "$W/scripts" "$D/scripts"; cp "$W/codex-config.base.toml" "$W/agy-settings.base.json" "$W/model-brain.json" "$W/mcp-package-floors.json" "$D/" 2>/dev/null
  jq --argjson r "$bad_role" '(.servers[] | select(.id == "indmoney")).role = $r' "$REG" > "$D/mcp-registry.json"
  for said in "SC_ROLE='personal'" "SC_ROLE='work'" ""; do
    C="$(ROLE_REG="$D/mcp-registry.json" role_run "bad-$bad_role-${said:+set}${said#SC_ROLE=}" "$said" "$D/scripts/generate-mcp-config.sh")"
    [ -f "$C/context7.json" ] && [ ! -f "$C/indmoney.json" ] \
      && ok "role $bad_role on a server, this Mac ${said:-declaring no role}: the server is not rendered" \
      || bad "role $bad_role on a server, this Mac ${said:-declaring no role}: it was rendered (or nothing was)"
  done
done

# ── Which registry is rendered ──────────────────────────────────────────────
# A host may get servers on top of the shared file (sc.mcp.registryLayers);
# the fold is Nix's and the generator is handed its result: as the third
# argument by the activation and the mcp-refresh alias, and for a run with
# fewer arguments (mcp-remote-latest.sh, pending's command, a run by hand)
# as the file the last switch linked into this home. Only with neither does
# it read the file beside the script. A registry that was named and cannot be
# read ends the run: falling back to the shared file would write every
# client's config without the host's own servers.
with_server() { # with_server ID: the committed registry plus one always-on local server
  jq --arg id "$1" '.servers += [(.servers[] | select(.id == "context7") | del(.names) | .id = $id)]' "$W/mcp-registry.json"
}
HOME_REG=".config/system-config/mcp-registry.json"
# reg_run TAG [THIRD-ARG]: the home is $T/home-reg-TAG, prepared by the caller.
reg_run() {
  local h="$T/home-reg-$1"; mkdir -p "$h/.claude"; [ -f "$h/.claude.json" ] || printf '{}\n' > "$h/.claude.json"
  HOME="$h" SECRETS_ENC="$W/secrets.env.age" SC_PATHS_ENV="$T/no-such-paths.env" \
    bash "$GEN" "$PERSONAL_HOST" personal ${2+"$2"} >"$T/gen-reg-$1.log" 2>&1
  REG_RC=$?
  C="$h/.config/system-config/mcp/claude"
}
with_server fromarg > "$T/arg-registry.json"

reg_run arg "$T/arg-registry.json"
[ "$REG_RC" = 0 ] && [ -f "$C/fromarg.json" ] && [ -f "$C/context7.json" ] \
  && ok "a registry named as the third argument is the one rendered" \
  || bad "a registry named as the third argument: rc=$REG_RC, its server $([ -f "$C/fromarg.json" ] && echo rendered || echo missing)"
grep -qF "$T/arg-registry.json" "$T/gen-reg-arg.log" \
  && ok "and the run says which registry it read" || bad "the run does not say which registry it read"

mkdir -p "$T/home-reg-home/.config/system-config"; with_server fromhome > "$T/home-reg-home/$HOME_REG"
reg_run home
[ "$REG_RC" = 0 ] && [ -f "$C/fromhome.json" ] \
  && ok "no third argument: the registry the switch linked into this home" \
  || bad "no third argument, a registry linked into this home: rc=$REG_RC, its server $([ -f "$C/fromhome.json" ] && echo rendered || echo missing)"

mkdir -p "$T/home-reg-both/.config/system-config"; with_server fromhome > "$T/home-reg-both/$HOME_REG"
reg_run both "$T/arg-registry.json"
[ -f "$C/fromarg.json" ] && [ ! -f "$C/fromhome.json" ] \
  && ok "both: the argument wins" || bad "both: the argument did not win"

reg_run neither
[ "$REG_RC" = 0 ] && [ -f "$C/context7.json" ] && [ ! -f "$C/fromarg.json" ] && [ ! -f "$C/fromhome.json" ] \
  && ok "neither: the file beside the script" || bad "neither: rc=$REG_RC (or a server from nowhere)"

mkdir -p "$T/home-reg-empty/.config/system-config"; with_server fromhome > "$T/home-reg-empty/$HOME_REG"
reg_run empty ""
[ "$REG_RC" = 0 ] && [ -f "$C/fromhome.json" ] \
  && ok "an empty third argument counts as none" || bad "an empty third argument: rc=$REG_RC"

# A named registry that cannot be read: the run ends, names the file, and the
# config a client is using stays as it was.
for kind in missing broken; do
  h="$T/home-reg-arg-$kind"; mkdir -p "$h/.claude"; printf '{"mcpServers":{"kept":{"command":"x"}}}\n' > "$h/.claude/.mcp.json"
  named="$T/$kind-registry.json"; [ "$kind" = missing ] || printf '{"servers":[' > "$named"
  reg_run "arg-$kind" "$named"
  [ "$REG_RC" != 0 ] && grep -qF "$named" "$T/gen-reg-arg-$kind.log" \
    && ok "a $kind registry as the third argument ends the run and is named" \
    || bad "a $kind registry as the third argument: rc=$REG_RC"
  [ "$(jq -c '.mcpServers | keys' "$h/.claude/.mcp.json" 2>/dev/null)" = '["kept"]' ] && [ ! -d "$C" ] \
    && ok "...and nothing a client reads was rewritten" || bad "...a $kind registry still rewrote a client's config"
done
h="$T/home-reg-home-broken"; mkdir -p "$h/.claude" "$h/.config/system-config"
printf '{"mcpServers":{"kept":{"command":"x"}}}\n' > "$h/.claude/.mcp.json"; printf '{"servers":[' > "$h/$HOME_REG"
reg_run home-broken
[ "$REG_RC" != 0 ] && [ "$(jq -c '.mcpServers | keys' "$h/.claude/.mcp.json" 2>/dev/null)" = '["kept"]' ] \
  && ok "a broken registry linked into this home ends the run too (no quiet fall back to the shared file)" \
  || bad "a broken registry linked into this home: rc=$REG_RC"
# A dangling link is what a collected store path leaves behind.
h="$T/home-reg-home-dangling"; mkdir -p "$h/.claude" "$h/.config/system-config"; ln -s "$T/collected-registry.json" "$h/$HOME_REG"
reg_run home-dangling
[ "$REG_RC" != 0 ] && ok "a dangling link in this home ends the run" || bad "a dangling link in this home: rc=$REG_RC"

printf '  %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
