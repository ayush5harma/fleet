#!/usr/bin/env bash
# Terminal.app as the flake's terminal (replaces Ghostty, 2026-12-01):
#
#   1. scripts/terminal-profile.py: the profile parses, holds every key the
#      owner's conditions need (opaque, no blur, no dimming, no image, Option as
#      Meta, TERM, large scrollback) and the Warp dark palette, and two runs
#      print the same bytes (nothing pasted, everything regenerable);
#   2. the NSKeyedArchiver data is real: AppKit's own NSKeyedUnarchiver decodes
#      the colours and the font (macOS only; skipped elsewhere and said so);
#   3. scripts/terminal-defaults.sh against a SCRATCH preferences file (never
#      com.apple.Terminal): the profile lands, the owner's own profile and the
#      built-ins survive, it becomes both the default and the startup profile,
#      a second run changes nothing, a hand-edit of the flake's profile is
#      put back;
#   4. hosts/common/home/tmux-keys.conf loads in an isolated tmux server and
#      binds the keys, new panes and windows keep the current directory, and
#      no key collides with the zsh and Claude Code Option bindings in use.
#   5-7. hosts/common/home/terminal-tmux.zsh, in terminal-tmux.py (it needs
#      ptys): the first window makes `main`, every other one gets its own
#      session and never attaches one that exists (typed-ahead text stays in
#      the new window), and every way tmux can end leaves a prompt or a closed
#      window; then that the flake puts the hook last in ~/.zshrc;
#   8. scripts/tmux-snapshot.sh and the hook's restore step, in
#      tmux-snapshot.py: a window's panes come back after the server has gone,
#      nothing is half-built or overwritten when they cannot, and the flake
#      deploys the command and its every-minute agent with the toggle.
#
# tmux is required (sections 4 to 8 are about it): without it this fails, it
# does not skip. python3, jq and /bin/zsh are needed too; without nix the
# checks on the flake are skipped, and say so.
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'tmux -L "terminal-test-$$" kill-server 2>/dev/null; rm -rf "$T"' EXIT
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf '  PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }

