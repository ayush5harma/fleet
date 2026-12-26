#!/usr/bin/env bash
#
# Files a cloud client has not put on this Mac: the setup folder, the .ipa
# files and the certificates usually sit in a cloud folder, where a file is a
# placeholder until something asks for it. ios-setup asks first, with a bound,
# and says what to do about one that does not arrive.
#
# No test can make a real placeholder (the flag is the kernel's), so the one
# question "is this a placeholder" is answered from a marker file, and the two
# programs that fetch (brctl, the bounded read) are stubs that remove it.
#
#   bash test/ios-setup/cloud-files.sh
set -u
# shellcheck source-path=SCRIPTDIR source=fixtures/world.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures/world.sh"

# fetch: what brctl does for a file iCloud holds. never: a client that is busy.
# shellcheck disable=SC2016
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/fetch.calls"\n[ "$1" = download ] && rm -f "$2.placeholder"\nexit 0\n' "$W" > "$W/bin/fetch"
# shellcheck disable=SC2016
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/never.calls"\nexit 0\n' "$W" > "$W/bin/never"
# shellcheck disable=SC2016
printf '#!/bin/sh\nfor a; do f="$a"; done\nprintf "%%s\\n" "$f" >> "%s/read.calls"\nrm -f "$f.placeholder"\nexit 0\n' "$W" > "$W/bin/reader"
chmod +x "$W/bin/fetch" "$W/bin/never" "$W/bin/reader"

python3 - <<'EOF'
import json, os, time, types
from pathlib import Path
from harness import *
from iossetup import apps, util
from iossetup.util import ensure_local, is_dataless, read_json, sha256_file

real_probe = list(util.READ_PROBE)
check("a file that is here is no placeholder", not is_dataless(Path(__file__ if "__file__" in dir() else os.devnull)))
check("neither is one that does not exist", not is_dataless(W / "nothing"))

# From here on a file is a placeholder while <file>.placeholder exists.
def marked(path):
    return Path(str(path) + ".placeholder").exists()
util.is_dataless = marked
apps.is_dataless = marked
util.READ_PROBE = [str(W / "bin" / "never")]

def placeholder(path, text="{}"):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    if not path.exists():
        path.write_text(text)
    Path(str(path) + ".placeholder").write_text("")
    return path

def lines(name):
    f = W / name
    return f.read_text().splitlines() if f.exists() else []

def env(brctl, **more):
    e = dict(os.environ, IOS_SETUP_BRCTL=str(W / "bin" / brctl))
    e.update(more)
    return e

# ── A file that is already here ─────────────────────────────────────────────
here = W / "cloud" / "here.json"
here.parent.mkdir(parents=True)
here.write_text('{"a": 1}')
said = []
equal("a local file comes straight back", ensure_local(here, say=said.append, env=env("fetch")), here)
equal("nothing was asked for", lines("fetch.calls"), [])
equal("and nothing was said", said, [])

# ── One that iCloud fetches on request ──────────────────────────────────────
f = placeholder(W / "cloud" / "manifest.json", '{"version": 1}')
said = []
equal("a placeholder is returned once it is here", ensure_local(f, say=said.append, env=env("fetch")), f)
equal("it was asked for by path", lines("fetch.calls"), [f"download {f}"])
check("and the person was told once, with the bound", len(said) == 1 and "manifest.json" in said[0] and "up to" in said[0], str(said))

# ── One that another client fetches when it is read ─────────────────────────
util.READ_PROBE = [str(W / "bin" / "reader")]
f = placeholder(W / "cloud" / "drive.json")
equal("without brctl, a bounded read fetches it", ensure_local(f, env=env("no-such-brctl")), f)
equal("the read named the file", lines("read.calls"), [str(f)])
util.READ_PROBE = [str(W / "bin" / "never")]

# ── One that does not arrive ────────────────────────────────────────────────
f = placeholder(W / "cloud" / "stuck.ipa")
t0 = time.monotonic()
refuses("a file that never arrives is an error that says what to do",
        lambda: ensure_local(f, wait=1.5, env=env("never")), str(f), "did not arrive", "Finder")
