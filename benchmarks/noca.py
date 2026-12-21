"""Foreground adapter for the pinned NOCA visual and physical input components."""

import json
import sys
import time
from types import SimpleNamespace as Request

from AppKit import NSApplication, NSApplicationActivationPolicyProhibited
from computer_controller.contracts.adapters import KeyboardOperation, PointerOperation
from computer_controller.contracts.base import UNSET
from computer_controller.contracts.scalars import IntPoint, MouseButton
from computer_controller.contracts.scheduler import PhysicalInputAcquire
from computer_controller.core.physical_input import (
    PhysicalInputAuthority,
    resolve_desktop_resource_key,
)
from computer_controller.platforms.macos.native import MacVisualNative
from computer_controller.services.input_controller import (
    InputExecutionTrace,
    MacQuartzInputExecutor,
)


def deadline():
    return time.monotonic_ns() + 8_000_000_000


def dispatch(window, root, task, x, y):
    session = authority.acquire(
        PhysicalInputAcquire(
            contract_version=1,
            lease_id="driver_fixture",
            owner_id="driver_fixture",
            desktop_resource_key=resolve_desktop_resource_key(),
            absolute_deadline_monotonic_ns=deadline(),
        )
    )
    trace = InputExecutionTrace()
    try:
        if native.focus_identity(root, deadline()) != root.provider_identity:
            raise ValueError("Fixture lost focus")
        if task == "home":
            key = Request(
                operation=KeyboardOperation.KEY_PRESS,
                text=UNSET,
                key="home",
                keys=UNSET,
                presses=1,
                interval_ms=0,
                duration_ms=50,
            )
            executor.dispatch_keyboard(session, key, trace)
        elif task in ("scroll", "link", "checkbox", "rollback"):
            box = window.bounds
            point = (round(box.x + x * box.width), round(box.y + y * box.height))
            check = native.preflight_window(root, (point,), deadline())
            if not (
                check.exists
                and check.visible
                and not check.minimized
                and check.bounds == box
                and len(check.points) == 1
                and check.points[0].inside
                and not check.points[0].occluded
            ):
                raise ValueError("Fixture moved or covered")
            scroll = task == "scroll"
            pointer = Request(
                operation=PointerOperation.SCROLL if scroll else PointerOperation.CLICK,
                button=MouseButton.LEFT,
                click_count=1,
                duration_ms=0,
                steps=12,
                start_desktop_px=UNSET,
                end_desktop_px=IntPoint(x=point[0], y=point[1]),
                interval_ms=UNSET,
                scroll_delta_x=UNSET,
                scroll_delta_y=-6 if scroll else UNSET,
            )
            executor.dispatch_pointer(session, pointer, trace)
        else:
            raise ValueError("Unknown fixture input")
    finally:
        cleanup = session.release(deadline())
    if cleanup.status.value not in ("completed", "not_needed") or not trace.provider_accepted:
        raise RuntimeError("Unconfirmed input or cleanup")


if __name__ == "__main__":
    if not NSApplication.sharedApplication().setActivationPolicy_(
        NSApplicationActivationPolicyProhibited
    ):
        raise RuntimeError("Cannot keep adapter in the background")
    pid, wid = map(int, sys.argv[1:])
    native = MacVisualNative()
    authority = PhysicalInputAuthority()
    executor = MacQuartzInputExecutor()
    view = None
    try:
        for line in sys.stdin:
            try:
                args = json.loads(line)
                if not args["foreground"]:
                    raise ValueError("NOCA requires the foreground")
                if args["task"] == "read":
                    window = next(w for w in native.roots(deadline(), pid=pid) if w.window_id == wid)
                    root = Request(
                        provider_identity=window.provider_identity,
                        native_surface_identity=window.native_identity,
                        process_generation=window.process_generation,
                        provider_generation=native.provider_generation,
                        descriptor=Request(pid=pid),
                    )
                    image = native.capture(
                        deadline_ns=deadline(),
                        media_type="image/jpeg",
                        window=root,
                        expected_provider_generation=root.provider_generation,
                    )
                    if not image.width or not image.height:
                        raise ValueError("No screenshot")
                    view = window, root
                else:
                    old, view = view, None
                    dispatch(*old, args["task"], args["x"], args["y"])
                print('"returned"', flush=True)
            except Exception as error:
                print(type(error).__name__, file=sys.stderr)
                print('"error"', flush=True)
    finally:
        native.close()
