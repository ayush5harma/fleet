#!/usr/bin/env bash
# scripts/remote-access.sh, the command the phone's app runs: the JSON and the
# pairing URL it promises, which keys it enrols, and what status says.
#
#   bash test/remote-access/remote-access.sh
#
# Scratch HOME, paths.env and key folder; stub tailscale, netbird, nc,
# qrencode, pbpaste and tmux-gui-server. tmux is a stub for the contract's
# shape, and a real server on a scratch socket (-L) for the format string
# itself, which a stub cannot prove. No real network client, key or tmux
# server is asked. Needs jq and python3; the last part needs tmux.
set -uo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PA="$W/scripts/remote-access.sh"
T="$(mktemp -d)"
SOCK="remote-access-cli-test.$$"
REAL_TMUX="$(command -v tmux 2>/dev/null || true)"
trap '[ -z "$REAL_TMUX" ] || "$REAL_TMUX" -L "$SOCK" kill-server 2>/dev/null; rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $(printf '%s' "$2" | tail -c 400))" ;; esac; }
lacks() { case "$2" in *"$3"*) bad "$1 (found '$3')" ;; *) ok "$1" ;; esac; }
for t in jq python3 ssh-keygen; do
  command -v "$t" >/dev/null 2>&1 || { printf 'SKIP  %s is not available here\n0 passed, 0 failed\n' "$t"; exit 77; }
done

H="$T/home"; SSHD="$T/icloud/SSH"; KEYS="$T/hostkeys"
mkdir -p "$H/.ssh" "$SSHD" "$KEYS" "$T/tmp"
paths() {  # paths [networks]: the paths.env the switch would render
  { printf "SC_HOST='testhost'\nSC_REMOTE_SHELL='1'\nSC_SSH_DIR='%s'\n" "$SSHD"
    [ -z "${1:-}" ] || printf "SC_REMOTE_NETWORKS='%s'\n" "$1"
    [ -z "${2:-}" ] || printf '%s\n' "$2"
  } >"$T/paths.env"
}
paths "tailscale netbird"

# ── stubs ───────────────────────────────────────────────────────────────────
cat >"$T/tailscale" <<EOF
#!/bin/sh
cat "$T/ts.json"
EOF
cat >"$T/netbird" <<EOF
#!/bin/sh
printf 'Management: Connected\nSignal: Connected\nFQDN: testhost.netbird.selfhosted\nNetBird IP: 100.80.0.10/16\nPeers count: %s Connected\n' "\$(cat "$T/nb.peers")"
EOF
cat >"$T/nc" <<EOF
#!/bin/sh
cat "$T/banner" 2>/dev/null
EOF
cat >"$T/qrencode" <<EOF
#!/bin/sh
echo "\$*" >"$T/qr.args"
cat >"$T/qr.in"
echo '[QR]'
EOF
cat >"$T/pbpaste" <<EOF
#!/bin/sh
cat "$T/clipboard"
EOF
cat >"$T/gui" <<EOF
#!/bin/sh
echo tmux-gui-server >>"$T/tmux.calls"
EOF
# The stub tmux: `ls` from tmux.state, list-panes from the file of records.
cat >"$T/tmux" <<EOF
#!/bin/sh
echo "tmux \$*" >>"$T/tmux.calls"
case "\$1" in
  ls) case "\$(cat "$T/tmux.state")" in
        up) printf 'work: 2 windows\nmain: 1 windows\n'; exit 0 ;;
        empty) echo 'no sessions'; exit 1 ;;
        hung) exec sleep 30 ;;
        *) echo 'no server running on /private/tmp/tmux-0/default'; exit 1 ;;
      esac ;;
  -u) [ "\$2" = list-panes ] && cat "$T/panes"
      [ "\$2" = list-sessions ] && printf '\$1\037main\n\$0\037work\n'
      exit 0 ;;
esac
EOF
chmod 755 "$T"/tailscale "$T"/netbird "$T"/nc "$T"/qrencode "$T"/pbpaste "$T"/gui "$T"/tmux
printf '{"BackendState":"Running","Self":{"DNSName":"testhost.example.ts.net.","TailscaleIPs":["100.64.0.10"]},"Peer":{"a":{"Online":true}}}\n' >"$T/ts.json"
echo 1/2 >"$T/nb.peers"
echo 'SSH-2.0-OpenSSH_10.5' >"$T/banner"
echo up >"$T/tmux.state"

