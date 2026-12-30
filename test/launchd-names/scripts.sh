#!/usr/bin/env bash
# The three pieces that give a launchd job its own name, offline: the launcher
# (helpers/launchd-job.sh), the install and cleanup of the per-job copies
# (scripts/launchd-launchers.sh) and the plist rewrite home-manager's
# generation gets (helpers/launchd-render.py). Scratch directories only:
# never the real ~/Library or /Library, and no launchd.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
T="$(cd "$(mktemp -d)" && pwd -P)"; trap 'rm -rf "$T"' EXIT
LAUNCHER="$W/helpers/launchd-job.sh"
TOOL="$W/scripts/launchd-launchers.sh"
RENDER="$W/helpers/launchd-render.py"

echo "================ 1. the launcher"
is "it waits for the store and then becomes the job" \
   "$(grep -v '^#' "$LAUNCHER")" '/bin/wait4path /nix/store && exec "$@"'
is "it is a /bin/sh script: nothing in the store runs before the wait" "$(head -n 1 "$LAUNCHER")" "#!/bin/sh"
# A copy whose wait4path is a stub; the real one would really wait.
stub() { printf '#!/bin/sh\necho "$1" >"%s/waited"\nexit %s\n' "$T" "$1" >"$T/wait4path"; chmod +x "$T/wait4path"; }
sed "s|/bin/wait4path|$T/wait4path|" "$LAUNCHER" >"$T/job-name"; chmod +x "$T/job-name"
printf '#!/bin/sh\nfor a in "$@"; do printf "[%%s]" "$a"; done\nexit 7\n' >"$T/args"; chmod +x "$T/args"
stub 0; rm -f "$T/waited"
out="$("$T/job-name" "$T/args" "two words" "" "it's" '$HOME')"; rc=$?
is "the arguments arrive as they were given" "$out" "[two words][][it's][\$HOME]"
is "the command's exit status is the job's" "$rc" "7"
is "it waited for the store" "$(cat "$T/waited")" "/nix/store"
printf '#!/bin/sh\necho $$ >"%s/pid"\ntrap "echo term >%s/signal; exit 42" TERM\n: >%s/ready\nwhile :; do /bin/sleep 0.1; done\n' "$T" "$T" "$T" >"$T/wait-term"; chmod +x "$T/wait-term"
rm -f "$T/ready" "$T/signal"
"$T/job-name" "$T/wait-term" & pid=$!
for _ in $(seq 1 100); do [ -e "$T/ready" ] && break; /bin/sleep 0.05; done
is "the job keeps the process launchd started (exec, no parent in between)" "$(cat "$T/pid" 2>/dev/null)" "$pid"
kill -TERM "$pid"; wait "$pid"; rc=$?
is "launchd's SIGTERM reaches the job" "$(cat "$T/signal" 2>/dev/null)" "term"
is "and its status comes back" "$rc" "42"
stub 3; rm -f "$T/ran"
"$T/job-name" /usr/bin/touch "$T/ran"; rc=$?
is "a failed wait is the job's failure" "$rc" "3"
[ ! -e "$T/ran" ] && ok "and the command is not run" || bad "the command ran although the wait failed"

echo "================ 2. install and cleanup"
D="$T/Application Support/launchd jobs"
tool() { out="$(/bin/bash "$TOOL" "$@" 2>&1)"; rc=$?; }
tool --help
is "--help exits 0" "$rc" "0"; case "$out" in *Usage*) ok "and prints its use" ;; *) bad "no use: $out" ;; esac
tool install --dir "$T/none" --launcher "$LAUNCHER" --bogus a
is "an unknown flag exits 2" "$rc" "2"; [ ! -e "$T/none" ] && ok "and creates nothing" || bad "it created the directory"
tool remove --dir "$T/none" a
is "an unknown command exits 2" "$rc" "2"
tool install --dir relative --launcher "$LAUNCHER" a
is "a relative directory is refused" "$rc" "2"
for n in ../x a/b .hidden -x "two words" ""; do
  tool install --dir "$D" --launcher "$LAUNCHER" "$n"
  is "the job name '$n' is refused" "$rc" "2"
done
[ ! -e "$D" ] && ok "a refused run creates nothing" || bad "a refused run created $D"
tool install --dir "$D" --launcher "$LAUNCHER"
is "no job: exits 0" "$rc" "0"; [ ! -e "$D" ] && ok "and makes no directory" || bad "it made a directory for no job"
tool prune --dir "$D" a
is "cleanup without a directory: exits 0" "$rc" "0"

tool install --dir "$D" --launcher "$LAUNCHER" audio-route disk-cleanup
is "install: exits 0" "$rc" "0"
for n in audio-route disk-cleanup; do
  cmp -s "$LAUNCHER" "$D/$n" && [ -x "$D/$n" ] && [ ! -L "$D/$n" ] \
    && ok "$n is an executable file of its own with the launcher's content" || bad "$n is not installed as a launcher"
