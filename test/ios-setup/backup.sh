#!/usr/bin/env bash
#
# Backup sets: packing into parts, noticing damage, telling a finished set from
# an unfinished one, and removing only what is older and ours.
#
#   bash test/ios-setup/backup.sh
set -u
# shellcheck source-path=SCRIPTDIR source=fixtures/world.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures/world.sh"

python3 - <<'EOF'
import io, json, os, signal, subprocess
from harness import *
from iossetup import backup

stage = W / "stage"
(stage / UDID / "sub").mkdir(parents=True)
(stage / UDID / "one").write_bytes(os.urandom(150_000))
(stage / UDID / "sub" / "two").write_bytes(os.urandom(90_000))
tar = "/usr/bin/tar"

folder = W / "set"
parts = backup.pack(stage, UDID, folder, 65536, tar, ui())
check("a small part size makes several parts", len(parts) >= 4, len(parts))
equal("numbered in order", [p["name"] for p in parts[:2]], ["part-0000.tar", "part-0001.tar"])
check("none over the size", all(p["size"] <= 65536 for p in parts))
equal("no .partial is left", list(folder.glob("*.partial")), [])
backup.verify_set(folder, parts)
check("the set verifies", True)

joined = W / "joined.tar"
joined.write_bytes(b"".join((folder / p["name"]).read_bytes() for p in parts))
(W / "back").mkdir()
subprocess.run([tar, "-xf", str(joined), "-C", str(W / "back")], check=True)
equal("the parts put together are the tree again",
      ((W / "back" / UDID / "one").read_bytes(), (W / "back" / UDID / "sub" / "two").read_bytes()),
      ((stage / UDID / "one").read_bytes(), (stage / UDID / "sub" / "two").read_bytes()))

victim = folder / parts[1]["name"]
data = bytearray(victim.read_bytes())
data[100] ^= 1
victim.write_bytes(data)
refuses("one flipped byte fails the check", lambda: backup.verify_set(folder, parts), "SHA-256", parts[1]["name"])
victim.write_bytes(data[:-1])
refuses("so does a short part", lambda: backup.verify_set(folder, parts), "wrong size")
victim.unlink()
refuses("and a missing one", lambda: backup.verify_set(folder, parts), "missing")

# A write that fails part way (a full disk, a cloud folder refusing) has to end
# with an error. tar is still writing when it happens.
big = W / "big"
(big / UDID).mkdir(parents=True)
(big / UDID / "blob").write_bytes(os.urandom(8 << 20))
(W / "blocked" / "part-0001.tar.partial").mkdir(parents=True)
def stuck(*_):
    raise RuntimeError("pack() never returned")
signal.signal(signal.SIGALRM, stuck)
signal.alarm(20)
refuses("a part that cannot be written is an error, not a hang",
        lambda: backup.pack(big, UDID, W / "blocked", 1 << 20, tar, ui()), "packing the backup failed")
signal.alarm(0)

refuses("a folder to pack that is not there",
        lambda: backup.pack(stage, "absent", W / "none", 65536, tar, ui()), "packing the backup failed")

# ── Which folders are sets ──────────────────────────────────────────────────
root = W / "drive"
def make(udid, created, finished=True, form=backup.FORMAT):
    where = root / udid / created
    where.mkdir(parents=True)
    (where / "part-0000.tar").write_bytes(b"x")
    if finished:
        (where / "backup.json").write_text(json.dumps({
            "format": form, "udid": udid, "created": created,
            "parts": [{"name": "part-0000.tar", "size": 1, "sha256": "0"}]}))
    return where

old = make(UDID, "20260101-000000")
kept_extra = make(UDID, "20260102-000000")
(kept_extra / "notes.txt").write_text("mine")
newest = make(UDID, "20260103-000000")
unfinished = make(UDID, "20260104-000000", finished=False)
foreign = make(UDID, "20250101-000000", form="something-else")
broken = make(UDID, "20250102-000000", finished=False)
(broken / "backup.json").write_text("{ half")
other = make("00000000-0000000000000002", "20250101-000000")

equal("only folders with a finished backup.json are sets, newest first",
      [(s["udid"][-1], s["created"]) for s in backup.sets(root)],
      [("1", "20260103-000000"), ("1", "20260102-000000"), ("1", "20260101-000000"), ("2", "20250101-000000")])
equal("a root that is not there has none", backup.sets(W / "nowhere"), [])

backup.prune(root, UDID, 1, ui())
check("the newest set stays", (newest / "backup.json").is_file() and (newest / "part-0000.tar").is_file())
check("an older set goes, folder and all", not old.exists())
equal("a file of the owner's in an older set stays, and only it", sorted(p.name for p in kept_extra.iterdir()), ["notes.txt"])
equal("an unfinished, foreign or unreadable folder is untouched",
      [(d / "part-0000.tar").is_file() for d in (unfinished, foreign, broken)], [True, True, True])
check("another device's set is untouched", (other / "backup.json").is_file())
backup.prune(root, UDID, 0, ui())
check("keep 0 still keeps the newest", (newest / "backup.json").is_file())

# ── Where it goes, and what it will not take ────────────────────────────────
seed()
dev, out = device(dry_run=True)
m = manifest({"backup": {"dir": "${HOME}/drive", "keep": 1, "part_size_mb": 1}})
equal("the manifest names the folder", backup.destination(m), W / "home" / "drive")
refuses("with none declared it says how to declare one", lambda: backup.destination(manifest({"backup": {}})), "backup.dir")
clear_calls()
equal("a dry run backs nothing up", backup.run(m, dev, out), None)
check("it says what it would do", "would back up testphone" in out.out.getvalue(), out.out.getvalue())
equal("and runs no helper", calls("helper-python"), [])
check("and makes no folder", not (W / "cache").exists() and not (W / "home" / "drive").exists())

# A set that failed half way is gone again: nothing else would ever remove it.
def half(stage, udid, out, *_):
    out.mkdir(parents=True)
    (out / "part-0000.tar").write_bytes(b"x")
    raise backup.SetupError("the disk is full")
real = {n: getattr(backup, n) for n in ("pack", "status", "_helper", "check_local")}
backup.pack, backup._helper = half, lambda *a, **k: None
backup.status = lambda d: {"encrypted": True}
backup.check_local = lambda stage, udid: {"encrypted": True}
(W / "home").mkdir(exist_ok=True)
dev, out = device()
refuses("a set that cannot be packed fails the run", lambda: backup.run(m, dev, out), "the disk is full")
equal("and leaves no parts in the cloud folder", [p.name for p in (W / "home" / "drive").rglob("part-*")], [])
for n, f in real.items():
    setattr(backup, n, f)

for name, state, plist in (("unfinished", "new", True), ("unencrypted", "finished", False)):
    import plistlib
    where = W / name / UDID
    where.mkdir(parents=True)
    (where / "Status.plist").write_bytes(plistlib.dumps({"SnapshotState": state}))
    (where / "Manifest.plist").write_bytes(plistlib.dumps({"IsEncrypted": plist}))
refuses("an unfinished backup is not accepted", lambda: backup.check_local(W / "unfinished", UDID), "did not finish")
equal("an unencrypted one is reported as such", backup.check_local(W / "unencrypted", UDID)["encrypted"], False)
refuses("an empty stage is incomplete", lambda: backup.check_local(W / "empty", UDID), "incomplete")
done()
EOF