# What the flake makes with terminalTmux forced one way or the other, as JSON.
# Forced, because a tree's one declared host may have it either way: the
# example host here has it off, so the tmux.conf check failed and no check of
# the toggle being on could run (measured 2026-12-22 at a74daca).
nix_here=0 with_toggle="" without_toggle=""
if command -v nix >/dev/null 2>&1 && [ "${TERMINAL_TEST_NIX:-1}" = 1 ] && . "$ROOT/test/lib/hosts.sh"; then
  nix_here=1
  # The two XDG directories are moved, to see the agent follow them.
  wiring() {  # wiring <true|false>
    nix eval --json "$ROOT#darwinConfigurations.\"$REG_ANY\"" --apply "s: let
        hm = (s.extendModules { modules = [ ({ lib, ... }: {
          sc.features.terminalTmux = lib.mkForce $1;
          home-manager.users.\"$REG_USER\".xdg.stateHome = lib.mkForce \"/moved/state\";
          home-manager.users.\"$REG_USER\".xdg.configHome = lib.mkForce \"/moved/config\";
        }) ]; }).config.home-manager.users.\"$REG_USER\";
        a = hm.launchd.agents;
      in {
        init = hm.programs.zsh.initContent;
        tmux = (hm.home.file.\".config/tmux/tmux.conf\" or { text = \"\"; }).text;
        agent = if a ? tmux-snapshot then let c = a.tmux-snapshot.config; in [ a.tmux-snapshot.enable c.Label c.StartInterval c.StandardOutPath (builtins.elemAt c.ProgramArguments 1) ] else false;
        deployed = hm.home.file ? \".local/bin/tmux-snapshot\";
        env = if a ? tmux-snapshot then let e = a.tmux-snapshot.config.EnvironmentVariables; in [ (e.XDG_STATE_HOME or \"\") (e.XDG_CONFIG_HOME or \"\") ] else false;
      }" 2>/dev/null
  }
  with_toggle="$(wiring true)"
  without_toggle="$(wiring false)"
fi

GEN="$ROOT/scripts/terminal-profile.py"
DEFS="$ROOT/scripts/terminal-defaults.sh"
KEYS="$ROOT/hosts/common/home/tmux-keys.conf"
NAME="Warp Dark"

echo "================ 1. the generated profile ================================"
python3 -I "$GEN" --name "$NAME" > "$T/profile.plist" || bad "the generator failed"
python3 -I "$GEN" --name "$NAME" > "$T/profile2.plist"
cmp -s "$T/profile.plist" "$T/profile2.plist" && ok "two runs print identical bytes" || bad "the output is not reproducible"
/usr/bin/plutil -lint "$T/profile.plist" >/dev/null 2>&1 && ok "plutil accepts it" || bad "plutil rejects it"

cat > "$T/check.py" <<'PY'
import plistlib, sys
p = plistlib.load(open(sys.argv[1], "rb"))
fail = []
def want(key, value):
    if p.get(key) != value:
        fail.append(f"{key}: want {value!r}, got {p.get(key)!r}")
def nsrgb(key):
    a = plistlib.loads(p[key])
    comps = a["$objects"][1]["NSRGB"].rstrip(b"\x00").split()
    return tuple(round(float(c) * 255) for c in comps[:3]), float(comps[3])
want("name", "Warp Dark"); want("type", "Window Settings")
want("useOptionAsMetaKey", True)
want("TerminalType", "xterm-256color")
want("BackgroundBlur", 0.0); want("BackgroundBlurInactive", 0.0)
want("BackgroundAlphaInactive", 1.0); want("BackgroundSettingsForInactiveWindows", False)
want("FontAntialias", True); want("FontHeightSpacing", 1.0)
want("shellExitAction", 1); want("Bell", False)
# The title tmux gives, not the command and its arguments (2026-12-28).
for k in ("ShowActiveProcessInTitle", "ShowActiveProcessArgumentsInTitle",
          "ShowActiveProcessInTabTitle", "ShowActiveProcessArgumentsInTabTitle",
          "ShowShellCommandInTitle", "ShowCommandKeyInTitle",
          "ShowComponentsWhenTabHasCustomTitle"):
    want(k, False)
want("ShouldLimitScrollback", True)
if p.get("ScrollbackLines", 0) < 10000:
    fail.append("scrollback is not large")
for k in p:
    if "Image" in k:
        fail.append(f"a background image key is set: {k}")
palette = {
    "BackgroundColor": (0, 0, 0), "TextColor": (255, 255, 255), "CursorColor": (0, 194, 255),
    "ANSIBlackColor": (0x61, 0x61, 0x61), "ANSIRedColor": (0xff, 0x82, 0x72),
    "ANSIGreenColor": (0xb4, 0xfa, 0x72), "ANSIYellowColor": (0xfe, 0xfd, 0xc2),
    "ANSIBlueColor": (0xa5, 0xd5, 0xfe), "ANSIMagentaColor": (0xff, 0x8f, 0xfd),
    "ANSICyanColor": (0xd0, 0xd1, 0xfe), "ANSIWhiteColor": (0xf1, 0xf1, 0xf1),
    "ANSIBrightBlackColor": (0x8e, 0x8e, 0x8e), "ANSIBrightRedColor": (0xff, 0xc4, 0xbd),
    "ANSIBrightGreenColor": (0xd6, 0xfc, 0xb9), "ANSIBrightYellowColor": (0xfe, 0xfd, 0xd5),
    "ANSIBrightBlueColor": (0xc1, 0xe3, 0xfe), "ANSIBrightMagentaColor": (0xff, 0xb1, 0xfe),
    "ANSIBrightCyanColor": (0xe5, 0xe6, 0xfe), "ANSIBrightWhiteColor": (0xfe, 0xff, 0xff),
}
for k, rgb in palette.items():
    got, alpha = nsrgb(k)
    if got != rgb:
        fail.append(f"{k}: want {rgb}, got {got}")
    if alpha != 1.0:
        fail.append(f"{k}: alpha {alpha}, the profile must be opaque")
font = plistlib.loads(p["Font"])["$objects"]
if font[2] != "JetBrainsMonoNFM-Regular":
    fail.append(f"font: {font[2]}")
print("\n".join(fail))
sys.exit(1 if fail else 0)
PY
out="$(python3 -I "$T/check.py" "$T/profile.plist")" && ok "every required key and the whole Warp dark palette" || bad "profile content: $out"

echo "================ 2. AppKit decodes the archives ==========================="
if [ -x /usr/bin/osascript ] && [ "$(uname)" = Darwin ]; then
  cat > "$T/decode.js" <<'JS'
ObjC.import("AppKit"); ObjC.import("Foundation");
function run(argv) {
  var d = $.NSDictionary.dictionaryWithContentsOfFile(argv[0]);
  function unarchive(key) {
    return $.NSKeyedUnarchiver.unarchiveObjectWithData(d.objectForKey(key));
  }
  var c = unarchive("ANSIGreenColor").colorUsingColorSpace($.NSColorSpace.genericRGBColorSpace);
  var f = unarchive("Font");
  var bg = unarchive("BackgroundColor");
  return [ObjC.unwrap(f.fontName), f.pointSize, bg.alphaComponent, Math.round(c.greenComponent * 100)].join(" ");
}
JS
  out="$(osascript -l JavaScript "$T/decode.js" "$T/profile.plist" 2>&1)"
  says "NSFont: the PostScript name survives a real NSKeyedUnarchiver" "$out" "JetBrainsMonoNFM-Regular 13"
  says "NSColor: the background decodes as fully opaque"               "$out" " 1 "
  case "$out" in *" 9"?|*" 100") ok "NSColor: the green decodes to a bright green" ;; *) bad "NSColor green: $out" ;; esac
else
  echo "  SKIP  not macOS: AppKit is not available"
fi

echo "================ 3. terminal-defaults.sh (scratch domain) ================="
DOM="$T/scratch-terminal"      # defaults takes a plist path as a domain
# The owner's state before: his own profile, Apple's Clear Dark, Clear Dark as default.
/usr/bin/defaults write "$DOM" "Window Settings" -dict \
  "Mine" '<dict><key>name</key><string>Mine</string><key>type</key><string>Window Settings</string></dict>' \
  "Clear Dark" '<dict><key>name</key><string>Clear Dark</string><key>type</key><string>Window Settings</string></dict>'
/usr/bin/defaults write "$DOM" "Default Window Settings" -string "Clear Dark"
/usr/bin/defaults write "$DOM" "Startup Window Settings" -string "Clear Dark"
/usr/bin/defaults write "$DOM" "SecureKeyboardEntry" -int 1

out="$(TERMINAL_DEFAULTS_DOMAIN="$DOM" bash "$DEFS" "$T/profile.plist" "$NAME" 2>&1)"; rc=$?
is   "first run exits 0"                       "$rc" "0"
says "first run says it applied the profile"   "$out" "profile 'Warp Dark' applied"
is   "Default Window Settings is the profile"  "$(/usr/bin/defaults read "$DOM" "Default Window Settings")" "$NAME"
is   "Startup Window Settings is the profile"  "$(/usr/bin/defaults read "$DOM" "Startup Window Settings")" "$NAME"
/usr/bin/defaults export "$DOM" - > "$T/after.plist"
/usr/bin/plutil -extract 'Window Settings.Mine.name' raw "$T/after.plist" 2>/dev/null | grep -qx Mine \
  && ok "the owner's own profile survived" || bad "the owner's own profile is gone"
/usr/bin/plutil -extract 'Window Settings.Clear Dark.name' raw "$T/after.plist" 2>/dev/null | grep -qx "Clear Dark" \
  && ok "Apple's built-in survived" || bad "Clear Dark is gone"
is   "keys outside the profile are untouched"  "$(/usr/bin/defaults read "$DOM" SecureKeyboardEntry)" "1"
is   "the stored profile is the generated one" \
     "$(/usr/bin/plutil -extract "Window Settings.$NAME" xml1 -o - "$T/after.plist" | md5)" \
     "$(/usr/bin/plutil -convert xml1 -o - "$T/profile.plist" | md5)"

out="$(TERMINAL_DEFAULTS_DOMAIN="$DOM" bash "$DEFS" "$T/profile.plist" "$NAME" 2>&1)"; rc=$?
is   "second run exits 0"                      "$rc" "0"
is   "second run changes nothing and says nothing" "$out" ""

/usr/bin/defaults write "$DOM" "Window Settings" -dict-add "$NAME" '<dict><key>name</key><string>Warp Dark</string><key>BackgroundBlur</key><real>0.9</real></dict>'
/usr/bin/defaults write "$DOM" "Default Window Settings" -string "Mine"
out="$(TERMINAL_DEFAULTS_DOMAIN="$DOM" bash "$DEFS" "$T/profile.plist" "$NAME" 2>&1)"
says "a hand-edited flake profile is put back"  "$out" "profile 'Warp Dark' applied"
is   "and the default is re-declared"           "$(/usr/bin/defaults read "$DOM" "Default Window Settings")" "$NAME"
/usr/bin/defaults export "$DOM" - | /usr/bin/plutil -extract 'Window Settings.Mine.name' raw - 2>/dev/null | grep -qx Mine \
  && ok "the owner's profile still survives" || bad "the owner's profile was lost on the repair"

# A fresh Mac: Terminal never ran, no preferences file at all.
out="$(TERMINAL_DEFAULTS_DOMAIN="$T/fresh-terminal" bash "$DEFS" "$T/profile.plist" "$NAME" 2>&1)"; rc=$?
is "a Mac with no Terminal preferences yet: exit 0" "$rc" "0"
is "... and the profile is the default" "$(/usr/bin/defaults read "$T/fresh-terminal" "Default Window Settings")" "$NAME"
bash "$DEFS" >/dev/null 2>&1; is "no arguments: usage, exit 2" "$?" "2"

echo "================ 4. the tmux keys ========================================"
if command -v tmux >/dev/null 2>&1; then
  L="terminal-test-$$"
  listing="$(tmux -L "$L" -f "$KEYS" start-server \; list-keys -T root 2>&1)"
  tmux -L "$L" kill-server 2>/dev/null
  for k in 'M-\\' 'M-|' M-- M-h M-j M-k M-l M-H M-J M-K M-L M-z M-w M-c 'M-}' 'M-{' M-1 M-9; do
    case "$listing" in *"root"*"$k"*) ok "root key $k is bound" ;; *) bad "root key $k is not bound" ;; esac
  done
  says "right split keeps the pane's directory" "$listing" 'split-window -h -c "#{pane_current_path}"'
  says "split below keeps the pane's directory" "$listing" 'split-window -v -c "#{pane_current_path}"'
  says "new window keeps the pane's directory"  "$listing" 'new-window -c "#{pane_current_path}"'
  prefix="$(tmux -L "$L" -f "$KEYS" start-server \; list-keys -T prefix 2>&1)"
  tmux -L "$L" kill-server 2>/dev/null
  says "prefix % still splits, in the current directory" "$prefix" 'prefix \%      split-window -h -c "#{pane_current_path}"'
  says "prefix c still opens a window in the current directory" "$prefix" 'new-window -c "#{pane_current_path}"'
  # Collisions: the Option keys zsh and Claude Code use for editing, Option+T/P/O
  # and the arrows Terminal turns into word movement must stay unbound.
  for k in M-b M-f M-d M-t M-p M-o M-Left M-Right 'M-[' M-.; do
    case "$listing" in *" $k "*) bad "$k is bound, but zsh or Claude Code uses it" ;; *) ok "$k is left alone" ;; esac
  done
  # The full config as the flake generates it, when nix can evaluate it.
  if [ -n "$with_toggle" ]; then
    full="$(printf '%s' "$with_toggle" | jq -r .tmux)"
    if [ -n "$full" ]; then
      printf '%s\n' "$full" > "$T/tmux.conf"
      full_list="$(tmux -L "$L" -f "$T/tmux.conf" start-server \; list-keys -T root \; show -g terminal-overrides 2>&1)"
      tmux -L "$L" kill-server 2>/dev/null
      says "the generated tmux.conf loads and carries the Option bindings" "$full_list" 'split-window -h -c "#{pane_current_path}"'
      says "its truecolor override names the terminal that is used" "$full_list" "xterm-256color:RGB"
      saysnt "and no longer names xterm-ghostty" "$full_list" "ghostty"
      says "it carries the pane states and the tab title (test/tmux-panes draws them)" "$full" "set -g pane-border-status top"
      says "... with titles on" "$full" "set -g set-titles on"
      is "and no status line in it runs a shell" "$(printf '%s\n' "$full" | grep -c -E '^[[:space:]]*set.*(status|set-titles).*#\(')" "0"
    else
      bad "could not evaluate the generated tmux.conf"
    fi
  else
    echo "  SKIP  nix or the host registry is not available: the generated tmux.conf was not evaluated"
  fi
