"""A WebDriverAgent that drives nothing: the Settings app of a phone that does
not exist, answering the few requests iossetup.wda makes.

It behaves the way Settings on iOS 27.4 was measured to (2026-12-26), because
each of these cost a wrong result on a real phone before it was known:

- a row with a switch is itself a switch as wide as the row, and a tap on it
  changes nothing; the nameless switch inside it is what flips;
- an alert-style button that is off has no value at all, only `selected`;
- an app's page shows its title before its rows;
- with notifications off, a pane holds the one switch and nothing else;
- an app that is not opened by its identifier lands on the Apps list.

Apps are plain dicts the test owns and can read back afterwards:

    {"name": "Chat", "allow": True, "row": True, "by_id": True, "late": 0,
     "flat": False, "stuck": [], "controls": {"sounds": True, ...},
     "labels": {}}

`controls` holds what the pane offers and whether each is on; `late` is how
many reads pass before the page's rows show; `flat` gives switches with
nothing inside (an older Settings); `stuck` names controls that ignore taps.
"""
import json
import re
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LABELS = {
    "allow": "Allow Notifications", "lock_screen": "Allow on Lock Screen",
    "notification_center": "Allow in Notification Center", "banners": "Allow as Banner",
    "sounds": "Sounds", "badges": "Badges", "show_on_mac": "Show on Mac",
    "background_refresh": "Background App Refresh", "live_activities": "Live Activities",
}
BUTTONS = ("lock_screen", "notification_center", "banners")
ON_APP_PAGE = ("background_refresh", "live_activities")
SWITCH, BUTTON, BAR = "XCUIElementTypeSwitch", "XCUIElementTypeButton", "XCUIElementTypeNavigationBar"


def matches(predicate, element):
    """The handful of NSPredicate forms the client writes, and no more."""
    text = re.sub(r"(\w+) ENDSWITH ('(?:[^'\\]|\\.)*')", r"str(\1 or '').endswith(\2)", predicate)
    text = re.sub(r"(\w+) BEGINSWITH ('(?:[^'\\]|\\.)*')", r"str(\1 or '').startswith(\2)", text)
    text = re.sub(r"\bAND\b", "and", re.sub(r"\bOR\b", "or", text)).replace("nil", "None")
    scope = {"type": element["type"], "label": element.get("label"), "name": element.get("name"), "str": str}
    return bool(eval(text, {"__builtins__": {}}, scope))  # noqa: S307 - a test's own strings


