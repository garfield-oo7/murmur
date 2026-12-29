#!/usr/bin/env python3
"""Tests for tune.py. Run with /usr/bin/python3 -I scripts/tune_test.py

Murmur (canonicalize, transcribe) is replaced by a small Python stand-in and `claude` by a stub script,
so nothing here runs the real tools or touches the real tuning folder."""
import json
import os
import plistlib
import re
import shutil
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import tune  # noqa: E402


def fake_canonicalize(cfg, texts, user_file):
    """Applies `Term | mishearing` rules from the user file, whole words, ignoring case."""
    rules = []
    for line in tune.vocabulary_lines(tune.read_text(user_file)):
        parts = [p.strip() for p in line.split("|")]
        rules += [(tune.parse_alias(m)[1], parts[0]) for m in parts[1:] if tune.parse_alias(m)[1]]
    out = []
    for text in texts:
        text = tune.flatten(text)
        for heard, term in rules:
            text = re.sub(r"\b%s\b" % re.escape(heard), term, text, flags=re.I)
        out.append(text)
    return out


def fake_transcribe(cfg, wavs, user_file):
    """The recognizer hears what <id>.heard says, whatever the vocabulary."""
    return {w: tune.read_text(w[:-4] + ".heard").strip() for w in wavs}, "dictation"


D1, D2, D3 = "2026-01-05T10:00:00Z", "2026-01-05T11:00:00Z", "2026-01-06T09:00:00Z"
HISTORY = [
    {"app": "Notes", "date": D1, "heard": "open the bloo widjet panel", "text": "open the bloo widjet panel"},
    {"app": "Notes", "date": D2, "heard": "ship the bloo widjet today", "text": "ship the bloo widjet today"},
    {"app": "Notes", "date": D3, "heard": "the sky is blue today", "text": "the sky is blue today"},
    {"app": "Private", "date": "2026-01-06T10:00:00Z", "heard": "skip me", "text": "skip me"},
]
CLAUDE_RESULT = {
    "type": "result", "is_error": False, "total_cost_usd": 0.5,
    "structured_output": {
        "flags": [
            {"date": D1, "heard": "bloo widjet", "meant": "BluWidget", "confidence": "high", "kind": "term"},
            {"date": D3, "heard": "blue", "meant": "Zed", "confidence": "low", "kind": "term"},
            {"date": D1, "heard": "not in the text", "meant": "x", "confidence": "high", "kind": "term"},
            {"date": "2020-01-01T00:00:00Z", "heard": "open", "meant": "x", "confidence": "high", "kind": "term"},
        ],
        "proposals": [
            {"line": "BluWidget | bloo widjet", "reason": "product name", "dates": [D1, D2]},
            {"line": "Zed | blue", "reason": "too broad", "dates": [D3]},
            {"line": "Fawx | fox", "reason": "breaks a guard sentence", "dates": [D1]},
            {"line": "Bad # comment", "reason": "invalid", "dates": []},
        ],
    },
}
STUB = """#!/bin/sh
# Stand-in for claude: ignores its arguments and prints a fixed result.
cat > /dev/null
echo call >> "$(dirname "$0")/calls.log"
cat "$(dirname "$0")/result.json"
"""


class Folder(unittest.TestCase):
    """A temporary Murmur folder: Vocabulary.txt, History.jsonl and Tuning/."""

    def setUp(self):
        self.root = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.root)
        self.tuning = os.path.join(self.root, "Murmur", "Tuning")
        rec = os.path.join(self.tuning, "eval", "recordings")
        os.makedirs(rec)
        bin_dir = os.path.join(self.root, "bin")
        os.makedirs(bin_dir)
        self.claude = os.path.join(bin_dir, "claude")
        self.write(self.claude, STUB)
        os.chmod(self.claude, 0o755)
        self.write(os.path.join(bin_dir, "result.json"), json.dumps(CLAUDE_RESULT))
        murmur = os.path.join(bin_dir, "Murmur")
        self.write(murmur, "")
        t3 = os.path.join(self.root, "t3.sqlite")
        con = sqlite3.connect(t3)
        con.execute("create table orchestration_v2_projection_messages "
                    "(message_id, thread_id, created_at, role, payload_json)")
        con.execute("insert into orchestration_v2_projection_messages values (?, ?, ?, ?, ?)",
                    ("m1", "t1", "2026-01-05T11:00:30.000Z", "user", json.dumps({"text": "ship the BluWidget today please"})))
        con.commit()
        con.close()
        self.write(os.path.join(self.tuning, "config.json"), json.dumps({
            "t3_databases": [t3], "ssh_hosts": [], "claude": self.claude, "murmur": murmur,
            "max_rules_per_week": 5, "exclude_apps": ["Private"]}))
        self.write(os.path.join(self.tuning, "about-me.md"), "A test speaker.\n")
        self.write(os.path.join(self.tuning, "guard.txt"), "# never change these\nThe quick fox naps.\n")
        self.write(os.path.join(self.tuning, "state.json"), json.dumps({"labelled_through": "2026-01-01T00:00:00Z"}))
        self.write(os.path.join(self.tuning, "eval", "prompts.tsv"), "P01\ttune\tA plain sentence.\nT01\theldout\tUse BluWidget now.\n")
        for rid, ref, heard in (("P01", "A plain sentence.", "A plain sentence."),
                                ("T01", "Use BluWidget now.", "Use bloo widjet now.")):
            self.write(os.path.join(rec, rid + ".wav"), "RIFF")
            self.write(os.path.join(rec, rid + ".txt"), ref + "\n")
            self.write(os.path.join(rec, rid + ".heard"), heard + "\n")
        self.vocabulary = os.path.join(self.root, "Murmur", "Vocabulary.txt")
        self.write(self.vocabulary, "# mine\nKnownTerm\n")
        self.write(os.path.join(self.root, "Murmur", "History.jsonl"), "".join(json.dumps(h) + "\n" for h in HISTORY))

        env = {"MURMUR_TUNING_DIR": self.tuning, "MURMUR_TUNE_QUIET": "1"}
        old_env = {k: os.environ.get(k) for k in env}
        os.environ.update(env)
        self.addCleanup(lambda: [os.environ.pop(k) if v is None else os.environ.__setitem__(k, v)
                                 for k, v in old_env.items()])
        for name, fake in (("canonicalize", fake_canonicalize), ("transcribe", fake_transcribe)):
            self.addCleanup(setattr, tune, name, getattr(tune, name))
            setattr(tune, name, fake)
        paths = tune.tuning_paths()
        for p in (paths.tuning, paths.user_vocabulary, paths.history):
            self.assertTrue(p.startswith(self.root + os.sep), p)

    def write(self, path, text):
        with open(path, "w") as f:
            f.write(text)

    def read(self, path):
        with open(path) as f:
            return f.read()

    def jsonl(self, name):
        return tune.read_jsonl(os.path.join(self.tuning, name))

    def run_tune(self, dry_run):
        return tune.run(dry_run, log=lambda *a: None)


