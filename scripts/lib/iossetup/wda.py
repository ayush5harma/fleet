"""A small WebDriverAgent client, for the settings Apple gives no other way to
set on a device nobody supervises.

WebDriverAgent (WDA) is the open-source XCUITest runner Appium drives phones
with. This tool does not build or sign it: the owner installs it once with
their own developer certificate (docs/ios-setup.md says how), and without it
every step here turns into a line of the checklist instead.

What keeps this stable is what it refuses to do. It never taps a coordinate,
never assumes which screen is showing, and never taps before reading: an
element is found by its type and its label, its value is read, it is tapped
only when the value differs from the one wanted, and the value is read again.
A label that is not found is a reported skip, not a guess. A control is
tapped once per run at most, so a slow screen can leave one unchanged but
never flipped twice.

IOS_SETUP_WDA_URL names a WebDriverAgent that is already running (Xcode's or
Appium's, on this Mac's own loopback address); it is then used as it is, and
neither started nor shut down here.
"""
from __future__ import annotations

import json
import os
import re
import socket
import time
import urllib.error
import urllib.request
from typing import Any, Dict, List, Optional

from .device import Device
from .util import SetupError, Ui, state_dir

DEVICE_PORT = 8100
SETTINGS = "com.apple.Preferences"
DEFAULT_RUNNER = "com.facebook.WebDriverAgentRunner.xctrunner"
# One line for the closing list, however many stages found it missing.
INSTALL_HINT = "install WebDriverAgent (docs/ios-setup.md), then run `ios-setup` again"


class WdaError(SetupError):
    pass


def free_port() -> int:
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


