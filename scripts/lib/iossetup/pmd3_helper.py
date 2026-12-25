"""The part of ios-setup that needs pymobiledevice3's Python API.

Run by the interpreter of pymobiledevice3's own environment (util.Tools
.pmd3_python), never imported by the rest of the package:

    <pmd3 python> pmd3_helper.py <command>      # one JSON request on stdin

Two reasons it exists. The command line has no way to WRITE the Home Screen
layout, and it takes a backup password as an argument, where every process on
the Mac can read it; here the password arrives on stdin. The request and the
reply are JSON; the last line printed is always the reply, {"ok": bool, ...}.
"""
import asyncio
import json
import plistlib
import sys


def reply(ok, **fields):
    fields["ok"] = ok
    print(json.dumps(fields), flush=True)
    return 0 if ok else 1


async def lockdown_for(udid):
    from pymobiledevice3.lockdown import create_using_usbmux
    # autopair off: a write must never be the thing that raises a Trust
    # dialog; pairing is a step the person takes in preflight.
    return await create_using_usbmux(serial=udid, autopair=False)


async def set_icon_state(request):
    """Send setIconState and report whether the device answered.

    Three things here were measured by others on real phones and are kept
    together (2026-12-25, see the layout notes in docs/ios-setup.md): the
    payload is the dictionary form, never the list a read returns; it is a
    BINARY plist, because an iPhone on iOS 27.2.1 kept its old layout when
    sent XML; and the wait for a reply is bounded, because SpringBoard often
    sends none and the library's own call waits for ever. No reply is not a
    failure: the caller re-reads the layout and that decides.
    """
    from pymobiledevice3.service_connection import build_plist
    from pymobiledevice3.services.springboard import SpringBoardServicesService

    lockdown = await lockdown_for(request["udid"])
    message = build_plist({"command": "setIconState", "iconState": request["payload"]}, fmt=plistlib.FMT_BINARY)
    answered = "none"
    service = SpringBoardServicesService(lockdown=lockdown)
    try:
        await service.connect()
        try:
            await asyncio.wait_for(service.service.send_recv_prefixed(message), float(request.get("wait", 5)))
            answered = "reply"
        except asyncio.TimeoutError:
            answered = "none"
        except Exception as exc:  # the device closing the socket is its usual way of saying "done"
            answered = "closed:" + type(exc).__name__
    finally:
        try:
            await asyncio.wait_for(service.close(), 5)
        except Exception:
            pass
    return reply(True, answered=answered)


def progress_printer():
    last = [-1]

    def show(percent):
        whole = int(percent)
        if whole != last[0] and whole % 5 == 0:
            last[0] = whole
            print(f"progress {whole}", flush=True)
    return show


async def backup(request):
    from pymobiledevice3.services.mobilebackup2 import Mobilebackup2Service

    lockdown = await lockdown_for(request["udid"])
    async with Mobilebackup2Service(lockdown) as service:
        if request.get("enable_encryption"):
            await service.change_password(request["directory"], new=request["password"])
        await service.backup(full=bool(request.get("full", True)), backup_directory=request["directory"],
                             progress_callback=progress_printer())
    return reply(True)


async def restore(request):
    from pymobiledevice3.services.mobilebackup2 import Mobilebackup2Service

    lockdown = await lockdown_for(request["udid"])
    async with Mobilebackup2Service(lockdown) as service:
        await service.restore(
            backup_directory=request["directory"], system=bool(request.get("system", True)),
            reboot=bool(request.get("reboot", True)), copy=False,
            settings=bool(request.get("settings", True)), remove=bool(request.get("remove", False)),
            password=request.get("password") or "", source=request.get("source") or "",
            progress_callback=progress_printer(), skip_apps=bool(request.get("skip_apps", False)))
    return reply(True)


COMMANDS = {"set-icon-state": set_icon_state, "backup": backup, "restore": restore}


def main(argv):
    if len(argv) != 2 or argv[1] not in COMMANDS:
        return reply(False, error="usage: pmd3_helper.py " + "|".join(sorted(COMMANDS)))
    try:
        request = json.load(sys.stdin)
    except ValueError as exc:
        return reply(False, error=f"the request on stdin is not JSON: {exc}")
    try:
        return asyncio.run(COMMANDS[argv[1]](request))
    except Exception as exc:
        # The exception's own text only: a request can hold a password and
        # must never be echoed back.
        return reply(False, error=f"{type(exc).__name__}: {exc}")


if __name__ == "__main__":
    sys.exit(main(sys.argv))
