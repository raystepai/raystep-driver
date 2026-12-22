"""A model-free learning trial on a disposable, local form. Takes over the desktop."""

import argparse
import csv
import os
import time

from playwright.sync_api import sync_playwright

import local_review
from run import Fixture, elapsed, process, receive, require, send
from score import WORKFLOW_ARMS

# This is the answer key for demonstrations, the hand-authored script and
# scoring. Search and learning receive just a field name and an allowlist.
PATHS = {
    "Colour": ("Panel A", "Group K"),
    "Length": ("Panel A", "Group S"),
    "Weight": ("Panel B", "Group V"),
    "Height": ("Panel B", "Group R"),
}
BOXES = {name for path in PATHS.values() for name in path}
LESSONS = [(None, "Panel A"), (None, "Panel B")] + list(PATHS.values())


def reset(fixture, order, opened=None, variant=None):
    fixture.guard()
    fixture.page.evaluate(
        "build",
        dict(
            order=order,
            open=opened,
            variant=variant,
            disclosure=getattr(fixture, "disclosure", False),
        ),
    )
    fixture.page.wait_for_timeout(200)
    fixture.guard()


class Session:
    def __init__(self, child, fixture, learning, *, boxes=BOXES, fields=PATHS):
        self.child, self.fixture, self.learning = child, fixture, learning
        self.boxes, self.fields = boxes, fields
        self.routes = {}
        send(child, dict(tool="observe"))
        local_review.select(child.pid, fixture.marker, fixture.wid, True)
        require(receive(child).get("mode") == "Drive", "Wrong session mode")
        time.sleep(2.4)  # Same accessibility warm-up for each arm.

    def observe(self, field=None):
        self.fixture.guard()
        request = dict(tool="observe")
        if field and self.learning:
            request["seek"] = field
        send(self.child, request)
        view = receive(self.child)
        require(not view.get("needsReview"), "A previous action requires local review")
        require("controls" in view and view.get("needsReview") is False, "No current view")
        self.fixture.guard()
        return view

    def act(self, view, item, value=None):
        self.fixture.guard()
        n = item["id"]
        role, _, title = item["label"].partition(" ")
        if role in ("AXCheckBox", "AXButton") and title in self.boxes:
            command, label = f"press #{n}", f"Press control #{n}"
        elif role == "AXTextField" and title in self.fields and item["editable"]:
            if value:
                command, label = f"type #{n} {value}", f"Replace the field with “{value}”"
            else:
                command, label = f"focus #{n}", f"Focus control #{n}"
        else:
            raise ValueError("Refused an unexpected control")
        send(self.child, dict(tool="act", view=view["view"], command=command))
        local_review.approve(self.child.pid, self.fixture.marker, label, self.fixture.guard)
        result = receive(self.child)
        self.fixture.guard()
        return result.get("status")


def teach(session, parent, box):
    reset(session.fixture, 0, parent)
    initial = session.fixture.page.evaluate("visible")
    start = time.perf_counter()
    for checked in (False, True):
        view = session.observe()
        [item] = [c for c in view["controls"] if c["label"].partition(" ")[2] == box]
        require(item.get("checked", item.get("expanded")) == checked, "Bad demonstration state")
        require(session.act(view, item) == "verified", "Incomplete demonstration")
        require(
            (session.fixture.page.evaluate("visible") == initial) == checked,
            "The demonstration did not open and restore the intended panel",
        )
    ms = elapsed(start)
    require(
        session.fixture.page.evaluate("changes") == [box, box]
        and session.fixture.page.evaluate("writes") == [],
        "Wrong control changed",
    )
    return dict(
        target=box,
        action="toggle",
        actions=2,
        hints=0,
        first=1,
        second=1,
        clean=1,
        verified=1,
        ms=ms,
    )


def names(view):
    return {c["label"].partition(" ")[2] for c in view["controls"]} & (BOXES | PATHS.keys())


def remember(routes, before, opened, after):
    """Cheap baseline for a static form. Attribute new names to the last verified press."""
    for name in after - before:
        routes[name] = routes.get(opened, ()) + (opened,)


