"""Opt-in desktop regression. Drive one search in a disposable Chrome page."""
import argparse
import os
import time

from run import Fixture, local_review, process, receive, require, send, sync_playwright


QUERY = "stainless steel coffee grinder"


def check(fixture, binary, prior, move, replace=False):
    page = fixture.page
    page.evaluate("""([prior, move, replace]) => {
        document.body.innerHTML = '<form role="search"><input aria-label="Search products"><input aria-label="Other"><output></output></form>';
        const [search, other, result] = document.querySelector('form').children;
        search.value = prior;
        window.events = [];
        search.oninput = () => {
            events.push(search.value);
            if (move) other.focus();
            if (replace) {
                const next = search.cloneNode();
                next.onkeyup = () => events.push("unexpected release");
                search.replaceWith(next);
                next.focus();
            }
        };
        search.onkeyup = () => result.value = search.value;
        other.oninput = other.onkeyup = () => events.push("wrong target");
    }""", [prior, move, replace])
    page.wait_for_timeout(300)
    with process([binary, "session"]) as child:
        send(child, dict(tool="observe"))
        local_review.select(child.pid, fixture.marker, fixture.wid, True)
        require(receive(child).get("mode") == "Drive", "Wrong mode")
        fixture.guard()
        send(child, dict(tool="observe"))
        view = receive(child)
        field, = [c for c in view["controls"] if c["editable"] and "Search products" in c["label"]]
        send(child, dict(tool="act", view=view["view"], command=f'type #{field["id"]} {QUERY}'))
        local_review.approve(child.pid, fixture.marker, f"Replace the field with “{QUERY}”", fixture.guard)
        receipt = receive(child)
        page.wait_for_timeout(300)
        fixture.guard()
        actual = page.evaluate("[events, document.querySelector('output').value]")
        print(prior, move, replace, receipt.get("status"), actual, flush=True)
        expected = "sent_unconfirmed" if move else "verified"
        return actual == [[QUERY], "" if move or replace else QUERY] and receipt.get("status") == expected


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run", required=True, action="store_true", help="Approve fixed local edits")
    parser.parse_args()
    with sync_playwright() as pw:
        browser = pw.chromium.launch(headless=False, channel="chrome", args=[
            "--window-position=38,92", "--window-size=940,700", "--force-renderer-accessibility=complete"])
        time.sleep(2)
        fixture = Fixture(browser)
        binary = os.environ.get("RAYSTEP_DRIVER", ".build/release/raystep-driver")
        results = [check(fixture, binary, prior, move) for prior, move in [
            ("", False), ("old", False), ("", True)]]
        results.append(check(fixture, binary, "", False, replace=True))
        browser.close()
        require(all(results), "Search suggestions, single delivery or focus isolation failed")
