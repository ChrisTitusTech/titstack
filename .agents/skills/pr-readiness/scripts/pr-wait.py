#!/usr/bin/env python3
"""Watch a GitHub pull request on an exact commit SHA until ready or action is needed.

Cross-platform (Linux, macOS, Windows) Python 3 standard-library helper for the
pr-readiness review loop. Uses `gh api` with exact-SHA verification, automatic
GraphQL -> REST fallback when GraphQL rate limits are low, CodeRabbit pause and
rate-limit detection, and bounded stall/total timeouts.

Exit codes:
  0  Remote PR gates pass on the expected SHA (complete local worktree and
     manual-test checks before declaring merge-ready).
  1  Action needed (failed checks, unresolved threads, actionable review-body
     findings, changes requested, conflicts/behind, paused/rate-limited
     CodeRabbit, head drift, timeout, --once while pending, or API failure).
  2  Invalid usage or missing prerequisites.
"""

from __future__ import annotations

import argparse
import json
import re
import shutil
import subprocess
import sys
import time
from typing import Any

REPO_PATTERN = re.compile(r"^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+\Z")
PR_NUM_PATTERN = re.compile(r"^[0-9]+\Z")
SHA_PATTERN = re.compile(r"^[0-9a-fA-F]{7,40}\Z")
PR_URL_PATTERN = re.compile(
    r"^https?://github\.com/([A-Za-z0-9._-]+/[A-Za-z0-9._-]+)/pull/([0-9]+)(?:[/?#][^\r\n]*)?\Z"
)

FAILING_CHECK_CONCLUSIONS = frozenset(
    {"failure", "timed_out", "cancelled", "action_required", "stale"}
)
PASSING_CHECK_CONCLUSIONS = frozenset({"success", "neutral", "skipped"})
CODERABBIT_LOGINS = frozenset({"coderabbitai", "coderabbitai[bot]", "coderabbit", "coderabbit[bot]"})
CODERABBIT_APP_SLUGS = frozenset({"coderabbitai", "coderabbit"})

RATE_LIMIT_PATTERNS = (
    re.compile(r"rate\s+limit(?:ed|\s+exceeded)", re.IGNORECASE),
    re.compile(r"quota\s+exhausted|exhausted\s+(?:review\s+)?quota", re.IGNORECASE),
    re.compile(r"out\s+of\s+credits|insufficient\s+credits", re.IGNORECASE),
    re.compile(r"review\s+cap\s+reached|exceeded[^.\r\n]{0,80}review\s+limit", re.IGNORECASE),
    re.compile(r"auto-generated\s+comment:\s*rate\s+limited\s+by\s+coderabbit", re.IGNORECASE),
)
PAUSED_PATTERNS = (
    re.compile(r"auto-generated\s+comment:\s*review\s+paused\s+by\s+coderabbit", re.IGNORECASE),
    re.compile(r"result:\s*skipped\s*-\s*review\s+paused", re.IGNORECASE),
    re.compile(r"automatically\s+paused\s+this\s+review", re.IGNORECASE),
)
IGNORED_COMMENT_MARKERS = tuple(
    (re.compile(re.escape(start), re.IGNORECASE), re.compile(re.escape(end), re.IGNORECASE))
    for start, end in (
        ("<!-- walkthrough_start -->", "<!-- walkthrough_end -->"),
        ("<!-- pre_merge_checks_walkthrough_start -->", "<!-- pre_merge_checks_walkthrough_end -->"),
        ("<!-- architecture_review_start -->", "<!-- architecture_review_end -->"),
        ("<!-- final_review_risk_start -->", "<!-- final_review_risk_end -->"),
    )
)

MAX_TRANSIENT_FAILURES = 5
GRAPHQL_LOW_WATERMARK = 100
GH_CALL_TIMEOUT_SECONDS = 120
ACTIONABLE_REVIEW_BODY_PATTERNS = (
    re.compile(r"<!--\s*actionable-architecture-row:start\s*-->", re.IGNORECASE),
    re.compile(r"^#{2,6}\s+architecture\s+findings\b", re.IGNORECASE | re.MULTILINE),
    re.compile(r"outside\s+diff\s+range\s+comments(?!\s*\(\s*0\s*\))", re.IGNORECASE),
)

PR_GRAPHQL_QUERY = """
query($owner: String!, $name: String!, $number: Int!, $cursor: String) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      state
      isDraft
      mergeable
      mergeStateStatus
      reviewDecision
      headRefOid
      baseRefName
      reviewThreads(first: 100, after: $cursor) {
        pageInfo {
          hasNextPage
          endCursor
        }
        nodes {
          id
          isResolved
          isOutdated
          path
          line
          comments(first: 1) {
            nodes {
              author {
                login
              }
            }
          }
        }
      }
    }
  }
}
"""


