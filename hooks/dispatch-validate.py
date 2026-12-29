#!/usr/bin/env python3
"""PreToolUse hook: validate the dispatch's isolation and safety facts.

The gate does NOT enforce the dispatch package format (fenced JSON, required
fields). It checks the facts a dispatch must get right:

- `feature_id`: must be identifiable — preferably from the JSON dispatch
  package when one parses, otherwise from an explicit field (`feature_id: <id>`
  or `feature_id=<id>`) in the dispatch text — and must match the slug rule
  (`^[a-z0-9][a-z0-9._-]*$`), because it names the `feature/<feature_id>`
  branch and the `.worktrees/<feature_id>` worktree.
- optional `worktree`: when present (a write task), it must equal
  `.worktrees/<feature_id>`, the directory must exist, and the branch checked
  out there must be `feature/<feature_id>`. Absent → read-only task, no
  worktree checks.
- handbook pointer: the dispatch content must mention
  `skills/orch-lite-executor/SKILL.md` (presence only, not necessarily first).

The Agent tool's `description` is NOT validated: it describes the task, it is
not an internal task identifier, so it is not required to equal `feature_id`.

This module is ALSO the single source of the gate contract: hooks/session-init.py
imports these constants (importlib — the filename carries a hyphen) and renders
the SessionStart GATE_NOTICE from them. Keep every fact the notice states in a
constant here; do not restate rules in strings elsewhere.

ZCode hook contract (exit-code style — the safe one): stdout is parsed as
STRICT JSON, so this hook prints NOTHING on stdout. Passing = exit 0 with
empty output; denying = exit 2 (ZCode's deny for PreToolUse) with a one-line
human reason on STDERR. Malformed stdin or any internal error → fail-open:
exit 0 with a one-line diagnostic on stderr — the hook never blocks a call
by accident. Requires Python >= 3.9 (guarded below: older interpreters get
a one-line stderr message and fail-open exit 0, never a traceback).
"""

import sys

if sys.version_info < (3, 9):
    # One-line human message, then fail-open: a hook that cannot run must
    # never block the session. `%`-formatting: this line must also parse on
    # pre-3.6 interpreters (no f-strings before the guard).
    sys.stderr.write(
        "[orch-lite] dispatch-validate requires Python >= 3.9 "
        "(found %d.%d); failing open (call allowed). Upgrade Python or run "
        "via `uv run --python 3.12 <script>`.\n" % sys.version_info[:2]
    )
    sys.exit(0)

import json
import re
import subprocess
from pathlib import Path
from typing import Optional

# ---- Gate contract constants (single source; session-init renders from these) ----

# Handbook path: the dispatch content must point the child at its handbook.
HANDBOOK_PATH = "skills/orch-lite-executor/SKILL.md"

# Slug rule: feature_id names the feature/<fid> branch and the
# .worktrees/<fid> worktree, so it must be a safe name for both.
FEATURE_ID_RE = re.compile(r"^[a-z0-9][a-z0-9._-]*$")

# Worktree convention: an optional package field naming a pre-created worktree.
WORKTREE_PREFIX = ".worktrees/"

# Feature branch convention: the worktree's checked-out branch must match.
BRANCH_PREFIX = "feature/"

# Explicit key/value field forms accepted when the JSON package does not parse.
# Only an explicit key (`feature_id: ...`, `feature_id=...`, with optional
# quotes) counts — incidental paths/IDs in prose are never dispatch config.
_FIELD_VALUE = r"""([^\s"'`,;)\]}]+)"""
_FEATURE_ID_KV_RE = re.compile(
    r"""(?<![A-Za-z0-9_])["']?feature_id["']?\s*[:=]\s*["']?""" + _FIELD_VALUE,
    re.IGNORECASE,
)
_WORKTREE_KV_RE = re.compile(
    r"""(?<![A-Za-z0-9_])["']?worktree["']?\s*[:=]\s*["']?""" + _FIELD_VALUE,
    re.IGNORECASE,
)

