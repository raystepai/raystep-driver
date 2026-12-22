"""Exercise learning guards in the disposable form. Takes over the desktop."""

import argparse
import os

from playwright.sync_api import sync_playwright

from run import Fixture, process, receive, require, send
from workflow import Session, choose, names, remember, reset, teach


def check_shortcut():
    # Use a deliberately different relationship from the fixture answer key.
    routes = {}
    remember(routes, {"Panel B", "Panel A"}, "Panel B", {"Panel B", "Panel A", "Group R"})
    remember(routes, {"Panel B", "Panel A", "Group R"}, "Group R",
             {"Panel B", "Panel A", "Group R", "Colour"})
    require(routes == {"Group R": ("Panel B",), "Colour": ("Panel B", "Group R")},
            "Shortcut used hidden knowledge")
    view = dict(controls=[dict(label="AXCheckBox " + x, checked=False)
                          for x in ("Panel A", "Panel B")])
    item, hinted = choose(view, "Colour", "shortcut", routes["Colour"])
    require(hinted and item["label"].endswith("Panel B"), "Shortcut followed the fixture order")
    item, hinted = choose(view, "Length", "shortcut", ())
    require(not hinted and item["label"].endswith("Panel A"), "Cold shortcut skipped search")
    view["controls"].append(dict(view["controls"][-1]))
    require(choose(view, "Colour", "shortcut", routes["Colour"]) == (None, False),
            "Shortcut guessed between identically named panels")


def check(session):
    fixture = session.fixture
    field = "Colour"

    if fixture.disclosure:
        fixture.page.evaluate("""() => {
            const button = document.createElement("button");
            button.textContent = "Save copy";
            document.querySelector("main").append(button);
        }""")
        fixture.page.wait_for_timeout(200)
        controls = {c["label"]: c for c in session.observe()["controls"]}
        require(controls["AXButton Panel A"].get("expanded") is False, "Missed collapsed panel")
        require("expanded" not in controls["AXButton Save copy"], "Save was mistaken for a panel")

    def expect(name=None):
        view = session.observe(field)
        item, _ = choose(view, field, "learn", ())
        actual = item["label"].partition(" ")[2] if item else None
        require(actual == name, f"Expected {name}, received {actual}")
        if name in (field, None):
            require("reveal" not in view, "Unexpected advice")
        return view, item

    expect()
    teach(session, None, "Panel A")
    teach(session, "Panel A", "Group K")
    reset(fixture, 3, variant="duplicate")
    expect()
    reset(fixture, 0)
    view, item = expect("Panel A")
    reset(fixture, 3)
    require(session.act(view, item) == "not_sent", "Stale view accepted")
    require(fixture.page.evaluate("changes") == [], "Stale toggle reached the form")
    print("Cold start, duplicate name and stale target passed", flush=True)

    reset(fixture, 0, "Panel A", "shift")
    require(session.act(*expect("Group K")) == "verified", "Known reveal moved on expansion")
    expect(field)
    for variant in (None, "renamed"):
        # Test a reordered layout, then a contradiction with stationary controls.
        reset(fixture, 3 if variant is None else 0, variant=variant)
        for title in ("Panel A", "Group K"):
            require(session.act(*expect(title)) == "verified", "Disclosure failed")
        expect(field if variant is None else None)
        require(fixture.page.evaluate("changes") == ["Panel A", "Group K"], "Wrong disclosure")
    reset(fixture, 2)
    expect()
    print("Moved controls, renamed target and invalidation passed", flush=True)

    teach(session, "Panel A", "Group K")
    reset(fixture, 0, variant="rollback")
    require(session.act(*expect("Panel A")) == "sent_unconfirmed", "Reversal went undetected")
    fixture.guard()
    send(session.child, dict(tool="observe", seek=field))
    after = receive(session.child)
    require(after["needsReview"] and "reveal" not in after, "Advice after uncertain input")
    require(fixture.page.evaluate("writes") == [], "Unexpected text input")
    print("Relearning, rollback and local review passed", flush=True)