class ClassifyTests(unittest.TestCase):
    def test_hand_corrected_when_sent_has_new_words_and_not_old(self):
        self.assertEqual(tune.classify("blue widget", "BluWidget", "ship the BluWidget today", []), "hand-corrected")

    def test_sent_with_old_words_is_not_evidence(self):
        self.assertEqual(tune.classify("blue", "Zed", "the Zed is blue", []), "unverified")

    def test_capitals_only_count_when_they_are_the_change(self):
        self.assertEqual(tune.classify("PRS.", "PRs.", "merge the PRs", []), "hand-corrected")
        self.assertEqual(tune.classify("PRS.", "PRs.", "merge the PRS", []), "unverified")

    def test_flagged_by_a_label_that_overlaps_the_old_words(self):
        label = {"heard": "GPT 6.1 soul", "meant": "GPT-6.1 Sol", "confidence": "medium"}
        self.assertEqual(tune.classify("6.1 soul", "6.1 Sol", None, [label]), "flagged")

    def test_low_confidence_or_unrelated_labels_do_not_verify(self):
        low = {"heard": "blue", "meant": "Zed", "confidence": "low"}
        other = {"heard": "panel", "meant": "Zed", "confidence": "high"}
        self.assertEqual(tune.classify("blue", "Zed", None, [low, other]), "unverified")

    def test_a_deletion_is_never_verified(self):
        label = {"heard": "um", "meant": "", "confidence": "high"}
        self.assertEqual(tune.classify("um", "", "hello", [label]), "unverified")


class GateTests(unittest.TestCase):
    dictations = [{"date": D1, "sent": None}, {"date": D3, "sent": None}]
    labels = {D1: [{"heard": "blue widget", "meant": "BluWidget", "confidence": "high"}]}
    guard = ["The quick fox naps."]

    def judge(self, candidate, guard_after=None, eval_after=3):
        baseline = ["open the blue widget panel", "the sky is blue today"]
        return tune.text_gate(self.dictations, baseline, candidate, self.labels, self.guard, self.guard,
                              guard_after or self.guard, 3, eval_after)

    def test_a_verified_fix_passes(self):
        v = self.judge(["open the BluWidget panel", "the sky is blue today"])
        self.assertIsNone(v["why"])
        self.assertEqual(len(v["fixes"]), 1)

    def test_a_rule_with_an_unverified_change_is_rejected(self):
        v = self.judge(["open the Zed widget panel", "the sky is Zed today"])
        self.assertIn("unverified", v["why"])

    def test_a_rule_that_touches_a_guard_sentence_is_rejected(self):
        v = self.judge(["open the BluWidget panel", "the sky is blue today"], guard_after=["The quick Fawx naps."])
        self.assertIn("guard", v["why"])

    def test_a_rule_that_lowers_the_recordings_score_is_rejected(self):
        v = self.judge(["open the BluWidget panel", "the sky is blue today"], eval_after=4)
        self.assertIn("recordings", v["why"])

    def test_without_a_recordings_score_nothing_passes(self):
        v = self.judge(["open the BluWidget panel", "the sky is blue today"], eval_after=None)
        self.assertIsNotNone(v["why"])


class LineTests(unittest.TestCase):
    existing = {"Tailscale", "TouchDeck | touch desk"}

    def test_valid_lines(self):
        for line in ("Ollama", "Ollama | all up | a llama", "Murmur | !mural", "GPT-6.1 Sol | GPT 6.1 soul",
                     "Fable 5.2 | ?paper v5.2", "Murmur | ?mural [voice dictation]"):
            self.assertIsNone(tune.line_problem(line, self.existing), line)

    def test_invalid_lines(self):
        for line in ("", "Two\nlines", "x" * 121, "Term # note", "| orphan", "Term | ", "Term | !", "Term | ?",
                     "Term | foo []", "Term | term", "Term | ?term", "Term | a | b | c | d | e | f | g",
                     "Tailscale", "TouchDeck | touch desk", None):
            self.assertIsNotNone(tune.line_problem(line, self.existing), repr(line))


