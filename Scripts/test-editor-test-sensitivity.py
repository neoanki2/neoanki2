#!/usr/bin/env python3
"""Hermetic sensitivity qualification classification and isolation tests."""
import importlib.util
from pathlib import Path
import sys
import tempfile
import unittest

SPEC = importlib.util.spec_from_file_location("editor_sensitivity", Path(__file__).with_name("check-editor-test-sensitivity.py"))
module = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = module
SPEC.loader.exec_module(module)


class EditorQualificationTests(unittest.TestCase):
    def setUp(self):
        self.mutant = module.MUTANTS[0]
        self.execution = "Build complete!\n◇ Test " + self.mutant.test + "(width:hydrateLater:) started.\n"
        self.issue = ("✘ Test " + self.mutant.test + "(width:hydrateLater:) recorded an issue at Contract.swift:4:2: Expectation failed\n"
                      "↳ " + self.mutant.marker + ": visible glyphs missing\n"
                      "✘ Test " + self.mutant.test + "(width:hydrateLater:) failed after 0.1 seconds.\n")

    def classify(self, text, code=1, timed_out=False):
        return module.support.classify({"exitCode": code, "timedOut": timed_out}, text, self.mutant, {self.mutant.test})[0]

    def test_only_executed_target_assertion_kills_native_mutant(self):
        self.assertEqual(self.classify(self.execution + self.issue), "killed")

    def test_compile_errors_timeouts_and_unexecuted_tests_are_inconclusive(self):
        self.assertEqual(self.classify("error: " + self.mutant.marker), "inconclusive")
        self.assertEqual(self.classify(self.execution + self.issue, timed_out=True), "inconclusive")
        self.assertEqual(self.classify(self.issue), "inconclusive")
        self.assertEqual(self.classify(self.execution, code=0), "survived")

    def test_marker_print_without_the_target_issue_does_not_kill(self):
        wrong = self.issue.replace(self.mutant.marker, "UNRELATED")
        self.assertEqual(self.classify(self.execution + self.mutant.marker + "\n" + wrong), "inconclusive")

    def test_missing_anchor_rolls_back_only_isolated_files(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            path = root / "input.swift"
            path.write_text("original")
            mutant = module.support.Mutant("broken", "fixture", "test", ("MARKER",), (
                module.support.Edit("input.swift", "original", "changed"),
                module.support.Edit("input.swift", "missing", "bad")))
            with self.assertRaises(RuntimeError): module.support.apply_mutant(root, mutant, root)
            self.assertEqual(path.read_text(), "original")

    def test_termination_runs_python_cleanup(self):
        with self.assertRaises(KeyboardInterrupt): module.interrupt(module.signal.SIGTERM, None)

    def test_every_mutant_is_a_headless_swift_contract(self):
        for mutant in module.MUTANTS:
            self.assertTrue(all(edit.path.startswith("Sources/") for edit in mutant.edits), mutant.name)

if __name__ == "__main__": unittest.main()
