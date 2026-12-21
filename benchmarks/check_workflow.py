"""Exercise learning guards in the disposable form. Takes over the desktop."""
import argparse
import os

from playwright.sync_api import sync_playwright

from run import Fixture, process, receive, require, send
from workflow import Session, choose, reset, teach


def check(session):
    fixture = session.fixture
    field = "Colour"

    def expect(name=None):
        view = session.observe(field)
        item, _ = choose(view, field, "learn", ())
        actual = item["label"].partition(" ")[2] if item else None
        require(actual == name, f"Expected {name}, received {actual}")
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

    for variant in (None, "renamed"):
        reset(fixture, 3, variant=variant)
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


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run", action="store_true", required=True,
                        help="Allow local reviewed inputs in the disposable learning fixture")
    parser.parse_args()
    with sync_playwright() as pw:
        for disclosure in (False, True):
            browser = pw.chromium.launch(headless=False, channel="chrome", args=[
                "--window-position=38,92", "--window-size=940,700",
                "--force-renderer-accessibility=complete"])
            try:
                fixture = Fixture(browser, workflow=True)
                fixture.disclosure = disclosure
                reset(fixture, 0)
                print("Disclosure" if disclosure else "Checkbox", flush=True)
                with process([os.environ["RAYSTEP_2_DRIVER"], "session-2"]) as child:
                    check(Session(child, fixture, True))
            finally:
                browser.close()
