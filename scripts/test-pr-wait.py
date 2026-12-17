#!/usr/bin/env python3
"""Unit tests for .agents/skills/pr-readiness/scripts/pr-wait.py."""

from __future__ import annotations

import importlib.util
from pathlib import Path
import subprocess
import sys
import unittest
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parent.parent
PR_WAIT_PATH = REPO_ROOT / ".agents" / "skills" / "pr-readiness" / "scripts" / "pr-wait.py"

SPEC = importlib.util.spec_from_file_location("pr_wait", PR_WAIT_PATH)
assert SPEC is not None and SPEC.loader is not None
pr_wait = importlib.util.module_from_spec(SPEC)
sys.modules["pr_wait"] = pr_wait
SPEC.loader.exec_module(pr_wait)


def base_pr(**overrides):
    data = {
        "state": "OPEN",
        "isDraft": False,
        "mergeable": "MERGEABLE",
        "mergeStateStatus": "CLEAN",
        "reviewDecision": "APPROVED",
        "headRefOid": "806e2411fc3aa10b86a4e55561d75fa96a7ac91c",
        "baseRefName": "main",
        "threads": [],
        "threads_checked": True,
        "transport": "graphql",
    }
    data.update(overrides)
    return data


def success_runs(sha="806e2411fc3aa10b86a4e55561d75fa96a7ac91c"):
    return [
        {"id": 1, "name": "Validate (ubuntu-latest)", "status": "completed", "conclusion": "success", "head_sha": sha},
        {
            "id": 2,
            "name": "CodeRabbit",
            "app": {"id": 347564, "slug": "coderabbitai"},
            "status": "completed",
            "conclusion": "success",
            "head_sha": sha,
            "output": {"title": "Finished", "summary": "Result: Success - Review completed"},
        },
    ]


class StepFakeClient:
    """Steps through snapshots cleanly across poll iterations."""

    def __init__(self, snapshots, graphql_rem=500):
        self.snapshots = list(snapshots)
        self.graphql_rem = graphql_rem
        self.calls = []
        self._cur = {}

    def graphql_remaining(self):
        return self.graphql_rem

    def _next(self):
        item = self.snapshots.pop(0)
        if isinstance(item, Exception):
            raise item
        self._cur = item
        return item["pr"]

    def fetch_pr_graphql(self, owner, name, number):
        self.calls.append("graphql")
        return self._next()

    def fetch_pr_rest(self, repo, number):
        self.calls.append("rest")
        return self._next()

    def fetch_check_runs(self, repo, sha):
        return self._cur.get("check_runs", [])

    def fetch_commit_status(self, repo, sha):
        return self._cur.get("commit_status", {"state": "pending", "total_count": 0, "statuses": []})

    def fetch_reviews(self, repo, number):
        return self._cur.get("reviews", [])

    def fetch_issue_comments(self, repo, number):
        return self._cur.get("comments", [])


class RecordingGhClient(pr_wait.GhClient):
    def __init__(self, responses):
        super().__init__("gh")
        self.responses = list(responses)
        self.recorded_args = []

    def run_json(self, args):
        self.recorded_args.append(list(args))
        return self.responses.pop(0)