# pa [args...]: the command, in the scratch world. PA_TMUX and PA_QR swap tools.
pa() {
  env -i HOME="$H" USER="$(id -un)" TMPDIR="$T/tmp" PATH="$PATH" LANG=C MESH_TIMEOUT="${PA_WAIT:-5}" \
    SC_PATHS_ENV="$T/paths.env" TMUX_BIN="${PA_TMUX:-$T/tmux}" TAILSCALE_BIN="$T/tailscale" \
    NETBIRD_BIN="$T/netbird" NC_BIN="$T/nc" QRENCODE_BIN="${PA_QR-$T/qrencode}" PBPASTE_BIN="$T/pbpaste" \
    TMUX_GUI_SERVER_BIN="$T/gui" REMOTE_ACCESS_HOSTKEY_DIR="$KEYS" \
    /bin/bash "$PA" "$@"
}

echo "================ arguments"
out="$(pa --help)"; is "--help exits 0" "$?" "0"; has "and prints the use" "$out" "Usage: remote-access"
for args in "frobnicate" "sessions --jsn" "status --json" "keys extra" "attach" "remove-key" "add-key ../up" "pair --clipboard"; do
  # shellcheck disable=SC2086  # the words are the point
  out="$(pa $args 2>&1 </dev/null)"; is "refused with 2: $args" "$?" "2"
done
has "and the argument is named" "$(pa sessions --jsn 2>&1)" "--jsn"

echo "================ sessions --json"
# 14 fields split by US, records ended by RS, in an order that must not show.
rec() { local IFS=$'\x1f'; printf '%s\x1e\n' "$*"; }
title='say "hi" \n $(x) ünï 日本'
# What tmux prints for it: each backslash doubled.
printed='say "hi" \\n $(x) ünï 日本'
{ rec '$0' 'work "q" \\ é' 2 1 '@1' 'b\\s' 1 '%2' zsh 1700000002 90 14 'second pane' ''
  rec '$0' 'work "q" \\ é' 2 1 '@1' 'b\\s' 0 '%1' claude 1700000002 90 15 "$printed" needs-you
  rec '$0' 'work "q" \\ é' 2 0 '@0' 'a' 0 '%0' node 1700000001 80 24 'first' $'working\nsecond line'
  rec '$1' main 0 0 '@2' zsh 0 '%3' 'a\\b' 1700000003 80 24 '' 'done'
  rec '$9' 'half a record'
} >"$T/panes"
pa sessions --json >"$T/s.json" 2>"$T/err"; is "exits 0" "$?" "0"
j() { jq -r "$1" "$T/s.json"; }
is "is JSON" "$(jq -e . "$T/s.json" >/dev/null 2>&1 && echo yes)" "yes"
is "the version" "$(j .version)" "1"
is "the host" "$(j .host)" "testhost"
is "the networks, in the declared order" "$(j '[.networks[] | "\(.name) \(.state) \(.address) \(.dnsName)"] | join(";")')" \
  "tailscale up 100.64.0.10 testhost.example.ts.net;netbird up 100.80.0.10 testhost.netbird.selfhosted"