class GhError(RuntimeError):
    def __init__(self, message: str, *, transient: bool = False, rate_limited: bool = False) -> None:
        super().__init__(message)
        self.transient = transient
        self.rate_limited = rate_limited


class DeadlineExceededError(GhError):
    def __init__(self, message: str = "watch timeout exceeded") -> None:
        super().__init__(message, transient=False, rate_limited=False)


class UsageError(ValueError):
    pass


def log(message: str) -> None:
    try:
        print(f"[pr-wait] {message}", file=sys.stderr, flush=True)
    except UnicodeEncodeError:
        safe = message.encode("ascii", errors="replace").decode("ascii")
        print(f"[pr-wait] {safe}", file=sys.stderr, flush=True)


def validate_repo(repo: str) -> str:
    cleaned = repo.strip()
    if not REPO_PATTERN.match(cleaned):
        raise UsageError(f"invalid --repo value (expected owner/name): {repo!r}")
    owner, name = cleaned.split("/", 1)
    if owner in (".", "..") or name in (".", ".."):
        raise UsageError(f"invalid --repo path segment: {repo!r}")
    return cleaned


def parse_target(pr_arg: str, repo_arg: str | None) -> tuple[str | None, int]:
    cleaned_pr = pr_arg.strip()
    cleaned_repo = validate_repo(repo_arg) if repo_arg is not None else None

    url_match = PR_URL_PATTERN.match(cleaned_pr)
    if url_match:
        url_repo = validate_repo(url_match.group(1))
        pr_number = int(url_match.group(2))
        if pr_number <= 0:
            raise UsageError(f"PR number must be positive: {pr_number}")
        if cleaned_repo is not None and cleaned_repo != url_repo:
            raise UsageError(f"--repo {cleaned_repo!r} conflicts with PR URL repo {url_repo!r}")
        return url_repo, pr_number

    if not PR_NUM_PATTERN.match(cleaned_pr):
        raise UsageError(f"invalid PR number or URL: {pr_arg!r}")
    pr_number = int(cleaned_pr)
    if pr_number <= 0:
        raise UsageError(f"PR number must be positive: {pr_number}")
    return cleaned_repo, pr_number


def validate_sha(sha: str | None) -> str | None:
    if sha is None:
        return None
    cleaned = sha.strip().lower()
    if not SHA_PATTERN.match(cleaned):
        raise UsageError(f"invalid --sha value (expected 7-40 hex chars): {sha!r}")
    return cleaned


def sha_matches(actual: str, expected: str) -> bool:
    actual_norm = actual.strip().lower()
    expected_norm = expected.strip().lower()
    if len(expected_norm) == 40:
        return actual_norm == expected_norm
    return actual_norm.startswith(expected_norm)


def is_transient_gh_error(stderr: str) -> bool:
    lower = stderr.lower()
    markers = (
        "tls handshake timeout",
        "i/o timeout",
        "connection reset",
        "connection refused",
        "temporary failure",
        "eof",
        "http 500",
        "http 502",
        "http 503",
        "http 504",
        "bad gateway",
        "service unavailable",
        "gateway timeout",
    )
    return any(marker in lower for marker in markers)


def is_rate_limit_error(stderr: str) -> bool:
    lower = stderr.lower()
    return "rate limit" in lower or "api rate limit exceeded" in lower or "secondary rate limit" in lower


