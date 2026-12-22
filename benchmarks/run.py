"""Run the opt-in, local-only Chrome fixture. See README before running."""

import argparse
import contextlib
import csv
import json
import os
import select
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path

import AppKit
import ApplicationServices as ax
import local_review
import Quartz as q
from playwright.sync_api import sync_playwright
from score import HERE, MODES, TASKS, participants

NOCA = "ccf20b80fa8633a611d3690a40a612aca763dc09"


def require(ok, reason):
    if not ok:
        raise RuntimeError(reason)


def front():
    app = local_review.get(ax.AXUIElementCreateSystemWide(), "FocusedApplication")
    if app is not None:
        err, pid = ax.AXUIElementGetPid(app, None)
        if not err:
            return pid
    return None


def pointer():
    return tuple(q.CGEventGetLocation(q.CGEventCreate(None)))


def windows():
    return q.CGWindowListCopyWindowInfo(q.kCGWindowListOptionOnScreenOnly, 0)


def elapsed(start):
    return round((time.perf_counter() - start) * 1000)


@contextlib.contextmanager
def process(cmd, env=None):
    child = subprocess.Popen(cmd, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    try:
        yield child
    finally:
        child.stdin.close()
        try:
            child.wait(3)
        except subprocess.TimeoutExpired:
            child.terminate()
            child.wait(3)


def send(child, data):
    print(json.dumps(data), file=child.stdin, flush=True)


def receive(child):
    require(select.select([child.stdout], [], [], 15)[0], "Driver timeout")
    return json.loads(child.stdout.readline())


class Cua:
    def __init__(self, stack, temp):
        driver = os.environ["CUA_DRIVER"]
        env = dict(HOME=temp, TMPDIR=temp, PATH=os.environ["PATH"])
        subprocess.run([driver, "telemetry", "disable"], env=env, check=True, stdout=subprocess.DEVNULL)
        self.child = stack.enter_context(process([driver, "mcp", "--direct"], env))
        self.counter = 0
        info = self.rpc(
            "initialize",
            dict(
                protocolVersion="2025-06-18",
                capabilities={},
                clientInfo=dict(name="fixture", version="1"),
            ),
        )
        require(info["serverInfo"]["version"] == "0.81.1", "Use cua-driver 0.81.1")
        send(self.child, dict(jsonrpc="2.0", method="notifications/initialized"))

    def rpc(self, method, params):
        self.counter += 1
        send(self.child, dict(jsonrpc="2.0", id=self.counter, method=method, params=params))
        while True:
            reply = receive(self.child)
            if reply.get("id") == self.counter:
                return reply.get("result", {"isError": True})

    def call(self, name, **kwargs):
        reply = self.rpc("tools/call", dict(name=name, arguments=kwargs))
        if reply.get("isError"):
            return None
        return reply.get("structuredContent", {})


class Fixture:
    def __init__(self, browser, *, workflow=False):
        webkit = browser.browser_type.name == "webkit"
        require(not webkit or workflow, "Use Chrome for the paired comparison")
        self.page = (browser.new_page(viewport={"width": 840, "height": 610}) if webkit
                     else browser.new_page(no_viewport=True))
        self.marker = "DriverFixture" + uuid.uuid4().hex[:12]
        self.url = (HERE / ("workflow.html" if workflow else "fixture.html")).as_uri()
        self.page.goto(self.url)
        self.page.evaluate("title => document.title = title", self.marker)
        if webkit:
            self.pid = self.activate_webkit()
        else:
            info = browser.new_browser_cdp_session().send("SystemInfo.getProcessInfo")
            self.pid = next(p["id"] for p in info["processInfo"] if p["type"] == "browser")
        window = local_review.wait(lambda: self.window())
        self.wid = window["kCGWindowNumber"]
        self.bounds = dict(window["kCGWindowBounds"])
        require(
            self.bounds["X"] + self.bounds["Width"]
            < AppKit.NSScreen.screens()[0].frame().size.width - 470,
            "Leave space to the right for local review",
        )
        self.expected = self.pid
        self.guard()

    def activate_webkit(self):
        # Playwright WebKit starts behind the active app and has no Chrome
        # debugging session. Identify the exact test window before activation.
        def matching():
            matches = [w for w in windows() if self.marker in w.get("kCGWindowName", "")
                       and w["kCGWindowLayer"] == 0]
            return matches[0] if len(matches) == 1 else None

        initial = local_review.wait(matching)
        pid = initial["kCGWindowOwnerPID"]
        app = AppKit.NSRunningApplication.runningApplicationWithProcessIdentifier_(pid)
        require(app and app.bundleIdentifier() == "org.webkit.Playwright"
                and app.activateWithOptions_(AppKit.NSApplicationActivateIgnoringOtherApps),
                "Cannot activate the disposable WebKit process")
        local_review.wait(lambda: front() == pid)
        self.page.wait_for_timeout(550)
        final = local_review.wait(matching)
        require(final["kCGWindowOwnerPID"] == pid
                and final["kCGWindowNumber"] == initial["kCGWindowNumber"], "Test window changed")
        return pid

    def window(self):
        return next(
            (
                w
                for w in windows()
                if w["kCGWindowOwnerPID"] == self.pid
                and self.marker in w.get("kCGWindowName", "")
                and w["kCGWindowLayer"] == 0
            ),
            None,
        )

    def guard(self, *, picker=None):
        win = self.window()
        require(
            win
            and win["kCGWindowNumber"] == self.wid
            and win["kCGWindowBounds"] == self.bounds
            and self.page.url.split("#")[0] == self.url,
            "Stop. The fixture window or selected document changed.",
        )
        active = front()
        if picker is not None and active in (None, picker):
            # A menu in our nonactivating picker can still own AX focus.
            # Never bring a window forward or retry an action.
            def ready():
                app = AppKit.NSWorkspace.sharedWorkspace().frontmostApplication()
                require(app and app.processIdentifier() == self.expected,
                        "Stop. The foreground app changed during selection.")
                focus = front()
                require(focus in (None, picker, self.expected), "Stop. Another app took focus.")
                return focus == self.expected

            local_review.wait(ready, timeout=0.25)
            print("Picker released focus before measurement", flush=True)
            return self.guard()
        require(active == self.expected, "Stop. The foreground app changed.")

    def focus_page(self):
        """Optional keyboard-focus control, once before the rotation and outside scoring."""
        self.guard()
        # Chrome can leave keyboard focus in the toolbar even after a DOM
        # click. Run the fixture's normal setup once and verify native focus.
        require(self.url == (HERE / "fixture.html").as_uri(), "Expected the local action fixture")
        self.page.bring_to_front()
        self.page.evaluate("prepare", ["scroll", 0])
        app = ax.AXUIElementCreateApplication(self.pid)

        def focused():
            item = local_review.get(app, "FocusedUIElement")
            if local_review.get(item, "Role") == "AXGroup":
                item = local_review.get(item, "Parent")
            return local_review.get(item, "Role") == "AXWebArea"

        local_review.wait(focused)
        self.guard()

    def background(self):
        self.guard()
        finder = AppKit.NSRunningApplication.runningApplicationsWithBundleIdentifier_(
            "com.apple.finder"
        )[0]
        self.expected = finder.processIdentifier()
        # AXFrontmost can report success with Finder minimized and Chrome still in front.
        require(finder.activateWithOptions_(AppKit.NSApplicationActivateIgnoringOtherApps),
                "Cannot activate Finder")
        local_review.wait(lambda: front() == self.expected)
        time.sleep(0.4)
        self.guard()


def raystep(child, fixture, foreground, task, x, y):
    send(child, dict(tool="observe"))
    local_review.select(child.pid, fixture.marker, fixture.wid, foreground)
    initial = receive(child)
    require(initial.get("mode") == ("Drive" if foreground else "Background"), "Wrong session mode")
    if not foreground:
        time.sleep(2.4)  # Let Chrome finish enabling Accessibility for this new session.
    point = f"{round(x * 1000)} {round(y * 1000)}"
    if task == "scroll":
        command, label = f"scroll {point} 0 -240", "Scroll 0, -240"
    elif task == "home":
        command, label = "key home", "Key “home”"
    else:
        command, label = "click " + point, "Click at " + point.replace(" ", ", ")
    fixture.guard(picker=child.pid)
    start = time.perf_counter()
    send(child, dict(tool="observe", image=True))
    view = receive(child)
    read = elapsed(start)
    if "jpeg" not in view:
        return read, 0, "read_error"
    fixture.guard()
    start = time.perf_counter()
    send(child, dict(tool="act", view=view["view"], command=command))
    local_review.approve(child.pid, fixture.marker, label, fixture.guard)
    reply = receive(child)
    return read, elapsed(start), reply["status"]


def cua(client, fixture, foreground, task, x, y):
    target = dict(pid=fixture.pid, window_id=fixture.wid)
    start = time.perf_counter()
    view = client.call("get_window_state", **target)
    read = elapsed(start)
    if not view or view.get("window_id") != fixture.wid:
        return read, 0, "read_error"
    point = dict(x=round(x * view["screenshot_width"]), y=round(y * view["screenshot_height"]))
    args = dict(**target, post_action_wait="none")
    if foreground:
        args["delivery_mode"] = "foreground"
    if task == "home":
        name = "press_key"
        args.update(key="home", modifiers=[])
    elif task == "scroll":
        name = "scroll"
        args.update(**point, direction="down", amount=3)
    else:
        name = "click"
        args.update(**point, capture_id=view["capture_id"])
    fixture.guard()
    start = time.perf_counter()
    result = client.call(name, **args)
    return read, elapsed(start), "returned" if result is not None else "error"


def adapter(child, fixture, foreground, task, x, y):
    start = time.perf_counter()
    send(child, dict(task="read", foreground=foreground))
    reply = receive(child)
    read = elapsed(start)
    if reply == "error":
        return read, 0, "read_error"
    require(reply in ("19.0.0", "returned"), "Unexpected adapter version")
    fixture.guard()
    start = time.perf_counter()
    send(child, dict(task=task, foreground=foreground, x=x, y=y))
    result = receive(child)
    return read, elapsed(start), result


def trial(fixture, drivers, mode, number, name, order, task):
    page = fixture.page
    foreground = mode == "foreground"
    fixture.guard()
    x, y = page.evaluate("prepare", [task, number])
    page.wait_for_timeout(200)
    require(0.04 < x < 0.96 and 0.12 < y < 0.93, "Target outside test page")
    require(page.evaluate("read", task) == (360 if task == "home" else 0), "Bad initial state")
    origin = pointer()
    fixture.guard()
    args = fixture, foreground, task, x, y
    start = time.perf_counter()
    if name in ("raystep", "raystep2"):
        command = ([os.environ["RAYSTEP_2_DRIVER"], "session-2"] if name == "raystep2"
                   else [os.environ["RAYSTEP_DRIVER"], "session"])
        with process(command) as child:
            read, send_ms, response = raystep(child, *args)
    else:
        handler = cua if name == "cua" else adapter
        read, send_ms, response = handler(drivers[name], *args)
    adapter_ms = elapsed(start)
    same = front() == fixture.expected
    still = pointer() == origin
    page.wait_for_timeout(550)
    first = page.evaluate("read", task)
    page.wait_for_timeout(200)
    second = page.evaluate("read", task)
    return dict(
        mode=mode,
        round=number,
        task=task,
        driver=name,
        order=order,
        response=response,
        read_ms=read,
        send_ms=send_ms,
        adapter_ms=adapter_ms,
        first=first,
        second=second,
        changed=int(page.evaluate("changed")),
        focus=int(same and front() == fixture.expected),
        pointer=int(still and pointer() == origin),
    )


def run(output, blocks, only, experiment=False, page_focus=False):
    repo = Path(os.environ["NOCA"]).resolve()
    require(
        subprocess.check_output(["git", "-C", repo, "rev-parse", "HEAD"], text=True).strip() == NOCA,
        "Use the documented NOCA revision",
    )
    subprocess.run(
        ["git", "-C", repo, "diff", "--quiet", "HEAD", "--", "controllers/computer_controller"],
        check=True,
    )
    with (
        sync_playwright() as pw,
        tempfile.TemporaryDirectory() as temp,
        contextlib.ExitStack() as stack,
    ):
        browser = pw.chromium.launch(
            headless=False,
            channel="chrome",
            args=[
                "--window-position=38,92",
                "--window-size=940,700",
                "--force-renderer-accessibility=complete",
            ],
        )
        stack.callback(browser.close)
        fixture = Fixture(browser)
        if page_focus:
            fixture.focus_page()
        ids = [str(fixture.pid), str(fixture.wid)]
        drivers = {
            "cua": Cua(stack, temp),
            "simulang": stack.enter_context(process(["node", HERE / "simulang.cjs", *ids])),
            "noca": stack.enter_context(
                process(
                    [sys.executable, HERE / "noca.py", *ids],
                    dict(os.environ, PYTHONPATH=str(repo / "controllers")),
                )
            ),
        }
        print("Chrome", browser.version, fixture.bounds, flush=True)
        writer = None
        for mode, original in MODES.items():
            if only and only != mode:
                continue
            names = participants(mode, experiment)
            if mode == "background":
                fixture.background()
            for driver in original[1:]:
                if driver == "cua":
                    view = drivers[driver].call(
                        "get_window_state", pid=fixture.pid, window_id=fixture.wid
                    )
                    require(view and view.get("window_id") == fixture.wid, "cua-driver warm-up failed")
                else:
                    send(drivers[driver], dict(task="read", foreground=mode == "foreground"))
                    require(
                        receive(drivers[driver]) == ("19.0.0" if driver == "simulang" else "returned"),
                        "Adapter warm-up failed",
                    )
            for i in range(blocks * len(names)):
                start = i % len(names)
                for order, driver in enumerate(names[start:] + names[:start], 1):
                    for task in TASKS:
                        load = os.getloadavg()[0]
                        row = trial(fixture, drivers, mode, i + 1, driver, order, task)
                        if page_focus:
                            row["start"] = "page"
                        if experiment:
                            row["load_1m"] = round(load, 2)
                        if writer is None:
                            writer = csv.DictWriter(output, fieldnames=list(row), lineterminator="\n")
                            writer.writeheader()
                        writer.writerow(row)
                        output.flush()
                        print(*row.values(), flush=True)
                        if not row["focus"] and mode == "background" and front() == fixture.pid:
                            # This is still a miss. Restore Finder before the next independent trial.
                            fixture.expected = fixture.pid
                            fixture.background()
                        fixture.guard()


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument(
        "--run",
        action="store_true",
        required=True,
        help="Allow foreground input and local review of fixed actions in this offline fixture",
    )
    cli.add_argument("--blocks", type=int, choices=(1, 2), default=2)
    cli.add_argument("--raystep-2", action="store_true", help="Add Raystep 2.0 to each rotation")
    cli.add_argument("--page-focus", action="store_true",
                     help="Verify keyboard focus on the fixture page before the first arm")
    cli.add_argument("--mode", choices=tuple(MODES), help="Run one complete mode in isolation")
    cli.add_argument("output", type=argparse.FileType("x"))
    args = cli.parse_args()
    with args.output:
        run(args.output, args.blocks, args.mode, args.raystep_2, args.page_focus)
