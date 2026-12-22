import csv
import unittest
from pathlib import Path

from score import (
    DRIVERS,
    TASKS,
    archive,
    compare,
    fixture,
    outcome,
    read,
    standalone_table,
    website_diagnostics,
    website_table,
    workflows,
)


class TestScores(unittest.TestCase):
    def test_single_opening_shortcut_is_charged_for_its_own_discovery(self):
        trials = read(Path(__file__).parent / "results/raystep-2/workflow.csv")
        shortcut = [dict(r, arm="shortcut", hints="2" if r["action"] == "edit" else "0")
                    for r in trials if r["arm"] == "search"]
        scores = workflows(trials + shortcut)
        self.assertEqual(scores["shortcut"]["actions"], scores["search"]["actions"])
        self.assertEqual(scores["shortcut"]["train_actions"], 0)
        self.assertEqual(scores["shortcut"]["hints"], 24)
        with self.assertRaises(ValueError):
            workflows(trials + shortcut[:-1])
        with self.assertRaises(ValueError):
            workflows(trials + shortcut + [dict(trials[-1], phase="train", arm="shortcut")])

    def test_learning_reports_the_cost_of_training_and_the_same_held_out_cases(self):
        rows = [
            dict(arm=arm, case=str(i), block="1", phase="test", actions="3", target=str((i-1) % 4),
                 hints="2" if arm == "learn" else "0",
                 first="1", second="1", clean="1", verified="1", ms="1200")
            for arm in ("search", "script", "learn")
            for i in range(1, 9)
        ]
        rows[-1]["clean"] = "0"
        training = [dict(rows[-2], phase="train", case=str(i), target=str(i), ms="300",
                         actions="2", hints="0") for i in range(1, 7)]
        result = workflows(rows + training)
        self.assertEqual(result["learn"]["passed"], 7)
        self.assertEqual(result["learn"]["train_ms"], 1800)
        self.assertEqual(result["script"]["paired"], 7)
        for bad in (rows, rows[:-1] + training, rows + training + training[:1],
                    rows[:-1] + [dict(rows[-1], target="wrong")] + training,
                    rows[:-1] + [dict(rows[-1], hints="4")] + training,
                    rows[:-1] + [dict(rows[-1], action="edit")] + training,
                    rows + training[:-1] + [dict(training[-1], verified="0")],
                    rows + training[:-1] + [dict(training[-1], actions="0")]):
            with self.assertRaises(ValueError):
                workflows(bad)

    def test_experiment_is_an_extra_arm_with_the_same_outcome_checks(self):
        rows = []
        for mode, drivers in (("foreground", DRIVERS), ("background", DRIVERS[:3])):
            arms = drivers + ("raystep2",)
            for i in range(len(arms)):
                for j, d in enumerate(arms):
                    for task, value in zip(TASKS, [240, 0, 1, 1, 0]):
                        rows.append(dict(
                            mode=mode, round=i + 1, order=(j - i) % len(arms) + 1,
                            driver=d, task=task, response="verified", changed=1,
                            read_ms=5, send_ms=10, focus="1", pointer="1",
                            first=value, second=value,
                        ))
        rows[-2]["second"] = 0
        scores, alerts = fixture(rows, "background")
        self.assertEqual(scores["raystep2"], (15, 16, 15, 15))
        self.assertEqual(scores["raystep"], (16, 16, 15, 15))
        self.assertEqual(alerts["raystep2"]["verified", 1, False], 4)
        self.assertIn("Raystep 2.0", standalone_table(rows))
        with self.assertRaises(ValueError):
            fixture(rows[:-5], "background")
        with self.assertRaises(ValueError):
            standalone_table([r for r in rows if r["driver"] != "raystep2" or r["mode"] == "foreground"])

    def test_shared_success_and_strict_pairing(self):
        rows = [
            dict(task="scroll", driver=d, passed=ok, ms=t)
            for d, ok, t in (("a", True, 6), ("b", True, 12))
        ]
        rows += [dict(r, task="home", passed=r["driver"] == "a", ms=1) for r in rows]
        result = compare(rows, ("a", "b"))
        self.assertEqual(result["a"], (2, 2, 1, 6))
        self.assertEqual(result["b"], (1, 2, 1, 12))
        for corrupt in (rows[:-1], rows + rows[:1]):
            with self.assertRaises(ValueError):
                compare(corrupt, ("a", "b"))

    def test_verification_uses_both_readings_and_desktop_state(self):
        self.assertTrue(outcome("home", 0, 0, True, True))
        self.assertFalse(outcome("scroll", 0, 240, True, True))
        self.assertFalse(outcome("scroll", 240, 240, False, True))
        self.assertFalse(outcome("checkbox", 1, 1, True, False))
        self.assertFalse(outcome("rollback", 1, 0, True, True))
        self.assertTrue(outcome("link", 1, 1, True, True))

    def test_rotation_and_rollback_are_separate_from_completion(self):
        rows = [
            dict(
                mode="foreground",
                round=i + 1,
                task=task,
                driver=d,
                order=(j - i) % 4 + 1,
                response="sent_unconfirmed" if not j else "returned",
                first=v,
                second=v,
                focus="1",
                pointer="0",
                read_ms="12",
                send_ms="7",
                changed=int(task in ("checkbox", "rollback")),
            )
            for i in range(4)
            for j, d in enumerate(DRIVERS)
            for task, v in zip(TASKS, ["461.5", 0, 1, 1, 0])
        ]
        result, alerts = fixture(rows, "foreground")
        mixed = [dict(r, start="page") for r in rows]
        mixed[0]["start"] = "original"
        with self.assertRaises(ValueError):
            fixture(mixed, "foreground")
        self.assertEqual(result["raystep"], (16, 16, 16, 19))
        self.assertEqual(alerts["raystep"]["sent_unconfirmed", 1, False], 4)
        rows[0]["focus"] = "0"
        self.assertEqual(fixture(rows, "foreground")[0]["raystep"][0], 15)
        self.assertEqual(fixture(rows, "foreground", page_only=True)[0]["raystep"][0], 16)
        with self.assertRaises(ValueError):
            fixture(rows[:-20], "foreground")
        rows[0]["order"] = 2
        with self.assertRaises(ValueError):
            fixture(rows, "foreground")

    def test_repeated_work_includes_training_and_distinct_edits(self):
        folder = Path(__file__).resolve().parent
        doc = (folder / "RAYSTEP-2.md").read_text()
        for name, n in (("workflow", 90), ("shortcut", 152)):
            rows = read(folder / f"results/raystep-2/{name}.csv")
            self.assertEqual(len(rows), n)
            for result in workflows(rows).values():
                self.assertIn(
                    f"| {result['passed']}/{result['total']} | {result['actions']} | "
                    f"{result['train_actions']} | {result['median_ms']:,g} ms | "
                    f"{(result['test_ms'] + result['train_ms']) / 1000:.2f} s |", doc,
                )
        # Agreement across all arms is insufficient if the second visit
        # isn't really an edit of the original field.
        for change in ({"action": "focus"}, {"target": "Spare"}):
            with self.assertRaises(ValueError):
                workflows([dict(r, **change) if r["action"] == "edit" else r for r in rows])
        with self.assertRaises(ValueError):
            workflows([dict(r, target="Same field") if r["phase"] == "test" else r for r in rows])

    def test_published_tables_match_the_checked_in_observations(self):
        root = Path(__file__).resolve().parents[1]
        data = root / "benchmarks/results"
        rows = read(data / "standalone.csv")
        self.assertEqual(len(rows), 250)
        old = read(data / "browser-2026-12.csv")
        for path in ("BENCHMARKS.md", "README.md"):
            doc = (root / path).read_text()
            self.assertIn(standalone_table(rows), doc)
            self.assertIn(website_table(old), doc)
        experiment = (root / "benchmarks/RAYSTEP-2.md").read_text()
        for setup in ("ordinary", "focused"):
            trials = read(data / "raystep-2" / (setup + ".csv"))
            self.assertEqual(len(trials), 410)
            self.assertIn(standalone_table(trials), experiment)
            self.assertEqual({r.get("start", "original") for r in trials},
                             {"page" if setup == "focused" else "original"})

    def test_website_caveats_come_from_matched_groups(self):
        data = read(Path(__file__).parent / "results/browser-2026-12.csv")
        note, counts = website_diagnostics(data)
        self.assertEqual(note, (149, 283, 11, 292))
        self.assertEqual(counts, [(26, 62, 15), (61, 62, 0), (64, 64, 0), (60, 60, 0)])

    def test_archive_excludes_skips_for_every_driver(self):
        with (Path(__file__).parent / "results/browser-2026-12.csv").open() as f:
            scores = archive(list(csv.DictReader(f)))
        self.assertEqual(scores["raystep"], (597, 659, 585, 224))
        self.assertEqual(scores["noca"], (599, 659, 585, 420))


if __name__ == "__main__":
    unittest.main()