done
is "modes are 755" "$(/usr/bin/stat -f '%Lp %Lp' "$D" "$D/audio-route" | tr '\n' ' ')" "755 755 755 755 "
before="$(/usr/bin/stat -f %i "$D/audio-route")"
tool install --dir "$D" --launcher "$LAUNCHER" audio-route disk-cleanup
is "an unchanged launcher keeps its file (macOS sees the same program)" "$(/usr/bin/stat -f %i "$D/audio-route")" "$before"
chmod 600 "$D/audio-route"; printf 'old\n' >"$D/disk-cleanup"
tool install --dir "$D" --launcher "$LAUNCHER" audio-route disk-cleanup
is "a lost execute bit is put back" "$(/usr/bin/stat -f %Lp "$D/audio-route")" "755"
cmp -s "$LAUNCHER" "$D/disk-cleanup" && ok "a changed file is written again" || bad "a changed file stayed"
: >"$T/victim"; rm "$D/audio-route"; ln -s "$T/victim" "$D/audio-route"
tool install --dir "$D" --launcher "$LAUNCHER" audio-route
[ ! -L "$D/audio-route" ] && [ ! -s "$T/victim" ] && ok "a symlink at a name is replaced, not written through" || bad "wrote through a symlink"

sed 's/^exec.*//' "$LAUNCHER" >"$D/gone-job"; printf 'mine\n' >"$D/a-persons-file"
sed -n p "$LAUNCHER" >"$D/.tmp.left"; ln -s "$T/victim" "$D/a-link"
tool install --dir "$D" --launcher "$LAUNCHER" audio-route
[ -e "$D/gone-job" ] && [ -e "$D/disk-cleanup" ] && ok "install removes nothing: the old job is still loaded then" || bad "install removed a file"
tool prune --dir "$D" audio-route
is "cleanup: exits 0" "$rc" "0"
[ -e "$D/audio-route" ] && ok "a declared job's launcher stays" || bad "the declared launcher was removed"
[ ! -e "$D/disk-cleanup" ] && [ ! -e "$D/gone-job" ] && [ ! -e "$D/.tmp.left" ] \
  && ok "launchers of jobs no longer declared go, a leftover temporary file too" || bad "stale files stayed: $(ls -A "$D")"
[ -e "$D/a-persons-file" ] && [ -L "$D/a-link" ] && ok "what is not a launcher is left alone" || bad "removed a file it did not write"
tool prune --dir "$D"
[ ! -e "$D/audio-route" ] && ok "with no job declared, the last launcher goes" || bad "the last launcher stayed"

# A rename that changes only the case of a name. On the usual (case-insensitive)
# disk the old file IS the new one, so the cleanup has to know it by the file,
# not by the spelling.
mkdir -p "$D"; cp "$LAUNCHER" "$D/MyJob"; chmod 755 "$D/MyJob"
tool install --dir "$D" --launcher "$LAUNCHER" myjob
tool prune --dir "$D" myjob
[ -x "$D/myjob" ] && ok "a job renamed only in case still has its launcher after the cleanup" || bad "the renamed job's launcher is gone: $(ls -A "$D")"

# home-manager keeps a removed agent's plist, still loaded, when it was edited
# by hand. A job file that is still installed keeps the launcher it names.
mkdir -p "$T/agents"; cp "$LAUNCHER" "$D/kept-by-hand"; cp "$LAUNCHER" "$D/really-gone"
printf '<plist><dict><key>ProgramArguments</key><array><string>%s</string><string>/x</string></array></dict></plist>\n' "$D/kept-by-hand" >"$T/agents/org.kept.plist"
tool prune --dir "$D" --plists "$T/no-such-directory" --plists "$T/agents" myjob
is "cleanup with job files to look at: exits 0" "$rc" "0"
[ -e "$D/kept-by-hand" ] && ok "a launcher an installed job file still names stays" || bad "removed a launcher a job file names"
[ ! -e "$D/really-gone" ] && ok "one that no job file names goes" || bad "an unused launcher stayed"
rm -f "$T/agents/org.kept.plist"; tool prune --dir "$D" --plists "$T/agents" myjob
[ ! -e "$D/kept-by-hand" ] && ok "and goes too once that job file is gone" || bad "the launcher outlived its job file"
rm -rf "$D"

echo "================ root's launchers: nobody else may swap one"
# Run as root, the tool refuses a directory somebody else could replace from
# above. The rule is one function, tried here on scratch trees.
eval "$(awk '/^path_is_closed\(\) \{/,/^}/' "$TOOL")"
me="$(id -u)"; R="$T/chain"; mkdir -p "$R/a/b"; chmod 755 "$R" "$R/a" "$R/a/b"
if declare -F path_is_closed >/dev/null; then
  path_is_closed "$R/a/b" "$me" && ok "directories of the owner's own, closed to others, pass" || bad "a closed chain was refused"
  chmod 775 "$R/a"
  path_is_closed "$R/a/b" "$me" && bad "a group-writable directory above passed" || ok "a group-writable directory above is refused"
  chmod 1777 "$R/a"
  path_is_closed "$R/a/b" "$me" && ok "a sticky one passes: only an owner renames in it" || bad "a sticky directory above was refused"
  chmod 755 "$R/a"
  path_is_closed "$R/a/b" 4242 && bad "directories of another user passed" || ok "a directory above that is another user's is refused"
  mv "$R/a" "$R/real"; ln -s real "$R/a"
  path_is_closed "$R/a/b" "$me" && bad "a symlink above passed" || ok "a symbolic link above is refused"