class PrWaitTests(unittest.TestCase):
    def test_parse_target_number_url_and_security_validation(self):
        self.assertEqual(pr_wait.parse_target("8", "ChrisTitusTech/titstack"), ("ChrisTitusTech/titstack", 8))
        self.assertEqual(
            pr_wait.parse_target("https://github.com/ChrisTitusTech/titstack/pull/8/files", None),
            ("ChrisTitusTech/titstack", 8),
        )
        for bad_pr, bad_repo in [
            ("not-a-pr", None),
            ("0", "a/b"),
            ("https://github.com/a/b/pull/0", None),
            ("\u00b2", "a/b"),
            ("8", "bad repo"),
            ("8", "../other"),
            ("8", "owner/.."),
            ("8", "owner/."),
            ("https://github.com/a/../pull/8", None),
            ("https://github.com/a/b/pull/8", "c/d"),
        ]:
            with self.assertRaises(pr_wait.UsageError):
                pr_wait.parse_target(bad_pr, bad_repo)

    def test_validate_sha_rejects_invalid_and_newlines(self):
        self.assertEqual(pr_wait.validate_sha("806E241"), "806e241")
        for bad in ("short", "zzzzzzz", "806e241\nfoo"):
            with self.assertRaises(pr_wait.UsageError):
                pr_wait.validate_sha(bad)

    def test_fetch_pr_graphql_uses_string_flags_and_paginates(self):
        client = RecordingGhClient(
            [
                {
                    "data": {
                        "repository": {
                            "pullRequest": {
                                "state": "OPEN",
                                "isDraft": False,
                                "mergeable": "MERGEABLE",
                                "mergeStateStatus": "CLEAN",
                                "reviewDecision": "APPROVED",
                                "headRefOid": "806e2411fc3aa10b86a4e55561d75fa96a7ac91c",
                                "baseRefName": "main",
                                "reviewThreads": {
                                    "pageInfo": {"hasNextPage": True, "endCursor": "CUR1"},
                                    "nodes": [{"id": "T1", "isResolved": True, "comments": {"nodes": [None]}}],
                                },
                            }
                        }
                    }
                },
                {
                    "data": {
                        "repository": {
                            "pullRequest": {
                                "state": "OPEN",
                                "isDraft": False,
                                "mergeable": "MERGEABLE",
                                "mergeStateStatus": "CLEAN",
                                "reviewDecision": "APPROVED",
                                "headRefOid": "806e2411fc3aa10b86a4e55561d75fa96a7ac91c",
                                "baseRefName": "main",
                                "reviewThreads": {
                                    "pageInfo": {"hasNextPage": False, "endCursor": None},
                                    "nodes": [{"id": "T2", "isResolved": False, "comments": {"nodes": [None]}}],
                                },
                            }
                        }
                    }
                },
            ]
        )
        pr = client.fetch_pr_graphql("true", "2048", 8)
        self.assertEqual(len(pr["threads"]), 2)
        first_args = client.recorded_args[0]
        self.assertIn("owner=true", first_args)
        self.assertEqual(first_args[first_args.index("owner=true") - 1], "-f")
        self.assertEqual(first_args[first_args.index("name=2048") - 1], "-f")
        self.assertEqual(first_args[first_args.index("number=8") - 1], "-F")
        self.assertIn("cursor=CUR1", client.recorded_args[1])

    def test_ready_when_clean_and_approved(self):
        decision, reason, details = pr_wait.evaluate_snapshot(
            pr=base_pr(),
            expected_sha="806e241",
            check_runs=success_runs(),
            commit_status={"state": "pending", "total_count": 0, "statuses": []},
            reviews=[
                {
                    "user": {"login": "coderabbitai[bot]"},
                    "state": "APPROVED",
                    "commit_id": "806e2411fc3aa10b86a4e55561d75fa96a7ac91c",
                }
            ],
            comments=[],
            elapsed_seconds=10,
            stall_timeout=300,
            total_timeout=1800,
        )
        self.assertEqual((decision, reason), ("ready", "clean_and_approved"))
        self.assertEqual(details["unresolvedThreadCount"], 0)

    def test_no_require_coderabbit_ignores_rate_limit_and_paused_notices(self):
        comments = [{"user": {"login": "coderabbitai[bot]"}, "body": "Rate limit exceeded."}]
        runs = [
            {"id": 1, "name": "Validate (ubuntu-latest)", "status": "completed", "conclusion": "success"},
            {
                "id": 2,
                "name": "CodeRabbit",
                "app": {"slug": "coderabbitai"},
                "status": "completed",
                "conclusion": "skipped",
            },
        ]
        decision, reason, _ = pr_wait.evaluate_snapshot(
            pr=base_pr(reviewDecision=""),
            expected_sha="806e241",
            check_runs=runs,
            commit_status={"state": "pending", "total_count": 0},
            reviews=[],
            comments=comments,
            elapsed_seconds=20,
            stall_timeout=300,
            total_timeout=1800,
            require_coderabbit=False,
        )
        self.assertEqual((decision, reason), ("ready", "clean_and_approved"))

    def test_retriggered_in_progress_coderabbit_stays_pending_despite_prior_review(self):
        sha = "806e2411fc3aa10b86a4e55561d75fa96a7ac91c"
        runs = [
            {"id": 1, "name": "Validate (ubuntu-latest)", "status": "completed", "conclusion": "success"},
            {"id": 2, "name": "CodeRabbit", "app": {"slug": "coderabbitai"}, "status": "completed", "conclusion": "skipped"},
            {"id": 3, "name": "CodeRabbit", "app": {"slug": "coderabbitai"}, "status": "in_progress", "conclusion": None},
        ]
        reviews = [{"user": {"login": "coderabbitai[bot]"}, "state": "DISMISSED", "commit_id": sha}]
        comments = [{"user": {"login": "coderabbitai[bot]"}, "body": "Rate limit exceeded."}]
        decision, reason, details = pr_wait.evaluate_snapshot(
            pr=base_pr(reviewDecision=""),
            expected_sha="806e241",
            check_runs=runs,
            commit_status={"state": "pending", "total_count": 0},
            reviews=reviews,
            comments=comments,
            elapsed_seconds=30,
            stall_timeout=300,
            total_timeout=1800,
        )
        self.assertEqual((decision, reason), ("pending", "waiting"))
        self.assertIn("CodeRabbit", details["pendingGates"])

    def test_action_needed_on_head_drift(self):
        decision, reason, _ = pr_wait.evaluate_snapshot(
            pr=base_pr(headRefOid="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"),
            expected_sha="806e2411fc3aa10b86a4e55561d75fa96a7ac91c",
            check_runs=success_runs("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"),
            commit_status={"state": "pending", "total_count": 0},
            reviews=[],
            comments=[],
            elapsed_seconds=5,
            stall_timeout=300,
            total_timeout=1800,
        )
        self.assertEqual((decision, reason), ("action_needed", "head_changed"))

    def test_action_needed_on_coderabbit_paused(self):
        runs = [
            {"id": 1, "name": "Validate (ubuntu-latest)", "status": "completed", "conclusion": "success"},
            {
                "id": 2,
                "name": "CodeRabbit",
                "app": {"slug": "coderabbitai"},
                "status": "completed",
                "conclusion": "skipped",
                "output": {"title": "Review paused", "summary": "Result: Skipped - Review paused"},
            },
        ]
        decision, reason, _ = pr_wait.evaluate_snapshot(
            pr=base_pr(),
            expected_sha="806e241",
            check_runs=runs,
            commit_status={"state": "pending", "total_count": 0},
            reviews=[],
            comments=[],
            elapsed_seconds=20,
            stall_timeout=300,
            total_timeout=1800,
        )
        self.assertEqual((decision, reason), ("action_needed", "coderabbit_paused_or_skipped"))

    def test_action_needed_on_coderabbit_rate_limit(self):
        comments = [
            {
                "user": {"login": "coderabbitai[bot]"},
                "body": "Rate limit exceeded. Please wait before requesting another review.",
            }
        ]
        decision, reason, _ = pr_wait.evaluate_snapshot(
            pr=base_pr(),
            expected_sha="806e241",
            check_runs=[{"id": 1, "name": "Validate (ubuntu-latest)", "status": "completed", "conclusion": "success"}],
            commit_status={"state": "pending", "total_count": 0},
            reviews=[],
            comments=comments,
            elapsed_seconds=15,
            stall_timeout=300,
            total_timeout=1800,
        )
        self.assertEqual((decision, reason), ("action_needed", "coderabbit_rate_limited"))

    def test_walkthrough_mentioning_rate_limit_does_not_false_positive(self):
        comments = [
            {
                "user": {"login": "coderabbitai[bot]"},
                "body": (
                    "\u0130 <!-- walkthrough_start -->\n"
                    "This PR documents rate limit exceeded handling and review paused recovery.\n"
                    "<!-- walkthrough_end -->"
                ),
            }
        ]
        decision, reason, details = pr_wait.evaluate_snapshot(
            pr=base_pr(),
            expected_sha="806e241",
            check_runs=[{"id": 1, "name": "Validate (ubuntu-latest)", "status": "completed", "conclusion": "success"}],
            commit_status={"state": "pending", "total_count": 0},
            reviews=[],
            comments=comments,
            elapsed_seconds=15,
            stall_timeout=300,
            total_timeout=1800,
        )
        self.assertEqual(pr_wait.strip_walkthrough_blocks(comments[0]["body"]), "\u0130 ")
        self.assertEqual((decision, reason), ("pending", "waiting"))
        self.assertNotIn("codeRabbitNotice", details)

    def test_review_required_takes_precedence_over_blocked_and_pending_review_ignored(self):
        reviews = [
            {"user": {"login": "alice"}, "state": "CHANGES_REQUESTED"},
            {"user": {"login": "alice"}, "state": "PENDING"},
        ]
        decision, reason, details = pr_wait.evaluate_snapshot(
            pr=base_pr(reviewDecision="", mergeStateStatus="CLEAN"),
            expected_sha="806e241",
            check_runs=success_runs(),
            commit_status={"state": "pending", "total_count": 0},
            reviews=reviews,
            comments=[],
            elapsed_seconds=10,
            stall_timeout=300,
            total_timeout=1800,
        )
        self.assertEqual((decision, reason), ("action_needed", "changes_requested"))
        self.assertEqual(details["activeChangesRequested"], ["alice"])

        decision2, reason2, _ = pr_wait.evaluate_snapshot(
            pr=base_pr(reviewDecision="REVIEW_REQUIRED", mergeStateStatus="BLOCKED"),
            expected_sha="806e241",
            check_runs=success_runs(),
            commit_status={"state": "pending", "total_count": 0},
            reviews=[],
            comments=[],
            elapsed_seconds=10,
            stall_timeout=300,
            total_timeout=1800,
        )
        self.assertEqual((decision2, reason2), ("action_needed", "review_required"))

    def test_timeout_applies_to_ci_and_mergeability_even_after_review(self):
        decision, reason, details = pr_wait.evaluate_snapshot(
            pr=base_pr(mergeable="UNKNOWN", mergeStateStatus="UNKNOWN"),
            expected_sha="806e241",
            check_runs=success_runs(),
            commit_status={"state": "pending", "total_count": 0},
            reviews=[],
            comments=[],
            elapsed_seconds=1805,
            stall_timeout=300,
            total_timeout=1800,
        )
        self.assertEqual((decision, reason), ("action_needed", "timeout"))
        self.assertIn("mergeability", details["pendingGates"])

    def test_review_stalled_after_stall_timeout(self):
        decision, reason, _ = pr_wait.evaluate_snapshot(
            pr=base_pr(),
            expected_sha="806e241",
            check_runs=[{"id": 1, "name": "Validate (ubuntu-latest)", "status": "completed", "conclusion": "success"}],
            commit_status={"state": "pending", "total_count": 0},
            reviews=[],
            comments=[],
            elapsed_seconds=305,
            stall_timeout=300,
            total_timeout=1800,
        )
        self.assertEqual((decision, reason), ("action_needed", "review_stalled"))

    def test_unresolved_threads_with_null_comment_node(self):
        decision, reason, details = pr_wait.evaluate_snapshot(
            pr=base_pr(
                reviewDecision="CHANGES_REQUESTED",
                threads=[
                    {
                        "id": "PRRT_1",
                        "isResolved": False,
                        "isOutdated": False,
                        "path": "SKILL.md",
                        "line": 10,
                        "comments": {"nodes": [None]},
                    }
                ],
            ),
            expected_sha="806e241",
            check_runs=success_runs(),
            commit_status={"state": "pending", "total_count": 0},
            reviews=[],
            comments=[],
            elapsed_seconds=30,
            stall_timeout=300,
            total_timeout=1800,
        )
        self.assertEqual((decision, reason), ("action_needed", "unresolved_threads"))
        self.assertEqual(details["unresolvedThreadCount"], 1)
        self.assertIsNone(details["unresolvedThreads"][0]["author"])

    def test_graphql_low_quota_falls_back_to_rest_without_claiming_threads_clean(self):
        client = StepFakeClient(
            [{"pr": base_pr(threads_checked=False, transport="rest"), "check_runs": success_runs()}],
            graphql_rem=20,
        )
        code, payload = pr_wait.watch_pr(
            client=client,
            repo="ChrisTitusTech/titstack",
            number=8,
            expected_sha="806e241",
            interval=10,
            timeout=60,
            stall_timeout=30,
            once=True,
            require_coderabbit=True,
        )
        self.assertEqual(client.calls, ["rest"])
        self.assertEqual(code, 1)
        self.assertEqual(payload["reason"], "threads_unchecked_rest_fallback")

    def test_pending_coderabbit_review_does_not_satisfy_completion_gate(self):
        sha = "806e2411fc3aa10b86a4e55561d75fa96a7ac91c"
        decision, reason, details = pr_wait.evaluate_snapshot(
            pr=base_pr(reviewDecision=""),
            expected_sha="806e241",
            check_runs=[{"id": 1, "name": "Validate (ubuntu-latest)", "status": "completed", "conclusion": "success"}],
            commit_status={"state": "pending", "total_count": 0},
            reviews=[{"user": {"login": "coderabbitai[bot]"}, "state": "PENDING", "commit_id": sha}],
            comments=[],
            elapsed_seconds=20,
            stall_timeout=300,
            total_timeout=1800,
        )
        self.assertEqual((decision, reason), ("pending", "waiting"))
        self.assertFalse(details["codeRabbitCompletedOnSha"])
        self.assertIn("CodeRabbit", details["pendingGates"])

    def test_commented_coderabbit_review_with_outside_diff_findings_blocks_ready(self):
        sha = "806e2411fc3aa10b86a4e55561d75fa96a7ac91c"
        outside_diff_review = {
            "user": {"login": "coderabbitai[bot]"},
            "state": "COMMENTED",
            "commit_id": sha,
            "body": (
                "<!-- walkthrough_start -->\nSummary\n<!-- walkthrough_end -->\n"
                "### Outside diff range comments (1)\n"
                "Fix the missing null check in helper.py.\n"
            ),
        }
        decision, reason, details = pr_wait.evaluate_snapshot(
            pr=base_pr(reviewDecision="", threads=[]),
            expected_sha="806e241",
            check_runs=success_runs(sha),
            commit_status={"state": "pending", "total_count": 0},
            reviews=[outside_diff_review],
            comments=[],
            elapsed_seconds=20,
            stall_timeout=300,
            total_timeout=1800,
        )
        self.assertEqual((decision, reason), ("action_needed", "review_body_findings"))
        self.assertTrue(details["codeRabbitReviewBodyFindings"])

        walkthrough_only_review = {
            "user": {"login": "coderabbitai[bot]"},
            "state": "COMMENTED",
            "commit_id": sha,
            "body": "<!-- walkthrough_start -->\nOutside diff range comments (0)\n<!-- walkthrough_end -->\nLooks good.",
        }
        decision2, reason2, details2 = pr_wait.evaluate_snapshot(
            pr=base_pr(reviewDecision="", threads=[]),
            expected_sha="806e241",
            check_runs=success_runs(sha),
            commit_status={"state": "pending", "total_count": 0},
            reviews=[walkthrough_only_review],
            comments=[],
            elapsed_seconds=20,
            stall_timeout=300,
            total_timeout=1800,
        )
        self.assertEqual((decision2, reason2), ("ready", "clean_and_approved"))
        self.assertFalse(details2["codeRabbitReviewBodyFindings"])

        inline_only_resolved_review = {
            "user": {"login": "coderabbitai[bot]"},
            "state": "COMMENTED",
            "commit_id": sha,
            "body": "<!-- actionable-findings-layout:v1 -->\n#### Inline Comments\nOutside diff range comments (0)\n",
        }
        decision3, reason3, details3 = pr_wait.evaluate_snapshot(
            pr=base_pr(reviewDecision="", threads=[{"id": "T1", "isResolved": True}]),
            expected_sha="806e241",
            check_runs=success_runs(sha),
            commit_status={"state": "pending", "total_count": 0},
            reviews=[inline_only_resolved_review],
            comments=[],
            elapsed_seconds=20,
            stall_timeout=300,
            total_timeout=1800,
        )
        self.assertEqual((decision3, reason3), ("ready", "clean_and_approved"))
        self.assertFalse(details3["codeRabbitReviewBodyFindings"])

        superseded_reviews = [
            outside_diff_review,
            {"user": {"login": "coderabbitai[bot]"}, "state": "APPROVED", "commit_id": sha, "body": ""},
            {"user": {"login": "coderabbitai[bot]"}, "state": "COMMENTED", "commit_id": sha, "body": ""},
        ]
        decision4, reason4, details4 = pr_wait.evaluate_snapshot(
            pr=base_pr(reviewDecision="APPROVED", threads=[]),
            expected_sha="806e241",
            check_runs=success_runs(sha),
            commit_status={"state": "pending", "total_count": 0},
            reviews=superseded_reviews,
            comments=[],
            elapsed_seconds=20,
            stall_timeout=300,
            total_timeout=1800,
        )
        self.assertEqual((decision4, reason4), ("ready", "clean_and_approved"))
        self.assertFalse(details4["codeRabbitReviewBodyFindings"])

    def test_gh_subprocess_timeout_raises_transient_error(self):
        client = pr_wait.GhClient("gh")
        with mock.patch.object(
            subprocess,
            "run",
            side_effect=subprocess.TimeoutExpired(cmd=["gh", "api"], timeout=pr_wait.GH_CALL_TIMEOUT_SECONDS),
        ) as mock_run:
            with self.assertRaises(pr_wait.GhError) as ctx:
                client.run_json(["api", "rate_limit"])
        self.assertTrue(ctx.exception.transient)
        self.assertEqual(mock_run.call_args.kwargs.get("timeout"), pr_wait.GH_CALL_TIMEOUT_SECONDS)

    def test_spoofed_coderabbit_check_run_is_ignored_for_completion_and_notices(self):
        spoofed_success = [
            {"id": 1, "name": "Validate (ubuntu-latest)", "status": "completed", "conclusion": "success"},
            {
                "id": 2,
                "name": "CodeRabbit",
                "app": {"id": 999999, "slug": "other-app"},
                "status": "completed",
                "conclusion": "success",
            },
        ]
        decision, reason, details = pr_wait.evaluate_snapshot(
            pr=base_pr(reviewDecision=""),
            expected_sha="806e241",
            check_runs=spoofed_success,
            commit_status={"state": "pending", "total_count": 0},
            reviews=[],
            comments=[],
            elapsed_seconds=20,
            stall_timeout=300,
            total_timeout=1800,
        )
        self.assertEqual((decision, reason), ("pending", "waiting"))
        self.assertFalse(details["codeRabbitCompletedOnSha"])
        self.assertIn("CodeRabbit", details["pendingGates"])

        spoofed_rate_limit = [
            {"id": 1, "name": "Validate (ubuntu-latest)", "status": "completed", "conclusion": "success"},
            {
                "id": 2,
                "name": "CodeRabbit",
                "app": {"id": 999999, "slug": "other-app"},
                "status": "completed",
                "conclusion": "skipped",
                "output": {"title": "Rate limit exceeded", "summary": "Rate limit exceeded"},
            },
        ]
        decision2, reason2, details2 = pr_wait.evaluate_snapshot(
            pr=base_pr(reviewDecision=""),
            expected_sha="806e241",
            check_runs=spoofed_rate_limit,
            commit_status={"state": "pending", "total_count": 0},
            reviews=[],
            comments=[],
            elapsed_seconds=20,
            stall_timeout=300,
            total_timeout=1800,
        )
        self.assertEqual((decision2, reason2), ("pending", "waiting"))
        self.assertNotIn("codeRabbitNotice", details2)

        spoofed_in_progress = [
            {"id": 1, "name": "Validate (ubuntu-latest)", "status": "completed", "conclusion": "success"},
            {
                "id": 2,
                "name": "CodeRabbit",
                "app": {"id": 999999, "slug": "other-app"},
                "status": "in_progress",
                "conclusion": None,
            },
        ]
        decision3, reason3, details3 = pr_wait.evaluate_snapshot(
            pr=base_pr(reviewDecision=""),
            expected_sha="806e241",
            check_runs=spoofed_in_progress,
            commit_status={"state": "pending", "total_count": 0},
            reviews=[],
            comments=[],
            elapsed_seconds=20,
            stall_timeout=300,
            total_timeout=1800,
            require_coderabbit=False,
        )
        self.assertEqual((decision3, reason3), ("pending", "waiting"))
        self.assertIn("CodeRabbit", details3["pendingGates"])

    def test_deadline_enforced_across_slow_snapshot_and_caps_subprocess_timeout(self):
        now = [100.0]

        def fake_monotonic():
            return now[0]

        client = pr_wait.GhClient("gh", monotonic_fn=fake_monotonic)
        client.set_deadline(125.0)
        with mock.patch.object(
            subprocess,
            "run",
            side_effect=subprocess.TimeoutExpired(cmd=["gh", "api"], timeout=25.0),
        ) as mock_run:
            now[0] = 100.0
            with self.assertRaises(pr_wait.GhError) as ctx:
                client.run_json(["api", "rate_limit"])
            self.assertEqual(mock_run.call_args.kwargs.get("timeout"), 25.0)
            self.assertTrue(ctx.exception.transient)

            now[0] = 126.0
            with self.assertRaises(pr_wait.DeadlineExceededError):
                client.run_json(["api", "rate_limit"])

        # Slow fetch that consumes past total timeout must return timeout without sleeping again.
        watch_now = [0.0]
        sleeps = []

        class SlowClient(StepFakeClient):
            def fetch_pr_graphql(self, owner, name, number):
                watch_now[0] += 65.0
                return super().fetch_pr_graphql(owner, name, number)

        slow_client = SlowClient(
            [
                {
                    "pr": base_pr(),
                    "check_runs": [
                        {
                            "id": 1,
                            "name": "CodeRabbit",
                            "app": {"slug": "coderabbitai"},
                            "status": "in_progress",
                            "conclusion": None,
                        }
                    ],
                }
            ],
            graphql_rem=500,
        )
        code, payload = pr_wait.watch_pr(
            client=slow_client,
            repo="ChrisTitusTech/titstack",
            number=8,
            expected_sha="806e241",
            interval=10,
            timeout=60,
            stall_timeout=30,
            once=False,
            require_coderabbit=True,
            sleep_fn=sleeps.append,
            monotonic_fn=lambda: watch_now[0],
        )
        self.assertEqual(code, 1)
        self.assertEqual(payload["reason"], "timeout")
        self.assertEqual(sleeps, [])

        # Multi-poll timeout sleeping up to deadline must preserve pendingGates from last snapshot.
        mp_now = [0.0]

        def mp_sleep(sec):
            mp_now[0] += sec

        mp_client = StepFakeClient(
            [
                {
                    "pr": base_pr(),
                    "check_runs": [
                        {
                            "id": 1,
                            "name": "CodeRabbit",
                            "app": {"slug": "coderabbitai"},
                            "status": "in_progress",
                            "conclusion": None,
                        }
                    ],
                },
                {
                    "pr": base_pr(),
                    "check_runs": [
                        {
                            "id": 1,
                            "name": "CodeRabbit",
                            "app": {"slug": "coderabbitai"},
                            "status": "in_progress",
                            "conclusion": None,
                        }
                    ],
                },
            ],
            graphql_rem=500,
        )
        mp_code, mp_payload = pr_wait.watch_pr(
            client=mp_client,
            repo="ChrisTitusTech/titstack",
            number=8,
            expected_sha="806e241",
            interval=30,
            timeout=50,
            stall_timeout=300,
            once=False,
            require_coderabbit=True,
            sleep_fn=mp_sleep,
            monotonic_fn=lambda: mp_now[0],
        )
        self.assertEqual(mp_code, 1)
        self.assertEqual(mp_payload["reason"], "timeout")
        self.assertIn("CodeRabbit", mp_payload.get("pendingGates", []))

        # Advancing the clock past deadline during final comments fetch must return timeout, not ready.
        fin_now = [0.0]

        class SlowCommentsClient(StepFakeClient):
            def fetch_issue_comments(self, repo, number):
                fin_now[0] += 65.0
                return super().fetch_issue_comments(repo, number)

        fin_client = SlowCommentsClient(
            [{"pr": base_pr(), "check_runs": success_runs()}],
            graphql_rem=500,
        )
        fin_code, fin_payload = pr_wait.watch_pr(
            client=fin_client,
            repo="ChrisTitusTech/titstack",
            number=8,
            expected_sha="806e241",
            interval=10,
            timeout=60,
            stall_timeout=30,
            once=False,
            require_coderabbit=True,
            sleep_fn=lambda _: None,
            monotonic_fn=lambda: fin_now[0],
        )
        self.assertEqual(fin_code, 1)
        self.assertEqual(fin_payload["reason"], "timeout")

    def test_watch_recovers_from_transient_error_and_reaches_ready(self):
        now = [0.0]

        def fake_monotonic():
            return now[0]

        def fake_sleep(sec):
            now[0] += sec

        client = StepFakeClient(
            [
                pr_wait.GhError("TLS handshake timeout", transient=True),
                {
                    "pr": base_pr(),
                    "check_runs": [
                        {
                            "id": 1,
                            "name": "CodeRabbit",
                            "app": {"slug": "coderabbitai"},
                            "status": "in_progress",
                            "conclusion": None,
                        }
                    ],
                },
                {"pr": base_pr(), "check_runs": success_runs()},
            ],
            graphql_rem=500,
        )
        code, payload = pr_wait.watch_pr(
            client=client,
            repo="ChrisTitusTech/titstack",
            number=8,
            expected_sha="806e241",
            interval=10,
            timeout=120,
            stall_timeout=60,
            once=False,
            require_coderabbit=True,
            sleep_fn=fake_sleep,
            monotonic_fn=fake_monotonic,
        )
        self.assertEqual(code, 0)
        self.assertEqual(payload["reason"], "clean_and_approved")


if __name__ == "__main__":
    unittest.main()
