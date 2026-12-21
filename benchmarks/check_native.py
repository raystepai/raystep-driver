"""Test the same learning session on a local AppKit form. Takes over the desktop."""

import argparse
import os
import plistlib
import subprocess
import tempfile
import time
import uuid
from pathlib import Path

import local_review
from run import Fixture, front, process, require
from workflow import Session

LABEL = "Delivery options"
GOAL = "Postal code"


class Native(Fixture):
    def __init__(self, child, marker):
        self.expected = self.pid = child.pid
        self.marker = marker
        initial = local_review.wait(lambda: self.window())
        self.wid = initial["kCGWindowNumber"]
        self.bounds = dict(initial["kCGWindowBounds"])
        local_review.wait(lambda: front() == child.pid)
        self.guard()

    def guard(self):
        win = self.window()
        require(
            front() == self.pid
            and win
            and win["kCGWindowNumber"] == self.wid
            and win["kCGWindowBounds"] == self.bounds,
            "AppKit fixture lost focus or moved",
        )


def exercise(session, root):
    def verify(expected):
        for interval in (0.55, 0.2):
            time.sleep(interval)
            session.fixture.guard()
            actual = (root / "observation").read_text().strip()
            require(actual == expected, f"AppKit state {actual!r}, expected {expected!r}")

    first = session.observe(GOAL)
    require("reveal" not in first, "Suggested a control before training")
    for state in ("1 0 false false", "2 0 true false"):
        view = session.observe(GOAL)
        [box] = [c for c in view["controls"] if c["label"] == "AXCheckBox " + LABEL]
        require(session.act(view, box) == "verified", "Native transition unconfirmed")
        verify(state)
    (root / "shift").touch()
    verify("2 0 true true")
    view = session.observe(GOAL)
    [hint] = [c for c in view["controls"] if c["id"] == view.get("reveal")]
    require(
        hint["label"] == "AXCheckBox " + LABEL and hint["x"] != box["x"],
        "Did not rebind moved control",
    )
    require(session.act(view, hint) == "verified", "Suggested control failed")
    verify("3 0 false true")
    view = session.observe(GOAL)
    [field] = [c for c in view["controls"] if c["label"] == "AXTextField " + GOAL]
    require(session.act(view, field, "WX7") == "verified", "Field edit unconfirmed")
    verify("3 0 false true WX7")
    print(
        "AppKit passed, learned next control after swap, correct edit and untouched second option"
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--run", required=True, action="store_true", help="Allow local AppKit test actions"
    )
    parser.parse_args()
    local = Path(__file__).resolve().parent.parent / ".local"
    local.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=local) as folder:
        root = Path(folder)
        app = root / "Fixture.app" / "Contents"
        binary = app / "MacOS" / "Fixture"
        binary.parent.mkdir(parents=True)
        (app / "Info.plist").write_bytes(
            plistlib.dumps(
                dict(
                    CFBundleIdentifier="app.raystep.disclosurefixture",
                    CFBundleExecutable=binary.name,
                    CFBundlePackageType="APPL",
                )
            )
        )
        subprocess.run(
            ["swiftc", Path(__file__).with_name("NativeDisclosure.swift"), "-o", binary], check=True
        )
        marker = "DriverFixture" + uuid.uuid4().hex[:12]
        with subprocess.Popen([binary, marker, root]) as fixture:
            try:
                target = Native(fixture, marker)
                with process([os.environ["RAYSTEP_2_DRIVER"], "session-2"]) as driver:
                    exercise(Session(driver, target, True, boxes={LABEL}, fields={GOAL}), root)
            finally:
                fixture.terminate()