class FakeWda:
    def __init__(self, apps):
        self.apps = apps              # bundle id -> the dict described above
        self.page = None              # None, ("apps",), ("app", bundle) or ("pane", bundle)
        self.reads = 0                # reads of the page since it opened
        self.taps = []                # (bundle, what was tapped)
        self.locked = False
        self.fail_click_in = 0        # the click this many clicks from now is refused as a stale element
        self.refuse_finds = 0         # this many searches are refused, as on a page that is still drawing
        self.opens = 0                # addresses opened since Settings was last ended
        self.requests = 0
        handler = self._handler()
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), handler)
        self.url = f"http://127.0.0.1:{self.server.server_address[1]}"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def close(self):
        self.server.shutdown()
        self.server.server_close()

    # ── What is on the screen ───────────────────────────────────────────────
    def label_of(self, app, key):
        return app.get("labels", {}).get(key, LABELS[key])

    def elements(self):
        """Every element of the page showing, as id -> description."""
        if self.page is None:
            return {}
        found = {}
        if self.page[0] == "apps":
            found["bar"] = {"type": BAR, "name": "Apps"}
            for bundle, app in self.apps.items():
                found[f"open:{bundle}"] = {"type": BUTTON, "label": app["name"]}
            return found
        kind, bundle = self.page
        app = self.apps[bundle]
        if kind == "app":
            found["bar"] = {"type": BAR, "name": "\u200e" + app.get("title", app["name"])}
            found["back"] = {"type": BUTTON, "label": "Back"}
            if self.reads <= app.get("late", 0):
                return found
            found["cellular"] = {"type": BUTTON, "label": "Cellular Data"}
            for key in ON_APP_PAGE:
                if key in app.get("controls", {}):
                    self._switch(found, app, key)
            if app.get("row", True):
                state = "Immediate, Announce" if app["allow"] else "Off"
                found["row"] = {"type": BUTTON, "label": f"Notifications, {state}"}
            return found
        found["bar"] = {"type": BAR, "name": "Notifications"}
        found["back"] = {"type": BUTTON, "label": app["name"]}
        self._switch(found, app, "allow")
        if app["allow"]:
            for key, on in app.get("controls", {}).items():
                if key in ON_APP_PAGE:
                    continue
                if key in BUTTONS:
                    found[f"button:{key}"] = {"type": BUTTON, "label": self.label_of(app, key), "key": key,
                                              "value": "1" if on else None, "selected": bool(on)}
                else:
                    self._switch(found, app, key)
        return found

    def _switch(self, found, app, key):
        on = app["allow"] if key == "allow" else app["controls"][key]
        found[f"switch:{key}"] = {"type": SWITCH, "label": self.label_of(app, key), "key": key,
                                  "value": "1" if on else "0", "width": 330}
        if not app.get("flat"):
            found[f"knob:{key}"] = {"type": SWITCH, "label": None, "key": key,
                                    "value": "1" if on else "0", "width": 63, "inside": f"switch:{key}"}

    def tap(self, ident):
        if self.page is None:
            raise KeyError(ident)
        if self.page[0] == "apps":
            self.page, self.reads = ("app", ident.split(":", 1)[1]), 0
            return
        kind, bundle = self.page
        app = self.apps[bundle]
        what, _, key = ident.partition(":")
        self.taps.append((bundle, ident))
        if ident == "row":
            self.page = ("pane", bundle)
        elif what == "switch" and not app.get("flat"):
            pass  # the middle of the row: the label, which flips nothing
        elif what in ("knob", "switch", "button") and key not in app.get("stuck", []):
            if key == "allow":
                app["allow"] = not app["allow"]
            else:
                app["controls"][key] = not app["controls"][key]

    # ── HTTP ────────────────────────────────────────────────────────────────
    def _handler(self):
        fake = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_args):
                pass

            def reply(self, value, status=200):
                body = json.dumps({"value": value}).encode()
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def gone(self, ident):
                self.reply({"error": "stale element reference",
                            "message": f"The previously found element \"{ident}\" is not present in the current view anymore"}, 404)

            def body(self):
                size = int(self.headers.get("Content-Length") or 0)
                return json.loads(self.rfile.read(size) or b"{}") if size else {}

            def do_DELETE(self):
                self.reply(None)

            def do_GET(self):
                fake.requests += 1
                path = self.path
                if path == "/status":
                    return self.reply({"ready": True})
                if path == "/wda/locked":
                    return self.reply(fake.locked)
                found = re.fullmatch(r"/session/S/element/([^/]+)/(attribute/(\w+)|selected|rect|enabled)", path)
                if not found:
                    return self.reply(None)
                element = fake.elements().get(found.group(1))
                if element is None:
                    return self.gone(found.group(1))
                if found.group(2) == "selected":
                    return self.reply(bool(element.get("selected", False)))
                if found.group(2) == "rect":
                    width = element.get("width", 100)
                    return self.reply({"x": 366 - width, "y": 100, "width": width, "height": 29})
                if found.group(2) == "enabled":
                    return self.reply(True)
                return self.reply(element.get(found.group(3)))

            def do_POST(self):
                fake.requests += 1
                path, data = self.path, self.body()
                if path == "/session":
                    return self.reply({"sessionId": "S"})
                if path.endswith("/wda/apps/terminate"):
                    fake.page, fake.opens = None, 0
                    return self.reply(True)
                if path == "/session/S/url":
                    bundle = data["url"].split(":", 1)[1]
                    app = fake.apps.get(bundle)
                    fake.opens += 1
                    # `by_id` False: never by its identifier. "second": only once Settings is running.
                    known = app and (app.get("by_id", True) is True or (app["by_id"] == "second" and fake.opens > 1))
                    fake.page = ("app", bundle) if known else ("apps",)
                    fake.reads = 0
                    return self.reply(None)
                if path == "/session/S/elements":
                    if fake.refuse_finds:
                        fake.refuse_finds -= 1
                        return self.gone("Dictate")
                    fake.reads += 1
                    return self.reply([{"ELEMENT": ident} for ident, element in fake.elements().items()
                                       if matches(data["value"], element)])
                found = re.fullmatch(r"/session/S/(?:wda/)?element/([^/]+)/(elements|click|scroll)", path)
                if not found:
                    return self.reply(None)
                ident, verb = found.groups()
                elements = fake.elements()
                if ident not in elements:
                    return self.gone(ident)
                if verb == "elements":
                    return self.reply([{"ELEMENT": other} for other, element in elements.items()
                                       if element.get("inside") == ident and matches(data["value"], element)])
                if verb == "click":
                    if fake.fail_click_in:
                        fake.fail_click_in -= 1
                        if fake.fail_click_in == 0:
                            return self.gone(ident)
                    fake.tap(ident)
                return self.reply(None)

        return Handler