class GhClient:
    def __init__(self, gh_bin: str = "gh", monotonic_fn=time.monotonic) -> None:
        self.gh_bin = gh_bin
        self.monotonic_fn = monotonic_fn
        self._deadline: float | None = None

    def set_deadline(self, deadline: float | None) -> None:
        self._deadline = deadline

    def _call_timeout(self) -> float:
        if self._deadline is None:
            return float(GH_CALL_TIMEOUT_SECONDS)
        remaining = self._deadline - self.monotonic_fn()
        if remaining <= 0:
            raise DeadlineExceededError()
        return min(float(GH_CALL_TIMEOUT_SECONDS), remaining)

    def run_json(self, args: list[str]) -> Any:
        call_timeout = self._call_timeout()
        cmd = [self.gh_bin, *args]
        try:
            proc = subprocess.run(
                cmd,
                capture_output=True,
                text=True,
                encoding="utf-8",
                errors="replace",
                check=False,
                timeout=call_timeout,
            )
        except subprocess.TimeoutExpired as exc:
            if self._deadline is not None and self.monotonic_fn() >= self._deadline:
                raise DeadlineExceededError() from exc
            raise GhError(
                f"gh timed out after {call_timeout:.1f}s",
                transient=True,
            ) from exc
        except FileNotFoundError as exc:
            raise UsageError(f"GitHub CLI not found: {self.gh_bin}") from exc
        except OSError as exc:
            raise GhError(f"failed to run gh: {exc}", transient=True) from exc

        if proc.returncode != 0:
            stderr = (proc.stderr or proc.stdout or "").strip()
            raise GhError(
                stderr or f"gh exited with code {proc.returncode}",
                transient=is_transient_gh_error(stderr),
                rate_limited=is_rate_limit_error(stderr),
            )

        raw = proc.stdout.strip()
        if not raw:
            return None
        try:
            return json.loads(raw)
        except json.JSONDecodeError as exc:
            raise GhError(f"invalid JSON from gh: {exc}", transient=False) from exc

    def resolve_repo(self) -> str:
        data = self.run_json(["repo", "view", "--json", "nameWithOwner"])
        name = data.get("nameWithOwner") if isinstance(data, dict) else None
        if not isinstance(name, str):
            raise UsageError("could not resolve repository; pass --repo owner/name")
        return validate_repo(name)

    def graphql_remaining(self) -> int | None:
        try:
            data = self.run_json(["api", "rate_limit"])
        except DeadlineExceededError:
            raise
        except GhError:
            return None
        if not isinstance(data, dict):
            return None
        resources = data.get("resources")
        if not isinstance(resources, dict):
            return None
        graphql = resources.get("graphql")
        if not isinstance(graphql, dict):
            return None
        remaining = graphql.get("remaining")
        return remaining if isinstance(remaining, int) else None

    def fetch_pr_graphql(self, owner: str, name: str, number: int) -> dict[str, Any]:
        threads: list[dict[str, Any]] = []
        cursor: str | None = None
        pr_meta: dict[str, Any] | None = None

        while True:
            args = [
                "api",
                "graphql",
                "-f",
                f"query={PR_GRAPHQL_QUERY}",
                "-f",
                f"owner={owner}",
                "-f",
                f"name={name}",
                "-F",
                f"number={number}",
            ]
            if cursor is not None:
                args.extend(["-f", f"cursor={cursor}"])
            data = self.run_json(args)
            if not isinstance(data, dict):
                raise GhError("unexpected GraphQL response payload")
            if data.get("errors"):
                err_msg = "; ".join(str(e.get("message", e)) for e in data["errors"])
                raise GhError(
                    err_msg,
                    transient=is_transient_gh_error(err_msg),
                    rate_limited=is_rate_limit_error(err_msg),
                )

            pr = ((data.get("data") or {}).get("repository") or {}).get("pullRequest")
            if not isinstance(pr, dict):
                raise GhError(f"pull request {owner}/{name}#{number} not found")

            pr_meta = pr
            rt = pr.get("reviewThreads") or {}
            nodes = rt.get("nodes") or []
            for node in nodes:
                if isinstance(node, dict):
                    threads.append(node)
            page_info = rt.get("pageInfo") or {}
            if not page_info.get("hasNextPage"):
                break
            cursor = page_info.get("endCursor")
            if not cursor:
                break

        if pr_meta is None:
            raise GhError(f"pull request {owner}/{name}#{number} metadata missing")
        return {
            "state": pr_meta.get("state"),
            "isDraft": bool(pr_meta.get("isDraft")),
            "mergeable": pr_meta.get("mergeable"),
            "mergeStateStatus": pr_meta.get("mergeStateStatus"),
            "reviewDecision": pr_meta.get("reviewDecision") or "",
            "headRefOid": pr_meta.get("headRefOid") or "",
            "baseRefName": pr_meta.get("baseRefName") or "",
            "threads": threads,
            "threads_checked": True,
            "transport": "graphql",
        }

    def fetch_pr_rest(self, repo: str, number: int) -> dict[str, Any]:
        pr = self.run_json(["api", f"repos/{repo}/pulls/{number}"])
        if not isinstance(pr, dict):
            raise GhError(f"pull request {repo}#{number} not found")

        state_raw = str(pr.get("state") or "").upper()
        if pr.get("merged"):
            state = "MERGED"
        elif state_raw == "OPEN":
            state = "OPEN"
        else:
            state = state_raw or "CLOSED"

        mergeable_bool = pr.get("mergeable")
        if mergeable_bool is True:
            mergeable = "MERGEABLE"
        elif mergeable_bool is False:
            mergeable = "CONFLICTING"
        else:
            mergeable = "UNKNOWN"

        mergeable_state_map = {
            "clean": "CLEAN",
            "dirty": "DIRTY",
            "behind": "BEHIND",
            "blocked": "BLOCKED",
            "unstable": "UNSTABLE",
            "has_hooks": "HAS_HOOKS",
            "draft": "DRAFT",
            "unknown": "UNKNOWN",
        }
        raw_ms = str(pr.get("mergeable_state") or "unknown").lower()
        merge_state_status = mergeable_state_map.get(raw_ms, raw_ms.upper())

        return {
            "state": state,
            "isDraft": bool(pr.get("draft")),
            "mergeable": mergeable,
            "mergeStateStatus": merge_state_status,
            "reviewDecision": "",
            "headRefOid": (pr.get("head") or {}).get("sha") or "",
            "baseRefName": (pr.get("base") or {}).get("ref") or "",
            "threads": [],
            "threads_checked": False,
            "transport": "rest",
        }

    def fetch_check_runs(self, repo: str, sha: str) -> list[dict[str, Any]]:
        pages = self.run_json(
            ["api", "--paginate", "--slurp", f"repos/{repo}/commits/{sha}/check-runs?per_page=100"]
        )
        runs: list[dict[str, Any]] = []
        if isinstance(pages, list):
            for page in pages:
                if isinstance(page, dict):
                    for run in page.get("check_runs") or []:
                        if isinstance(run, dict):
                            runs.append(run)
        elif isinstance(pages, dict):
            for run in pages.get("check_runs") or []:
                if isinstance(run, dict):
                    runs.append(run)
        return runs

    def fetch_commit_status(self, repo: str, sha: str) -> dict[str, Any]:
        data = self.run_json(["api", f"repos/{repo}/commits/{sha}/status"])
        return data if isinstance(data, dict) else {"state": "pending", "total_count": 0, "statuses": []}

    def fetch_reviews(self, repo: str, number: int) -> list[dict[str, Any]]:
        pages = self.run_json(
            ["api", "--paginate", "--slurp", f"repos/{repo}/pulls/{number}/reviews?per_page=100"]
        )
        reviews: list[dict[str, Any]] = []
        if isinstance(pages, list):
            for page in pages:
                if isinstance(page, list):
                    reviews.extend(item for item in page if isinstance(item, dict))
                elif isinstance(page, dict):
                    reviews.append(page)
        return reviews

    def fetch_issue_comments(self, repo: str, number: int) -> list[dict[str, Any]]:
        pages = self.run_json(
            ["api", "--paginate", "--slurp", f"repos/{repo}/issues/{number}/comments?per_page=100"]
        )
        comments: list[dict[str, Any]] = []
        if isinstance(pages, list):
            for page in pages:
                if isinstance(page, list):
                    comments.extend(item for item in page if isinstance(item, dict))
                elif isinstance(page, dict):
                    comments.append(page)
        return comments


