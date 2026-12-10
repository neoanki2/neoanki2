#!/usr/bin/env python3
"""Run a test command and fail it when its output stops progressing.

A deadlocked async test leaves `swift test` idle forever, which turns a
validation run into an indefinite wait. This wrapper streams the command's
output unchanged, and when no output arrives for the stall limit it reports
the tests that started without finishing, then terminates the command's whole
process group and exits with status 124.

Usage: run-with-stall-watchdog.py [--stall-seconds N] -- command [args...]
The limit defaults to NEOANKI_UNIT_STALL_SECONDS or 900 seconds.
"""
from __future__ import annotations

import argparse
import os
import re
import selectors
import signal
import subprocess
import sys
import tempfile
import time

DEFAULT_STALL_SECONDS = 900
STALL_EXIT_STATUS = 124
ANSI = re.compile(r"\x1b\[[0-9;]*m")
SWIFT_TESTING_STARTED = re.compile(r"^◇ Test (?:case passing .*? to )?(\S+?\)) started\.")
SWIFT_TESTING_FINISHED = re.compile(r"Test (?:case passing .*? to )?(\S+?\)) (?:passed|failed|skipped)")
XCTEST_STARTED = re.compile(r"Test Case '(-\[[^\]]+\])' started")
XCTEST_FINISHED = re.compile(r"Test Case '(-\[[^\]]+\])' (?:passed|failed|skipped)")


def unfinished_tests(lines: list[str]) -> list[str]:
    """Return tests that reported a start but no result, in start order."""
    started: list[str] = []
    finished: set[str] = set()
    for raw in lines:
        line = ANSI.sub("", raw).strip()
        for pattern, target in ((SWIFT_TESTING_STARTED, started), (XCTEST_STARTED, started)):
            match = pattern.search(line)
            if match and match.group(1) not in target:
                target.append(match.group(1))
        for pattern in (SWIFT_TESTING_FINISHED, XCTEST_FINISHED):
            match = pattern.search(line)
            if match:
                finished.add(match.group(1))
    return [name for name in started if name not in finished]


def terminate_group(process: subprocess.Popen[bytes], grace_seconds: float = 10) -> None:
    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.killpg(process.pid, sig)
        except ProcessLookupError:
            return
        try:
            process.wait(timeout=grace_seconds)
            return
        except subprocess.TimeoutExpired:
            continue


def run(command: list[str], stall_seconds: float, output=None) -> int:
    output = output or sys.stdout.buffer
    # Own the outer directory so a stalled test cannot strand its fixtures,
    # even if it is killed before its process-exit cleanup runs.
    with tempfile.TemporaryDirectory(prefix="neoanki2-test-run-") as directory:
        process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                   start_new_session=True, env=dict(os.environ, TMPDIR=directory))
        try:
            with selectors.DefaultSelector() as selector:
                return monitor(command, process, stall_seconds, output, selector)
        finally:
            if process.poll() is None:
                terminate_group(process)
            process.stdout.close()


def monitor(command, process, stall_seconds, output, selector) -> int:
    assert process.stdout is not None
    os.set_blocking(process.stdout.fileno(), False)
    selector.register(process.stdout, selectors.EVENT_READ)
    lines: list[str] = []
    pending = b""
    last_output = time.monotonic()
    while True:
        events = selector.select(timeout=min(5.0, stall_seconds))
        if events:
            chunk = process.stdout.read()
            if chunk == b"":
                break  # End of output; wait for the exit status below.
            if chunk:
                last_output = time.monotonic()
                output.write(chunk)
                output.flush()
                pending += chunk
                *complete, pending = pending.split(b"\n")
                lines.extend(part.decode(errors="replace") for part in complete)
                continue
        elif process.poll() is not None:
            break
        if time.monotonic() - last_output >= stall_seconds:
            if pending:
                lines.append(pending.decode(errors="replace"))
            unfinished = unfinished_tests(lines)
            message = [f"\nStall watchdog: no output for {int(stall_seconds)}s; terminating: {' '.join(command)}"]
            if unfinished:
                message.append("Tests started without a result (output may be buffered; the hang is among these or later):")
                message.extend(f"  {name}" for name in unfinished[-20:])
            output.write(("\n".join(message) + "\n").encode())
            output.flush()
            terminate_group(process)
            return STALL_EXIT_STATUS
    remainder = process.stdout.read()  # Non-blocking: a lingering grandchild must not hold the exit.
    if remainder:
        output.write(remainder)
        output.flush()
    return process.wait()


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--stall-seconds", type=float,
                        default=float(os.environ.get("NEOANKI_UNIT_STALL_SECONDS", DEFAULT_STALL_SECONDS)))
    parser.add_argument("command", nargs=argparse.REMAINDER)
    arguments = parser.parse_args(argv)
    command = arguments.command[1:] if arguments.command[:1] == ["--"] else arguments.command
    if not command or arguments.stall_seconds <= 0:
        parser.error("provide a positive --stall-seconds and a command after --")
    return run(command, arguments.stall_seconds)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
