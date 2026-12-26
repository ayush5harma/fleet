#!/usr/bin/env bash
#
# Secrets stay off command lines: a sentinel password is followed through a
# backup, a restore, the helper that talks to pymobiledevice3 and the hand-over
# to Eider, while every process started is recorded.
#
#   bash test/ios-setup/secrets.sh
set -u
# shellcheck source-path=SCRIPTDIR source=fixtures/world.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures/world.sh"

python3 - <<'EOF'
import builtins, datetime, json, os, plistlib, subprocess, sys, time
from harness import *
from iossetup import backup, eider, secrets
from iossetup.util import Runner

SECRET = "sentinel-secret-4f1c"
ARGV = []
RealPopen = subprocess.Popen

class Spy(RealPopen):
    def __init__(self, args, *rest, **kwargs):
        ARGV.append([str(a) for a in args])
        super().__init__(args, *rest, **kwargs)

subprocess.Popen = Spy  # subprocess.run goes through this name too

def clean_argv(what):
    check(what, ARGV and not any(SECRET in part for argv in ARGV for part in argv),
          [a for a in ARGV if any(SECRET in p for p in a)])

# ── Where a password comes from ─────────────────────────────────────────────
equal("the environment answers first", secrets.lookup("IOS_BACKUP_PASSWORD", Runner(ui()), {"IOS_BACKUP_PASSWORD": "x"}), "x")
ARGV.clear()
equal("with the stores off and no terminal there is none",
      secrets.lookup("IOS_BACKUP_PASSWORD", Runner(ui()), {"IOS_SETUP_NO_SECRET_STORES": "1"}), None)
equal("and no store was asked", ARGV, [])
check("the advice never puts a value on a command line",
      secrets.how_to_store("IOS_BACKUP_PASSWORD").count("-w`") == 1)

# ── Backup, turning encryption on ───────────────────────────────────────────
(W / "drive").mkdir()
options = {"backup": {"dir": str(W / "drive" / "backups"), "keep": 1, "part_size_mb": 1}}
env = dict(os.environ, IOS_BACKUP_PASSWORD=SECRET)
seed(encrypted=False)

dev, out = device()
refuses("unattended, encryption is never turned on and nothing is copied",
        lambda: backup.run(manifest(options), dev, out, env), "unencrypted backup is never copied")
check("no set was made", not (W / "drive" / "backups").exists())

builtins.input = lambda *_: "y"
dev, out = device(out=ui(interactive=True))
ARGV.clear()
made = backup.run(manifest(options), dev, out, env)
index = json.loads((made / "backup.json").read_text())
equal("a finished set is written, naming the device and its parts",
      (index["format"], index["udid"], index["encrypted"], len(index["parts"])), (backup.FORMAT, UDID, True, 1))
request = json.loads((STUB / "helper-backup.json").read_text())
equal("the password reached the helper on stdin", (request["enable_encryption"], request["password"]), (True, SECRET))
clean_argv("and no command line held it")
check("nor the output, nor the set's index",
      SECRET not in out.out.getvalue() and SECRET not in (made / "backup.json").read_text())
check("the local copy is removed", not (W / "cache" / "backup" / UDID).exists())

# ── Restore ─────────────────────────────────────────────────────────────────
seed()
for what, interactive, typed in (("unattended", False, "testphone"), ("with the wrong name typed", True, "yes")):
    builtins.input = lambda *_: typed
    dev, out = device(out=ui(interactive=interactive))
    (STUB / "helper-restore.json").unlink(missing_ok=True)
    check(f"a restore does not start {what}", backup.restore(manifest(options), dev, out, env=env) is False
          and not (STUB / "helper-restore.json").exists())
builtins.input = lambda *_: "testphone"
dev, out = device(out=ui(interactive=True))
ARGV.clear()
check("a restore runs once the device's name is typed", backup.restore(manifest(options), dev, out, env=env), out.out.getvalue())
request = json.loads((STUB / "helper-restore.json").read_text())
equal("the password reached the helper on stdin", (request["password"], request["source"]), (SECRET, UDID))
clean_argv("and no command line held it")
check("the unpacked copy is removed", not (W / "cache" / "backup" / "restore").exists())
dev, out = device(dry_run=True)
(STUB / "helper-restore.json").unlink()
check("a dry restore says what it would replace",
      backup.restore(manifest(options), dev, out, env=env) and "replaces the data" in out.out.getvalue()
      and not (STUB / "helper-restore.json").exists())