else
  bad "tmux is not installed: this suite needs it"
fi

if [ -x /bin/zsh ]; then
  /bin/zsh -n "$ROOT/hosts/common/home/terminal-tmux.zsh" && ok "terminal-tmux.zsh parses" || bad "terminal-tmux.zsh does not parse"
  /bin/bash -n "$ROOT/scripts/tmux-snapshot.sh" && ok "tmux-snapshot.sh parses under /bin/bash" || bad "tmux-snapshot.sh does not parse under /bin/bash"
  for suite in terminal-tmux tmux-snapshot; do
    tt="$(python3 -I "$ROOT/test/terminal/$suite.py" 2>&1)"; tt_rc=$?
    printf '%s\n' "$tt" | grep -v '^$' | grep -v ' failed$'
    pass=$((pass + $(printf '%s\n' "$tt" | grep -c '^  PASS  ')))
    fail=$((fail + $(printf '%s\n' "$tt" | grep -c '^  FAIL  ')))
    # A run that died without printing a FAIL line (the alarm, a traceback).
    if [ "$tt_rc" -ne 0 ] && ! printf '%s\n' "$tt" | grep -q '^  FAIL  '; then bad "$suite.py exited $tt_rc"; fi
  done
  # The wiring: with the toggle on the hook is the LAST thing ~/.zshrc does
  # (it runs tmux in the foreground, so anything after it would wait for the
  # detach); with it off, it is not there at all.
  if [ -n "$with_toggle" ] && [ -n "$without_toggle" ]; then
    init="$(printf '%s' "$with_toggle" | jq -r .init)"
    last="$(printf '%s\n' "$init" | grep -v '^[[:space:]]*$' | tail -1)"
    is "toggle on: the hook is the last line of the generated zsh init" "$last" "unfunction _sc_terminal_tmux 2>/dev/null"
    saysnt "toggle off: the generated zsh init has no hook" "$(printf '%s' "$without_toggle" | jq -r .init)" "_sc_terminal_tmux"
    is "toggle on: the agent saves every minute, under the owner's label prefix" \
      "$(printf '%s' "$with_toggle" | jq -c .agent)" "[true,\"$REG_LABEL_PREFIX.tmux-snapshot\",60,\"/dev/null\",\"save\"]"
    is "toggle on: the agent looks where a shell with moved XDG directories does" \
      "$(printf '%s' "$with_toggle" | jq -c .env)" '["/moved/state","/moved/config"]'
    is "toggle on: the command is deployed" "$(printf '%s' "$with_toggle" | jq -r .deployed)" "true"
    is "toggle off: no snapshot agent" "$(printf '%s' "$without_toggle" | jq -c .agent)" "false"
    is "toggle off: the command is not deployed" "$(printf '%s' "$without_toggle" | jq -r .deployed)" "false"
  elif [ "$nix_here" = 1 ]; then
    bad "could not evaluate what the flake makes with the toggle on and off"
  else
    echo "  SKIP  nix or the host registry is not available: the generated zsh init was not evaluated"
  fi
else
  echo "  SKIP  /bin/zsh is not here: the Terminal-into-tmux hook was not run"
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