class SafeLineTests(unittest.TestCase):
    vocabulary = "Murmur | !mural\nTouchDeck | touch desk\nTailscale"

    def test_a_model_rule_never_fixes_ordinary_english_everywhere(self):
        self.assertEqual(tune.safe_line("Murmur | !mamma", self.vocabulary), "Murmur | mamma")

    def test_made_up_words_keep_their_bang(self):
        self.assertEqual(tune.safe_line("Murmur | !murmr", self.vocabulary), "Murmur | !murmr")

    def test_known_mishearings_are_dropped_so_their_setting_stays(self):
        self.assertEqual(tune.safe_line("Murmur | !mural | !mamma", self.vocabulary), "Murmur | mamma")
        self.assertIsNone(tune.safe_line("TouchDeck | !touch desk", self.vocabulary))

    def test_mixed_mishearings_that_would_fire_everywhere_are_dropped(self):
        self.assertEqual(tune.safe_line("Fable 5.2 | paper v5.2 | fabel", self.vocabulary),
                         "Fable 5.2 | ?paper v5.2 | fabel")

    def test_a_word_before_the_terms_own_version_is_the_model_name(self):
        self.assertEqual(tune.safe_line("Fable 5.2 | favorable 5.2 | paper 5.2 | paper 6.2", self.vocabulary),
                         "Fable 5.2 | favorable 5.2 | paper 5.2 | ?paper 6.2")

    def test_a_new_term_without_mishearings_is_kept(self):
        self.assertEqual(tune.safe_line("Ollama", self.vocabulary), "Ollama")

    def test_mixed_aliases_emit_question_mark_and_preserve_cues(self):
        self.assertEqual(tune.safe_line("Fable 5.2 | !paper v5.2", self.vocabulary), "Fable 5.2 | ?paper v5.2")
        self.assertEqual(tune.safe_line("Fable 5.2 | ?paper v5.2 [model]", self.vocabulary),
                         "Fable 5.2 | ?paper v5.2 [model]")
        self.assertEqual(tune.safe_line("Fable 5.2 | paper v5.2 [model]", self.vocabulary),
                         "Fable 5.2 | paper v5.2 [model]")
        self.assertEqual(tune.safe_line("Astra 6.3 | Astra 613 | !Astra 613", self.vocabulary),
                         "Astra 6.3 | Astra 613")

    def test_bare_terms_under_hintless_engine_only_keep_canonicalizable_terms(self):
        self.assertIsNone(tune.safe_line("Bevel", self.vocabulary, uses_hints=False))
        self.assertIsNone(tune.safe_line("Obsidian", self.vocabulary, uses_hints=False))
        self.assertIsNone(tune.safe_line("new thread", self.vocabulary, uses_hints=False))
        self.assertEqual(tune.safe_line("Bevel", self.vocabulary, uses_hints=True), "Bevel")
        self.assertEqual(tune.safe_line("CLAUDE.md", self.vocabulary, uses_hints=False), "CLAUDE.md")
        self.assertEqual(tune.safe_line("TouchDeck", "", uses_hints=False), "TouchDeck")
        self.assertEqual(tune.safe_line("Bevel | beval", self.vocabulary, uses_hints=False), "Bevel | beval")


class ScoreTests(unittest.TestCase):
    def test_cache_and_audio_gate_follow_the_ranked_hint_list(self):
        bundle = "# Hints: on GitHub | Build plan\n" + "\n".join(f"Term{i}" for i in range(150))
        hints = tune.recognition_hints(bundle, "Term149 | alias\nPersonalTerm")
        self.assertEqual(hints[:5], ["Term149", "PersonalTerm", "on GitHub", "Build plan", "Term0"])
        self.assertEqual(len(hints), 100)
        self.assertNotEqual(hints, tune.recognition_hints(bundle, "PersonalTerm"))

    def test_counts_word_errors_against_the_reference(self):
        self.assertEqual(tune.word_errors("Open a pull request on GitHub.", "Open a pull request on GitHub."), (0, 6))
        self.assertEqual(tune.word_errors("Open a full request on github", "Open a pull request on GitHub."), (2, 6))
        self.assertEqual(tune.word_errors("open a request", "Open a pull request."), (1, 4))

    def test_ignores_what_the_scorer_treats_as_the_same(self):
        self.assertEqual(tune.word_errors("The train leaves at 9:45 p.m. today", "The train leaves at 9 45 PM today."), (0, 8))
        self.assertEqual(tune.word_errors("one two-three, off-line", "1 2 3 offline"), (0, 4))
        self.assertEqual(tune.word_errors("GPT 6.1", "GPT-6.1"), (0, 2))

    def test_capitals_count_except_on_the_first_word(self):
        self.assertEqual(tune.word_errors("hello World", "Hello world"), (1, 2))


class MatchTests(unittest.TestCase):
    row = {"date": D1, "text": "send the draft today"}

    def test_window_includes_both_endpoints(self):
        for seconds, included in [(-6, False), (-5, True), (10800, True), (10801, False)]:
            with self.subTest(seconds=seconds):
                at = tune.parse_time(D1) + tune.dt.timedelta(seconds=seconds)
                msg = tune.message(at.isoformat(), self.row["text"], "local")
                expected = (self.row["text"], 1.0, "local") if included else None
                self.assertEqual(tune.match(self.row, [msg]), expected)

    def test_first_equal_score_wins(self):
        msgs = [tune.message(D1, "Send the draft tomorrow.", "first"),
                tune.message(D1, "edit the draft today", "second")]
        self.assertEqual(tune.match(self.row, msgs), ("Send the draft tomorrow.", 0.75, "first"))

    def test_only_round_the_winning_score(self):
        words = [str(i) for i in range(2001)]
        row = {"date": D1, "text": " ".join(words)}
        msgs = [tune.message(D1, " ".join(words[:n]), str(n)) for n in (1200, 1201)]
        self.assertEqual(tune.match(row, msgs), (" ".join(words[:1201]), 0.6, "1201"))

    def test_unsorted_input_skips_stale_messages_and_stops_at_first_future_message(self):
        hit = tune.message(D1, self.row["text"], "first")
        stale = tune.message("2026-01-05T09:59:54Z", self.row["text"], "old")
        miss = tune.message(D1, "unrelated", "local")
        future = tune.message(D3, "later", "local")
        for sequence in (list, iter):
            self.assertIsNone(tune.match(self.row, sequence([miss, miss, stale])))
            self.assertEqual(tune.match(self.row, sequence([hit, stale])), (self.row["text"], 1.0, "first"))
            self.assertIsNone(tune.match(self.row, sequence([future, hit])))

    def test_sorted_batch_stops_at_a_perfect_span_with_extra_words(self):
        first = tune.message(D1, "please send the draft today thanks", "first")
        later = {"at": first["at"]}
        result = tune._match(self.row, [first, later], [first["at"], later["at"]])
        self.assertEqual(result, (self.row["text"], 1.0, "first"))

    def test_perfect_span_keeps_first_duplicate_and_consumes_iterator_through_cutoff(self):
        first = tune.message(D1, "please SEND the draft today! thanks", "first")
        second = tune.message(D1, self.row["text"], "second")
        stream = iter([first, second, tune.message(D3, "later", "local"), second])
        self.assertEqual(tune.match(self.row, stream), ("SEND the draft today!", 1.0, "first"))
        self.assertEqual(list(stream), [second])

    def test_perfect_match_preserves_later_input_errors(self):
        hit = tune.message(D1, self.row["text"], "first")

        def broken():
            yield hit
            raise RuntimeError("iterator failed")

        with self.assertRaises(RuntimeError):
            tune.match(self.row, broken())
        with self.assertRaises(KeyError):
            tune.match(self.row, [hit, hit, {}])

    def test_extreme_dates_only_compute_bounds_when_needed(self):
        late = dict(self.row, date="9999-12-31T23:00:00Z")
        early = dict(self.row, date="0001-01-01T00:00:01Z")
        old = tune.message(D1, self.row["text"], "old")
        for sequence in (list, iter):
            self.assertIsNone(tune.match(late, sequence([])))
            self.assertIsNone(tune.match(late, sequence([old])))
            self.assertIsNone(tune.match(early, sequence([])))
        with self.assertRaises(ValueError):
            tune.match(dict(self.row, date="invalid"), [])

    def test_overlap_alone_does_not_match_reversed_words(self):
        msg = tune.message(D1, "today draft the send", "local")
        self.assertIsNone(tune.match(self.row, [msg]))

    def test_disjoint_words_and_short_dictations_do_not_match(self):
        msg = tune.message(D1, "read my notes now", "local")
        self.assertIsNone(tune.match(self.row, [msg]))
        self.assertIsNone(tune.match({"date": D1, "text": "read my notes"}, [msg]))

    def test_exact_threshold_with_repeated_words(self):
        row = {"date": D1, "text": "word " * 20}
        msgs = [tune.message(D1, "word " * n, str(n)) for n in (10, 11)]
        self.assertIsNone(tune.match(row, msgs[:1]))
        self.assertEqual(tune.match(row, msgs), ("word" + " word" * 10, 0.55, "11"))


