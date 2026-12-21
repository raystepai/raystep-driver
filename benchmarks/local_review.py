"""Exercise the real picker and review UI for this run's disposable window only."""

import time

import ApplicationServices as ax


def get(element, key):
    if element is not None:
        err, value = ax.AXUIElementCopyAttributeValue(element, "AX" + key, None)
        if not err:
            return value


def wait(read, timeout=6):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        value = read()
        if value:
            return value
        time.sleep(0.015)
    raise TimeoutError("Expected fixture or review UI was unavailable")


def children(element):
    yield element
    for child in get(element, "Children") or []:
        yield from children(child)


def press(button):
    if ax.AXUIElementPerformAction(button, "AXPress"):
        raise RuntimeError("Local review failed")


def panel(pid):
    app = ax.AXUIElementCreateApplication(pid)
    return next((w for w in get(app, "Windows") or [] if get(w, "Title") == "Raystep Driver"), None)


def button(window, title):
    return next(
        (e for e in children(window) if get(e, "Role") == "AXButton" and get(e, "Title") == title), None
    )


def select(pid, marker, wid, foreground):
    window = wait(lambda: panel(pid))
    target, mode = wait(lambda: [e for e in children(window) if get(e, "Role") == "AXPopUpButton"])
    for menu, text in [(target, marker), (mode, "Drive (" if foreground else "Background")]:
        time.sleep(0.4)
        press(menu)
        item = wait(
            lambda menu=menu, text=text: next(
                (
                    e
                    for e in children(menu)
                    if get(e, "Role") == "AXMenuItem" and text in str(get(e, "Title"))
                ),
                None,
            )
        )
        press(item)
        wait(lambda menu=menu, text=text: text in str(get(menu, "Value")))
    if not str(get(target, "Value")).endswith("·  " + str(wid)):
        raise RuntimeError("Wrong window ID")
    press(wait(lambda: button(window, "Share window")))


def approve(pid, marker, label, guard):
    window = wait(lambda: panel(pid) if button(panel(pid), "Allow once") else None)
    text = " ".join(str(get(e, "Value")) for e in children(window) if get(e, "Role") == "AXStaticText")
    if marker not in text or label not in text:
        raise RuntimeError("Unexpected proposal for local fixture")
    guard()
    press(button(window, "Allow once"))
