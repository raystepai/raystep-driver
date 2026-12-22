"""Recompute both comparisons with the standard library. No desktop access."""

import csv
import sys
from collections import Counter, defaultdict
from pathlib import Path
from statistics import median

HERE = Path(__file__).resolve().parent
DRIVERS = ("raystep", "cua", "simulang", "noca")
LABELS = ("Raystep", "cua-driver", "Simulang", "NVIDIA NOCA")
TASKS = ("scroll", "home", "link", "checkbox", "rollback")
MODES = {"foreground": DRIVERS, "background": DRIVERS[:3]}


def participants(mode, experiment):
    return MODES[mode] + (("raystep2",) if experiment else ())


def compare(rows, drivers):
    """Count every attempt. Time only the same successful actions for everyone."""
    groups = defaultdict(dict)
    for row in rows:
        group = groups[row["task"]]
        driver = row["driver"]
        if driver in group:
            raise ValueError("Duplicate observation")
        group[driver] = row
    if not groups or any(group.keys() != set(drivers) for group in groups.values()):
        raise ValueError("Missing or unexpected observation")
    shared = [g for g in groups.values() if all(r["passed"] for r in g.values())]
    return {
        d: (
            sum(g[d]["passed"] for g in groups.values()),
            len(groups),
            len(shared),
            median(g[d]["ms"] for g in shared) if shared else None,
        )
        for d in drivers
    }


def website_groups(rows):
    groups = defaultdict(list)
    for r in rows:
        groups[r["site"], r["browser"], r["action"]].append(r)
    for key, group in groups.items():
        if sorted(r["driver"] for r in group) != sorted(DRIVERS):
            raise ValueError("Bad driver set")
        if any(r["outcome"] == "skip" for r in group):
            continue
        if len({(r["entry"], r["target"]) for r in group}) != 1:
            raise ValueError("Mismatched browser targets")
        yield key, group


def website_diagnostics(rows):
    groups = dict(website_groups(rows))
    sites = len({site for site, _, _ in groups})
    excluded = len(rows) // len(DRIVERS) - len(groups)
    counts = []
    matched = [row for group in groups.values() for row in group]
    for driver in DRIVERS:
        own = [r for r in matched if r["driver"] == driver]
        missed = [r for r in own if r["outcome"] == "miss"]
        no_warning = sum(r["response"] == "delivered" for r in missed)
        warned = sum(r["outcome"] == "pass" and r["response"] != "delivered" for r in own)
        counts.append((no_warning, len(missed), warned))
    scrolls = [r for r in matched if r["driver"] == "raystep" and r["action"] == "scroll"]
    disagreed = sum(r["driver_verified"] == "1" and r["outcome"] == "miss" for r in scrolls)
    return (sites, excluded, disagreed, len(scrolls)), counts


def archive(rows):
    pairs = []
    for key, group in website_groups(rows):
        for r in group:
            pairs.append(
                dict(
                    task=key,
                    driver=r["driver"],
                    passed=r["outcome"] == "pass",
                    ms=int(r["read_ms"]) + int(r["send_ms"]),
                )
            )
    return compare(pairs, DRIVERS)


def outcome(task, first, second, focus, pointer):
    if not (focus and pointer):
        return False
    if task == "scroll":
        return min(first, second) >= 32
    if task == "home":
        return first == second == 0
    if task in ("link", "checkbox", "rollback"):
        return first == second == 1
    raise ValueError("Unknown task")


def fixture(rows, mode, *, page_only=False):
    if {r.get("start", "original") for r in rows} not in ({"original"}, {"page"}):
        raise ValueError("Missing or mixed keyboard focus setup")
    drivers = participants(mode, any(r["driver"] == "raystep2" for r in rows))
    attempts, alerts = [], defaultdict(Counter)
    rounds = set()
    for r in rows:
        if r["mode"] != mode:
            continue
        number = int(r["round"])
        rounds.add(number)
        task, d = r["task"], r["driver"]
        if int(r["order"]) != (drivers.index(d) - number + 1) % len(drivers) + 1:
            raise ValueError("Driver order did not rotate")
        ok = outcome(
            task,
            float(r["first"]),
            float(r["second"]),
            page_only or r["focus"] == "1",
            page_only or mode == "foreground" or r["pointer"] == "1",
        )
        if task == "rollback":
            alerts[d][r["response"], int(r["changed"]), ok] += 1
        attempts.append(
            dict(task=(number, task), driver=d, passed=ok, ms=int(r["read_ms"]) + int(r["send_ms"]))
        )
    if (
        not rounds
        or len(rounds) % len(drivers) != 0
        or rounds != set(range(1, max(rounds) + 1))
        or len(attempts) != len(rounds) * len(drivers) * len(TASKS)
    ):
        raise ValueError("Incomplete fixture run")
    compare(attempts, drivers)
    regular = [r for r in attempts if r["task"][1] != "rollback"]
    return compare(regular, drivers), alerts


def read(path):
    with open(path, newline="") as file:
        return list(csv.DictReader(file))


WORKFLOW_ARMS = ("search", "script", "learn")