is "top keys" "$(j 'keys | join(",")')" "host,networks,sessions,version"
is "session keys" "$(j '.sessions[0] | keys | join(",")')" "attached,id,name,windows"
is "window keys" "$(j '.sessions[0].windows[0] | keys | join(",")')" "index,name,panes"
is "pane keys" "$(j '.sessions[0].windows[0].panes[0] | keys | join(",")')" "activity,command,height,id,state,title,width"
is "sessions by name" "$(j '[.sessions[].id] | join(" ")')" '$1 $0'
is "windows by index, panes by their place" "$(j '[.sessions[1].windows[].panes[].id] | join(" ")')" "%0 %1 %2"
is "attached is a boolean" "$(j '[.sessions[].attached | tostring] | join(" ")')" "false true"
is "numbers are numbers" "$(j '.sessions[0].windows[0].panes[0] | [.width, .height, .activity, .] | .[:3] | map(type) | join(" ")')" "number number number"
is "an awkward session name survives" "$(j '.sessions[1].name')" 'work "q" \ é'
is "a window name is undoubled too" "$(j '.sessions[1].windows[1].name')" 'b\s'
is "and a command name" "$(j '.sessions[0].windows[0].panes[0].command')" 'a\b'
is "an awkward title survives" "$(j '.sessions[1].windows[1].panes[0].title')" "$title"
is "a state is passed on" "$(j '.sessions[1].windows[1].panes[0].state')" "needs-you"
is "a state that is not one of the three words is null" "$(j '.sessions[1].windows[0].panes[0].state | type')" "null"
is "a record that is not a pane costs only itself" "$(j '[.sessions[].windows[].panes[]] | length')" "4"
is "no state is null" "$(j '.sessions[1].windows[1].panes[1].state | type')" "null"
is "tmux was asked for UTF-8" "$(grep -c '^tmux -u list-panes -a' "$T/tmux.calls")" "1"
has "the plain form names each session" "$(pa sessions)" 'main  $1'
has "and each pane with its state" "$(pa sessions)" "[needs-you]"
is "no scratch file is left" "$(find "$T/tmp" -mindepth 1 | wc -l | tr -d ' ')" "0"
for s in down empty; do
  echo "$s" >"$T/tmux.state"
  is "server $s: an empty list, still valid" "$(pa sessions --json | jq -c .sessions)" "[]"
done
echo hung >"$T/tmux.state"
PA_WAIT=1 pa sessions --json >"$T/s.json" 2>"$T/err"; is "a server that hangs is an error" "$?" "1"
is "with no document" "$(cat "$T/s.json")" ""
echo up >"$T/tmux.state"
printf 'no separators here\n' >"$T/panes"
pa sessions --json >/dev/null 2>&1; is "output it cannot read is an error, not an empty list" "$?" "1"
paths ""
is "no network chosen: an empty list" "$(echo down >"$T/tmux.state"; pa sessions --json | jq -c .networks)" "[]"
paths "tailscale netbird"; echo up >"$T/tmux.state"

echo "================ pair"
for k in ed25519 ecdsa rsa; do ssh-keygen -q -t "$k" -N '' -C "root@testhost" -f "$KEYS/ssh_host_${k}_key" </dev/null; done
fp() { ssh-keygen -l -E sha256 -f "$1" | awk '{ print $2 }'; }
pa pair >"$T/pair.out" 2>"$T/pair.err"; is "exits 0" "$?" "0"
url="$(grep '^fleet-remote://pair?' "$T/pair.out")"
python3 -I - "$url" >"$T/q" <<'PY'
import sys, urllib.parse
u = urllib.parse.urlsplit(sys.argv[1])
print("scheme=%s\nwhere=%s" % (u.scheme, u.netloc))
for k, v in urllib.parse.parse_qsl(u.query, strict_parsing=True):
    print("%s=%s" % (k, v))
PY
q() { sed -n "s/^$1=//p" "$T/q" | tr '\n' ' ' | sed 's/ $//'; }
is "a fleet-remote URL" "$(q scheme) $(q where)" "fleet-remote pair"
is "version, host, user, port" "$(q v) $(q host) $(q user) $(q port)" "1 testhost $(id -un) 22"
is "each network's address" "$(q tailscale.address) $(q netbird.address)" "100.64.0.10 100.80.0.10"
is "and name" "$(q tailscale.dnsName) $(q netbird.dnsName)" "testhost.example.ts.net testhost.netbird.selfhosted"
is "the three host key fingerprints, from the public files" "$(q hostkey)" \
  "$(fp "$KEYS/ssh_host_ed25519_key.pub") $(fp "$KEYS/ssh_host_ecdsa_key.pub") $(fp "$KEYS/ssh_host_rsa_key.pub")"
is "nothing else is in it" "$(sed 's/=.*//' "$T/q" | sort -u | tr '\n' ' ')" \
  "host hostkey netbird.address netbird.dnsName port scheme tailscale.address tailscale.dnsName user v where "