class Wda:
    def __init__(self, device: Device, ui: Ui, runner_bundle: Optional[str] = None, env=None):
        self.device, self.ui = device, ui
        self.runner_bundle = runner_bundle or DEFAULT_RUNNER
        self.env = env
        self.port = 0
        self.base = ""
        self.session: Optional[str] = None
        self.procs: List[Any] = []
        self.started_runner = False
        self.log = state_dir(env) / device.udid / "wda.log"
        # WebDriverAgent is always on this Mac's loopback address. A proxy
        # named in the environment (http_proxy) would otherwise be asked to
        # reach it, and could not.
        self.opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    # ── HTTP ────────────────────────────────────────────────────────────────
    def call(self, method: str, path: str, body: Optional[Dict[str, Any]] = None, timeout: float = 30) -> Any:
        data = json.dumps(body).encode("utf-8") if body is not None else None
        request = urllib.request.Request(f"{self.base or f'http://127.0.0.1:{self.port}'}{path}", data=data, method=method,
                                         headers={"Content-Type": "application/json"})
        try:
            with self.opener.open(request, timeout=timeout) as response:
                payload = json.loads(response.read().decode("utf-8") or "{}")
        except urllib.error.HTTPError as exc:
            try:
                payload = json.loads(exc.read().decode("utf-8"))
            except ValueError:
                raise WdaError(f"WDA answered {exc.code} to {path}") from exc
            value = payload.get("value")
            message = value.get("message") if isinstance(value, dict) else str(value)
            raise WdaError(f"WDA refused {path}: {str(message).splitlines()[0][:200]}") from exc
        except (urllib.error.URLError, OSError, ValueError) as exc:
            raise WdaError(f"WDA did not answer {path}: {getattr(exc, 'reason', exc)}") from exc
        return payload.get("value") if isinstance(payload, dict) else payload

    def s(self, path: str) -> str:
        if not self.session:
            raise WdaError("no WDA session")
        return f"/session/{self.session}{path}"

    def alive(self) -> bool:
        try:
            value = self.call("GET", "/status", timeout=4)
        except WdaError:
            return False
        return isinstance(value, dict) and value.get("ready", True) is not False

    # ── Start and stop ──────────────────────────────────────────────────────
    def _forward(self) -> bool:
        self.port = free_port()
        tools = self.device.tools
        candidates = []
        exe = tools.find("pymobiledevice3")
        if exe:
            candidates.append([exe, "usbmux", "forward", str(self.port), str(DEVICE_PORT), "--serial", self.device.udid])
        exe = tools.find("iproxy")
        if exe:
            candidates.append([exe, f"{self.port}:{DEVICE_PORT}", "-u", self.device.udid])
        for argv in candidates:
            proc = self.device.runner.spawn(argv, self.log)
            if proc is None:
                continue
            for _ in range(20):
                time.sleep(0.25)
                if proc.poll() is not None:
                    break
                with socket.socket() as probe:
                    probe.settimeout(0.5)
                    if probe.connect_ex(("127.0.0.1", self.port)) == 0:
                        self.procs.append(proc)
                        return True
            if proc.poll() is None:
                proc.terminate()
        return False

    def _starters(self) -> List[Dict[str, Any]]:
        tools, udid, bundle = self.device.tools, self.device.udid, self.runner_bundle
        found = []
        exe = tools.find("xcrun")
        if exe:
            # Apple's own launcher starts an installed runner on iOS 17 and
            # later without a developer tunnel, which the two below need.
            found.append({"name": "devicectl", "once": [exe, "devicectl", "device", "process", "launch",
                                                         "--device", udid, "--terminate-existing", bundle]})
        exe = tools.find("pymobiledevice3")
        if exe:
            found.append({"name": "pymobiledevice3", "keep": [exe, "developer", "dvt", "xcuitest", bundle],
                          "env": self.device.env()})
        exe = tools.find("ios")
        if exe:
            found.append({"name": "go-ios", "keep": [exe, "runwda", f"--bundleid={bundle}",
                                                      f"--testrunnerbundleid={bundle}",
                                                      "--xctestconfig=WebDriverAgentRunner.xctest", f"--udid={udid}"]})
        return found

    def start(self, wait: float = 25.0) -> bool:
        """True when WDA answers. Nothing on the device changes by starting it."""
        given = (self.env if self.env is not None else os.environ).get("IOS_SETUP_WDA_URL")
        if given:
            # Loopback only: whoever answers this address is given the device's screen.
            if not re.fullmatch(r"http://(127\.0\.0\.1|localhost):\d{1,5}", given.rstrip("/")):
                self.ui.info("IOS_SETUP_WDA_URL must look like http://127.0.0.1:8100")
                return False
            self.base = given.rstrip("/")
            if not self.alive():
                self.ui.info(f"no WebDriverAgent answers at {self.base}")
                return False
            return self._open_session()
        if self.device.installed_version(self.runner_bundle) is None:
            self.ui.info(f"WebDriverAgent ({self.runner_bundle}) is not on the device")
            return False
        if not self._forward():
            self.ui.info("could not forward a port to the device for WebDriverAgent")
            return False
        if not self.alive():
            for starter in self._starters():
                if "once" in starter:
                    self.device.runner.read(starter["once"], timeout=60)
                else:
                    proc = self.device.runner.spawn(starter["keep"], self.log, env=starter.get("env"))
                    if proc is None:
                        continue
                    self.procs.append(proc)
                deadline = time.monotonic() + wait
                while time.monotonic() < deadline and not self.alive():
                    time.sleep(1)
                if self.alive():
                    self.started_runner = True
                    break
            else:
                self.ui.info(f"WebDriverAgent did not start (log: {self.log})")
                self.stop()
                return False
        return self._open_session()

    def _open_session(self) -> bool:
        try:
            value = self.call("POST", "/session", {"capabilities": {"alwaysMatch": {}}})
        except WdaError as exc:
            self.ui.info(str(exc))
            self.stop()
            return False
        self.session = value.get("sessionId") if isinstance(value, dict) else None
        if not self.session:
            self.stop()
            return False
        return True

    def stop(self) -> None:
        if self.session:
            try:
                self.call("POST", "/wda/homescreen", {}, timeout=10)
                self.call("DELETE", f"/session/{self.session}", timeout=10)
            except WdaError:
                pass
            self.session = None
        if self.started_runner:
            try:
                self.call("GET", "/wda/shutdown", timeout=5)
            except WdaError:
                pass
            self.started_runner = False
        for proc in self.procs:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=5)
                except Exception:
                    proc.kill()
        self.procs = []

    def revive(self) -> bool:
        """Start again after WDA stopped answering in the middle of a run
        (seen once on 2026-12-26: "Remote end closed connection")."""
        self.session = None   # the old one died with the runner; do not talk to it while stopping
        self.stop()
        time.sleep(2)
        return self.start()

    def __enter__(self) -> "Wda":
        return self

    def __exit__(self, *_exc) -> None:
        self.stop()

    # ── The device's screen ─────────────────────────────────────────────────
    def locked(self) -> bool:
        try:
            return bool(self.call("GET", "/wda/locked", timeout=10))
        except WdaError:
            return False

    def open_url(self, url: str) -> None:
        self.call("POST", self.s("/url"), {"url": url}, timeout=30)

    def terminate(self, bundle: str) -> None:
        try:
            self.call("POST", self.s("/wda/apps/terminate"), {"bundleId": bundle}, timeout=20)
        except WdaError:
            pass

    def activate(self, bundle: str) -> None:
        self.call("POST", self.s("/wda/apps/activate"), {"bundleId": bundle}, timeout=30)

    def find(self, predicate: str) -> List[str]:
        # While a page is still drawing, WebDriverAgent can refuse a search
        # because an element of the page before has gone ("The previously
        # found element ... is not present in the current view anymore", five
        # apps of one run on 2026-12-26). The page settles; ask again.
        for attempt in range(4):
            try:
                value = self.call("POST", self.s("/elements"), {"using": "predicate string", "value": predicate}, timeout=30)
                break
            except WdaError as exc:
                if attempt == 3 or "is not present in the current view" not in str(exc):
                    raise
                time.sleep(0.6)
        ids = []
        for item in value or []:
            if isinstance(item, dict):
                ids.append(item.get("ELEMENT") or next(iter(item.values())))
        return [i for i in ids if i]

    def attribute(self, element: str, name: str) -> Any:
        return self.call("GET", self.s(f"/element/{element}/attribute/{name}"), timeout=20)

    def click(self, element: str) -> None:
        self.call("POST", self.s(f"/element/{element}/click"), {}, timeout=20)

    def rect(self, element: str) -> Dict[str, Any]:
        value = self.call("GET", self.s(f"/element/{element}/rect"), timeout=20)
        return value if isinstance(value, dict) else {}

    def inside(self, element: str, predicate: str) -> List[str]:
        value = self.call("POST", self.s(f"/element/{element}/elements"),
                          {"using": "predicate string", "value": predicate}, timeout=30)
        ids = [(item.get("ELEMENT") or next(iter(item.values()))) for item in value or [] if isinstance(item, dict)]
        return [i for i in ids if i and i != element]

    def knob(self, element: str) -> str:
        """The part of a switch that flips it. In Settings on iOS 27.4 a row
        with a switch is itself a switch as wide as the row, and a tap on its
        middle lands on the label and changes nothing; the part that flips is
        a nameless switch inside it (measured 2026-12-26: 63 points wide at
        the end of a row of 330, and every tap on the row's middle read back
        unchanged). A switch with nothing inside is its own knob."""
        try:
            inner = self.inside(element, "type == 'XCUIElementTypeSwitch'")
        except WdaError:
            return element
        best, narrowest = element, None
        for item in inner:
            try:
                width = self.rect(item).get("width") or 0
            except WdaError:
                continue
            if width > 0 and (narrowest is None or width < narrowest):
                best, narrowest = item, width
        return best

    def show(self, element: str) -> None:
        try:
            self.call("POST", self.s(f"/wda/element/{element}/scroll"), {"toVisible": True}, timeout=20)
        except WdaError:
            pass

    def source(self) -> str:
        value = self.call("GET", self.s("/source"), timeout=60)
        return value if isinstance(value, str) else json.dumps(value)

    # ── Read, then act, then read again ─────────────────────────────────────
    @staticmethod
    def quote(text: str) -> str:
        return "'" + text.replace("\\", "\\\\").replace("'", "\\'") + "'"

    def toggle(self, label: str, kinds=("XCUIElementTypeSwitch",)) -> Optional[str]:
        """The one element of the given kinds with this label, or None when
        there is none or more than one (two would mean guessing)."""
        types = " OR ".join(f"type == '{k}'" for k in kinds)
        found = self.find(f"({types}) AND label == {self.quote(label)}")
        return found[0] if len(found) == 1 else None

    def is_on(self, element: str, kinds=("XCUIElementTypeSwitch",)) -> Optional[bool]:
        """A switch says 1 or 0. A button that acts as a checkbox (the three
        alert styles of a notification pane) says 1 when on and nothing at
        all when off, so for a button the element's selected state is asked
        first (measured on iOS 27.4, 2026-12-26: the first real write was
        reported as stuck because "nothing" was read as unreadable)."""
        if "XCUIElementTypeButton" in kinds:
            try:
                selected = self.call("GET", self.s(f"/element/{element}/selected"), timeout=20)
            except WdaError:
                selected = None
            if isinstance(selected, bool):
                return selected
            value = self.attribute(element, "value")
            return value in ("1", 1, True, "true")
        value = self.attribute(element, "value")
        if value in ("1", 1, True, "true"):
            return True
        if value in ("0", 0, False, "false"):
            return False
        return None

    def set_toggle(self, label: str, want: bool, kinds=("XCUIElementTypeSwitch",), dry_run: bool = False) -> str:
        """One of: `already`, `changed`, `would`, `absent`, `unreadable`, `stuck`."""
        element = self.toggle(label, kinds)
        if element is None:
            return "absent"
        state = self.is_on(element, kinds)
        if state is None:
            return "unreadable"
        if state == want:
            return "already"
        if dry_run:
            return "would"
        self.show(element)
        element = self.toggle(label, kinds) or element   # scrolling can replace the element
        self.click(self.knob(element) if "XCUIElementTypeSwitch" in kinds else element)
        for _ in range(8):
            time.sleep(0.4)
            again = self.toggle(label, kinds)
            if again is not None and self.is_on(again, kinds) == want:
                return "changed"
        return "stuck"