def workflows(rows):
    arms = WORKFLOW_ARMS + (("shortcut",) if any(r["arm"] == "shortcut" for r in rows) else ())
    blocks = {int(row["block"]) for row in rows}
    expected = {
        (block, arm, "test", case)
        for block in blocks for arm in arms for case in range(1, 9)
    } | {(block, "learn", "train", case) for block in blocks for case in range(1, 7)}
    observed = {
        (int(r["block"]), r["arm"], r["phase"], int(r["case"])) for r in rows
    }
    if not blocks or blocks != set(range(1, max(blocks) + 1)) or observed != expected or len(rows) != len(expected):
        raise ValueError("Missing, unexpected or duplicate workflow trial")
    targets = {}
    checks = ("first", "second", "clean", "verified")
    for r in rows:
        key = r["phase"], int(r["case"])
        target = r["target"], r.get("action")
        if not r["target"] or targets.setdefault(key, target) != target:
            raise ValueError("Mismatched workflow targets")
        # The pilot predates the action column.
        if "action" in r:
            action = "toggle" if key[0] == "train" else "focus" if key[1] <= 4 else "edit"
            if r["action"] != action:
                raise ValueError("Unexpected workflow action")
        if not 0 <= int(r["hints"]) <= int(r["actions"]) or (
            r["arm"] not in ("learn", "shortcut") and int(r["hints"])
        ):
            raise ValueError("Invalid number of workflow hints")
        if any(r[k] not in ("0", "1") for k in checks) or int(r["ms"]) < 0:
            raise ValueError("Invalid workflow reading")
        if r["phase"] == "train" and (int(r["actions"]) != 2 or any(r[k] != "1" for k in checks)):
            raise ValueError("Incomplete demonstration")
    if "action" in rows[0]:
        fields = [targets["test", case][0] for case in range(1, 9)]
        if len(set(fields[:4])) != 4 or fields[:4] != fields[4:]:
            raise ValueError("Each focus task must repeat as an edit of the same field")
    test = [r for r in rows if r["phase"] == "test"]
    matched = compare([
        dict(task=(int(r["block"]), int(r["case"])), driver=r["arm"], ms=int(r["ms"]),
             passed=all(r[key] == "1" for key in checks))
        for r in test
    ], arms)
    results = {}
    for arm, (passed, total, paired, ms) in matched.items():
        trials = [r for r in test if r["arm"] == arm]
        training = [r for r in rows if r["phase"] == "train" and r["arm"] == arm]
        results[arm] = dict(
            passed=passed, total=total, paired=paired, median_ms=ms,
            actions=sum(int(r["actions"]) for r in trials),
            hints=sum(int(r["hints"]) for r in trials),
            test_ms=sum(int(r["ms"]) for r in trials),
            train_ms=sum(int(r["ms"]) for r in training),
            train_actions=sum(int(r["actions"]) for r in training),
        )
    return results


def duration(ms):
    return "—" if ms is None else f"{ms:,} ms"


def website_table(rows):
    scores = archive(rows)
    lines = [
        "| Driver | Passed | Success rate | Median on shared successes |",
        "| --- | ---: | ---: | ---: |",
    ]
    for d, label in zip(DRIVERS, LABELS):
        wins, total, _, ms = scores[d]
        lines.append(f"| {label} | {wins}/{total} | {wins / total:.1%} | {duration(ms)} |")
    return "\n".join(lines)


def standalone_table(rows):
    scores = [fixture(rows, m)[0] for m in MODES]
    lines = [
        "| Driver | Foreground | Median | Background | Median |",
        "| --- | ---: | ---: | ---: | ---: |",
    ]
    labels = dict(zip(DRIVERS, LABELS), raystep2="Raystep 2.0 (experiment)")
    for d in scores[0]:
        label = labels[d]
        fields = [label]
        for mode in scores:
            if d in mode:
                wins, total, _, ms = mode[d]
                fields += [f"{wins}/{total}", duration(ms)]
            else:
                fields += ["—", "—"]
        lines.append("| " + " | ".join(fields) + " |")
    return "\n".join(lines)


if __name__ == "__main__":
    data = read(sys.argv[1] if len(sys.argv) > 1 else HERE / "results/standalone.csv")
    if data and "phase" in data[0]:
        for arm, totals in workflows(data).items():
            print(arm, totals)
        sys.exit(0)
    print("Standalone Chrome comparison")
    print(standalone_table(data))
    for mode in MODES:
        regular, alerts = fixture(data, mode)
        print(mode, regular["raystep"][2], "shared successes")
        page, _ = fixture(data, mode, page_only=True)
        print("Passes by page state alone", {d: values[0] for d, values in page.items()})
        for driver, counts in alerts.items():
            for (response, changed, stayed), count in counts.items():
                print("  rollback", driver, response, f"{changed=} {stayed=} n={count}")
    print("Earlier website comparison")
    old = read(HERE / "results/browser-2026-12.csv")
    print(website_table(old))
    metadata, counts = website_diagnostics(old)
    print("Sites, excluded groups, Raystep scroll disagreements, matched scrolls", metadata)
    for label, count in zip(LABELS, counts):
        print(label, "misses without a warning, all misses, passes despite warning", count)
