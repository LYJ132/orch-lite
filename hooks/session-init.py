#!/usr/bin/env python3
"""SessionStart hook: inject the orch-lite contracts and gate notice.

The skill must travel as a unit, so every path here derives from this file's
own location (`__file__`) — zero hardcoded absolute paths. On session start:

1. Consume the stdin event JSON (best-effort; its content is not needed).
2. Extract the "## 5 Invariants (memorize)", "## Request Routing" and
   "## Dispatch Package (MUST template)" sections verbatim from SKILL.md
   (single source of truth; the hook holds no second copy of the contracts)
   and inject each as its own labeled part.
3. Render the GATE_NOTICE from the gate contract constants single-sourced in
   dispatch-validate.py (importlib — the filename carries a hyphen).
4. Probe `orch-lite doctor` (Health). A non-zero doctor exit with
   argparse-style "invalid choice"/"unrecognized" output means the
   subcommand is absent and the section is skipped silently; an empty
   output is likewise skipped.
5. Run `orch-lite worktree gc` and inject its single `gc: ...` summary line,
   so worktree cleanup is a session event rather than a step the main agent
   has to remember. This is the only part of SessionStart that touches the
   repository, and it only ever reaps checkouts git already proves integrated
   or abandoned; a dirty checkout, an unregistered directory and anything the
   integration record cannot vouch for is left alone and reported. Outside a
   repository nothing happens; set
   `ORCH_LITE_GC=0` to keep the hook read-only.

Fail-soft rendering: a CLI-derived section whose CLI call fails (non-zero
exit or traceback-shaped output — e.g. the session cwd is unwritable)
collapses to ONE human line, '--- <Section> (skipped: <reason>) ---'. The
words "Traceback", 'File "' and "PermissionError" never survive into the
payload, so an unwritable cwd can no longer poison the session context with
a raw traceback.

Graceful degradation: any error → best-effort output; the hook always exits 0
and prints exactly one {"additionalContext": ...} JSON — it never crashes the
session. (That shape is ZCode-valid: stdout JSON is parsed against a schema
that accepts a top-level additionalContext string.)

Requires Python >= 3.9 (guarded below: older interpreters get a one-line
stderr message and fail-open exit 0, never a traceback).
"""
# Python >= 3.9 guard, first thing after the docstring: an interpreter too
# old to run the hook must print one human line and fail-open (exit 0), not
# traceback. `%`-formatting only — this file must also PARSE on pre-3.6
# interpreters (no f-strings before the guard).
import sys

if sys.version_info < (3, 9):
    sys.stderr.write(
        "[orch-lite] session-init requires Python >= 3.9 "
        "(found %d.%d); failing open (session continues without injected "
        "context). Upgrade Python or run via `uv run --python 3.12 "
        "<script>`.\n" % sys.version_info[:2]
    )
    sys.exit(0)

import importlib.util
import json
import os
import re
import subprocess
from pathlib import Path
from typing import List, Tuple

# Skill root: this hook lives in <skill>/hooks/, so the parent's parent is the
# skill root. Everything (CLI, SKILL.md) is resolved from here — the skill
# works no matter where it is installed.
SKILL_DIR = Path(__file__).resolve().parent.parent
CLI = SKILL_DIR / "scripts" / "orch-lite"
# Plugin layout keeps SKILL.md at skills/orch-lite/SKILL.md; the legacy flat
# skill layout had it at the root. Prefer the plugin layout, fall back to flat.
_SKILL_MD_CANDIDATES = (
    SKILL_DIR / "skills" / "orch-lite" / "SKILL.md",
    SKILL_DIR / "SKILL.md",
)
SKILL_MD = next(
    (p for p in _SKILL_MD_CANDIDATES if p.is_file()), _SKILL_MD_CANDIDATES[0]
)

# Sections injected verbatim from SKILL.md: (heading prefix, label). Each runs
# from its heading to the next '---' or '## ' heading. SKILL.md is the single
# source of truth — the hook holds no second copy. Tuple order is injection
# order: the iron rules come first so they are read before the routing and
# dispatch sections. The Health section (doctor probe) renders last.
CONTRACT_SECTIONS = (
    ("## 5 Invariants (memorize)", "5 Invariants (memorize)"),
    ("## Request Routing (main agent's first decision)", "Request Routing"),
    ("## Dispatch Package (MUST template)", "Dispatch Package (MUST template)"),
)
MISSING_CONTRACT = "(contract section missing in SKILL.md)"

# argparse marks a not-yet-existing subcommand with these strings.
DOCTOR_ABSENT_MARKERS = ("invalid choice", "unrecognized")