def matches_any(text: str, patterns: tuple[re.Pattern[str], ...]) -> bool:
    return any(p.search(text) for p in patterns)


def is_coderabbit_check_run(run: dict[str, Any]) -> bool:
    if str(run.get("name") or "").lower() != "coderabbit":
        return False
    app = run.get("app")
    if not isinstance(app, dict):
        return False
    slug = str(app.get("slug") or "").lower()
    return slug in CODERABBIT_APP_SLUGS


def latest_check_runs_by_key(runs: list[dict[str, Any]]) -> dict[tuple[Any, str], dict[str, Any]]:
    latest: dict[tuple[Any, str], dict[str, Any]] = {}
    for run in runs:
        name = str(run.get("name") or "")
        if not name:
            continue
        app = run.get("app")
        app_id = app.get("id") if isinstance(app, dict) else None
        key = (app_id, name)
        prev = latest.get(key)
        if prev is None or int(run.get("id") or 0) >= int(prev.get("id") or 0):
            latest[key] = run
    return latest


def strip_walkthrough_blocks(text: str) -> str:
    """Linear-time removal of CodeRabbit walkthrough/summary HTML blocks."""
    cleaned = text
    for start_re, end_re in IGNORED_COMMENT_MARKERS:
        out_parts: list[str] = []
        pos = 0
        while True:
            start_match = start_re.search(cleaned, pos)
            if start_match is None:
                out_parts.append(cleaned[pos:])
                break
            out_parts.append(cleaned[pos:start_match.start()])
            end_match = end_re.search(cleaned, start_match.end())
            if end_match is None:
                out_parts.append(cleaned[start_match.start():])
                break
            pos = end_match.end()
        cleaned = "".join(out_parts)
    return cleaned


def detect_coderabbit_notice(
    cr_run: dict[str, Any] | None,
    comments: list[dict[str, Any]],
    *,
    cr_completed_on_sha: bool,
    cr_in_progress: bool,
) -> tuple[str | None, str | None]:
    if cr_completed_on_sha or cr_in_progress:
        return None, None

    texts: list[str] = []
    if cr_run is not None:
        output = cr_run.get("output") or {}
        if isinstance(output, dict):
            for key in ("title", "summary", "text"):
                val = output.get(key)
                if isinstance(val, str) and val.strip():
                    texts.append(val)

    for comment in reversed(comments):
        login = str(((comment.get("user") or {}).get("login")) or "").lower()
        if login in CODERABBIT_LOGINS:
            body = comment.get("body")
            if isinstance(body, str) and body.strip():
                stripped = strip_walkthrough_blocks(body).strip()
                if stripped:
                    texts.append(stripped)
            break

    for text in texts:
        if matches_any(text, RATE_LIMIT_PATTERNS):
            first_line = next(
                (ln.strip() for ln in text.splitlines() if ln.strip() and not ln.strip().startswith("<!--")),
                text[:200],
            )
            return "coderabbit_rate_limited", first_line[:200]

    for text in texts:
        if matches_any(text, PAUSED_PATTERNS):
            first_line = next(
                (ln.strip() for ln in text.splitlines() if ln.strip() and not ln.strip().startswith("<!--")),
                text[:200],
            )
            return "coderabbit_paused_or_skipped", first_line[:200]

    if cr_run is not None and cr_run.get("status") == "completed" and cr_run.get("conclusion") == "skipped":
        return "coderabbit_paused_or_skipped", "CodeRabbit check run completed with conclusion=skipped"

    return None, None


