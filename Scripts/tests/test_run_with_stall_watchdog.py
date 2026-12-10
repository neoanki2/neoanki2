import importlib.util
import io
import sys
import time
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "run-with-stall-watchdog.py"
spec = importlib.util.spec_from_file_location("stall_watchdog", SCRIPT)
watchdog = importlib.util.module_from_spec(spec)
spec.loader.exec_module(watchdog)


class StallWatchdogTests(unittest.TestCase):
    def run_python(self, source: str, stall_seconds: float) -> tuple[int, str]:
        output = io.BytesIO()
        status = watchdog.run([sys.executable, "-c", source], stall_seconds, output)
        return status, output.getvalue().decode()

    def test_streams_output_and_preserves_exit_status(self):
        status, text = self.run_python("print('one'); print('two'); raise SystemExit(3)", 30)
        self.assertEqual(status, 3)
        self.assertEqual(text, "one\ntwo\n")

    def test_removes_a_distinct_temp_directory_on_success_and_failure(self):
        directories = []
        for exit_code in (0, 7):
            with self.subTest(exit_code=exit_code):
                source = (
                    "import os\n"
                    "from pathlib import Path\n"
                    "directory = Path(os.environ['TMPDIR'])\n"
                    "(directory / 'fixture.sqlite').touch()\n"
                    "print(directory)\n"
                    f"raise SystemExit({exit_code})\n"
                )
                status, text = self.run_python(source, 30)
                self.assertEqual(status, exit_code)
                directory = Path(text.strip())
                directories.append(directory)
                self.assertFalse(directory.exists())
        self.assertEqual(len(set(directories)), 2)

    def test_progressing_output_is_not_a_stall(self):
        source = "import time\nfor i in range(4):\n    print(i, flush=True); time.sleep(0.4)"
        # Python startup before the first line counts toward the stall window,
        # so leave room for a loaded machine.
        status, text = self.run_python(source, 5)
        self.assertEqual(status, 0)
        self.assertEqual(text.split(), ["0", "1", "2", "3"])

    def test_silent_command_is_terminated_and_names_unfinished_tests(self):
        source = (
            "import os, time\n"
            "print('TMPDIR=' + os.environ['TMPDIR'])\n"
            "print('◇ Test finishes() started.')\n"
            "print('✔ Test finishes() passed after 0.1 seconds.')\n"
            "print('◇ Test case passing 1 argument x → 1 to hangs(x:) started.', flush=True)\n"
            "time.sleep(60)\n"
        )
        started = time.monotonic()
        # The window must outlast interpreter startup on a loaded machine;
        # otherwise the watchdog fires before the child prints its test lines.
        status, text = self.run_python(source, 5)
        self.assertEqual(status, watchdog.STALL_EXIT_STATUS)
        self.assertLess(time.monotonic() - started, 30)
        self.assertIn("Stall watchdog: no output for 5s", text)
        self.assertIn("  hangs(x:)", text)
        self.assertNotIn("  finishes()", text)
        directory = Path(text.splitlines()[0].removeprefix("TMPDIR="))
        self.assertFalse(directory.exists())

    def test_unfinished_tests_reads_xctest_and_ansi_colored_swift_testing(self):
        lines = [
            "Test Case '-[Suite testDone]' started.",
            "Test Case '-[Suite testDone]' passed (0.1 seconds).",
            "Test Case '-[Suite testWaiting]' started.",
            "\x1b[90m◇\x1b[0m Test colored() started.",
        ]
        self.assertEqual(watchdog.unfinished_tests(lines), ["-[Suite testWaiting]", "colored()"])


if __name__ == "__main__":
    unittest.main()