took = time.monotonic() - t0
check("within its bound", 1.0 <= took < 8.0, f"{took:.1f} s")
equal("it was asked for once, not once a second", len(lines("never.calls")) >= 1 and
      sum(1 for l in lines("never.calls") if l.startswith("download ")), 1)
refuses("IOS_SETUP_CLOUD_WAIT sets the bound", lambda: ensure_local(f, env=env("never", IOS_SETUP_CLOUD_WAIT="1")),
        "within 1 s")

# ── The readers go through it ───────────────────────────────────────────────
os.environ["IOS_SETUP_BRCTL"] = str(W / "bin" / "fetch")
f = placeholder(W / "cloud" / "layout-iphone.json", '{"dock": []}')
equal("read_json fetches, then reads", read_json(f), {"dock": []})
f = placeholder(W / "cloud" / "blob.bin", "abc")
equal("sha256_file fetches, then hashes", sha256_file(f),
      "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

# The folder of .ipa files: one that arrives is indexed; one that does not is
# said by name, and the rest of the folder is still read.
store = W / "cloud" / "apps"
good = ipa(store / "Good.ipa", "com.example.good", "2.0")
late = placeholder(ipa(store / "sub" / "Late.ipa", "com.example.late", "1.1"))
out = ui()
found = apps.scan_ipa_dirs([store], out)
equal("an .ipa in the cloud is fetched and indexed", sorted(found), ["com.example.good", "com.example.late"])
check("and the person saw that it was waited for", "Late.ipa is in a cloud folder" in out.out.getvalue(), out.out.getvalue())

os.environ["IOS_SETUP_BRCTL"] = str(W / "bin" / "never")
os.environ["IOS_SETUP_CLOUD_WAIT"] = "1"
stuck = placeholder(ipa(store / "Stuck.ipa", "com.example.stuck", "3.0"))
out = ui()
found = apps.scan_ipa_dirs([store], out)
equal("one that does not arrive is left out", sorted(found), ["com.example.good", "com.example.late"])
check("and said by name, with what to do", "Stuck.ipa" in out.out.getvalue() and "Finder" in out.out.getvalue(),
      out.out.getvalue())

# A manifest that is a placeholder loads like any other.
os.environ["IOS_SETUP_BRCTL"] = str(W / "bin" / "fetch")
del os.environ["IOS_SETUP_CLOUD_WAIT"]
SETUP.mkdir(parents=True, exist_ok=True)
(SETUP / "manifest.json").write_text(json.dumps({"version": 1, "apps": {"Mine": "com.example.mine"}}))
placeholder(SETUP / "manifest.json")
from iossetup.manifest import load
e = dict(os.environ, IOS_SETUP_BASE=str(W / "no-base.json"))
m = load(SETUP, None, e)
check("the manifest in a cloud folder loads", "Mine" in m["apps"], str(m["apps"]))
check("its placeholder is gone", not marked(SETUP / "manifest.json"))

# A restore reads every part to check it. Parts still in the cloud are asked for
# before that first read, not after it (review, 2026-12-26).
from iossetup import backup
order = []
real_local, real_read = backup.ensure_local, backup._read_with_retry
backup.ensure_local = lambda path, **_: order.append("local")
backup._read_with_retry = lambda path: order.append("read") or "sum"
part = W / "cloud" / "set" / "part-0000.tar"
part.parent.mkdir(parents=True, exist_ok=True); part.write_bytes(b"x")
phone = types.SimpleNamespace(name="Test phone", udid="u", os_version="1.0", runner=types.SimpleNamespace(dry_run=False))
index = part.parent / "backup.json"
index.write_text(json.dumps({"format": backup.FORMAT, "udid": "u", "os": "2.0", "created": "now",
                             "parts": [{"name": part.name, "size": 1, "sha256": "sum"}]}))
try:
    backup.restore({"backup": {}}, phone, ui(), source=str(part.parent), env=dict(os.environ))
except backup.SetupError as exc:
    check("the restore stopped at the older iOS, after the check", "older iOS" in str(exc), str(exc))
equal("a part is on this Mac before it is first read", order, ["local", "read"])
backup.ensure_local, backup._read_with_retry = real_local, real_read

equal("the real probe was left alone", real_probe, ["/usr/bin/head", "-c", "1"])
done()
EOF
