"""Run with /usr/bin/python3 -I scripts/benchmark_test.py."""
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import benchmark


class ReplayTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.rows = []
        for i, (folder_name, group, reference, text) in enumerate([
            ("eval", "tune", "One hot tea.", "1 hot tea"),
            ("eval-long", "heldout", "A cup of coffee.", "A cup of tea."),
        ]):
            folder = self.root / folder_name
            rec = folder / "recordings"
            rec.mkdir(parents=True)
            (folder / "prompts.tsv").write_text("A\t" + group + "\tprompt\n")
            (rec / "A.txt").write_text(reference)
            wav = rec / "A.wav"
            wav.touch()
            self.rows.append(dict(file=str(wav), text=text, releaseMs=[60, 200][i],
                                  engine="cohere", localModelUsed=(i == 0)))

    def test_scores_by_file_across_sets_and_reports_fallback(self):
        clips = benchmark.clips(self.root)
        result = benchmark.summarize(clips, self.rows[::-1])
        total = result["all"]
        self.assertEqual(total["words"], 7)
        self.assertEqual(total["errors"], 1)
        self.assertAlmostEqual(total["accuracy"], 6 / 7)
        self.assertEqual(total["medianMs"], 130)
        self.assertEqual(total["p95Ms"], 200)
        self.assertEqual(total["fallbacks"], 1)
        self.assertEqual(result["heldout"]["clips"], 1)
        self.assertEqual(result["heldout"]["accuracy"], 0.75)
        self.assertNotIn("coffee", json.dumps(result))
        self.assertNotIn(str(self.root), json.dumps(result))

    def test_missing_duplicate_and_untimed_results_are_errors(self):
        clips = benchmark.clips(self.root)
        for bad in [[], self.rows[:1], self.rows * 2, [self.rows[0], dict(self.rows[1], releaseMs=None)],
                    [dict(self.rows[0], engine="parakeet"), self.rows[1]]]:
            with self.assertRaises(ValueError):
                benchmark.summarize(clips, bad)

    def test_replay_uses_real_time_and_a_fixed_vocabulary(self):
        clips = benchmark.clips(self.root)
        with mock.patch.object(benchmark.subprocess, "run") as run:
            run.return_value.stdout = "\n".join(json.dumps(r) for r in self.rows)
            run.return_value.returncode = 0
            for live in [False, True]:
                benchmark.replay("Murmur", clips, "cohere", "test-vocabulary", live)
                command = run.call_args.args[0]
                self.assertIn("--realtime", command)
                self.assertEqual("--on-release" in command, not live)
                self.assertIn("test-vocabulary", command)
                self.assertIn("cohere", command)

    def test_missing_recording_does_not_silently_raise_accuracy(self):
        Path(self.rows[1]["file"]).unlink()
        with self.assertRaises(ValueError):
            benchmark.clips(self.root)


if __name__ == "__main__":
    unittest.main()
