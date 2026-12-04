#!/usr/bin/env python3
"""Tests for the `schedule` check in `~/.local/bin/agent-process-guard`.

Run by hand: `python3 ~/.config/agent-process-guard/schedule_check_test.py`
"""

import importlib.machinery
import importlib.util
import io
import json
import pathlib
import sys
import unittest
from unittest import mock

sys.dont_write_bytecode = True

_GUARD_PATH = (
    pathlib.Path(__file__).resolve().parents[2]
    / ".local"
    / "bin"
    / "agent-process-guard"
)


def _load_guard():
  """Imports the extensionless guard script as a module."""
  loader = importlib.machinery.SourceFileLoader("guard", str(_GUARD_PATH))
  spec = importlib.util.spec_from_loader("guard", loader)
  module = importlib.util.module_from_spec(spec)
  loader.exec_module(module)
  return module


guard = _load_guard()


def _run_hook(tool_name: str, args: dict) -> dict:
  """Feeds one IDE-harness payload through `main()` and returns its reply."""
  payload = {"preToolHookArgs": {"toolCall": {"name": tool_name, "args": args}}}
  out = io.StringIO()
  with mock.patch.object(sys, "stdin", io.StringIO(json.dumps(payload))):
    with mock.patch.object(sys, "stdout", out):
      guard.main()
  return json.loads(out.getvalue())


class ScheduleCheckTest(unittest.TestCase):

  def test_blocks_timer_polling_pr_checks(self):
    allowed, reason = guard._check_schedule({
        "DurationSeconds": 180,
        "Prompt": "Check CI via `gh pr checks 18 -R kevmoo/flutter_web_audit`.",
    })
    self.assertFalse(allowed)
    self.assertIn("async-watch pr", reason)

  def test_blocks_timer_polling_pr_view_on_enterprise_host(self):
    allowed, _ = guard._check_schedule({
        "DurationSeconds": 1500,
        "Prompt": "Run `ggh pr view 111 --json state` and report.",
    })
    self.assertFalse(allowed)

  def test_blocks_timer_reading_status_check_rollup(self):
    allowed, _ = guard._check_schedule({
        "DurationSeconds": 300,
        "Prompt": "Inspect statusCheckRollup for the PR.",
    })
    self.assertFalse(allowed)

  def test_blocks_timer_described_as_ci_status(self):
    for prompt in (
        "Check pubviz#199 CI status.",
        "Check if PR 598 CI checks are 100% green.",
    ):
      with self.subTest(prompt=prompt):
        self.assertFalse(
            guard._check_schedule({"DurationSeconds": 120, "Prompt": prompt})[0]
        )

  def test_allows_local_build_wait_that_mentions_checks(self):
    allowed, _ = guard._check_schedule({
        "DurationSeconds": 60,
        "Prompt": "Check if local whitefly --prod server finished building.",
    })
    self.assertTrue(allowed)

  def test_allows_recurring_cron_schedule(self):
    allowed, _ = guard._check_schedule({
        "CronExpression": "*/15 * * * *",
        "MaxIterations": 12,
        "Prompt": "Run `gh pr checks 18` and report.",
    })
    self.assertTrue(allowed)

  def test_allows_timer_that_only_names_a_pr(self):
    allowed, _ = guard._check_schedule({
        "DurationSeconds": 300,
        "Prompt": "Re-read the relay review-queue thread for PR #18.",
    })
    self.assertTrue(allowed)

  def test_allows_timer_for_subagent_wait(self):
    allowed, _ = guard._check_schedule({
        "DurationSeconds": 300,
        "Prompt": "Check status of subagent 994133f8.",
        "TimerCondition": "994133f8",
    })
    self.assertTrue(allowed)

  def test_allows_missing_or_non_string_prompt(self):
    self.assertTrue(guard._check_schedule({})[0])
    self.assertTrue(guard._check_schedule({"Prompt": 7})[0])

  def test_main_denies_schedule_poll_with_reason(self):
    reply = _run_hook(
        "schedule", {"DurationSeconds": 90, "Prompt": "gh pr checks 18"}
    )
    self.assertEqual(reply["decision"], "deny")
    self.assertIn("schedule", reply["reason"])

  def test_main_allows_unrelated_schedule(self):
    reply = _run_hook(
        "schedule", {"DurationSeconds": 90, "Prompt": "Check the build."}
    )
    self.assertEqual(reply, {"decision": "allow"})


if __name__ == "__main__":
  unittest.main()