is "the QR code holds the same URL" "$(cat "$T/qr.in")" "$url"
lacks "and the URL is not on its command line" "$(cat "$T/qr.args")" "fleet-remote"
has "it is shown" "$(cat "$T/pair.out")" "[QR]"
out="$(PA_QR="" pa pair)"; lacks "without qrencode: the URL only" "$out" "[QR]"; has "still the URL" "$out" "fleet-remote://pair?"
echo 0/0 >"$T/nb.peers"; pa pair >/dev/null 2>"$T/pair.err"
has "a network that cannot carry a session is noted" "$(cat "$T/pair.err")" "netbird: connected, but the server offers this Mac no devices"
echo 1/2 >"$T/nb.peers"
paths ""; pa pair >/dev/null 2>"$T/pair.err"; is "no network chosen: refused" "$?" "1"
paths "tailscale netbird"
mv "$KEYS" "$KEYS.gone"; pa pair >"$T/pair.out" 2>"$T/pair.err"; is "no host key: refused" "$?" "1"
lacks "with no URL to pin nothing with" "$(cat "$T/pair.out")" "fleet-remote"
mv "$KEYS.gone" "$KEYS"

echo "================ add-key"
mk() { ssh-keygen -q -t "$1" -N '' -C "$3" -f "$T/$2" </dev/null; }
mk ed25519 phone "My iPhone"
# Security-key public keys need no authenticator to build: type, key, and the
# application string. The ECDSA point is a real one, which ssh-keygen checks.
mk ecdsa seed x
python3 -I - "$T/seed.pub" "$T/ecsk.pub" "$T/edsk.pub" "$T/phone.pub" <<'PY'
import base64, struct, sys
def s(b): return struct.pack(">I", len(b)) + b
def fields(blob):
    out = []
    while blob:
        n = struct.unpack(">I", blob[:4])[0]
        out.append(blob[4:4 + n]); blob = blob[4 + n:]
    return out
ec = fields(base64.b64decode(open(sys.argv[1]).read().split()[1]))
ed = fields(base64.b64decode(open(sys.argv[4]).read().split()[1]))
t = b"sk-ecdsa-sha2-nistp256@openssh.com"
open(sys.argv[2], "w").write("%s %s ecdsa-sk-phone\n" % (t.decode(), base64.b64encode(s(t) + s(ec[1]) + s(ec[2]) + s(b"ssh:")).decode()))
t = b"sk-ssh-ed25519@openssh.com"
open(sys.argv[3], "w").write("%s %s\n" % (t.decode(), base64.b64encode(s(t) + s(ed[1]) + s(b"ssh:")).decode()))
PY
D="$SSHD/authorized_keys.d"
enrolled() { find "$D" -name '*.pub' 2>/dev/null | wc -l | tr -d ' '; }
is "none yet" "$(enrolled)" "0"
has "keys says so" "$(pa keys)" "No phone key is enrolled"

# refuse <what> <file of input> <word in the reason>
refuse() {
  local before out rc; before="$(enrolled)"
  out="$(pa add-key bad <"$2" 2>&1)"; rc=$?
  is "$1: exit 1" "$rc" "1"
  has "$1: says why" "$out" "$3"
  is "$1: nothing saved" "$(enrolled)" "$before"
}
cp "$T/phone" "$T/in"; refuse "a private key" "$T/in" "PRIVATE key"
lacks "a private key is not echoed back" "$(pa add-key <"$T/phone" 2>&1)" "$(sed -n 2p "$T/phone")"
cat "$T/phone.pub" "$T/seed.pub" >"$T/in"; refuse "two keys" "$T/in" "more than one line"
echo 'this is not a key' >"$T/in"; refuse "garbage" "$T/in" "not a public key line"
: >"$T/in"; refuse "nothing" "$T/in" "nothing was read"
printf 'command="id" %s\n' "$(cat "$T/phone.pub")" >"$T/in"; refuse "a key with options" "$T/in" "not a public key line"
printf 'ssh-ed25519-cert-v01@openssh.com AAAA x\n' >"$T/in"; refuse "a certificate" "$T/in" "not a public key line"
cut -c 1-60 "$T/phone.pub" >"$T/in"; refuse "a key cut off" "$T/in" "does not accept"