MISSING_FEATURE_ID_REASON = (
    "Dispatch rejected: could not identify feature_id in the dispatch content. "
    "Provide it explicitly (in the JSON dispatch package or as "
    "'feature_id: <id>') — feature_id names the feature/<feature_id> branch "
    "and the .worktrees/<feature_id> worktree"
)

MISSING_HANDBOOK_REASON = (
    "Dispatch rejected: the dispatch content never points the child at its "
    "handbook. Include " + HANDBOOK_PATH + " in the prompt — see the Dispatch "
    "Package template in the orch-lite SKILL.md"
)


def _slug_reason(feature_id) -> str:
    return (
        "Dispatch rejected: feature_id %r must match "
        "^[a-z0-9][a-z0-9._-]*$ (it names the feature/<feature_id> branch "
        "and the .worktrees/<feature_id> worktree)" % (feature_id,)
    )


def _worktree_shape_reason(value) -> str:
    return (
        "Dispatch rejected: the package's worktree field must be "
        + WORKTREE_PREFIX
        + "<feature_id> (the isolation worktree created for this feature) "
        "— got %r" % (value,)
    )


def _worktree_missing_reason(value) -> str:
    return (
        "Dispatch rejected: worktree %r does not exist in the project root — "
        "create it first (`worktree create --feature-id <fid>`); a write task "
        "must have its isolation workspace before it is dispatched" % (value,)
    )


def _worktree_branch_reason(value, actual: Optional[str], expected: str) -> str:
    found = actual if actual else "(none — not a git checkout or detached HEAD)"
    return (
        "Dispatch rejected: worktree %r is checked out on branch %r, expected "
        "%r — the isolation worktree must be on its feature branch"
        % (value, found, expected)
    )


def _project_root(cwd: Optional[str]) -> Path:
    """The repository root the worktree path is resolved against.

    The worktree lives at the repository's MAIN working tree, not at the
    current directory: a session started in a repository subdirectory must
    still find `<repo>/.worktrees/<fid>/`. The root is resolved with
    `git rev-parse --show-toplevel`; when the cwd is not inside a repository
    (or git is unavailable), the cwd itself is used.
    """
    base = Path(cwd) if cwd is not None else Path.cwd()
    try:
        proc = subprocess.run(
            ["git", "rev-parse", "--show-toplevel"],
            cwd=str(base),
            capture_output=True,
            text=True,
            timeout=10,
        )
    except (OSError, subprocess.SubprocessError):
        return base
    if proc.returncode == 0 and proc.stdout.strip():
        root = Path(proc.stdout.strip())
        if root.is_dir():
            return root
    return base