# ── The real helper, over a stand-in pymobiledevice3 ────────────────────────
fake = W / "fake" / "pymobiledevice3"
(fake / "services").mkdir(parents=True)
(fake / "__init__.py").write_text("")
(fake / "services" / "__init__.py").write_text("")
(fake / "lockdown.py").write_text("""
async def create_using_usbmux(serial=None, autopair=True):
    record(serial=serial, autopair=autopair)
    return object()
import json, os
def record(**fields):
    with open(os.environ["W"] + "/stub/real-helper.jsonl", "a") as handle:
        handle.write(json.dumps(fields) + "\\n")
""")
(fake / "service_connection.py").write_text("""
import plistlib
def build_plist(value, fmt=plistlib.FMT_XML):
    return plistlib.dumps(value, fmt=fmt)
""")
(fake / "services" / "springboard.py").write_text("""
import plistlib
from pymobiledevice3.lockdown import record
class Connection:
    async def send_recv_prefixed(self, message):
        value = plistlib.loads(message)
        record(binary=message.startswith(b"bplist00"), command=value["command"], state=value["iconState"])
class SpringBoardServicesService:
    def __init__(self, lockdown): self.service = Connection()
    async def connect(self): pass
    async def close(self): pass
""")
(fake / "services" / "mobilebackup2.py").write_text("""
import os
from pymobiledevice3.lockdown import record
class Mobilebackup2Service:
    def __init__(self, lockdown): pass
    async def __aenter__(self): return self
    async def __aexit__(self, *exc): return False
    async def change_password(self, directory, new=""):
        if os.environ.get("FAKE_FAILS"): raise RuntimeError("the device said no")
        record(password=new)
    async def backup(self, **kwargs): kwargs["progress_callback"](10.0)
    async def restore(self, **kwargs): record(restore_password=kwargs["password"], remove=kwargs["remove"])
""")
helper = REPO / "scripts" / "lib" / "iossetup" / "pmd3_helper.py"

def run_helper(command, request, **more):
    (STUB / "real-helper.jsonl").unlink(missing_ok=True)
    done_ = subprocess.run([sys.executable, str(helper), command], input=request, capture_output=True, text=True,
                           env=dict(os.environ, PYTHONPATH=str(W / "fake"), **more))
    log = STUB / "real-helper.jsonl"
    seen = [json.loads(x) for x in log.read_text().splitlines()] if log.is_file() else []
    return done_, json.loads(done_.stdout.strip().splitlines()[-1]), seen

ask = json.dumps({"udid": UDID, "directory": str(W), "enable_encryption": True, "password": SECRET})
done_, reply, seen = run_helper("backup", ask)
equal("the helper reads its request, password and all, from stdin",
      (reply["ok"], [s["password"] for s in seen if "password" in s]), (True, [SECRET]))
equal("it never pairs on its own", seen[0], {"serial": UDID, "autopair": False})
check("it reports progress and never echoes the password",
      "progress 10" in done_.stdout and SECRET not in done_.stdout + done_.stderr, done_.stdout)
done_, reply, seen = run_helper("backup", ask, FAKE_FAILS="1")
check("a failure is a reply, without the request in it",
      reply["ok"] is False and "the device said no" in reply["error"] and SECRET not in done_.stdout + done_.stderr, reply)
done_, reply, seen = run_helper("restore", ask)
equal("restore takes its password the same way and removes nothing by default",
      [(s["restore_password"], s["remove"]) for s in seen if "restore_password" in s], [(SECRET, False)])
payload = {"buttonBar": [], "iconLists": [], "ignored": ["com.example.a"]}
done_, reply, seen = run_helper("set-icon-state", json.dumps({"udid": UDID, "payload": payload, "wait": 1}))
sent = [s for s in seen if "command" in s]
equal("the layout goes as a binary plist of the dictionary form",
      (reply["ok"], sent[0]["binary"], sent[0]["command"], sent[0]["state"]), (True, True, "setIconState", payload))