out="$(pa add-key <"$T/phone.pub")"; is "an ed25519 key" "$?" "0"
has "named after its comment" "$out" "Enrolled My-iPhone "
has "with its fingerprint" "$out" "$(fp "$T/phone.pub")"
is "stored as it was given" "$(cat "$D/My-iPhone.pub")" "$(cat "$T/phone.pub")"
is "readable by the sync" "$(stat -f '%Lp' "$D/My-iPhone.pub")" "644"
has "and says what makes it count" "$out" "sync-ssh-keys"
has "the same key again is not a second file" "$(pa add-key other <"$T/phone.pub")" "Already enrolled as My-iPhone"
pa add-key My-iPhone <"$T/seed.pub" >/dev/null 2>&1; is "a taken name is refused" "$?" "1"
printf '%s\r\n\r\n' "$(cat "$T/ecsk.pub")" >"$T/clipboard"
pa add-key blink --clipboard >/dev/null; is "an ecdsa-sk key from the clipboard, CRLF and all" "$?" "0"
is "saved as one clean line" "$(cat "$D/blink.pub")" "$(cat "$T/ecsk.pub")"
pa add-key <"$T/edsk.pub" >/dev/null; is "an ed25519-sk key with no comment" "$?" "0"
[ -f "$D/phone.pub" ] && ok "is called phone" || bad "is called phone"
is "three enrolled" "$(enrolled)" "3"
is "no temporary file left in the folder" "$(find "$D" -type f ! -name '*.pub' | wc -l | tr -d ' ')" "0"
has "keys: not yet accepted" "$(pa keys)" "not in ~/.ssh/authorized_keys yet"

# The composition that makes it count is sync-ssh-keys', run as it runs.
HOME="$H" /bin/bash "$W/scripts/sync-ssh-keys.sh" "$SSHD" >"$T/sync.out" 2>&1
is "sync-ssh-keys composes all three" "$(grep -cE '^(ssh|ecdsa|sk)-' "$H/.ssh/authorized_keys")" "3"
lacks "keys: accepted now" "$(pa keys)" "not in"
has "keys: by name and fingerprint" "$(pa keys)" "blink  $(fp "$T/ecsk.pub")"

paths "tailscale" "SC_FEATURES_OFF='sshKeySync'"
mk ed25519 late late
has "with sshKeySync off it says nothing composes the file" "$(pa add-key <"$T/late.pub")" "NOT ACCEPTED YET"
paths "tailscale netbird"
pa remove-key late >/dev/null; is "remove-key" "$?" "0"
[ ! -e "$D/late.pub" ] && ok "the file is gone" || bad "the file is gone"
has "remove-key syncs, checks and says so" "$(pa remove-key blink)" "Removed $(fp "$T/ecsk.pub")"
pa remove-key blink >/dev/null 2>&1; is "removing it twice fails" "$?" "1"
pa remove-key phone >/dev/null
has "the last one cannot be withdrawn by the sync" "$(pa remove-key My-iPhone 2>&1)" "STILL ACCEPTED"

echo "================ status and doctor"
pa add-key <"$T/phone.pub" >/dev/null
out="$(pa status)"; is "a network up and sshd answering: exit 0" "$?" "0"
has "names the network, address and peers" "$out" "up, 100.64.0.10 (testhost.example.ts.net), 1 of 1 other devices connected"
has "sshd" "$out" "answering on this Mac"
has "the key" "$out" "My-iPhone"
has "tmux" "$out" "server up, 2 sessions"
echo 0/0 >"$T/nb.peers"; printf '{"BackendState":"NeedsLogin"}\n' >"$T/ts.json"
out="$(pa status)"; is "no network can carry a session: exit 1" "$?" "1"
has "the NetBird case is in words" "$out" "the server offers this Mac no devices"
has "with the address set apart from the sentence" "$out" "decide that; this Mac is 100.80.0.10"
has "Tailscale's too" "$out" "not signed in"
lacks "status gives no fixes" "$out" "fix:"
out="$(pa doctor)"; is "doctor exits the same way" "$?" "1"
has "doctor: the sign-in command" "$out" "fix: sudo tailscale up"
has "doctor: who can change NetBird's rules" "$out" "fix: ask whoever runs the NetBird server"
echo 1/2 >"$T/nb.peers"
pa status >/dev/null; is "one network of two is enough" "$?" "0"
: >"$T/banner"; echo down >"$T/tmux.state"
out="$(pa doctor)"; is "sshd not answering: exit 1" "$?" "1"
has "and says so" "$out" "not answering on port 22"
has "tmux not running" "$out" "server not running"
paths ""; echo 'SSH-2.0-x' >"$T/banner"
out="$(pa status)"; is "no network chosen: exit 1" "$?" "1"
has "and says so plainly" "$out" "sshd admits logins from any address; set sc.remoteShell.networks to limit it"
has "doctor shows the line to write" "$(pa doctor)" 'sc.remoteShell.networks = [ "tailscale" ];'
paths "tailscale netbird"