def latest_reviewer_states(reviews: list[dict[str, Any]]) -> dict[str, dict[str, Any]]:
    by_user: dict[str, dict[str, Any]] = {}
    for rev in reviews:
        state = str(rev.get("state") or "").upper()
        if state in ("COMMENTED", "PENDING"):
            continue
        user = str(((rev.get("user") or {}).get("login")) or "").lower()
        if not user:
            continue
        by_user[user] = rev
    return by_user


def has_actionable_coderabbit_review_body(reviews: list[dict[str, Any]], head_sha: str) -> bool:
    """Return True if an un-superseded CodeRabbit review on head_sha reports body-only findings."""
    cr_on_sha = [
        r
        for r in reviews
        if str(((r.get("user") or {}).get("login")) or "").lower() in CODERABBIT_LOGINS
        and sha_matches(str(r.get("commit_id") or ""), head_sha)
        and str(r.get("state") or "").upper() not in ("PENDING", "DISMISSED")
    ]
    if not cr_on_sha:
        return False
    for rev in reversed(cr_on_sha):
        # Any APPROVED review by CodeRabbit on the same SHA supersedes earlier COMMENTED bodies.
        if str(rev.get("state") or "").upper() == "APPROVED":
            return False
        body = rev.get("body")
        if not isinstance(body, str) or not body.strip():
            continue
        stripped = strip_walkthrough_blocks(body).strip()
        if stripped and matches_any(stripped, ACTIONABLE_REVIEW_BODY_PATTERNS):
            return True
    return False


def extract_thread_author(thread: dict[str, Any]) -> str | None:
    comments_obj = thread.get("comments")
    if not isinstance(comments_obj, dict):
        return None
    nodes = comments_obj.get("nodes")
    if not isinstance(nodes, list) or not nodes:
        return None
    first_node = nodes[0]
    if not isinstance(first_node, dict):
        return None
    author = first_node.get("author")
    if not isinstance(author, dict):
        return None
    login = author.get("login")
    return login if isinstance(login, str) else None