done_, reply, seen = run_helper("backup", "not json " + SECRET)
check("a bad request is refused without repeating it", reply["ok"] is False and SECRET not in done_.stdout, reply)

# ── The hand-over to Eider ──────────────────────────────────────────────────
certs = SETUP / "certs"
certs.mkdir(parents=True)
(certs / "dev.p12").write_bytes(b"not a real certificate")
(certs / "dev.mobileprovision").write_bytes(plistlib.dumps({
    "Name": "Test profile", "ProvisionedDevices": [UDID], "TeamIdentifier": ["TEAM000000"],
    "ExpirationDate": datetime.datetime(2099, 1, 1), "Entitlements": {"application-identifier": "TEAM000000.*"}}))
handover = {"eider": {"bundle_id": "com.example.eider", "handover": True}, "signing": {"certificates_dir": "certs"},
            "sources": ["https://example.com/source.json"]}
seed(apps={"com.example.eider": app("Eider")})
put("result.json", {"format": "eider-setup-result", "ok": True,
                    "importedAt": datetime.datetime.now(datetime.timezone.utc).isoformat()})
env = dict(os.environ, SIGNING_P12_PASSWORD=SECRET)
time.sleep = lambda *_: None  # the wait for Eider's answer, not under test

def leftovers():
    return sorted(p.name for p in (W / "tmp").iterdir())

dev, out = device()
ARGV.clear()
equal("Eider confirms the import", eider.run(manifest(handover), dev, out, [], env), True)
pushed = json.loads((STUB / "pushed").read_text())
equal("the setup file carries the certificate and its password", pushed["certificates"][0]["password"], SECRET)
clean_argv("no command line held the password")
check("the output does not either", SECRET not in out.out.getvalue())
where = json.loads((STUB / "push.json").read_text())
equal("it sat in a private folder, readable by the owner alone", (where["dir_mode"], where["file_mode"]), (0o700, 0o600))
check("and both are gone", not os.path.exists(where["local"]) and not os.path.exists(os.path.dirname(where["local"])))
equal("nothing is left in the temporary folder", leftovers(), [])

mark_stub("push-fails")
dev, out = device()
equal("a copy that fails is reported", eider.run(manifest(handover), dev, out, [], env), False)
equal("and still leaves nothing behind", leftovers(), [])
(STUB / "push-fails").unlink()

# Eider alone removes the file. One that never answers must not leave the
# certificate and its password on the device (security review, 2026-12-26).
(STUB / "result.json").rename(STUB / "result.later")
dev, out = device()
equal("no answer from Eider is not a success", eider.run(manifest(handover), dev, out, [], env, wait=1), False)
equal("an empty file took the place of the certificate", sorted(json.loads((STUB / "pushed").read_text())), ["format", "version"])
check("and it says to run the step again", "run this step again" in out.out.getvalue(), out.out.getvalue())
(STUB / "result.later").rename(STUB / "result.json")

dev, out = device(dry_run=True)
(STUB / "pushed").unlink()
equal("a dry run hands nothing over", eider.run(manifest(handover), dev, out, [], env), None)
check("and writes no setup file", not (STUB / "pushed").exists() and leftovers() == [])

for field in ("p12", "provision"):
    dev, out = device()
    typo = dict(handover, eider=dict(handover["eider"], certificate={field: "certs/typo." + field}))
    try:
        cert = eider.certificate(manifest(typo), dev, out, env)
        check(f"a certificate.{field} that is not there is said, not a traceback",
              cert is None and "typo." + field in out.out.getvalue(), out.out.getvalue())
    except Exception as exc:
        check(f"a certificate.{field} that is not there is said, not a traceback", False, f"{type(exc).__name__}: {exc}")

# And statically, for the paths not run here: no password flag is ever built.
package = REPO / "scripts" / "lib" / "iossetup"
flags = [f"{p.name}: {line.strip()}" for p in package.glob("*.py") for line in p.read_text().splitlines()
         if any(f in line for f in ('"--password"', '"-passin"', '"-passout"', '"pass:'))]
equal("no password flag is built anywhere in the package", flags, [])
done()
EOF
