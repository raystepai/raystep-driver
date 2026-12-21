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
)


class TestScores(unittest.TestCase):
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