def evaluate_snapshot(
    *,
    pr: dict[str, Any],
    expected_sha: str,
    check_runs: list[dict[str, Any]],
    commit_status: dict[str, Any],
    reviews: list[dict[str, Any]],
    comments: list[dict[str, Any]],
    elapsed_seconds: float,
    stall_timeout: float,
    total_timeout: float,
    require_coderabbit: bool = True,
) -> tuple[str, str, dict[str, Any]]:
    """Return (decision, reason, details). decision is 'ready', 'action_needed', or 'pending'."""
    head_sha = str(pr.get("headRefOid") or "")
    state = str(pr.get("state") or "")
    is_draft = bool(pr.get("isDraft"))
    mergeable = str(pr.get("mergeable") or "UNKNOWN")
    merge_state = str(pr.get("mergeStateStatus") or "UNKNOWN")
    review_decision = str(pr.get("reviewDecision") or "")

    unresolved_threads = [
        {
            "id": t.get("id"),
            "path": t.get("path"),
            "line": t.get("line"),
            "isOutdated": bool(t.get("isOutdated")),
            "author": extract_thread_author(t),
        }
        for t in (pr.get("threads") or [])
        if not t.get("isResolved")
    ]

    latest_runs = latest_check_runs_by_key(check_runs)
    pending_checks: list[str] = []
    failed_checks: list[dict[str, Any]] = []
    passed_checks: list[str] = []
    cr_run: dict[str, Any] | None = None

    for (_, name), run in sorted(latest_runs.items(), key=lambda kv: (kv[0][1], str(kv[0][0]))):
        if is_coderabbit_check_run(run):
            if cr_run is None or int(run.get("id") or 0) >= int(cr_run.get("id") or 0):
                cr_run = run
        status = str(run.get("status") or "")
        conclusion = str(run.get("conclusion") or "")
        if status != "completed":
            pending_checks.append(name)
        elif conclusion in FAILING_CHECK_CONCLUSIONS:
            failed_checks.append({"name": name, "conclusion": conclusion})
        elif conclusion in PASSING_CHECK_CONCLUSIONS:
            passed_checks.append(name)
        else:
            failed_checks.append({"name": name, "conclusion": conclusion or "unknown"})

    status_total = int(commit_status.get("total_count") or 0)
    status_state = str(commit_status.get("state") or "pending").lower()
    if status_total > 0:
        if status_state in ("failure", "error"):
            failed_checks.append({"name": "commit-status", "conclusion": status_state})
        elif status_state == "pending":
            pending_checks.append("commit-status")

    cr_reviews_on_sha = [
        r
        for r in reviews
        if str(((r.get("user") or {}).get("login")) or "").lower() in CODERABBIT_LOGINS
        and sha_matches(str(r.get("commit_id") or ""), head_sha)
        and str(r.get("state") or "").upper() != "PENDING"
    ]
    cr_body_has_findings = has_actionable_coderabbit_review_body(reviews, head_sha)
    cr_in_progress = cr_run is not None and cr_run.get("status") != "completed"
    cr_completed_on_sha = (not cr_in_progress) and (
        (cr_run is not None and cr_run.get("status") == "completed" and cr_run.get("conclusion") == "success")
        or bool(cr_reviews_on_sha)
    )
    if require_coderabbit:
        cr_notice_reason, cr_notice_detail = detect_coderabbit_notice(
            cr_run,
            comments,
            cr_completed_on_sha=cr_completed_on_sha,
            cr_in_progress=cr_in_progress,
        )
    else:
        cr_notice_reason, cr_notice_detail = None, None

    reviewer_states = latest_reviewer_states(reviews)
    active_changes_requested = [
        user
        for user, rev in sorted(reviewer_states.items())
        if str(rev.get("state") or "").upper() == "CHANGES_REQUESTED"
    ]

    details: dict[str, Any] = {
        "headRefOid": head_sha,
        "expectedSha": expected_sha,
        "state": state,
        "isDraft": is_draft,
        "mergeable": mergeable,
        "mergeStateStatus": merge_state,
        "reviewDecision": review_decision,
        "transport": pr.get("transport"),
        "threadsChecked": bool(pr.get("threads_checked")),
        "unresolvedThreadCount": len(unresolved_threads),
        "unresolvedThreads": unresolved_threads,
        "passedChecks": passed_checks,
        "pendingChecks": pending_checks,
        "failedChecks": failed_checks,
        "activeChangesRequested": active_changes_requested,
        "codeRabbitCompletedOnSha": cr_completed_on_sha,
        "codeRabbitReviewBodyFindings": cr_body_has_findings,
        "elapsedSeconds": round(elapsed_seconds, 1),
    }
    if cr_notice_detail:
        details["codeRabbitNotice"] = cr_notice_detail

    if state == "MERGED":
        return "action_needed", "merged", details
    if state != "OPEN":
        return "action_needed", "closed", details
    if not sha_matches(head_sha, expected_sha):
        return "action_needed", "head_changed", details
    if is_draft:
        return "action_needed", "draft", details
    if mergeable == "CONFLICTING" or merge_state == "DIRTY":
        return "action_needed", "merge_conflict", details
    if merge_state == "BEHIND":
        return "action_needed", "behind_base", details
    if require_coderabbit and cr_notice_reason == "coderabbit_rate_limited":
        return "action_needed", "coderabbit_rate_limited", details
    if require_coderabbit and cr_notice_reason == "coderabbit_paused_or_skipped":
        return "action_needed", "coderabbit_paused_or_skipped", details
    if failed_checks:
        return "action_needed", "checks_failed", details

    non_cr_pending = [
        str(run.get("name") or "")
        for run in latest_runs.values()
        if str(run.get("status") or "") != "completed" and not is_coderabbit_check_run(run)
    ]
    if status_total > 0 and status_state == "pending":
        non_cr_pending.append("commit-status")
    non_cr_pending.sort()
    gates_pending: list[str] = []
    if mergeable == "UNKNOWN" or merge_state == "UNKNOWN":
        gates_pending.append("mergeability")
    if non_cr_pending:
        gates_pending.extend(non_cr_pending)
    if require_coderabbit and (cr_in_progress or not cr_completed_on_sha):
        gates_pending.append("CodeRabbit")
    details["pendingGates"] = gates_pending

    if not gates_pending:
        if not pr.get("threads_checked"):
            return "action_needed", "threads_unchecked_rest_fallback", details
        if unresolved_threads:
            return "action_needed", "unresolved_threads", details
        if cr_body_has_findings:
            return "action_needed", "review_body_findings", details
        if review_decision == "CHANGES_REQUESTED" or active_changes_requested:
            return "action_needed", "changes_requested", details
        if review_decision == "REVIEW_REQUIRED":
            return "action_needed", "review_required", details
        if merge_state == "BLOCKED":
            return "action_needed", "blocked", details
        if merge_state == "UNSTABLE":
            return "action_needed", "unstable", details
        if mergeable == "MERGEABLE" and merge_state in ("CLEAN", "HAS_HOOKS"):
            return "ready", "clean_and_approved", details
        return "action_needed", f"merge_state_{merge_state.lower()}", details

    if elapsed_seconds >= total_timeout:
        return "action_needed", "timeout", details
    if (
        require_coderabbit
        and not cr_completed_on_sha
        and not cr_in_progress
        and elapsed_seconds >= stall_timeout
    ):
        return "action_needed", "review_stalled", details

    return "pending", "waiting", details