class VocabularyTests(unittest.TestCase):
    def test_terms_keep_first_occurrence_and_case(self):
        text = "Zed | z\n# ignored\nAlpha\nZed | other\n | empty\nzed\n Alpha | a\n"
        self.assertEqual(tune.vocabulary_terms(text), ["Zed", "Alpha", "zed"])


class StoreTests(Folder):
    def test_sync_twice_gives_the_same_store(self):
        paths, cfg = tune.tuning_paths(), tune.load_config(tune.tuning_paths())
        first = tune.sync(paths, cfg)
        once = self.read(paths.dictations)
        second = tune.sync(paths, cfg)
        self.assertEqual(self.read(paths.dictations), once)
        self.assertEqual(first, second)
        self.assertEqual([d["date"] for d in first], [D1, D2, D3])


class RunTests(Folder):
    def test_sorted_messages_include_first_lower_bound_duplicate_and_skip_stale_tail(self):
        history = [HISTORY[0], dict(HISTORY[0], date="9999-12-31T23:00:00Z")]
        self.write(os.path.join(os.path.dirname(self.vocabulary), "History.jsonl"),
                   "".join(json.dumps(row) + "\n" for row in history))
        msgs = [tune.message("2026-01-05T09:59:55Z", HISTORY[0]["text"], env) for env in ("first", "second")]
        with mock.patch.object(tune, "load_messages", return_value=(msgs, [])):
            self.assertEqual(self.run_tune(False), 0)
        first, late = self.jsonl("dictations.jsonl")
        self.assertEqual(first["sent_env"], "first")
        self.assertNotIn("sent", late)

    def test_dry_run_writes_no_state_and_prints_its_preview(self):
        root = Path(self.vocabulary).parent
        def snapshot():
            return {p.relative_to(root): (p.read_bytes(), p.stat().st_mtime_ns)
                    for p in root.rglob("*") if p.is_file()}
        before = snapshot()
        messages = []
        with mock.patch.object(tune, "write_atomic", side_effect=AssertionError("dry run wrote to disk")):
            self.assertEqual(tune.run(True, log=messages.append), 0)
        self.assertEqual(snapshot(), before)
        report = messages[-1]
        self.assertIn("dry run", report)
        self.assertIn("BluWidget | bloo widjet", report.split("## Would apply")[1].split("##")[0])

    def test_a_real_run_after_a_dry_run_labels_and_applies_only_safe_rules(self):
        self.run_tune(dry_run=True)
        self.assertEqual(self.run_tune(dry_run=False), 0)
        self.assertEqual(self.read(os.path.join(self.root, "bin", "calls.log")).count("call"), 2)
        vocabulary = self.read(self.vocabulary)
        self.assertIn("BluWidget | bloo widjet\n", vocabulary)
        self.assertNotIn("Zed", vocabulary)
        self.assertNotIn("Fawx", vocabulary)
        status = {p["line"]: p["status"] for p in self.jsonl("proposals.jsonl")}
        self.assertEqual(status, {"BluWidget | bloo widjet": "applied", "Zed | blue": "pending", "Fawx | fox": "pending"})

    def test_a_failed_labelling_call_does_not_advance(self):
        self.write(self.claude, "#!/bin/sh\ncat > /dev/null\necho 'boom' >&2\nexit 1\n")
        self.assertEqual(self.run_tune(dry_run=False), 1)
        self.assertEqual(json.loads(self.read(os.path.join(self.tuning, "state.json")))["labelled_through"],
                         "2026-01-01T00:00:00Z")
        report = os.listdir(os.path.join(self.tuning, "reports"))
        self.assertIn("Labelling stopped", self.read(os.path.join(self.tuning, "reports", report[0])))

    def test_transient_label_error_recovers_without_losing_the_chunk(self):
        success = (CLAUDE_RESULT["structured_output"], 0)
        with mock.patch.object(tune, "call_claude", side_effect=[RuntimeError("DNS ENOTFOUND"), success]) as call, \
                mock.patch.object(tune.time, "sleep") as sleep:
            self.assertEqual(self.run_tune(False), 0)
            self.assertEqual(call.call_count, 2)
            self.assertEqual(call.call_args_list[0], call.call_args_list[1])
            sleep.assert_called_once_with(1)
        self.assertEqual(tune.read_json(tune.tuning_paths().state, {})["labelled_through"], D3)

    def test_ssh_backoff_is_bounded_and_reports_an_unreachable_host(self):
        cfg = {"ssh_hosts": ["offline"], "t3_databases": []}
        with mock.patch.object(tune.subprocess, "run", return_value=mock.Mock(
                returncode=255, stderr="connection timed out")) as ssh, mock.patch.object(tune.time, "sleep") as sleep:
            messages, unreachable = tune.load_messages(cfg, tune.parse_time(D1))
        self.assertEqual(messages, [])
        self.assertIn("offline", unreachable[0])
        self.assertEqual(ssh.call_count, 3)
        self.assertEqual(sleep.call_args_list, [mock.call(1), mock.call(2)])

    def test_infrastructure_failure_preserves_proposal_budget_and_success_time(self):
        with mock.patch.object(tune.Eval, "score", side_effect=RuntimeError("speech service unavailable")):
            self.assertEqual(self.run_tune(False), 0)
        self.assertEqual({p["tries"] for p in self.jsonl("proposals.jsonl")}, {0})
        self.assertNotIn("last_success", tune.read_json(tune.tuning_paths().state, {}))

    def test_unmatched_rows_can_be_matched_after_the_label_watermark(self):
        with mock.patch.object(tune, "load_messages", return_value=([], ["devbox"])), \
                mock.patch.object(tune, "now_iso", return_value=D3):
            self.run_tune(False)
        rows = self.jsonl("dictations.jsonl")
        self.assertEqual(tune.parse_time(rows[0]["match_retry_until"]) - tune.parse_time(D3), tune.dt.timedelta(days=14))
        self.assertNotIn("last_success", tune.read_json(tune.tuning_paths().state, {}))
        remote = tune.message(D1, HISTORY[0]["text"], "devbox")
        with mock.patch.object(tune, "load_messages", return_value=([remote], [])), \
                mock.patch.object(tune, "now_iso", return_value="2026-01-19T09:00:00Z"):
            self.run_tune(False)
        rows = self.jsonl("dictations.jsonl")
        self.assertEqual(rows[0]["sent_env"], "devbox")
        self.assertNotIn("match_retry_until", rows[0])
        self.assertNotIn("needs_relabel", rows[0])
        self.assertEqual(tune.read_json(tune.tuning_paths().state, {})["labelled_through"], D3)
        self.assertEqual(self.read(os.path.join(self.root, "bin", "calls.log")).count("call"), 2)
        with mock.patch.object(tune, "load_messages", side_effect=AssertionError("expired retry")), \
                mock.patch.object(tune, "now_iso", return_value="2026-01-21T09:00:00Z"):
            self.run_tune(False)
        self.assertFalse(any("match_retry_until" in d for d in self.jsonl("dictations.jsonl")))

    def test_guard_expected_output_and_missing_prompt_are_reported(self):
        paths = tune.tuning_paths()
        self.write(paths.guard, "bloo widjet\tBluWidget\nThe quick fox naps.\n")
        self.write(paths.prompts, self.read(paths.prompts) + "R01\ttune\tNo audio yet.\n")
        messages = []
        self.assertEqual(tune.run(True, log=messages.append), 0)
        report = messages[-1]
        self.assertIn("Baseline guard failures", report)
        self.assertIn("expected 'BluWidget', got 'bloo widjet'", report)
        self.assertIn("Prompt IDs without a recording: R01", report)
        self.assertIn("BluWidget | bloo widjet", report.split("## Would apply")[1].split("##")[0])

    def test_successful_run_skips_a_scheduled_duplicate(self):
        self.run_tune(False)
        with mock.patch.object(tune, "run_locked", side_effect=AssertionError("ran twice")):
            self.assertEqual(tune.run(False, scheduled=True, log=lambda *a: None), 0)

    def test_an_edit_made_during_the_run_is_never_overwritten(self):
        self.write(self.claude, STUB + 'echo "MyEdit" >> "%s"\n' % self.vocabulary)
        self.assertEqual(self.run_tune(dry_run=False), 0)
        self.assertEqual(self.read(self.vocabulary), "# mine\nKnownTerm\nMyEdit\n")
        self.assertEqual({p["status"] for p in self.jsonl("proposals.jsonl")}, {"pending"})

    def test_undo_restores_the_backup(self):
        before = self.read(self.vocabulary)
        self.run_tune(dry_run=False)
        self.assertNotEqual(self.read(self.vocabulary), before)
        self.assertEqual(tune.undo(log=lambda *a: None), 0)
        self.assertEqual(self.read(self.vocabulary), before)
        status = {p["line"]: p["status"] for p in self.jsonl("proposals.jsonl")}
        self.assertEqual(status["BluWidget | bloo widjet"], "undone")
        self.assertEqual(tune.undo(log=lambda *a: None), 1)
        self.assertEqual(self.read(self.vocabulary), before)