def choose(view, field, arm, allowed_path):
    targets = [c for c in view["controls"] if c["label"] == "AXTextField " + field]
    if targets:
        require(len(targets) == 1, "Ambiguous target")
        return targets[0], False
    boxes = [
        c
        for c in view["controls"]
        if c.get("checked", c.get("expanded")) is False and c["label"].partition(" ")[2] in BOXES
    ]
    if arm == "script" or (arm == "shortcut" and allowed_path):
        boxes = [c for c in boxes if c["label"].partition(" ")[2] in allowed_path]
        if len(boxes) != 1:
            return None, False
    if arm == "learn":
        boxes = [c for c in boxes if c["id"] == view.get("reveal")]
    hinted = arm == "learn" or (arm == "shortcut" and bool(allowed_path))
    return (boxes[0], hinted) if boxes else (None, False)


def exercise(session, arm, case, block):
    field = list(PATHS)[(case - 1) % len(PATHS)]
    # Each field appears twice. Change both column and row order on the repeat.
    order = (case - 1) % 4
    prior = session.fixture.page.evaluate("values")
    reset(session.fixture, order if case <= 4 else order ^ 3, variant="draft")
    require(session.fixture.page.evaluate("values") == prior, "Fixture discarded the draft")
    value = f"Sample {block}-{case}" if case > 4 else None
    actions = hints = 0
    opened = []
    before = None
    start = time.perf_counter()
    sent = False
    for _ in range(len(BOXES) + 1):
        view = session.observe(field)
        if arm == "shortcut":
            visible = names(view)
            if before is not None:
                remember(session.routes, before, opened[-1], visible)
            before = visible
        path = PATHS[field] if arm == "script" else session.routes.get(field, ())
        item, hinted = choose(view, field, arm, path)
        if not item:
            break
        hints += int(hinted)
        actions += 1
        if not item["editable"]:
            opened.append(item["label"].partition(" ")[2])
        status = session.act(view, item, value)
        if status != "verified":
            print("Unverified action", block, arm, case, item["label"], status, flush=True)
            break
        if item["editable"]:
            sent = True
            break
    ms = elapsed(start)
    results = []
    for delay in (550, 200):
        session.fixture.page.wait_for_timeout(delay)
        session.fixture.guard()
        results.append(session.fixture.page.evaluate("result", [field, value, prior]))
    clean = all(r["retained"] and r["changes"] == opened
                and all(w == field for w in r["writes"]) for r in results)
    return dict(
        target=field,
        action="edit" if value else "focus",
        actions=actions,
        hints=hints,
        first=int(results[0]["correct"]),
        second=int(results[1]["correct"]),
        clean=int(clean),
        verified=int(sent),
        ms=ms,
    )


def run(output, blocks, shortcut=False):
    arms = WORKFLOW_ARMS + (("shortcut",) if shortcut else ())
    columns = "block arm phase case target action actions hints first second clean verified ms load_1m".split()
    writer = csv.DictWriter(output, fieldnames=columns, lineterminator="\n")
    writer.writeheader()

    def record(phase, case, result):
        writer.writerow(
            dict(
                block=block,
                arm=arm,
                phase=phase,
                case=case,
                load_1m=round(os.getloadavg()[0], 2),
                **result,
            )
        )
        output.flush()
        print(block, arm, phase, case, result, flush=True)

    with sync_playwright() as pw:
        for i in range(blocks):
            block = i + 1
            for arm in arms[i:] + arms[:i]:
                learning = arm == "learn"
                driver = os.environ["RAYSTEP_2_DRIVER" if learning else "RAYSTEP_DRIVER"]
                browser = pw.chromium.launch(
                    headless=False,
                    channel="chrome",
                    args=[
                        "--window-position=38,92",
                        "--window-size=940,700",
                        "--force-renderer-accessibility=complete",
                    ],
                )
                try:
                    fixture = Fixture(browser, workflow=True)
                    reset(fixture, 0)
                    with process([driver, "session-2" if learning else "session"]) as child:
                        session = Session(child, fixture, learning)
                        if learning:
                            for case, (parent, box) in enumerate(LESSONS, 1):
                                record("train", case, teach(session, parent, box))
                        for case in range(1, 9):
                            record("test", case, exercise(session, arm, case, block))
                finally:
                    browser.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--run",
        action="store_true",
        required=True,
        help="Allow local reviewed inputs in the disposable learning fixture",
    )
    parser.add_argument("--shortcut", action="store_true",
                        help="Include a release client that remembers names after one opening")
    parser.add_argument("--blocks", type=int, choices=(1, 3, 4))
    parser.add_argument("output", type=argparse.FileType("x"))
    args = parser.parse_args()
    with args.output:
        run(args.output, args.blocks or (4 if args.shortcut else 3), args.shortcut)