def _checked_out_branch(worktree_path: Path) -> Optional[str]:
    """Actual checked-out branch of `worktree_path`, or None when unknown."""
    try:
        proc = subprocess.run(
            ["git", "-C", str(worktree_path), "branch", "--show-current"],
            capture_output=True,
            text=True,
            timeout=10,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if proc.returncode != 0:
        return None
    return proc.stdout.strip() or None


def _find_json_package(text: str) -> Optional[dict]:
    """Return the JSON dispatch object carrying `feature_id`, if one parses.

    Fenced code blocks are tried first (preferring the existing JSON package),
    then any embedded JSON object. A malformed block simply yields None so the
    explicit key/value fallback can take over.
    """
    text = text or ""
    parts = text.split("```")
    for chunk in parts[1::2]:
        bodies = [chunk]
        if "\n" in chunk:
            first_line, rest = chunk.split("\n", 1)
            if first_line.strip().lower() in ("json", ""):
                bodies.insert(0, rest)
        for body in bodies:
            try:
                obj = json.loads(body.strip())
            except Exception:
                continue
            if isinstance(obj, dict) and "feature_id" in obj:
                return obj

    decoder = json.JSONDecoder()
    idx = 0
    while True:
        idx = text.find("{", idx)
        if idx == -1:
            break
        try:
            obj, _end = decoder.raw_decode(text, idx)
        except Exception:
            idx += 1
            continue
        if isinstance(obj, dict) and "feature_id" in obj:
            return obj
        idx += 1
    return None


def _extract_kv_fields(text: str) -> dict:
    """Explicit key/value fields from plain dispatch text (fallback only)."""
    fields = {}
    m = _FEATURE_ID_KV_RE.search(text or "")
    if m:
        fields["feature_id"] = m.group(1)
    m = _WORKTREE_KV_RE.search(text or "")
    if m:
        fields["worktree"] = m.group(1)
    return fields


def evaluate(prompt, cwd=None):
    """Validate the dispatch's isolation/safety facts found in `prompt`.

    Returns (allowed, reason): (True, "") when the call may proceed,
    (False, reason) with a human-readable deny reason otherwise.
    `cwd` is the project root the optional worktree path is resolved against.
    """
    text = prompt if isinstance(prompt, str) else ""

    package = _find_json_package(text)
    if package is not None and "feature_id" in package:
        feature_id = package.get("feature_id")
        worktree = package.get("worktree")
    else:
        fields = _extract_kv_fields(text)
        feature_id = fields.get("feature_id")
        worktree = fields.get("worktree")

    if feature_id is None or (
        isinstance(feature_id, str) and not feature_id.strip()
    ):
        return False, MISSING_FEATURE_ID_REASON
    if not isinstance(feature_id, str) or not FEATURE_ID_RE.match(feature_id):
        return False, _slug_reason(feature_id)

    # Handbook pointer: the dispatch content must mention the path (presence
    # only — it need not be the first instruction or a line of its own).
    if HANDBOOK_PATH not in text:
        return False, MISSING_HANDBOOK_REASON

    # Optional worktree checks: shape, directory existence, and the actual
    # checked-out branch. A write task carries the worktree field; a read-only
    # task carries none and needs no isolation workspace.
    if worktree is not None:
        expected = WORKTREE_PREFIX + feature_id
        if worktree != expected:
            return False, _worktree_shape_reason(worktree)
        base = _project_root(cwd)
        worktree_path = base / worktree
        if not worktree_path.is_dir():
            return False, _worktree_missing_reason(worktree)
        expected_branch = BRANCH_PREFIX + feature_id
        actual_branch = _checked_out_branch(worktree_path)
        if actual_branch != expected_branch:
            return False, _worktree_branch_reason(
                worktree, actual_branch, expected_branch
            )

    return True, ""


def main():
    try:
        raw = sys.stdin.read()
        event = json.loads(raw) if raw.strip() else {}
        if not isinstance(event, dict):
            return 0

        tool_name = event.get("tool_name") or ""
        if tool_name and tool_name not in ("Agent", "Task", "spawn_agent"):
            return 0  # the matcher scopes this hook; belt-and-braces only

        tool_input = event.get("tool_input") or {}
        if not isinstance(tool_input, dict):
            return 0

        # The dispatch package lives in the prompt text. The tool description
        # is free-form (it describes the task); it is not checked against the
        # package's feature_id.
        prompt = tool_input.get("prompt")
        if not isinstance(prompt, str) or not prompt:
            prompt = tool_input.get("description") or ""
        if not isinstance(prompt, str):
            prompt = str(prompt)

        allowed, reason = evaluate(prompt)
        if allowed:
            return 0  # pass: empty stdout, exit 0 (ZCode exit-code contract)
        # deny: reason on STDERR, exit 2 (ZCode's deny for PreToolUse).
        sys.stderr.write(reason.rstrip() + "\n")
        return 2
    except Exception as exc:
        # Malformed stdin / internal error → fail-open, with a diagnostic.
        sys.stderr.write(
            "[orch-lite] dispatch-validate internal error, failing open "
            "(call allowed): %r\n" % (exc,)
        )
        return 0


if __name__ == "__main__":
    sys.exit(main())