class EngineAndDedupeTests(Folder):
    def write_prefs(self, name, data):
        prefs = os.path.join(self.root, f"{name}.plist")
        with open(prefs, "wb") as f:
            plistlib.dump(data, f)
        return prefs

    def test_fingerprint_defaults_to_speech_and_ignores_hints_for_speech_and_mixed(self):
        paths = tune.tuning_paths()
        cfg = tune.load_config(paths)
        recs = tune.recordings(paths)
        missing_prefs = os.path.join(self.root, "no-such.plist")
        speech_prefs = self.write_prefs("speech", {"recognitionEngine": "speech"})
        mixed_prefs = self.write_prefs("mixed", {"recognitionEngine": "mixed"})
        dictation_prefs = self.write_prefs("dictation", {"recognitionEngine": "dictation"})

        with mock.patch.object(tune, "PREFERENCES", missing_prefs):
            self.assertEqual(tune.recognition_engine(), "speech")
            fp_default_a = tune.fingerprint(cfg, recs, "TermA\n", "")
            fp_default_b = tune.fingerprint(cfg, recs, "TermA\nTermB\n", "")
            self.assertEqual(fp_default_a, fp_default_b)

        with mock.patch.object(tune, "PREFERENCES", speech_prefs):
            fp_speech = tune.fingerprint(cfg, recs, "TermA\n", "")
            self.assertEqual(fp_default_a, fp_speech)

        with mock.patch.object(tune, "PREFERENCES", mixed_prefs):
            fp_mixed_a = tune.fingerprint(cfg, recs, "TermA\n", "")
            fp_mixed_b = tune.fingerprint(cfg, recs, "TermA\nTermB\n", "")
            self.assertEqual(fp_mixed_a, fp_mixed_b)
            self.assertNotEqual(fp_mixed_a, fp_speech)

        with mock.patch.object(tune, "PREFERENCES", dictation_prefs):
            fp_dict_a = tune.fingerprint(cfg, recs, "TermA\n", "")
            fp_dict_b = tune.fingerprint(cfg, recs, "TermA\nTermB\n", "")
            self.assertNotEqual(fp_dict_a, fp_dict_b)

    def test_voting_has_its_own_audio_cache_and_ignores_recognition_hints(self):
        paths = tune.tuning_paths()
        cfg, recs = tune.load_config(paths), tune.recordings(paths)

        def key(engine, terms):
            prefs = self.write_prefs(engine, {"recognitionEngine": engine})
            with mock.patch.object(tune, "PREFERENCES", prefs):
                return tune.fingerprint(cfg, recs, terms, "")

        voted = key("voted", "NewTerm")
        self.assertNotEqual(voted, key("speech", "NewTerm"))
        self.assertEqual(voted, key("voted", "OtherTerm"))

    def test_local_model_changes_invalidate_only_their_own_audio_cache(self):
        paths = tune.tuning_paths()
        cfg, recs = tune.load_config(paths), tune.recordings(paths)
        with tempfile.TemporaryDirectory() as root, mock.patch.dict(os.environ, MURMUR_MODELS_DIR=root):
            def key(engine):
                prefs = self.write_prefs(engine, {"recognitionEngine": engine})
                with mock.patch.object(tune, "PREFERENCES", prefs):
                    return tune.fingerprint(cfg, recs, "", "")
            before = [key("cohere"), key("parakeet"), key("speech")]
            self.assertEqual(len(set(before)), 3)
            os.makedirs(os.path.join(root, "cohere-nano", "q8"))
            with open(os.path.join(root, "cohere-nano", "q8", "vocab.json"), "w") as f:
                f.write("{}")
            self.assertNotEqual(before[0], key("cohere"))
            self.assertEqual(before[1:], [key("parakeet"), key("speech")])

    def test_gate_skips_audio_retranscription_on_hint_changes_under_hintless_engines(self):
        for engine, expect_retranscribe in (("speech", False), ("mixed", False), ("voted", False),
                                            ("cohere", False), ("parakeet", False), ("dictation", True)):
            with self.subTest(engine=engine):
                prefs = self.write_prefs(engine, {"recognitionEngine": engine})
                with mock.patch.object(tune, "PREFERENCES", prefs), \
                        mock.patch.object(tune, "transcribe", wraps=fake_transcribe) as tr:
                    self.assertEqual(self.run_tune(dry_run=True), 0)
                    # 1 call for baseline eval recordings; only dictation re-transcribes for hint changes.
                    self.assertEqual(tr.call_count, 2 if expect_retranscribe else 1)

    def test_duplicate_and_overlapping_proposals_collapse_into_one_slot(self):
        d4 = "2026-01-06T11:00:00Z"
        d5 = "2026-01-06T12:00:00Z"
        d6 = "2026-01-06T13:00:00Z"
        history = [
            {"app": "Notes", "date": D1, "heard": "ask yash rajan about it", "text": "ask yash rajan about it"},
            {"app": "Notes", "date": D2, "heard": "ask yash raja about it", "text": "ask yash raja about it"},
            {"app": "Notes", "date": D3, "heard": "ask yash wadi about it", "text": "ask yash wadi about it"},
            {"app": "Notes", "date": d4, "heard": "ask yash rajesh about it", "text": "ask yash rajesh about it"},
            {"app": "Notes", "date": d5, "heard": "run astra 613 now", "text": "run astra 613 now"},
            {"app": "Notes", "date": d6, "heard": "play balatri later", "text": "play balatri later"},
        ]
        self.write(os.path.join(self.root, "Murmur", "History.jsonl"), "".join(json.dumps(h) + "\n" for h in history))
        cfg_path = os.path.join(self.tuning, "config.json")
        cfg = json.loads(self.read(cfg_path))
        cfg["max_rules_per_week"] = 3
        self.write(cfg_path, json.dumps(cfg))

        # Pre-seed duplicate/overlapping pending proposals as from prior runs
        preexisting = [
            {"line": "Yashraj | yash rajan | yash raja | yash wadi", "reason": "name", "dates": [D1, D2, D3],
             "proposed_at": "2026-01-01", "status": "pending", "why": "", "tries": 0},
            {"line": "Yashraj | yash wadi | yash rajan | yash raja", "reason": "perm", "dates": [D1, D2, D3],
             "proposed_at": "2026-01-02", "status": "pending", "why": "", "tries": 0},
            {"line": "Yashraj | yash rajan | yash raja", "reason": "subset", "dates": [D1, D2],
             "proposed_at": "2026-01-03", "status": "pending", "why": "", "tries": 0},
            {"line": "Yashraj | yash raja | yash rajesh", "reason": "partial overlap", "dates": [D2, d4],
             "proposed_at": "2026-01-04", "status": "pending", "why": "", "tries": 0},
            {"line": "Astra 6.3 | astra 613", "reason": "model", "dates": [d5],
             "proposed_at": "2026-01-04", "status": "pending", "why": "", "tries": 0},
            {"line": "Astra 6.3 | !astra 613", "reason": "bang dupe", "dates": [d5],
             "proposed_at": "2026-01-04", "status": "pending", "why": "", "tries": 0},
            {"line": "Astra | astra 613", "reason": "same mishearing", "dates": [d5],
             "proposed_at": "2026-01-04", "status": "pending", "why": "", "tries": 0},
            {"line": "Balatro | balatri", "reason": "game", "dates": [d6],
             "proposed_at": "2026-01-04", "status": "pending", "why": "", "tries": 0},
        ]
        tune.write_jsonl(os.path.join(self.tuning, "proposals.jsonl"), preexisting)

        claude_result = {
            "type": "result", "is_error": False, "total_cost_usd": 0.1,
            "structured_output": {
                "flags": [
                    {"date": D1, "heard": "yash rajan", "meant": "Yashraj", "confidence": "high", "kind": "name"},
                    {"date": D2, "heard": "yash raja", "meant": "Yashraj", "confidence": "high", "kind": "name"},
                    {"date": D3, "heard": "yash wadi", "meant": "Yashraj", "confidence": "high", "kind": "name"},
                    {"date": d4, "heard": "yash rajesh", "meant": "Yashraj", "confidence": "high", "kind": "name"},
                    {"date": d5, "heard": "astra 613", "meant": "Astra 6.3", "confidence": "high", "kind": "term"},
                    {"date": d6, "heard": "balatri", "meant": "Balatro", "confidence": "high", "kind": "term"},
                ],
                "proposals": [
                    {"line": "Astra 6.3 | !astra 613", "reason": "dupe from claude", "dates": [d5]},
                    {"line": "Bevel", "reason": "bare dict word", "dates": [d6]},
                ],
            },
        }
        self.write(os.path.join(self.root, "bin", "result.json"), json.dumps(claude_result))

        prefs = self.write_prefs("speech", {"recognitionEngine": "speech"})
        with mock.patch.object(tune, "PREFERENCES", prefs):
            self.assertEqual(self.run_tune(dry_run=False), 0)

        vocab_lines = tune.vocabulary_lines(self.read(self.vocabulary))
        # All 3 distinct targets fit in max_rules_per_week=3; Yashraj aliases merged into 1 line!
        self.assertIn("Yashraj | yash rajan | ?yash raja | ?yash wadi | ?yash rajesh", vocab_lines)
        self.assertIn("Astra 6.3 | astra 613", vocab_lines)
        self.assertIn("Balatro | balatri", vocab_lines)
        self.assertNotIn("Astra 6.3 | !astra 613", vocab_lines)
        self.assertNotIn("Astra | astra 613", vocab_lines)
        self.assertNotIn("Bevel", vocab_lines)
        # Only KnownTerm + 3 accepted rules
        self.assertEqual(len(vocab_lines), 4)

        by_line = {p["line"]: p for p in self.jsonl("proposals.jsonl")}
        self.assertEqual(by_line["Yashraj | yash rajan | ?yash raja | ?yash wadi"]["status"], "applied")
        self.assertEqual(by_line["Yashraj | ?yash raja | ?yash rajesh"]["status"], "applied")
        self.assertEqual(by_line["Yashraj | yash wadi | yash rajan | yash raja"]["status"], "rejected")
        self.assertEqual(by_line["Yashraj | yash rajan | ?yash raja"]["status"], "rejected")
        self.assertEqual(by_line["Astra 6.3 | !astra 613"]["status"], "rejected")
        self.assertEqual(by_line["Astra | astra 613"]["status"], "rejected")
        self.assertEqual(by_line["Balatro | balatri"]["status"], "applied")
        self.assertNotIn("Bevel", by_line)

    def test_proposal_key_preserves_gate_mode_and_cues_while_deduping_normalized_rules(self):
        self.assertNotEqual(tune.proposal_key("Sol | sold"), tune.proposal_key("Sol | sold [agent]"))
        self.assertNotEqual(tune.proposal_key("Sol | sold [agent]"), tune.proposal_key("Sol | ?sold [agent]"))
        self.assertNotEqual(tune.proposal_key("Sol | sold"), tune.proposal_key("Sol | !sold"))
        self.assertEqual(tune.proposal_key("Sol | sold"), tune.proposal_key("Sol | ?sold"))
        self.assertEqual(tune.proposal_key("Sol | sold [agent model]"), tune.proposal_key("Sol | sold [Model  agent]"))
        self.assertEqual(tune.proposal_key("Astra 6.3 | Astra 613"), tune.proposal_key("Astra 6.3 | !Astra 613"))

        # Previously rejected `Sol | sold` must not suppress a narrower `Sol | sold [agent]`,
        # while `Astra 6.3 | Astra 613` still suppresses `Astra 6.3 | !Astra 613`.
        known = {"Sol | sold", "Astra 6.3 | Astra 613"}
        raw = [
            {"line": "Sol | sold [agent]", "reason": "narrowed with cue", "dates": [D1]},
            {"line": "Sol | ?sold [agent]", "reason": "cue or technical", "dates": [D1]},
            {"line": "Sol | sold [Agent]", "reason": "duplicate cue case", "dates": [D1]},
            {"line": "Astra 6.3 | !Astra 613", "reason": "duplicate bang", "dates": [D1]},
        ]
        kept = tune.checked_proposals(raw, set(), known, {D1}, vocabulary_text="", uses_hints=False)
        self.assertEqual([p["line"] for p in kept], ["Sol | sold [agent]", "Sol | ?sold [agent]"])

    def test_audio_gate_scores_exact_final_capped_vocabulary(self):
        # Reproduce A+B passes audio gate, but A alone fails under max_rules_per_week=1.
        history = [
            {"app": "Notes", "date": D1, "heard": "open alfatool panel", "text": "open alfatool panel"},
            {"app": "Notes", "date": D2, "heard": "ship alfatool now", "text": "ship alfatool now"},
            {"app": "Notes", "date": D3, "heard": "check beetatool status", "text": "check beetatool status"},
        ]
        self.write(os.path.join(self.root, "Murmur", "History.jsonl"), "".join(json.dumps(h) + "\n" for h in history))
        cfg_path = os.path.join(self.tuning, "config.json")
        cfg = json.loads(self.read(cfg_path))
        cfg["max_rules_per_week"] = 1
        self.write(cfg_path, json.dumps(cfg))

        rec = os.path.join(self.tuning, "eval", "recordings")
        self.write(os.path.join(rec, "T01.txt"), "Use AlphaTool now.\n")
        self.write(os.path.join(rec, "T01.heard"), "Use alfatool now.\n")

        claude_result = {
            "type": "result", "is_error": False, "total_cost_usd": 0.1,
            "structured_output": {
                "flags": [
                    {"date": D1, "heard": "alfatool", "meant": "AlphaTool", "confidence": "high", "kind": "term"},
                    {"date": D2, "heard": "alfatool", "meant": "AlphaTool", "confidence": "high", "kind": "term"},
                    {"date": D3, "heard": "beetatool", "meant": "BetaTool", "confidence": "high", "kind": "term"},
                ],
                "proposals": [
                    {"line": "AlphaTool | alfatool", "reason": "fixes 2", "dates": [D1, D2]},
                    {"line": "BetaTool | beetatool", "reason": "fixes 1", "dates": [D3]},
                ],
            },
        }
        self.write(os.path.join(self.root, "bin", "result.json"), json.dumps(claude_result))

        seen_vocab_sets = []

        def hint_sensitive_transcribe(cfg_arg, wavs, user_file):
            terms = set(tune.vocabulary_terms(tune.read_text(user_file)))
            seen_vocab_sets.append(frozenset(terms))
            has_a = "AlphaTool" in terms
            has_b = "BetaTool" in terms
            out = {}
            for w in wavs:
                if os.path.basename(w) == "P01.wav":
                    out[w] = "A plain sentence."
                elif has_a and not has_b:
                    # A alone regresses audio recognition!
                    out[w] = "Use broken wrong words now."
                elif has_a and has_b:
                    # A+B together looks fine.
                    out[w] = "Use AlphaTool now."
                else:
                    out[w] = "Use alfatool now."
            return out, "dictation"

        prefs = self.write_prefs("dictation", {"recognitionEngine": "dictation"})
        with mock.patch.object(tune, "PREFERENCES", prefs), \
                mock.patch.object(tune, "transcribe", side_effect=hint_sensitive_transcribe):
            self.assertEqual(self.run_tune(dry_run=False), 0)

        vocab_lines = tune.vocabulary_lines(self.read(self.vocabulary))
        # A alone regressed so it MUST NOT be applied; B alone passed so B is applied.
        self.assertNotIn("AlphaTool | alfatool", vocab_lines)
        self.assertIn("BetaTool | beetatool", vocab_lines)
        # Verify the audio gate actually scored the exact single-rule candidates, never A+B together.
        self.assertNotIn(frozenset({"KnownTerm", "AlphaTool", "BetaTool"}), seen_vocab_sets)
        self.assertIn(frozenset({"KnownTerm", "AlphaTool"}), seen_vocab_sets)
        self.assertIn(frozenset({"KnownTerm", "BetaTool"}), seen_vocab_sets)

    def test_cached_hintless_gate_rejects_plain_recording_changes(self):
        # Even when total word errors decrease on T01 under a hintless engine, changing a P* recording must fail.
        history = [
            {"app": "Notes", "date": D1, "heard": "open plain panel", "text": "open plain panel"},
        ]
        self.write(os.path.join(self.root, "Murmur", "History.jsonl"), "".join(json.dumps(h) + "\n" for h in history))
        rec = os.path.join(self.tuning, "eval", "recordings")
        self.write(os.path.join(rec, "P01.txt"), "A plain sentence.\n")
        self.write(os.path.join(rec, "P01.heard"), "A plain sentence.\n")
        self.write(os.path.join(rec, "T01.txt"), "Use BluWidget and BluWidget now.\n")
        self.write(os.path.join(rec, "T01.heard"), "Use plain and plain now.\n")

        claude_result = {
            "type": "result", "is_error": False, "total_cost_usd": 0.1,
            "structured_output": {
                "flags": [
                    {"date": D1, "heard": "plain", "meant": "BluWidget", "confidence": "high", "kind": "term"},
                ],
                "proposals": [
                    {"line": "BluWidget | plain", "reason": "too broad", "dates": [D1]},
                ],
            },
        }
        self.write(os.path.join(self.root, "bin", "result.json"), json.dumps(claude_result))

        prefs = self.write_prefs("speech", {"recognitionEngine": "speech"})
        with mock.patch.object(tune, "PREFERENCES", prefs):
            self.assertEqual(self.run_tune(dry_run=False), 0)

        self.assertNotIn("BluWidget | plain", tune.vocabulary_lines(self.read(self.vocabulary)))
        props = {p["line"]: p for p in self.jsonl("proposals.jsonl")}
        self.assertEqual(props["BluWidget | plain"]["status"], "pending")
        self.assertIn("plain recording P01 changes", props["BluWidget | plain"]["why"])


class ScheduleTests(unittest.TestCase):
    def test_daily_trigger_recovers_a_missed_sunday(self):
        last = "2026-11-22T10:00:00Z"
        self.assertFalse(tune.schedule_due(last, tune.parse_time("2026-11-28T12:00:00Z")))
        self.assertTrue(tune.schedule_due(last, tune.parse_time("2026-11-30T12:00:00Z")))
        self.assertFalse(tune.schedule_due("2026-11-26T12:00:00Z", tune.parse_time("2026-11-30T12:00:00Z")))

    def test_launch_agent_runs_weekly_with_claude_on_the_path(self):
        agent = tune.launch_agent("/opt/murmur/scripts/tune.py", "/opt/tools/bin/claude")
        self.assertEqual(agent["ProgramArguments"], ["/usr/bin/python3", "-I", "/opt/murmur/scripts/tune.py", "run", "--scheduled"])
        self.assertEqual(agent["StartCalendarInterval"], {"Hour": 10, "Minute": 0})
        self.assertTrue(agent["RunAtLoad"])
        self.assertIn("/opt/tools/bin", agent["EnvironmentVariables"]["PATH"].split(":"))


if __name__ == "__main__":
    unittest.main()