def fetch_snapshot(
    client: GhClient,
    repo: str,
    number: int,
    prefer_graphql: bool,
    *,
    deadline: float | None = None,
    monotonic_fn=time.monotonic,
) -> tuple[dict[str, Any], list[dict[str, Any]], dict[str, Any], list[dict[str, Any]], list[dict[str, Any]]]:
    if hasattr(client, "set_deadline"):
        client.set_deadline(deadline)
    if deadline is not None and monotonic_fn() >= deadline:
        raise DeadlineExceededError()

    owner, name = repo.split("/", 1)
    use_graphql = prefer_graphql
    if use_graphql:
        remaining = client.graphql_remaining()
        if remaining is not None and remaining < GRAPHQL_LOW_WATERMARK:
            log(f"GraphQL quota low ({remaining} remaining); falling back to REST")
            use_graphql = False

    if deadline is not None and monotonic_fn() >= deadline:
        raise DeadlineExceededError()

    if use_graphql:
        try:
            pr = client.fetch_pr_graphql(owner, name, number)
        except DeadlineExceededError:
            raise
        except GhError as exc:
            if exc.rate_limited:
                if deadline is not None and monotonic_fn() >= deadline:
                    raise DeadlineExceededError() from exc
                log("GraphQL rate limit hit; falling back to REST")
                pr = client.fetch_pr_rest(repo, number)
            else:
                raise
    else:
        pr = client.fetch_pr_rest(repo, number)

    sha = str(pr.get("headRefOid") or "").strip()
    if not SHA_PATTERN.match(sha):
        raise GhError(f"invalid PR headRefOid from GitHub response: {sha!r}")

    if deadline is not None and monotonic_fn() >= deadline:
        raise DeadlineExceededError()
    check_runs = client.fetch_check_runs(repo, sha)
    if deadline is not None and monotonic_fn() >= deadline:
        raise DeadlineExceededError()
    commit_status = client.fetch_commit_status(repo, sha)
    if deadline is not None and monotonic_fn() >= deadline:
        raise DeadlineExceededError()
    reviews = client.fetch_reviews(repo, number)
    if deadline is not None and monotonic_fn() >= deadline:
        raise DeadlineExceededError()
    comments = client.fetch_issue_comments(repo, number)
    return pr, check_runs, commit_status, reviews, comments