echo "================ attach"
echo up >"$T/tmux.state"; : >"$T/tmux.calls"
pa attach main >/dev/null 2>&1
calls="$(tr '\n' ';' <"$T/tmux.calls")"
has "the login-session server first" "$calls" "tmux-gui-server;tmux ls;"
has "then the session of exactly that name, by id, starting no server" "$calls" 'tmux -N -u attach-session -t $1;'
: >"$T/tmux.calls"; pa attach '%3' >/dev/null 2>&1
has "a pane target selects its window and pane" "$(tr '\n' ';' <"$T/tmux.calls")" "tmux select-window -t %3;tmux select-pane -t %3;tmux -N -u attach-session -t %3;"
: >"$T/tmux.calls"; out="$(pa attach mai 2>&1)"; is "the start of a name is not the name" "$?" "1"
has "and it says so" "$out" "no session is called mai"
lacks "nothing is attached" "$(cat "$T/tmux.calls")" "attach-session"
echo down >"$T/tmux.state"; : >"$T/tmux.calls"
out="$(pa attach main 2>&1)"; is "no server after the login-session start: exit 1" "$?" "1"
has "said" "$out" "no tmux server is running"
lacks "and nothing that would start one" "$(cat "$T/tmux.calls")" "attach-session"
echo up >"$T/tmux.state"

echo "================ sessions against a real tmux, scratch socket"
if [ -z "$REAL_TMUX" ]; then
  echo "  SKIP  no tmux here"; printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"; [ "$FAIL" -eq 0 ] && exit 77; exit 1
fi
# A server this config starts stays up with no session, so one started by
# mistake can be seen.
echo 'set -g exit-empty off' >"$T/tmux.conf"
printf '#!/bin/sh\nexec %s -L %s -f %s "$@"\n' "$REAL_TMUX" "$SOCK" "$T/tmux.conf" >"$T/realtmux"; chmod 755 "$T/realtmux"
t() { "$T/realtmux" -u "$@"; }
PA_TMUX="$T/realtmux" pa attach nosuch >/dev/null 2>&1; is "attach with no server: exit 1" "$?" "1"
# A server started by mistake answers `ls` with 0 and no line; none, with 1.
t ls >/dev/null 2>&1; is "and none was started" "$?" "1"
t new-session -d -s 'odd "q" é' -x 90 -y 30 'sleep 60'
odd_title='title "x" \ ünï 日本 $(no)'
t select-pane -T "$odd_title"
t set -p @fleet_state working
t rename-window 'w "n" é'
t split-window 'sleep 60'
t new-session -d -s plain -x 80 -y 24 'sleep 60'
PA_TMUX="$T/realtmux" pa sessions --json >"$T/s.json" 2>"$T/err"; is "exits 0 under LANG=C, as over ssh" "$?" "0"
first="$(t list-panes -t 'odd "q" é' -F '#{pane_id}' | head -n 1)"
p() { jq -r --arg id "$first" ".sessions[].windows[].panes[] | select(.id == \$id) | $1" "$T/s.json"; }
is "both sessions" "$(j '.sessions | length')" "2"
is "the title is the one that was set" "$(p .title)" "$odd_title"
has "non-ASCII intact" "$(p .title)" "ünï 日本"
is "the session name" "$(j '[.sessions[].name] | first')" "$(t display-message -p -t "$first" '#{session_name}')"
is "the window name" "$(j '.sessions[0].windows[0].name')" "$(t display-message -p -t "$first" '#{window_name}')"
is "the command" "$(p .command)" "sleep"
is "the state" "$(p .state)" "working"
is "the size" "$(p '"\(.width)x\(.height)"')" "$(t display-message -p -t "$first" '#{pane_width}x#{pane_height}')"
is "an activity time" "$(p '.activity > 1600000000')" "true"
out="$(PA_TMUX="$T/realtmux" pa attach pla 2>&1)"; has "a prefix of a real name is refused" "$out" "no session is called pla"
out="$(PA_TMUX="$T/realtmux" pa attach plain 2>&1)"; has "the whole name reaches attach" "$out" "not a terminal"
out="$(PA_TMUX="$T/realtmux" pa attach 'odd "q" é' 2>&1)"; has "an awkward name too" "$out" "not a terminal"