def check_unexpected_shift(session, variant):
    teach(session, "Panel A", "Group K")
    reset(session.fixture, 0, "Panel A", variant)
    view = session.observe("Colour")
    [box] = [c for c in view["controls"] if c["id"] == view.get("reveal")]
    require(session.act(view, box) == "sent_unconfirmed", "Unexpected outcome was verified")
    require(session.fixture.page.evaluate("changes") == ["Group K"], "Wrong control")
    print(variant, "stopped", flush=True)


def check_unrelated_field(session):
    # A second field finishes loading during the press. It stays visible
    # when the group closes, so the group cannot explain its presence.
    fixture = session.fixture
    reset(fixture, 0, "Panel A")
    fixture.page.evaluate("""() => document.addEventListener("change", () => {
        const input = document.createElement("input");
        input.setAttribute("aria-label", "Weight");
        document.querySelector("main").append(input);
    }, {once: true})""")
    routes = {}
    view = session.observe("Weight")
    for opening in (True, False):
        [group] = [c for c in view["controls"] if c["label"] == "AXCheckBox Group K"]
        require(group["checked"] != opening, "Wrong initial group state")
        require(session.act(view, group) == "verified", "Group toggle failed")
        after = session.observe("Weight")
        require("Weight" in names(after), "Independent field must survive the close")
        if opening:
            require("Weight" not in names(view), "Independent field appeared too early")
            remember(routes, names(view), "Group K", names(after))
        view = after
    reset(fixture, 0, "Panel A")
    view = session.observe("Weight")
    require("Weight" not in names(view) and "reveal" not in view, "Learned an unrelated change")
    require(not fixture.page.evaluate("changes"), "A hint must never send input")
    item, hinted = choose(view, "Weight", "shortcut", routes.get("Weight"))
    print("Unrelated field, two-way learner withheld hint, shortcut suggested",
          item["label"] if hinted else "nothing", flush=True)


def check_document(session):
    fixture = session.fixture
    teach(session, "Panel A", "Group K")
    require(session.observe("Colour").get("reveal"), "Missing original hint")
    # Same window and control names, different document. No input after navigating.
    fixture.url += "?different-document"
    fixture.page.goto(fixture.url)
    fixture.page.evaluate("title => document.title = title", fixture.marker)
    fixture.page.wait_for_timeout(400)
    reset(fixture, 0, "Panel A")
    send(session.child, dict(tool="observe", seek="Colour"))
    result = receive(session.child)
    require(
        "reveal" not in result and "shared document changed" in result.get("error", ""),
        "The session remained valid on a different document",
    )
    print("Document boundary passed", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--run",
        action="store_true",
        required=True,
        help="Allow local reviewed inputs in the disposable learning fixture",
    )
    parser.add_argument("--webkit", action="store_true", help="Repeat on Playwright WebKit")
    args = parser.parse_args()
    check_shortcut()
    with sync_playwright() as pw:
        for disclosure in (False, True):
            browser = (
                pw.webkit.launch(headless=False)
                if args.webkit
                else pw.chromium.launch(
                    headless=False,
                    channel="chrome",
                    args=[
                        "--window-position=38,92",
                        "--window-size=940,700",
                        "--force-renderer-accessibility=complete",
                    ],
                )
            )
            try:
                fixture = Fixture(browser, workflow=True)
                fixture.disclosure = disclosure
                reset(fixture, 0)
                print("Disclosure" if disclosure else "Checkbox", flush=True)
                with process([os.environ["RAYSTEP_2_DRIVER"], "session-2"]) as child:
                    check(Session(child, fixture, True))
                if disclosure:
                    with process([os.environ["RAYSTEP_2_DRIVER"], "session-2"]) as child:
                        check_document(Session(child, fixture, True))
                else:
                    with process([os.environ["RAYSTEP_2_DRIVER"], "session-2"]) as child:
                        check_unrelated_field(Session(child, fixture, True))
                    for variant in ("shift-rename", "shift-replace"):
                        with process([os.environ["RAYSTEP_2_DRIVER"], "session-2"]) as child:
                            check_unexpected_shift(Session(child, fixture, True), variant)
            finally:
                browser.close()