else
  bad "scripts/launchd-launchers.sh has no path_is_closed"
fi

mkdir -p "$T/real"; ln -s "$T/real" "$T/linked"
tool install --dir "$T/linked" --launcher "$LAUNCHER" a
is "a directory that is a symlink is refused" "$rc" "1"
[ ! -e "$T/real/a" ] && ok "and nothing is written through it" || bad "wrote through a symlinked directory"
tool prune --dir "$T/linked"
is "cleanup refuses it too" "$rc" "1"
tool install --dir "$T/real" --launcher "$T/no-such-file" a
is "a launcher that is not there fails" "$rc" "1"

echo "================ 3. the plist rewrite"
command -v python3 >/dev/null 2>&1 || { echo "SKIP  no python3"; exit 77; }
# plist <file> <xml of ProgramArguments strings>
plist() {
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0">\n<dict>\n<key>Label</key><string>x</string>\n<key>Nice</key><integer>5</integer>\n<key>ProgramArguments</key>\n<array>%s</array>\n<key>RunAtLoad</key><true/>\n</dict>\n</plist>\n' "$2" >"$1"
}
s() { local a; for a in "$@"; do printf '<string>%s</string>' "$a"; done; }
fresh() {   # fresh: home-manager's layout, a symlink to a directory of symlinks
  chmod -R u+w "$T/gen" 2>/dev/null; rm -rf "$T/gen" "$T/store"; mkdir -p "$T/gen" "$T/store/agents"
  plist "$T/store/a.plist" "$(s /bin/sh -c "/bin/wait4path /nix/store &amp;&amp; exec /x/bin/a 'two words' '' 'it'\\''s' --log /p")"
  plist "$T/store/b.plist" "$(s /nix/store/h-b/bin/b)"
  ln -s "$T/store/a.plist" "$T/store/agents/org.a.plist"; ln -s "$T/store/b.plist" "$T/store/agents/org.b.plist"
  ln -s "$T/store/agents" "$T/gen/LaunchAgents"
}
render() { printf '%s' "$1" >"$T/jobs.json"; out="$(python3 -I "$RENDER" "$T/gen/LaunchAgents" "$T/jobs.json" "/Users/o/L S/jobs" 2>&1)"; rc=$?; }
args() { python3 -I -c 'import json,plistlib,sys; print(json.dumps(plistlib.load(open(sys.argv[1],"rb"))[sys.argv[2]]))' "$1" "$2"; }
fresh; render '{"org.a.plist": "a", "org.b.plist": null}'
is "rewrite: exits 0" "$rc" "0"
is "the launcher comes first, the job's own arguments unchanged" \
   "$(args "$T/gen/LaunchAgents/org.a.plist" ProgramArguments)" \
   '["/Users/o/L S/jobs/a", "/x/bin/a", "two words", "", "it'"'"'s", "--log", "/p"]'
is "the other keys are kept" "$(args "$T/gen/LaunchAgents/org.a.plist" Nice) $(args "$T/gen/LaunchAgents/org.a.plist" RunAtLoad)" "5 true"
cmp -s "$T/store/b.plist" "$T/gen/LaunchAgents/org.b.plist" && ok "an agent that asked not to wait is left as home-manager rendered it" || bad "b.plist changed"
[ -d "$T/gen/LaunchAgents" ] && [ ! -L "$T/gen/LaunchAgents" ] && ok "home-manager's directory is replaced in place" || bad "LaunchAgents is not a directory"
fresh; render '{"org.a.plist": "a"}'
is "a plist home-manager renders and the config does not name fails" "$rc" "1"
fresh; render '{"org.a.plist": "a", "org.b.plist": null, "org.c.plist": "c"}'
is "a declared agent without a plist fails" "$rc" "1"
fresh; render '{"org.a.plist": "a", "org.b.plist": "b"}'
is "a program that is not home-manager's wrapper fails" "$rc" "1"
case "$out" in *org.b.plist*) ok "and names the plist" ;; *) bad "the failure does not name the plist: $out" ;; esac
fresh; python3 -I -c 'import plistlib,sys; p=plistlib.load(open(sys.argv[1],"rb")); p["Program"]="/x/bin/a"; plistlib.dump(p,open(sys.argv[2],"wb"))' "$T/store/a.plist" "$T/store/a2.plist"
ln -sf "$T/store/a2.plist" "$T/store/agents/org.a.plist"; render '{"org.a.plist": "a", "org.b.plist": null}'
is "a plist that still names a Program fails: launchd would start that and not the launcher" "$rc" "1"
rm -rf "$T/gen"; mkdir -p "$T/gen"; render '{"org.a.plist": "a"}'
is "no LaunchAgents directory where one is expected fails" "$rc" "1"
render '{}'
is "no agent and no directory is fine" "$rc" "0"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