def watch_pr(
    *,
    client: GhClient,
    repo: str,
    number: int,
    expected_sha: str | None,
    interval: int,
    timeout: int,
    stall_timeout: int,
    once: bool,
    require_coderabbit: bool,
    prefer_graphql: bool = True,
    sleep_fn=time.sleep,
    monotonic_fn=time.monotonic,
) -> tuple[int, dict[str, Any]]:
    start = monotonic_fn()
    deadline = start + float(timeout)
    transient_failures = 0
    pinned_sha = expected_sha
    last_status_line = ""
    last_payload: dict[str, Any] | None = None
    last_error: str | None = None

    while True:
        try:
            pr, check_runs, commit_status, reviews, comments = fetch_snapshot(
                client,
                repo,
                number,
                prefer_graphql=prefer_graphql,
                deadline=deadline,
                monotonic_fn=monotonic_fn,
            )
            transient_failures = 0
            last_error = None
        except DeadlineExceededError:
            elapsed = monotonic_fn() - start
            timeout_payload = dict(last_payload) if last_payload is not None else {"repo": repo, "pr": number}
            timeout_payload.update(
                {
                    "decision": "action_needed",
                    "reason": "timeout",
                    "elapsedSeconds": round(elapsed, 1),
                }
            )
            if last_error:
                timeout_payload["error"] = last_error
            return 1, timeout_payload
        except GhError as exc:
            elapsed = monotonic_fn() - start
            last_error = str(exc)
            if exc.transient and not once:
                transient_failures += 1
                log(f"transient gh error ({transient_failures}/{MAX_TRANSIENT_FAILURES}): {exc}")
                remaining_budget = deadline - monotonic_fn()
                if transient_failures < MAX_TRANSIENT_FAILURES and remaining_budget > float(interval):
                    sleep_fn(float(interval))
                    continue
                if remaining_budget <= float(interval):
                    timeout_payload = dict(last_payload) if last_payload is not None else {"repo": repo, "pr": number}
                    timeout_payload.update(
                        {
                            "decision": "action_needed",
                            "reason": "timeout",
                            "error": str(exc),
                            "elapsedSeconds": round(elapsed, 1),
                        }
                    )
                    return 1, timeout_payload
            return 1, {
                "decision": "action_needed",
                "reason": "api_error",
                "error": str(exc),
                "repo": repo,
                "pr": number,
                "elapsedSeconds": round(elapsed, 1),
            }

        elapsed = monotonic_fn() - start
        if monotonic_fn() >= deadline:
            timeout_payload = dict(last_payload) if last_payload is not None else {"repo": repo, "pr": number}
            timeout_payload.update(
                {
                    "decision": "action_needed",
                    "reason": "timeout",
                    "elapsedSeconds": round(elapsed, 1),
                }
            )
            return 1, timeout_payload
        if pinned_sha is None:
            pinned_sha = str(pr.get("headRefOid") or "")

        decision, reason, details = evaluate_snapshot(
            pr=pr,
            expected_sha=pinned_sha,
            check_runs=check_runs,
            commit_status=commit_status,
            reviews=reviews,
            comments=comments,
            elapsed_seconds=elapsed,
            stall_timeout=stall_timeout,
            total_timeout=timeout,
            require_coderabbit=require_coderabbit,
        )
        payload = {
            "decision": decision,
            "reason": reason,
            "repo": repo,
            "pr": number,
            **details,
        }
        last_payload = payload

        if decision == "ready":
            return 0, payload
        if decision == "action_needed" or once:
            return 1, payload

        pending_str = ", ".join(details.get("pendingGates") or []) or "none"
        status_line = (
            f"sha={details['headRefOid'][:7]} mergeState={details['mergeStateStatus']} "
            f"pending=[{pending_str}] elapsed={int(elapsed)}s"
        )
        if status_line != last_status_line:
            log(status_line)
            last_status_line = status_line

        remaining_budget = deadline - monotonic_fn()
        if remaining_budget <= 0:
            payload["decision"] = "action_needed"
            payload["reason"] = "timeout"
            payload["elapsedSeconds"] = round(monotonic_fn() - start, 1)
            return 1, payload
        sleep_fn(min(float(interval), remaining_budget))


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="pr-wait.py",
        description="Watch a GitHub PR on an exact commit SHA until clean/ready or action is needed.",
    )
    parser.add_argument("pr", help="Pull request number or GitHub PR URL")
    parser.add_argument("--repo", help="Base repository as owner/name (inferred from URL or current repo)")
    parser.add_argument("--sha", help="Expected PR head commit SHA (7-40 hex chars)")
    parser.add_argument("--interval", type=int, default=30, help="Polling interval in seconds (default 30, min 10)")
    parser.add_argument("--timeout", type=int, default=1800, help="Total wait timeout in seconds (default 1800)")
    parser.add_argument(
        "--stall-timeout",
        type=int,
        default=300,
        help="Seconds before reporting stalled hosted review if never started (default 300)",
    )
    parser.add_argument("--once", action="store_true", help="Check once and exit immediately")
    parser.add_argument(
        "--no-require-coderabbit",
        action="store_true",
        help="Do not require a CodeRabbit check run or review on the expected SHA",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    if hasattr(sys.stderr, "reconfigure"):
        try:
            sys.stderr.reconfigure(errors="replace")
        except (OSError, ValueError):
            pass

    parser = build_parser()
    args = parser.parse_args(argv)

    try:
        repo, number = parse_target(args.pr, args.repo)
        expected_sha = validate_sha(args.sha)
        if args.interval < 10:
            raise UsageError("--interval must be at least 10 seconds")
        if args.timeout < 1:
            raise UsageError("--timeout must be at least 1 second")
        if args.stall_timeout < 1:
            raise UsageError("--stall-timeout must be at least 1 second")

        gh_path = shutil.which("gh")
        if not gh_path:
            raise UsageError("GitHub CLI (`gh`) is required on PATH")
        client = GhClient(gh_path)
        if repo is None:
            repo = client.resolve_repo()
    except UsageError as exc:
        print(json.dumps({"decision": "usage_error", "error": str(exc)}, indent=2))
        return 2
    except GhError as exc:
        print(json.dumps({"decision": "action_needed", "reason": "api_error", "error": str(exc)}, indent=2))
        return 1

    code, payload = watch_pr(
        client=client,
        repo=repo,
        number=number,
        expected_sha=expected_sha,
        interval=args.interval,
        timeout=args.timeout,
        stall_timeout=args.stall_timeout,
        once=args.once,
        require_coderabbit=not args.no_require_coderabbit,
    )
    print(json.dumps(payload, indent=2))
    return code


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except KeyboardInterrupt:
        raise SystemExit(130)