echo "================ hostile text in a real tmux"
# Titles come from whatever runs in the pane: control bytes, bytes that are not
# UTF-8, the Unicode line separator, set by the escape sequence programs use.
t new-session -d -s hostile -x 80 -y 24 "printf '\033]2;a\377\376b\342\200\250c\001d\036\037e\007'; sleep 60"
t new-window -t hostile -n second 'sleep 60'
t rename-window -t hostile:second $'w\001\036\037\nx'
t set -p -t hostile:second @fleet_state $'done\x1e\nmore'
t set -p -t plain @fleet_state $'\x1f\x1e\n'
sleep 1
PA_TMUX="$T/realtmux" pa sessions --json >"$T/s.json" 2>"$T/err"; is "the listing still comes" "$?" "0"
is "as UTF-8 JSON, read strictly" "$(python3 -I -c 'import json,sys; d=json.loads(open(sys.argv[1],"rb").read().decode("utf-8")); print(len(d["sessions"]), sum(len(w["panes"]) for s in d["sessions"] for w in s["windows"]))' "$T/s.json" 2>&1)" "3 5"
is "no state but the three words" "$(j '[.sessions[].windows[].panes[].state | select(. != null)] | join(",")')" "working"
is "no control character in any string" "$(j '[.. | strings | select(test("[\u0001-\u001f\u007f]"))] | length')" "0"
is "the good panes keep their titles" "$(p .title)" "$odd_title"

echo "================ backslashes are the pane's, not tmux's"
# One backslash, two, a literal backslash-n and one at the end, set by the escape
# sequence programs use and by tmux's own command.
bs='one \ two \\ lit \n end\'
printf '\033]2;%s\007' "$bs" >"$T/osc"
sid="$(t new-session -d -P -F '#{session_id}' -s 'back\slash' -x 80 -y 24 "cat '$T/osc'; sleep 60")"
t rename-window -t "$sid:" 'w\in\\dow'
second="$(t split-window -P -F '#{pane_id}' -t "$sid:" 'sleep 60')"
t select-pane -t "$second" -T "$bs"
sleep 1
is "tmux itself prints them doubled" "$(t display-message -p -t "$second" '#{pane_title}')" 'one \\ two \\\\ lit \\n end\\'
PA_TMUX="$T/realtmux" pa sessions --json >"$T/s.json" 2>"$T/err"; is "exits 0" "$?" "0"
is "decoded, each title and name is byte for byte what was set" "$(python3 -I - "$T/s.json" "$bs" 'back\slash' 'w\in\\dow' <<'PY' 2>&1
import json, sys
path, title, session, window = sys.argv[1:]
doc = json.load(open(path, "rb"))
found = [s for s in doc["sessions"] if s["name"] == session]
if not found:
    sys.exit("no session by that name: %r" % [s["name"] for s in doc["sessions"]])
w = found[0]["windows"][0]
print(w["name"] == window, [p["title"] == title for p in w["panes"]])
PY
)" "True [True, True]"
out="$(PA_TMUX="$T/realtmux" pa attach 'back\slash' 2>&1)"; has "and that name attaches" "$out" "not a terminal"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