# Worktree gc pass (session-start janitor). Short deadline: the session must not
# wait on disk housekeeping, and the CLI itself never blocks longer than its git
# calls take.
GC_TIMEOUT = 8
# Escape hatch: ORCH_LITE_GC=0 (also `false`/`off`/`no`) makes the hook purely
# observational again. The gc pass is the one part of SessionStart that changes
# the repository, so the test suite runs the hook against real checkouts with it
# off, and a user who wants a read-only session can set it too.
GC_OFF_VALUES = ("0", "false", "off", "no")

# Traceback machinery words that must never reach the payload (an unwritable
# cwd once injected a raw PermissionError traceback via the CLI's stderr).
TRACEBACK_MARKERS = ("Traceback", 'File "', "PermissionError")
# Final line of a raw Python traceback for an OS error, e.g.
# "PermissionError: [Errno 13] Permission denied: '/home/x/orch-lite'" --
# reduced to path + reason, the exception machinery itself is dropped.
_ERRNO_EXC_RE = re.compile(
    r"^[A-Za-z_][\w.]*(?:Error|Exception): \[Errno \d+\] (.+): '(.+)'$"
)


# Fixed visibility line: the dispatch gate must be seen from session start.
# Single-sourced: rendered from the gate contract constants that live in
# dispatch-validate.py (the enforcer) — importlib, because the filename
# carries a hyphen. Any load failure degrades to a generic notice that names
# no field (never re-introduce a drifted field list here).
def _load_gate_module():
    gate_path = Path(__file__).resolve().parent / "dispatch-validate.py"
    spec = importlib.util.spec_from_file_location(
        "orch_lite_dispatch_validate", gate_path
    )
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


try:
    _GATE = _load_gate_module()
    GATE_NOTICE = (
        "Dispatch gate: every Agent dispatch is hook-validated — its package "
        "must carry the required fields ("
        + ", ".join(_GATE.REQUIRED_FIELDS)
        + ") and its first instruction must tell the child to read "
        + _GATE.HANDBOOK_PATH
        + "; a write task adds its worktree ("
        + _GATE.WORKTREE_PREFIX + "<feature_id>, the directory must exist), "
        "a read-only task carries no worktree. "
        "Dispatches missing any of this are blocked before they run."
    )
except Exception:
    GATE_NOTICE = (
        "Dispatch gate: every Agent dispatch is hook-validated (the gate "
        "contract could not be loaded; see the Dispatch Package template in "
        "the orch-lite SKILL.md)."
    )


def _has_traceback_markers(text: str) -> bool:
    return any(marker in text for marker in TRACEBACK_MARKERS)


def _failure_detail(out: str, code: int) -> str:
    """One human clause from a failed CLI run; traceback text never survives.

    A raw traceback (older CLI, or a crash on stderr) is reduced to its final
    exception line's path + reason; a human one-liner (e.g. python's "can't
    open file ...") passes through as-is; anything traceback-shaped or empty
    becomes a generic clause.
    """
    for line in reversed((out or "").splitlines()):
        m = _ERRNO_EXC_RE.match(line.strip())
        if m:
            return "cannot create %s: %s" % (m.group(2), m.group(1))
    for line in reversed((out or "").splitlines()):
        line = line.strip()
        if line and not _has_traceback_markers(line):
            return line[:160]
    return "CLI failed (exit %d)" % code


def _render_cli(label: str, args: List[str], default_body: str,
                code: int, out: str) -> str:
    """Render one CLI-derived section with fail-soft fallback.

    Success → '--- <label> (orch-lite <args>) ---' plus the CLI output.
    Failure (non-zero exit or traceback-shaped text) → the single human line
    '--- <label> (skipped: <reason>) ---'.
    """
    out = (out or "").strip()
    if code == 0 and not _has_traceback_markers(out):
        return "--- %s (orch-lite %s) ---\n%s" % (
            label, " ".join(args), out or default_body
        )
    return "--- %s (skipped: %s) ---" % (label, _failure_detail(out, code))


def read_stdin_event() -> dict:
    """Consume the SessionStart event JSON; anything unreadable → {}."""
    try:
        raw = sys.stdin.read()
        data = json.loads(raw) if raw.strip() else {}
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def run_cli(args: List[str], timeout: int = 15) -> Tuple[int, str]:
    """Run the skill CLI via the current Python interpreter (no exec bit
    required), returning (returncode, output). Never raises."""
    try:
        # Run via sys.executable so the CLI never needs the executable bit.
        proc = subprocess.run(
            [sys.executable, str(CLI), *args],
            capture_output=True, text=True, timeout=timeout,
        )
        out = (proc.stdout or "").strip() or (proc.stderr or "").strip()
        return proc.returncode, out
    except Exception as exc:
        return 1, f"(hook error: {exc})"


def health_section() -> str:
    """`orch-lite doctor` output as the Health section, or '' when there is
    nothing to report.

    Absence (argparse usage/error text on a non-zero exit) or empty output is
    skipped silently — doctor may be absent on an older install. A hard
    failure renders the human '--- Health (skipped: ...) ---' fallback line.
    """
    code, out = run_cli(["doctor"])
    out = (out or "").strip()
    if not out:
        return ""
    if code != 0 and any(marker in out for marker in DOCTOR_ABSENT_MARKERS):
        return ""
    return _render_cli("Health", ["doctor"], "", code, out)


def gc_disabled() -> bool:
    """True when the operator switched the session-start gc pass off
    (`ORCH_LITE_GC=0`): the hook then stays purely observational."""
    try:
        return os.environ.get("ORCH_LITE_GC", "").strip().lower() in GC_OFF_VALUES
    except Exception:
        return False


def gc_section() -> str:
    """The worktree cleanup pass — exactly ONE line of session context.

    This is where the manual T2 step used to live: instead of asking the model
    to remember `worktree remove`, the hook runs `orch-lite worktree gc` (which
    reaps integrated and abandoned checkouts, never a dirty one, never a branch)
    and injects the single `gc: ...` summary line the command ends with.

    Fail-soft by construction: a shorter timeout than the doctor probe, a
    subcommand that may not exist on an older install, and any exception at all
    degrade to at most one human line. SessionStart must not break because a
    janitor ran.
    """
    if gc_disabled():
        return ""
    try:
        code, out = run_cli(["worktree", "gc"], timeout=GC_TIMEOUT)
    except Exception as exc:  # run_cli is already exception-proof
        return "gc: skipped (hook error: %s)" % exc
    text = (out or "").strip()
    if not text:
        return ""
    if "(gc: not a repo)" in text:
        return ""  # a session that is not in a repository has nothing to reap
    if code != 0 and any(marker in text for marker in DOCTOR_ABSENT_MARKERS):
        return ""  # an install without the gc subcommand stays silent
    for line in reversed(text.splitlines()):
        if line.startswith("gc: "):
            return line  # the CLI's own one-line summary, verbatim
    if code != 0:
        return "gc: skipped (%s)" % _failure_detail(text, code)
    return ""


def extract_contract(heading_prefix: str, lines: List[str]) -> str:
    """Extract one section (heading → next '---' / '## ') from `lines` verbatim.

    Falls back to a one-line warning if missing — never crashes.
    """
    start = None
    for i, line in enumerate(lines):
        if line.strip().startswith(heading_prefix):
            start = i
            break
    if start is None:
        return MISSING_CONTRACT

    section = [lines[start]]
    for line in lines[start + 1:]:
        stripped = line.strip()
        if stripped == "---" or stripped.startswith("## "):
            break
        section.append(line)
    contract = "\n".join(section).strip()
    return contract or MISSING_CONTRACT


def contract_sections() -> List[Tuple[str, str]]:
    """(label, verbatim section text) pairs for every CONTRACT_SECTIONS entry."""
    try:
        lines = SKILL_MD.read_text(encoding="utf-8").splitlines()
    except Exception:
        lines = []
    return [
        (label, extract_contract(prefix, lines))
        for prefix, label in CONTRACT_SECTIONS
    ]


def build_context() -> str:
    """Assemble the single additionalContext payload (compact).

    Attention-critical content first: the SKILL.md contract sections (iron
    rules, routing, dispatch) open the payload, the gate notice follows, the
    doctor Health probe comes next, and the one-line worktree gc summary closes
    it — the observations last, because they are read-only context, not rules.
    """
    parts = ["[orch-lite]"]
    for label, section in contract_sections():
        parts.append(f"--- {label} (from SKILL.md) ---\n{section}")
    parts.append("--- Dispatch gate (hook-enforced) ---\n" + GATE_NOTICE)
    health = health_section()
    if health:
        parts.append(health)
    gc_line = gc_section()
    if gc_line:
        parts.append(gc_line)
    return "\n\n".join(parts)


def main() -> int:
    event = read_stdin_event()  # consume the event payload; content not needed
    try:
        context = build_context()
        if event.get("hook_event_name") == "SessionStart":
            payload = {
                "hookSpecificOutput": {
                    "hookEventName": "SessionStart",
                    "additionalContext": context,
                }
            }
        else:
            payload = {"additionalContext": context}
        print(json.dumps(payload))
    except Exception:
        # Last-resort degradation: never crash the session.
        try:
            print(json.dumps({
                "additionalContext":
                    "[orch-lite] session-init degraded (internal error)."
            }))
        except Exception:
            pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
