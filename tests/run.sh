#!/usr/bin/env bash
# tests/run.sh — executable counterpart of the manual matrix in tests/hooks.md.
#
# Self-contained: no network, no writes outside mktemp -d sandboxes. From 1.4.0
# session-init also runs the worktree gc pass, which DOES reap checkouts — so the
# harness switches it off globally (below) and only the GC/SI.9 cases re-enable
# it inside a sandbox. doctor stays a pure read everywhere.
#
# Git discovery is ceiling-restricted so the sandboxes are HERMETIC: a repo at
# an ancestor of $TMPDIR (e.g. a stray /tmp/.git left by an init run whose cwd
# was reset) must never be discovered inside a temp project — that exact leak
# is what broke 3.1 ("git not bootstrapped": init saw /tmp's repo and skipped
# bootstrapping). The ceiling dir itself is excluded from the upward walk.
export GIT_CEILING_DIRECTORIES="${TMPDIR:-/tmp}"
# Global kill switch for the session-start janitor (see hooks/session-init.py
# gc_disabled). A case that wants the real pass sets ORCH_LITE_GC=1 itself.
export ORCH_LITE_GC=0
#
# dispatch-validate is asserted against ZCode's real hook contract (v4):
# pass = exit 0 with EMPTY stdout; deny = exit 2 with the reason on STDERR;
# internal error = fail-open exit 0 with a stderr diagnostic. No JSON ever.
#
# Usage: bash tests/run.sh   (exit 0 + per-case PASS/FAIL summary + ALL PASS)
set -u

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$SKILL_DIR" || exit 1

# SKILL.md lives at skills/orch-lite/SKILL.md (plugin layout, Phase 1); the
# hooks resolve it via _SKILL_MD_CANDIDATES. Temp-copy builders keep the
# deployed flat shape (SKILL.md at the copy root).
SKILL_MD="skills/orch-lite/SKILL.md"

TMP_DIRS=()
cleanup() { [ ${#TMP_DIRS[@]} -gt 0 ] && rm -rf "${TMP_DIRS[@]}"; }
trap cleanup EXIT

CASE_COUNT=0
PASS_COUNT=0
SUMMARY=()

# run_case <name> <fn...> — the fn prints details on failure; rc!=0 marks FAIL.
run_case() {
  local name="$1"; shift
  local out rc=0
  CASE_COUNT=$((CASE_COUNT + 1))
  out="$("$@" 2>&1)" || rc=$?
  if [ "$rc" -eq 0 ]; then
    PASS_COUNT=$((PASS_COUNT + 1))
    SUMMARY+=("PASS  $name")
  else
    SUMMARY+=("FAIL  $name")
    [ -n "$out" ] && while IFS= read -r line; do SUMMARY+=("        | $line"); done <<< "$out"
  fi
}

fresh_copy() {
  # Clone the pieces the hooks need into a throwaway skill dir; echo its path.
  local d
  d="$(mktemp -d)" || return 1
  TMP_DIRS+=("$d")
  mkdir -p "$d/skill" || return 1
  cp -r "$SKILL_DIR/hooks" "$SKILL_DIR/scripts" "$SKILL_DIR/$SKILL_MD" "$d/skill/" || return 1
  printf '%s\n' "$d/skill"
}

# --- assertion helpers (exit non-zero with a message on mismatch) ---

# dispatch-validate run harness: DV_RC / DV_STDOUT / DV_STDERR globals.
DV_ERR_FILE="$(mktemp)"
TMP_DIRS+=("$DV_ERR_FILE")
DV_RC=0
DV_STDOUT=""
DV_STDERR=""

dv_run() {  # $1=event json — run the PreToolUse hook, capture all three channels
  DV_STDOUT="$(printf '%s' "$1" | python3 hooks/dispatch-validate.py 2>"$DV_ERR_FILE")"
  DV_RC=$?
  DV_STDERR="$(cat "$DV_ERR_FILE")"
}

expect_pass() {  # ZCode pass shape: exit 0, empty stdout (reason channel unused)
  if [ "$DV_RC" -ne 0 ]; then
    printf 'expected exit 0 (pass), got %s (stderr: %s)\n' "$DV_RC" "$DV_STDERR"
    return 1
  fi
  if [ -n "$DV_STDOUT" ]; then
    printf 'expected EMPTY stdout on pass, got %s\n' "$DV_STDOUT"
    return 1
  fi
}

expect_deny() {  # $1=required stderr substring — ZCode deny shape: exit 2, empty stdout, reason on stderr
  local reason="$1"
  if [ "$DV_RC" -ne 2 ]; then
    printf 'expected exit 2 (deny), got %s (stderr: %s)\n' "$DV_RC" "$DV_STDERR"
    return 1
  fi
  if [ -n "$DV_STDOUT" ]; then
    printf 'deny must print nothing on stdout, got %s\n' "$DV_STDOUT"
    return 1
  fi
  case "$DV_STDERR" in
    *"$reason"*) : ;;
    *) printf 'stderr lacks %s: got %s\n' "$reason" "$DV_STDERR"; return 1 ;;
  esac
}

# Build an Agent-shaped PreToolUse event; args: tool_name, prompt, rib(true|false|absent),
# description (defaults to $PKG_FID so the description==feature_id binding passes).
agent_event() {
  python3 - "$1" "$2" "$3" "${4:-$PKG_FID}" <<'PY'
import json, sys
tool_name, prompt, rib, desc = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
ti = {"description": desc, "prompt": prompt, "subagent_type": "impl"}
if rib == "true":
    ti["run_in_background"] = True
elif rib == "false":
    ti["run_in_background"] = False
print(json.dumps({"tool_name": tool_name, "tool_input": ti}))
PY
}

# Standard dispatch package (the main agent's convention; the hook only
# extracts feature_id/worktree from it and does not enforce its format).
PKG_OK='{"feature_id": "probe-1", "objective": "o", "acceptance_criteria": ["a"]}'
PKG_FID="probe-1"

# Handbook pointer every dispatch content must carry (presence only).
HANDBOOK_LINE='MANDATORY FIRST ACTION: read skills/orch-lite-executor/SKILL.md (your handbook).'

fenced_prompt() {  # $1=fenced payload content; appends the handbook-first line
  printf 'context line\n\n```json\n%s\n```\n\n%s\n' "$1" "$HANDBOOK_LINE"
}

fenced_prompt_nohb() {  # same, WITHOUT the handbook-first line (gate-negative)
  printf 'context line\n\n```json\n%s\n```\n' "$1"
}

# Run dispatch-validate from a different cwd (the gate resolves the optional
# worktree path from the process cwd = project root, as in a live session).
dv_run_in() {  # $1=cwd, $2=event json
  DV_STDOUT="$( ( cd "$1" && printf '%s' "$2" | python3 "$SKILL_DIR/hooks/dispatch-validate.py" 2>"$DV_ERR_FILE" ) )"
  DV_RC=$?
  DV_STDERR="$(cat "$DV_ERR_FILE")"
}

# --- frontmatter ---

case_fm_parse() {
  python3 - "$SKILL_MD" <<'PY'
import sys, yaml
src = open(sys.argv[1]).read()
parts = src.split("---", 2)
if len(parts) < 3:
    raise SystemExit("no '---' frontmatter block")
d = yaml.safe_load(parts[1])
if not isinstance(d, dict):
    raise SystemExit(f"frontmatter is {type(d).__name__}, not a mapping")
for key in ("name", "description"):
    assert key in d, f"missing key {key!r}"
PY
}

# --- hooks.json manifest (Codex strict schema) ---

case_hooks_manifest() {
  # Codex Desktop validates hooks.json STRICTLY against {description, hooks}:
  # the 1.2.0 _sections/_comment metadata keys made it reject the whole file
  # ("unknown field _sections"). Pin: the manifest parses and carries NO
  # top-level keys beyond the two accepted ones (platform sectioning lives in
  # tests/hooks.md, not in the manifest).
  python3 - hooks/hooks.json <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
extra = set(d) - {"description", "hooks"}
assert not extra, f"extra top-level keys (Codex strict schema): {sorted(extra)}"
assert d.get("hooks"), "manifest has no hooks object"
assert "SubagentStart" not in d["hooks"], "SubagentStart was deleted in 1.3.0 and must not return"
for event in ("SessionStart", "PreToolUse"):
    assert event in d["hooks"], f"event group missing from manifest: {event}"
PY
}

# --- Hook 1: dispatch-validate (isolation/safety facts only) ---

case_1_1() {
  # Standard JSON package with complete info (read-only: no worktree) -> pass
  dv_run "$(agent_event Agent "$(fenced_prompt "$PKG_OK")" true)"
  expect_pass
}

case_1_2() {
  # Non-JSON text but recognizable valid feature_id + handbook path -> pass
  local prompt='probe-1. You are a dispatched child executor.
feature_id: probe-1
First action: read skills/orch-lite-executor/SKILL.md (your handbook).'
  dv_run "$(agent_event Agent "$prompt" true)"
  expect_pass
}

case_1_3() {
  # Malformed JSON but recognizable necessary info -> pass
  local prompt='context

```json
{"feature_id": "probe-1", "objective": "o",, broken}
```

Read skills/orch-lite-executor/SKILL.md (your handbook).'
  dv_run "$(agent_event Agent "$prompt" true)"
  expect_pass
}

case_1_4() {
  # Missing feature_id -> block
  local pkg='{"objective": "o", "acceptance_criteria": ["a"]}'
  dv_run "$(agent_event Agent "$(fenced_prompt "$pkg")" true)"
  expect_deny "could not identify feature_id"
}

case_1_5() {
  # Invalid feature_id slug -> block
  local pkg="{\"feature_id\": \"Bad_Branch!\", \"objective\": \"o\", \"acceptance_criteria\": [\"a\"]}"
  dv_run "$(agent_event Agent "$(fenced_prompt "$pkg")" true)"
  expect_deny "must match"
}

case_1_6() {
  # Missing handbook path -> block
  dv_run "$(agent_event Agent "$(fenced_prompt_nohb "$PKG_OK")" true)"
  expect_deny "handbook"
  case "$DV_STDERR" in *skills/orch-lite-executor/SKILL.md*) : ;; *) printf 'deny must name the handbook path\n'; return 1 ;; esac
}

case_1_7() {
  # Handbook path present but NOT the first instruction -> pass (presence only)
  local prompt='probe-1. You are a dispatched child executor.

```json
'"$PKG_OK"'
```

Read skills/orch-lite-executor/SKILL.md (your handbook).'
  dv_run "$(agent_event Agent "$prompt" true)"
  expect_pass
}

case_1_8() {
  # Read-only task with no worktree -> pass
  local prompt='probe-1. You are a dispatched child executor.
feature_id=probe-1
Read skills/orch-lite-executor/SKILL.md'
  dv_run "$(agent_event Agent "$prompt" true)"
  expect_pass
}

case_1_9() {
  # Worktree path mismatch -> block
  local pkg="{\"feature_id\": \"probe-1\", \"objective\": \"o\", \"acceptance_criteria\": [\"a\"], \"worktree\": \".worktrees/some-other-fid\"}"
  dv_run "$(agent_event Agent "$(fenced_prompt "$pkg")" true)"
  expect_deny "worktree field must be"
}

case_1_10() {
  # Worktree shape right but directory missing -> block
  local d pkg
  d="$(mktemp -d)" || return 1
  TMP_DIRS+=("$d")
  pkg="{\"feature_id\": \"probe-1\", \"objective\": \"o\", \"acceptance_criteria\": [\"a\"], \"worktree\": \".worktrees/probe-1\"}"
  dv_run_in "$d" "$(agent_event Agent "$(fenced_prompt "$pkg")" true)"
  expect_deny "does not exist"
}

case_1_11() {
  # Worktree directory exists but branch mismatches -> block
  local d pkg
  d="$(wt_repo)" || return 1
  mkdir -p "$d/.worktrees" || return 1
  git -C "$d" worktree add -q -b feature/other "$d/.worktrees/probe-1" || return 1
  pkg="{\"feature_id\": \"probe-1\", \"objective\": \"o\", \"acceptance_criteria\": [\"a\"], \"worktree\": \".worktrees/probe-1\"}"
  dv_run_in "$d" "$(agent_event Agent "$(fenced_prompt "$pkg")" true)"
  expect_deny "checked out on branch"
}

case_1_12() {
  # Worktree directory exists and branch matches -> pass
  local d pkg
  d="$(wt_repo)" || return 1
  wt_cli "$d" worktree create --feature-id probe-1 >/dev/null || return 1
  pkg="{\"feature_id\": \"probe-1\", \"objective\": \"o\", \"acceptance_criteria\": [\"a\"], \"worktree\": \".worktrees/probe-1\"}"
  dv_run_in "$d" "$(agent_event Agent "$(fenced_prompt "$pkg")" true)"
  expect_pass
}

case_1_13() {
  # Invoked from a repo subdirectory: worktree at repo root + matching branch -> pass
  local d pkg
  d="$(wt_repo)" || return 1
  wt_cli "$d" worktree create --feature-id probe-1 >/dev/null || return 1
  mkdir -p "$d/sub/dir" || return 1
  pkg="{\"feature_id\": \"probe-1\", \"objective\": \"o\", \"acceptance_criteria\": [\"a\"], \"worktree\": \".worktrees/probe-1\"}"
  dv_run_in "$d/sub/dir" "$(agent_event Agent "$(fenced_prompt "$pkg")" true)"
  expect_pass
}

case_1_14() {
  # Incidental paths/IDs in prose are NOT dispatch config -> missing feature_id block
  local prompt='Please inspect .worktrees/probe-1 and branch feature/probe-1 for login-fix.
Read skills/orch-lite-executor/SKILL.md (your handbook).'
  dv_run "$(agent_event Agent "$prompt" true)"
  expect_deny "could not identify feature_id"
}

case_1_15() {
  # Background flag absent / false / true are all ignored -> pass
  dv_run "$(agent_event Agent "$(fenced_prompt "$PKG_OK")" absent)"
  expect_pass
  dv_run "$(agent_event Agent "$(fenced_prompt "$PKG_OK")" false)"
  expect_pass
  dv_run "$(agent_event Agent "$(fenced_prompt "$PKG_OK")" true)"
  expect_pass
}

case_1_16() {
  # Retired instance_id field ignored -> pass
  local pkg="{\"feature_id\": \"probe-1\", \"objective\": \"o\", \"acceptance_criteria\": [\"a\"], \"instance_id\": \"retired-ignorer\"}"
  dv_run "$(agent_event Agent "$(fenced_prompt "$pkg")" true)"
  expect_pass
}

case_1_17() {
  # Task alias -> pass
  dv_run "$(agent_event Task "$(fenced_prompt "$PKG_OK")" true)"
  expect_pass
}

case_1_18() {
  # description != feature_id / absent -> pass (description is free-form)
  dv_run "$(agent_event Agent "$(fenced_prompt "$PKG_OK")" true some-other-desc)"
  expect_pass
  local ev prompt
  prompt="$(fenced_prompt "$PKG_OK")"
  ev="$(python3 - "$prompt" <<'PY'
import json, sys
print(json.dumps({"tool_name": "Agent", "tool_input": {"prompt": sys.argv[1], "run_in_background": True}}))
PY
)"
  dv_run "$ev"
  expect_pass
}

case_1_19() {
  # Malformed stdin -> fail-open: exit 0, empty stdout, one-line stderr
  # diagnostic (v4 contract; never blocks the call).
  # (No NUL bytes: bash command substitution silently drops them.)
  local out rc=0
  out="$(printf '%s' 'not json {{{ %%%' | python3 hooks/dispatch-validate.py 2>"$DV_ERR_FILE")" || rc=$?
  [ "$rc" -eq 0 ] || { printf 'expected exit 0 (fail-open), got %s\n' "$rc"; return 1; }
  [ -z "$out" ] || { printf 'expected empty stdout, got %s\n' "$out"; return 1; }
  grep -q "failing open" "$DV_ERR_FILE" || { printf 'expected fail-open diagnostic on stderr, got: %s\n' "$(cat "$DV_ERR_FILE")"; return 1; }
  out="$(printf '\xff\xfe\x80binary-invalid-utf8' | python3 hooks/dispatch-validate.py 2>/dev/null)" || return 1
  [ -z "$out" ]
}

case_1_20() {
  # Broken tool_input shapes: pass (non-dict) or clean deny (no crash)
  dv_run "$(printf '%s' '{"tool_name": "Agent", "tool_input": ["not","a","dict"]}')"
  expect_pass
  dv_run "$(printf '%s' '{"tool_name": "Agent", "tool_input": {"prompt": 42, "run_in_background": "true"}}')"
  expect_deny "could not identify feature_id"
}

case_1_21() {
  # Key/value fallback extracts feature_id and worktree as well -> pass
  local d prompt
  d="$(wt_repo)" || return 1
  wt_cli "$d" worktree create --feature-id probe-1 >/dev/null || return 1
  prompt='feature_id=probe-1
worktree: .worktrees/probe-1
Read skills/orch-lite-executor/SKILL.md'
  dv_run_in "$d" "$(agent_event Agent "$prompt" true)"
  expect_pass
}

case_gate_notice() {
  # Regression pin: the SessionStart GATE_NOTICE describes the real checks
  # (feature_id, optional worktree + branch, handbook path) and says the
  # dispatch content format is not enforced — no JSON-format enforcement or
  # deleted fields may reappear.
  local json
  json="$(printf '{}' | python3 hooks/session-init.py)" || return 1
  python3 - "$json" <<'PY'
import json, sys
ctx = json.loads(sys.argv[1])["additionalContext"]
marker = "--- Dispatch gate (hook-enforced) ---\n"
i = ctx.index(marker) + len(marker)
j = ctx.find("\n\n--- ", i)
notice = ctx[i:j if j != -1 else len(ctx)].strip()
for banned in ("reuses", "task_id", "role"):
    assert banned not in notice, f"notice names deleted field: {banned}"
for forbidden in ("objective", "acceptance_criteria", "fenced", "required field"):
    assert forbidden not in notice.lower(), f"notice still claims format enforcement: {forbidden}"
assert "json" not in notice.lower(), "notice still mentions JSON-format enforcement"
assert "feature_id" in notice, "notice misses feature_id"
assert "worktree" in notice, "notice misses worktree"
assert ".worktrees/" in notice, "notice misses the worktree prefix"
assert "feature/<feature_id>" in notice, "notice misses the branch rule"
assert "skills/orch-lite-executor/SKILL.md" in notice, "notice misses the handbook path"
assert "existing directory" in notice, "notice misses worktree existence"
assert "matching feature/<feature_id> branch" in notice, "notice misses branch matching"
assert "format is not enforced" in notice, "notice must state the format is not enforced"
PY
}

case_route_must() {
  # B: Step 0 routing line is a hard MUST; self-repair clause and the THREE
  # routing states (chat / task / resume) stay in the Request Routing section.
  # The retired "orchestration" state must not come back, and the task mode
  # must carry the orchestration-declaration syntax.
  python3 - "$SKILL_MD" <<'PY'
import sys
src = open(sys.argv[1]).read()
start = src.index("## Request Routing")
end = src.index("\n## ", start + 5)
section = src[start:end].replace("**", "")
assert "MUST output exactly one `[routing] ...` line as the first line of every reply" in section, \
    "routing MUST line missing"
assert "Self-repair." in section, "self-repair clause missing"
for state in ("[routing] chat → handle directly",
              "[routing] task → dispatch",
              "[routing] resume <fid>"):
    assert state in section, f"routing state missing: {state}"
# The retired fourth state must be gone from the routing states.
assert "[routing] orchestration" not in src, "the retired 'orchestration' routing state is back"
assert "orchestration → worktree per feature" not in src, "stale orchestration routing text"
# Three states only — the routing decision must name exactly them.
assert "choosing among three states" in section, "routing must declare exactly three states"
# The orchestration declaration syntax must be present.
for token in ("任务 @<branch>", "[A, B]", "A → B", "[A, B] → C", "[A → C, B → D]"):
    assert token in src, f"orchestration declaration syntax missing: {token}"
PY
}

case_isolation_rules() {
  # The isolation rule is by construction: every dispatched WRITE task gets
  # its own worktree; a read-only task needs none; a worktree preparation
  # failure stops the dispatch and never falls back to the primary tree.
  python3 - "$SKILL_MD" "$SKILL_DIR/skills/orch-lite-executor/SKILL.md" <<'PY'
import sys
main_src = open(sys.argv[1]).read()
exec_src = open(sys.argv[2]).read()
both = main_src + exec_src
assert "Every dispatched **write** task runs in its own worktree" in main_src, \
    "write-task worktree rule missing from the main skill"
assert "**write** task runs only inside the named worktree" in exec_src, \
    "write-task worktree rule missing from the executor handbook"
assert "read-only" in both.lower(), "read-only task rule missing"
assert "never fall back to writing in the primary tree" in both, \
    "no-fallback-to-primary-tree rule missing"
# The retired lazy-isolation wording must be gone.
assert "Dispatch into the primary tree (solo)" not in both, \
    "the retired 'solo means primary tree' isolation rule is back"
assert "no other task running → the working tree" not in both.lower(), \
    "the retired concurrency-gated workspace rule is back"
PY
}

case_git_bootstrap_rules() {
  # The Git-init rules are CODE-ENFORCED by `scripts/orch-lite repo`, and the
  # executor handbook points at that command instead of repeating the steps.
  # The prose must not drift back into a hand-rolled bootstrap.
  python3 - "$SKILL_DIR/skills/orch-lite-executor/SKILL.md" <<'PY'
import sys
src = open(sys.argv[1]).read()
# The handbook defers to the CLI.
assert "scripts/orch-lite repo" in src, "the executor must defer the bootstrap to the CLI"
# A hand-rolled bootstrap must not come back.
assert "git init -b main" not in src, "the hand-rolled git init is back in the handbook"
assert "printf '.worktrees/" not in src, "the hand-rolled .gitignore append is back in the handbook"
assert "git add .gitignore" not in src, "the hand-rolled .gitignore staging is back in the handbook"
# The verify-don't-rebuild rule stays.
assert "--show-toplevel" in src, "the workspace verification step is missing"
assert "STOP and report" in src, "the stop-and-report rule is missing"
PY
}

# --- Hook 3: session-init (matrix 3.1–3.6) + fail-soft audit ---

# Drop one '## <heading>' line from the copy's SKILL.md.
strip_heading() {  # $1=dir $2=heading prefix
  python3 - "$1" "$2" <<'PY'
import sys
path = f"{sys.argv[1]}/SKILL.md"
lines = open(path).read().splitlines()
out = [l for l in lines if not l.strip().startswith(sys.argv[2])]
open(path, "w").write("\n".join(out) + "\n")
PY
}

expect_fallback_for() {  # $1=o.json path $2=label that fell back $3=label that must stay verbatim
  python3 - "$1" "$2" "$3" <<'PY'
import json, sys, pathlib
FALLBACK = "(contract section missing in SKILL.md)"
ctx = json.loads(pathlib.Path(sys.argv[1]).read_text())["additionalContext"]

def part(label):
    marker = f"--- {label} (from SKILL.md) ---\n"
    i = ctx.index(marker) + len(marker)
    j = ctx.find("\n\n--- ", i)
    return ctx[i:j if j != -1 else len(ctx)].strip()

missing, intact = sys.argv[2], sys.argv[3]
if part(missing) != FALLBACK:
    sys.exit(f"{missing!r} part is not the fallback: {part(missing)[:80]!r}")
body = part(intact)
if FALLBACK in body:
    sys.exit(f"{intact!r} part unexpectedly fell back")
if not body.startswith("## "):
    sys.exit(f"{intact!r} part is not the verbatim section: {body[:80]!r}")
PY
}

case_3_3() {
  local d
  d="$(fresh_copy)" || return 1
  strip_heading "$d" "## Request Routing" || return 1
  ( cd "$d" && python3 hooks/session-init.py >o.json ) || return 1
  expect_fallback_for "$d/o.json" "Request Routing" "Dispatch Package (MUST template)"
}

case_3_6() {
  local d
  d="$(fresh_copy)" || return 1
  strip_heading "$d" "## Dispatch Package (MUST template)" || return 1
  ( cd "$d" && python3 hooks/session-init.py >o.json ) || return 1
  expect_fallback_for "$d/o.json" "Dispatch Package (MUST template)" "Request Routing"
}

case_3_5() {
  # Byte-identity: all three SKILL.md contract segments in the hook payload
  # match the corresponding SKILL.md slices (mirrors tests/hooks.md 3.5).
  # Runs in the repo — safe because the harness exports ORCH_LITE_GC=0, so the
  # session-start janitor stays off (with it on, this case would reap real
  # checkouts, which is exactly what the kill switch exists to prevent).
  local json
  json="$(printf '{}' | python3 hooks/session-init.py)" || return 1
  python3 - "$json" "$SKILL_MD" <<'PY'
import hashlib, json, sys

ctx = json.loads(sys.argv[1])["additionalContext"]

def hook_segment(label):
    marker = f"--- {label} (from SKILL.md) ---\n"
    i = ctx.index(marker) + len(marker)
    j = ctx.find("\n\n--- ", i)
    return ctx[i:j if j != -1 else len(ctx)]

def skill_slice(lines, prefix):
    start = next(i for i, l in enumerate(lines) if l.strip().startswith(prefix))
    section = [lines[start]]
    for line in lines[start + 1:]:
        s = line.strip()
        if s == "---" or s.startswith("## "):
            break
        section.append(line)
    return "\n".join(section).strip()

lines = open(sys.argv[2]).read().splitlines()
for prefix, label in (
    ("## Main Agent Loop (memorize)", "Main Agent Loop (memorize)"),
    ("## Request Routing", "Request Routing"),
    ("## Dispatch Package (MUST template)", "Dispatch Package (MUST template)"),
):
    h, s = hook_segment(label), skill_slice(lines, prefix)
    hh, sh = hashlib.sha256(h.encode()).hexdigest(), hashlib.sha256(s.encode()).hexdigest()
    if h != s or hh != sh:
        sys.exit(f"{label} not byte-identical (hook {hh[:12]} vs skill {sh[:12]})")

# The injected Main Agent Loop must carry the reorganized action skeleton
# (invariants + mental-model content woven in), in injection order, with the
# retired standalone sections gone.
loop = hook_segment("Main Agent Loop (memorize)")
for token in (
    "NEW_TASK", "DONE `<fid>`", "STUCK `<fid>`", "FEATURE_INTEGRATION",
    "Check state, then declare the plan",
    "Every dispatched **write** task runs in its own worktree",
    "children never commit on main", "no state file",
    "orch-lite-executor",
    "#request-routing-main-agents-first-decision",
    "#worktree-model", "#dispatch-package-must-template",
):
    assert token in loop, f"injected Main Agent Loop lacks {token!r}"
for stale in (
    "5 Invariants (memorize)", "Mental Model",
    "Main Agent Action Table", "Communication Model",
):
    assert stale not in ctx, f"stale section token in injected payload: {stale!r}"
assert (
    ctx.index("--- Main Agent Loop (memorize) (from SKILL.md) ---")
    < ctx.index("--- Request Routing (from SKILL.md) ---")
    < ctx.index("--- Dispatch Package (MUST template) (from SKILL.md) ---")
), "contract sections injected out of order"
print("all three segments byte-identical; Main Agent Loop content intact")
PY
}

case_si_garbage_stdin() {
  local out
  out="$(printf '%s' 'not json {{{ %%% <<<>>>' | python3 hooks/session-init.py)" || return 1
  printf '%s' "$out" | python3 -c "import json,sys; d=json.load(sys.stdin); assert 'additionalContext' in d"
}

case_si_empty_stdin() {
  local out
  out="$(python3 hooks/session-init.py </dev/null)" || return 1
  printf '%s' "$out" | python3 -c "import json,sys; d=json.load(sys.stdin); assert 'additionalContext' in d"
}

# Fail-soft audit probes: broken CLI / missing SKILL.md → still exit 0 + valid JSON.
case_si_audit_no_cli() {
  local d
  d="$(fresh_copy)" || return 1
  rm "$d/scripts/orch-lite" || return 1
  ( cd "$d" && python3 hooks/session-init.py >o.json ) || return 1
  python3 - "$d" <<'PY'
import json, sys, pathlib
ctx = json.loads(pathlib.Path(sys.argv[1], "o.json").read_text())["additionalContext"]
# Interpreter starts but the script file is gone: the doctor probe must
# degrade into a skipped Health line, never abort the payload.
assert ("Health (skipped" in ctx and ("can't open file" in ctx or "(hook error" in ctx)), \
    "CLI-absent path should degrade into a skipped Health line"
assert "Request Routing" in ctx
PY
}

case_si_audit_no_skillmd() {
  local d
  d="$(fresh_copy)" || return 1
  rm "$d/SKILL.md" || return 1
  ( cd "$d" && python3 hooks/session-init.py >o.json ) || return 1
  python3 - "$d" <<'PY'
import json, sys, pathlib
ctx = json.loads(pathlib.Path(sys.argv[1], "o.json").read_text())["additionalContext"]
assert ctx.count("(contract section missing in SKILL.md)") == 3, "all three contract sections should fall back"
assert "[orch-lite]" in ctx
PY
}

# --- fail-soft on an unwritable cwd (live SessionStart traceback regression) ---
# A session opened in an unwritable cwd (root-owned 755, e.g. ~/unmanned-store)
# once poisoned its own SessionStart context: the CLI's raw PermissionError
# traceback from ensure_multi_agent_dir reached additionalContext. These cases
# pin the fix: one human fallback line per affected section, observer exit 0,
# explicit init clean non-zero, no traceback word on stdout. Vacuously green
# under root (chmod 555 cannot block root).

unwritable_dir() {  # echo the path of a fresh chmod-555 dir (registered for cleanup)
  local d
  d="$(mktemp -d)" || return 1
  TMP_DIRS+=("$d")
  chmod 555 "$d" || return 1
  printf '%s\n' "$d"
}

case_si_unwritable_cwd() {
  [ "$(id -u)" -eq 0 ] && return 0
  local d out rc=0
  d="$(unwritable_dir)" || return 1
  out="$(cd "$d" && printf '{}' | python3 "$SKILL_DIR/hooks/session-init.py")" || rc=$?
  chmod 755 "$d"
  [ "$rc" -eq 0 ] || { printf 'hook must exit 0 in an unwritable cwd, got %s\n' "$rc"; return 1; }
  [ -z "$(ls -A "$d")" ] || { printf 'nothing may be created in the unwritable cwd, found: %s\n' "$(ls -A "$d")"; return 1; }
  python3 - "$out" <<'PY'
import json, sys
ctx = json.loads(sys.argv[1])["additionalContext"]
assert "[orch-lite]" in ctx
# No state file since 1.3.0: the hook claims no bootstrap and no index.
assert "Bootstrap" not in ctx and "Agent Index" not in ctx, \
    "session-init must not bootstrap or list an index any more"
for banned in ("Traceback", 'File "', "PermissionError"):
    assert banned not in ctx, f"traceback word leaked into the payload: {banned!r}"
assert "Request Routing" in ctx, "contract sections must still inject"
PY
}

case_cli_unwritable_cwd() {
  [ "$(id -u)" -eq 0 ] && return 0
  local d out rc=0
  d="$(unwritable_dir)" || return 1
  # doctor: one human line, exit 0 (the quality bar every command must match)
  out="$(cd "$d" && python3 "$SKILL_DIR/scripts/orch-lite" doctor)"; rc=$?
  chmod 755 "$d"
  [ "$rc" -eq 0 ] || { printf 'doctor must exit 0, got %s: %s\n' "$rc" "$out"; return 1; }
  grep -q "(doctor: not a repo)" <<< "$out" || { printf 'doctor human line missing: %s\n' "$out"; return 1; }
  [ -z "$(ls -A "$d")" ] || { printf 'cwd must stay empty, found: %s\n' "$(ls -A "$d")"; return 1; }
}

# --- doctor check (3) in scratch repos: direct-on-main flagged, merged clean ---

case_doctor() {
  # Branch discipline: a feature_id-authored commit made DIRECTLY on main
  # surfaces as main-violation; the same commit reaching main through the
  # main agent's --no-ff merge (second parent) must NOT — the scan is
  # first-parent. doctor always exits 0. Sandboxes are mktemp -d, fully
  # independent of this repo's history and .orch-lite/ state.
  #
  # The author IS the feature_id, so the case uses the CURRENT slug shape
  # (1.3.0+). The pre-1.3.0 `{role}-{YYYYMMDD}-{seq}` task_id shape is
  # covered too — the old scan matched ONLY that shape, so a child using a
  # plain slug (`login-api-fix`) went completely undetected. See the
  # `case_doctor_slug_author` case below.
  local dir out

  # (a) direct child commit on main -> violation
  dir="$(mktemp -d)" || return 1
  TMP_DIRS+=("$dir")
  git -C "$dir" init -q -b main || return 1
  git -C "$dir" -c user.name=linyujian -c user.email=linyujian@github.com commit -q --allow-empty -m baseline || return 1
  git -C "$dir" -c user.name=ops-20260912-99 -c user.email=ops-20260912-99@local commit -q --allow-empty -m "child work committed on main" || return 1
  out="$(cd "$dir" && python3 "$SKILL_DIR/scripts/orch-lite" doctor)" || { echo "doctor exited non-zero"; return 1; }
  printf '%s\n' "$out"
  grep -q "main-violation: ops-20260912-99" <<< "$out" || { echo "(a) expected main-violation for a direct commit on main"; return 1; }

  # (b) task commit on a feature branch, merged into main -> no violation
  dir="$(mktemp -d)" || return 1
  TMP_DIRS+=("$dir")
  git -C "$dir" init -q -b main || return 1
  git -C "$dir" -c user.name=linyujian -c user.email=linyujian@github.com commit -q --allow-empty -m baseline || return 1
  git -C "$dir" checkout -q -b feature/demo || return 1
  git -C "$dir" -c user.name=impl-20260912-99 -c user.email=impl-20260912-99@local commit -q --allow-empty -m "child work on feature branch" || return 1
  git -C "$dir" checkout -q main || return 1
  git -C "$dir" -c user.name=orchestrator-merge -c user.email=orchestrator@local merge -q --no-ff feature/demo -m "Merge feature/demo into main" || return 1
  out="$(cd "$dir" && python3 "$SKILL_DIR/scripts/orch-lite" doctor)" || { echo "doctor exited non-zero"; return 1; }
  printf '%s\n' "$out"
  grep -q "main-violation" <<< "$out" && { echo "(b) merge-integrated task commit must NOT surface as main-violation"; return 1; }
  grep -q "doctor: all clear" <<< "$out" || { echo "(b) expected 'doctor: all clear' in the merged-clean repo"; return 1; }
  grep -q "version " <<< "$out" || { echo "(b) expected the running version line"; return 1; }
  grep -q "Integrated feature branches" <<< "$out" || { echo "(b) expected the integrated-branch state"; return 1; }

  # (c) stale: a worktree whose feature branch git already records as integrated
  # (one classifier for both views: git worktree list + main's reflog/ancestry).
  # Since 1.4.0 `worktree merge` is a pure merge — it LEAVES the checkout in
  # place for gc to reap — so this stale state is simply what a merge produces;
  # doctor must report it, pointing at gc instead of a manual `worktree remove`
  # step.
  dir="$(wt_repo)" || return 1
  wt_cli "$dir" worktree create --feature-id login-fix >/dev/null || return 1
  printf 'work\n' > "$dir/.worktrees/login-fix/work.txt"
  git -C "$dir/.worktrees/login-fix" add work.txt || return 1
  git -C "$dir/.worktrees/login-fix" -c user.name=login-fix -c user.email=login-fix@local commit -q -m work || return 1
  wt_cli "$dir" worktree merge --feature-id login-fix >/dev/null || return 1
  out="$(cd "$dir" && python3 "$SKILL_DIR/scripts/orch-lite" doctor)" || { echo "doctor exited non-zero"; return 1; }
  printf '%s\n' "$out"
  grep -q "stale: login-fix (feature/login-fix is integrated" <<< "$out" || { echo "(c) expected stale finding for the integrated worktree"; return 1; }
  if grep -q "run: worktree remove" <<< "$out"; then
    echo "(c) doctor must not suggest a manual worktree remove now that gc reaps it"
    return 1
  fi
}

case_doctor_slug_author() {
  # THE regression case: the main-violation scan must catch the CURRENT
  # feature_id shape. Before the fix the pattern was the pre-1.3.0 task_id
  # shape (`^[a-z]+-[0-9]{8}-[0-9]+$`), so a child committing straight to
  # main as `login-api-fix` was NOT detected — the scan was green on a
  # branch-discipline violation. This is the case the old test missed: it
  # used the old author shape, so it passed while the real shape failed.
  local dir out

  # (a) a plain slug feature_id committing directly on main -> detected
  dir="$(mktemp -d)" || return 1
  TMP_DIRS+=("$dir")
  git -C "$dir" init -q -b main || return 1
  git -C "$dir" -c user.name=linyujian -c user.email=linyujian@github.com commit -q --allow-empty -m baseline || return 1
  git -C "$dir" -c user.name=login-api-fix -c user.email=login-api-fix@local commit -q --allow-empty -m "child work on main" || return 1
  out="$(cd "$dir" && python3 "$SKILL_DIR/scripts/orch-lite" doctor)" || { echo "doctor exited non-zero"; return 1; }
  printf '%s\n' "$out"
  grep -q "main-violation: login-api-fix" <<< "$out" \
    || { echo "(a) a slug feature_id committing on main MUST be flagged"; return 1; }

  # (b) a HUMAN's own commit on main -> NOT flagged (no false positive)
  dir="$(mktemp -d)" || return 1
  TMP_DIRS+=("$dir")
  git -C "$dir" init -q -b main || return 1
  git -C "$dir" -c user.name=linyujian -c user.email=linyujian@github.com commit -q --allow-empty -m baseline || return 1
  git -C "$dir" -c user.name=linyujian -c user.email=linyujian@github.com commit -q --allow-empty -m "human chore" || return 1
  out="$(cd "$dir" && python3 "$SKILL_DIR/scripts/orch-lite" doctor)" || { echo "doctor exited non-zero"; return 1; }
  printf '%s\n' "$out"
  if grep -q "main-violation" <<< "$out"; then
    echo "(b) a human's own commit must NOT be flagged as a violation"
    return 1
  fi
  grep -q "doctor: all clear" <<< "$out" || { echo "(b) expected 'doctor: all clear'"; return 1; }

  # (c) a slug feature_id integrated by a --no-ff merge -> NOT flagged
  dir="$(mktemp -d)" || return 1
  TMP_DIRS+=("$dir")
  git -C "$dir" init -q -b main || return 1
  git -C "$dir" -c user.name=linyujian -c user.email=linyujian@github.com commit -q --allow-empty -m baseline || return 1
  git -C "$dir" checkout -q -b feature/demo || return 1
  git -C "$dir" -c user.name=login-api-fix -c user.email=login-api-fix@local commit -q --allow-empty -m "child work on feature branch" || return 1
  git -C "$dir" checkout -q main || return 1
  git -C "$dir" -c user.name=linyujian -c user.email=linyujian@github.com merge -q --no-ff feature/demo -m "Merge feature/demo into main" || return 1
  out="$(cd "$dir" && python3 "$SKILL_DIR/scripts/orch-lite" doctor)" || { echo "doctor exited non-zero"; return 1; }
  printf '%s\n' "$out"
  # `||` form on purpose: with `&&`, a NON-matching grep leaves the whole
  # expression at exit 1, and that becomes the function's return value —
  # the case would be reported as FAIL even though the assertion passed.
  if grep -q "main-violation" <<< "$out"; then
    echo "(c) a merge-integrated slug feature_id must NOT be flagged"
    return 1
  fi
  grep -q "doctor: all clear" <<< "$out" || { echo "(c) expected 'doctor: all clear'"; return 1; }
}

# --- worktree: create (new / idempotent reuse / busy) + list + remove + merge ---
# 1.3.0's load-bearing wall: .worktrees/<feature_id>/ on branch feature/<feature_id>,
# create is IDEMPOTENT (dsh-validated), and the CLI is pure git (no state file).

wt_repo() {  # echo a sandbox git repo with one baseline commit on main
  local d
  d="$(mktemp -d)" || return 1
  TMP_DIRS+=("$d")
  git -C "$d" init -q -b main || return 1
  git -C "$d" -c user.name=t -c user.email=t@l commit -q --allow-empty -m base || return 1
  printf '%s\n' "$d"
}

wt_cli() {  # $1=repo dir, rest: CLI args — run the CLI with the repo as cwd
  local d="$1"; shift
  ( cd "$d" && python3 "$SKILL_DIR/scripts/orch-lite" "$@" )
}

case_wt_create_new() {
  local d out
  d="$(wt_repo)" || return 1
  out="$(wt_cli "$d" worktree create --feature-id login-fix)" || { echo "create exited non-zero: $out"; return 1; }
  grep -q "Worktree created: $d/.worktrees/login-fix" <<< "$out" || { echo "created line missing: $out"; return 1; }
  grep -q "created branch feature/login-fix from main" <<< "$out" || { echo "branch line missing: $out"; return 1; }
  [ -d "$d/.worktrees/login-fix" ] || { echo "worktree dir missing"; return 1; }
  git -C "$d" rev-parse -q --verify refs/heads/feature/login-fix >/dev/null || { echo "branch missing"; return 1; }
}

case_wt_create_idempotent() {
  # the load-bearing case: an existing .worktrees/<fid> is REUSED, its real
  # path printed with a `reused:` line, nothing created, exit 0
  local d out
  d="$(wt_repo)" || return 1
  wt_cli "$d" worktree create --feature-id login-fix >/dev/null || return 1
  out="$(wt_cli "$d" worktree create --feature-id login-fix)" || { echo "reuse must exit 0: $out"; return 1; }
  grep -q "^reused: $d/.worktrees/login-fix" <<< "$out" || { echo "reused line missing: $out"; return 1; }
  grep -q "nothing created" <<< "$out" || { echo "reuse note missing: $out"; return 1; }
  # one worktree only, still registered
  [ "$(git -C "$d" worktree list --porcelain | grep -c '^worktree ')" -eq 2 ] || { echo "worktree count != 2 (main + feature)"; return 1; }
}

case_wt_create_busy() {
  # branch checked out elsewhere (the main tree) and no .worktrees/<fid> dir -> refuse
  local d out
  d="$(wt_repo)" || return 1
  git -C "$d" checkout -q -b feature/login-fix || return 1
  out="$(wt_cli "$d" worktree create --feature-id login-fix 2>&1)"; [ $? -eq 2 ] || { echo "expected exit 2 (feature busy): $out"; return 1; }
  grep -q "feature busy" <<< "$out" || { echo "busy line missing: $out"; return 1; }
}

case_wt_list() {
  local d out
  d="$(wt_repo)" || return 1
  wt_cli "$d" worktree create --feature-id login-fix >/dev/null || return 1
  out="$(wt_cli "$d" worktree list)" || { echo "list failed: $out"; return 1; }
  grep -q "feature/login-fix" <<< "$out" || { echo "branch group missing: $out"; return 1; }
  grep -q "login-fix  $d/.worktrees/login-fix  \[clean\]" <<< "$out" || { echo "row missing: $out"; return 1; }
  # dirty marking: an uncommitted file shows up as dirty (pure git, no index)
  printf 'x\n' > "$d/.worktrees/login-fix/uncommitted.txt" || return 1
  out="$(wt_cli "$d" worktree list)"
  grep -q "dirty" <<< "$out" || { echo "dirty flag missing: $out"; return 1; }
}

case_wt_remove() {
  local d out
  d="$(wt_repo)" || return 1
  wt_cli "$d" worktree create --feature-id login-fix >/dev/null || return 1
  # refuses when dirty
  printf 'x\n' > "$d/.worktrees/login-fix/uncommitted.txt"
  out="$(wt_cli "$d" worktree remove --feature-id login-fix 2>&1)"; [ $? -ne 0 ] || { echo "dirty remove must refuse: $out"; return 1; }
  # --force removes, keeps the branch
  out="$(wt_cli "$d" worktree remove --feature-id login-fix --force)" || { echo "force remove failed: $out"; return 1; }
  [ ! -d "$d/.worktrees/login-fix" ] || { echo "dir still present"; return 1; }
  git -C "$d" rev-parse -q --verify refs/heads/feature/login-fix >/dev/null || { echo "branch must be kept"; return 1; }
  grep -q "Branch kept" <<< "$out" || { echo "branch-kept note missing: $out"; return 1; }
}

case_wt_merge() {
  local d out
  d="$(wt_repo)" || return 1
  wt_cli "$d" worktree create --feature-id login-fix >/dev/null || return 1
  # the child commits inside its worktree on the feature branch
  printf 'work\n' > "$d/.worktrees/login-fix/work.txt"
  git -C "$d/.worktrees/login-fix" add work.txt || return 1
  git -C "$d/.worktrees/login-fix" -c user.name=login-fix -c user.email=f@l commit -q -m "work" || return 1
  out="$(wt_cli "$d" worktree merge --feature-id login-fix)" || { echo "merge failed: $out"; return 1; }
  grep -q "Merged feature/login-fix into main" <<< "$out" || { echo "merged line missing: $out"; return 1; }
  git -C "$d" rev-parse -q --verify refs/heads/feature/login-fix >/dev/null || { echo "branch must be kept after merge"; return 1; }
  [ "$(git -C "$d" show main:work.txt 2>/dev/null)" = "work" ] || { echo "merge content missing on main"; return 1; }
  # 1.4.0: merge is PURE — reaping has exactly one owner, `worktree gc`. The
  # merge only records the integration (main's reflog), the next pass reaps.
  grep -q "nothing else to clean up" <<< "$out" || { echo "merge does not point the reaping at gc: $out"; return 1; }
  [ -d "$d/.worktrees/login-fix" ] \
    || { echo "merge touched the checkout — that is gc's job, not merge's"; return 1; }
  out="$(wt_cli "$d" worktree gc)" || { echo "gc after merge failed: $out"; return 1; }
  grep -q "removed login-fix (integrated); feature/login-fix is integrated: main's reflog records the merge" <<< "$out" \
    || { echo "gc did not reap the checkout the merge integrated: $out"; return 1; }
  [ ! -d "$d/.worktrees/login-fix" ] || { echo "the integrated worktree is still on disk"; return 1; }
}

case_wt_merge_reflog_witness() {
  # 1.4.0: merge is pure and the checkout stays until a gc pass — what the
  # merge DOES leave behind is the witness gc reads: an integration entry in
  # main's reflog naming the branch (and the branch, kept, still checked out).
  local d out
  d="$(wt_repo)" || return 1
  wt_cli "$d" worktree create --feature-id login-fix >/dev/null || return 1
  printf 'work\n' > "$d/.worktrees/login-fix/work.txt"
  git -C "$d/.worktrees/login-fix" add work.txt || return 1
  git -C "$d/.worktrees/login-fix" -c user.name=login-fix -c user.email=f@l commit -q -m "work" || return 1
  out="$(wt_cli "$d" worktree merge --feature-id login-fix)" || { echo "merge failed: $out"; return 1; }
  git -C "$d" log -g --format=%gs main | grep -q "merge feature/login-fix" \
    || { echo "the merge left no integration record in main's reflog: $(git -C "$d" log -g --format=%gs main)"; return 1; }
  git -C "$d" worktree list --porcelain | grep -q 'login-fix' \
    || { echo "the pure merge must not detach the checkout: $out"; return 1; }
  [ -d "$d/.worktrees/login-fix" ] || { echo "merge must leave the worktree in place"; return 1; }
}

case_wt_merge_dirty_kept() {
  # dirty => never touched: a merge of the branch must NOT throw away
  # uncommitted work sitting in the checkout
  local d out
  d="$(wt_repo)" || return 1
  wt_cli "$d" worktree create --feature-id login-fix >/dev/null || return 1
  printf 'work\n' > "$d/.worktrees/login-fix/work.txt"
  git -C "$d/.worktrees/login-fix" add work.txt || return 1
  git -C "$d/.worktrees/login-fix" -c user.name=login-fix -c user.email=f@l commit -q -m "work" || return 1
  printf 'scratch\n' > "$d/.worktrees/login-fix/scratch.txt"
  out="$(wt_cli "$d" worktree merge --feature-id login-fix)" || { echo "merge failed: $out"; return 1; }
  grep -q "Branch kept" <<< "$out" || { echo "branch-kept line missing: $out"; return 1; }
  [ -f "$d/.worktrees/login-fix/scratch.txt" ] || { echo "the uncommitted file was destroyed"; return 1; }
  [ -d "$d/.worktrees/login-fix" ] || { echo "merge touched a dirty checkout — the one thing it must not do"; return 1; }
}

# --- worktree gc: the classifier (1.4.0) -----------------------------------
# One sandbox carrying every class the classifier can produce, built once per
# case (mktemp -d, thrown away by the trap). Integration is a git fact — main's
# reflog and the ancestry graph — never a lock this CLI holds:
#   g-merged   clean, --no-ff integrated into main          -> removed (integrated)
#   g-dirty    uncommitted file                             -> kept, never touched
#   g-live     clean, unmerged, own commit, recent          -> kept (waiting, in flight)
#   g-aged     clean, unmerged, 40d old                     -> removed (aged)
#   g-waiting  clean, unmerged, recent                      -> kept (waiting)
#   g-ancient  clean, unmerged, 40d old (was a lock class)   -> removed (aged): the
#              stale-lock class is gone with the lock machinery, age decides it
#   g-stray    a directory git does not know                -> kept

gc_repo() {  # echo a sandbox repo holding every gc class
  local d old
  d="$(wt_repo)" || return 1
  old="2020-01-01T00:00:00 +0000"

  # merged + clean: its one commit is reachable from main
  wt_cli "$d" worktree create --feature-id g-merged >/dev/null || return 1
  printf 'integrated\n' > "$d/.worktrees/g-merged/a.txt" || return 1
  git -C "$d/.worktrees/g-merged" add a.txt || return 1
  git -C "$d/.worktrees/g-merged" -c user.name=g-merged -c user.email=g@l commit -q -m "integrated work" || return 1
  ( cd "$d" && git -c user.name=t -c user.email=t@l merge -q --no-ff feature/g-merged -m "Merge feature/g-merged into main" ) || return 1

  # dirty: a real commit (so the branch is unmerged) plus uncommitted work
  wt_cli "$d" worktree create --feature-id g-dirty >/dev/null || return 1
  printf 'committed\n' > "$d/.worktrees/g-dirty/a.txt" || return 1
  git -C "$d/.worktrees/g-dirty" add a.txt || return 1
  git -C "$d/.worktrees/g-dirty" -c user.name=g-dirty -c user.email=g@l commit -q -m "dirty feature work" || return 1
  printf 'scratch\n' > "$d/.worktrees/g-dirty/scratch.txt" || return 1

  # live checkout in flight: clean, unmerged, recent commits of its own
  wt_cli "$d" worktree create --feature-id g-live >/dev/null || return 1
  printf 'live\n' > "$d/.worktrees/g-live/a.txt" || return 1
  git -C "$d/.worktrees/g-live" add a.txt || return 1
  git -C "$d/.worktrees/g-live" -c user.name=g-live -c user.email=g@l commit -q -m "live work" || return 1

  # aged: clean, unmerged, last commit 20+ years old
  wt_cli "$d" worktree create --feature-id g-aged >/dev/null || return 1
  printf 'abandoned\n' > "$d/.worktrees/g-aged/b.txt" || return 1
  git -C "$d/.worktrees/g-aged" add b.txt || return 1
  GIT_AUTHOR_DATE="$old" GIT_COMMITTER_DATE="$old" \
    git -C "$d/.worktrees/g-aged" -c user.name=g-aged -c user.email=g@l commit -q -m "abandoned" || return 1

  # waiting: clean, unmerged, recent
  wt_cli "$d" worktree create --feature-id g-waiting >/dev/null || return 1
  printf 'recent\n' > "$d/.worktrees/g-waiting/c.txt" || return 1
  git -C "$d/.worktrees/g-waiting" add c.txt || return 1
  git -C "$d/.worktrees/g-waiting" -c user.name=g-waiting -c user.email=g@l commit -q -m "recent" || return 1

  # ancient: the class the old stale-lock machinery used to keep alive regardless
  # of age — with no lock to honour it is simply an unmerged tree past the
  # retention window, and the window decides it like any other
  wt_cli "$d" worktree create --feature-id g-ancient >/dev/null || return 1
  printf 'ancient\n' > "$d/.worktrees/g-ancient/e.txt" || return 1
  git -C "$d/.worktrees/g-ancient" add e.txt || return 1
  GIT_AUTHOR_DATE="$old" GIT_COMMITTER_DATE="$old" \
    git -C "$d/.worktrees/g-ancient" -c user.name=g-ancient -c user.email=g@l commit -q -m "ancient work" || return 1

  # a directory git does not know about
  mkdir -p "$d/.worktrees/g-stray" || return 1
  printf '%s\n' "$d"
}

# Every branch a case must still be able to see after a pass.
gc_branches() { git -C "$1" branch --list 'feature/*' --format='%(refname:short)'; }

case_gc_dry_run() {
  # The classification of every class, and NOTHING changes: dirs, branches,
  # tags and worktree registrations are all still there after --dry-run.
  local d out before
  d="$(gc_repo)" || return 1
  before="$(cd "$d" && git worktree list --porcelain | grep -c '^worktree ')"
  out="$(wt_cli "$d" worktree gc --dry-run)" || { echo "gc --dry-run exited non-zero: $out"; return 1; }
  printf '%s\n' "$out"
  grep -q "would remove g-merged (integrated)" <<< "$out" || { echo "integrated+clean not classified as removable"; return 1; }
  grep -q "would keep g-dirty (dirty)" <<< "$out" || { echo "dirty not kept"; return 1; }
  grep -q "waiting g-live" <<< "$out" || { echo "live unintegrated worktree not waiting"; return 1; }
  grep -q "aged g-aged (would remove)" <<< "$out" || { echo "aged worktree not classified"; return 1; }
  grep -q "waiting g-waiting" <<< "$out" || { echo "recent unintegrated worktree not waiting"; return 1; }
  grep -q "aged g-ancient (would remove)" <<< "$out" || { echo "the old stale-lock class now simply ages out"; return 1; }
  grep -q "would keep g-stray (not a git worktree)" <<< "$out" || { echo "stray directory not reported"; return 1; }
  [ "$(cd "$d" && git worktree list --porcelain | grep -c '^worktree ')" = "$before" ] \
    || { echo "--dry-run changed the worktree registrations"; return 1; }
  [ -d "$d/.worktrees/g-merged" ] && [ -d "$d/.worktrees/g-aged" ] && [ -d "$d/.worktrees/g-ancient" ] \
    || { echo "--dry-run removed a worktree"; return 1; }
  [ "$(gc_branches "$d" | wc -l)" -eq 6 ] || { echo "--dry-run deleted a branch: $(gc_branches "$d")"; return 1; }
  [ -z "$(git -C "$d" tag --list)" ] || { echo "--dry-run created a tag"; return 1; }
}

case_gc_removes_only_disposable() {
  # The real pass: integrated and aged checkouts go, everything with uncommitted
  # work or still in flight stays, NO branch is ever deleted without --branches,
  # and the pass always ends with `git worktree prune`.
  local d out
  d="$(gc_repo)" || return 1
  out="$(wt_cli "$d" worktree gc)" || { echo "gc exited non-zero: $out"; return 1; }
  printf '%s\n' "$out"
  [ ! -d "$d/.worktrees/g-merged" ] || { echo "the integrated worktree survived"; return 1; }
  [ ! -d "$d/.worktrees/g-aged" ] || { echo "the aged worktree survived"; return 1; }
  [ ! -d "$d/.worktrees/g-ancient" ] || { echo "gc still honours a stale lock that no longer exists"; return 1; }
  [ -d "$d/.worktrees/g-dirty" ] || { echo "gc removed a DIRTY worktree — the one rule it must never break"; return 1; }
  [ -f "$d/.worktrees/g-dirty/scratch.txt" ] || { echo "gc discarded uncommitted work"; return 1; }
  [ -d "$d/.worktrees/g-live" ] || { echo "gc removed a live checkout git does not record as integrated"; return 1; }
  [ -d "$d/.worktrees/g-waiting" ] || { echo "gc removed a recent worktree inside the retention window"; return 1; }
  [ -d "$d/.worktrees/g-stray" ] || { echo "gc deleted a directory git does not own"; return 1; }
  grep -q "^  prune:" <<< "$out" || { echo "gc did not end with a prune step: $out"; return 1; }
  grep -Eq "^gc: " <<< "$(tail -n 1 <<< "$out")" || { echo "last line is not the gc summary"; return 1; }
  grep -q "removed 2 aged" <<< "$out" || { echo "the aged class did not report both old trees: $out"; return 1; }
  # never a branch, never a tag, without --branches
  [ "$(gc_branches "$d" | wc -l)" -eq 6 ] || { echo "gc deleted a branch without --branches: $(gc_branches "$d")"; return 1; }
  [ -z "$(git -C "$d" tag --list)" ] || { echo "gc created tags without --branches"; return 1; }
  grep -q "unarchived — run: scripts/orch-lite worktree gc --branches" <<< "$out" \
    || { echo "summary does not offer the opt-in branch pass"; return 1; }
}

case_gc_retention_window() {
  # --older-than moves the window over every worktree git does not record as
  # integrated: at 0 days even a live checkout ages out, at 3650 days even a
  # 40-year-old one stays.
  local d out
  d="$(gc_repo)" || return 1
  out="$(wt_cli "$d" worktree gc --dry-run --older-than 0)" || return 1
  grep -q "aged g-waiting (would remove)" <<< "$out" || { echo "--older-than 0 must age out the recent unintegrated worktree"; return 1; }
  grep -q "aged g-live (would remove)" <<< "$out" || { echo "--older-than 0 ages every clean unintegrated checkout, live ones included — nothing but the window decides"; return 1; }
  grep -q "would remove g-merged (integrated)" <<< "$out" || { echo "--older-than 0 must still reap an integrated tree"; return 1; }
  d="$(gc_repo)" || return 1
  out="$(wt_cli "$d" worktree gc --dry-run --older-than 3650)" || return 1
  grep -q "waiting g-aged" <<< "$out" || { echo "a window of 3650 days must leave the aged worktree waiting"; return 1; }
  grep -q "waiting g-ancient" <<< "$out" || { echo "a window of 3650 days must leave the ancient worktree waiting too"; return 1; }
}

case_gc_branches() {
  # --branches is the only path that deletes a branch, and it never deletes one
  # that is not integrated or that still has a live checkout: the commits stay
  # reachable through the annotated tag (reuse-first: `git log archive/<fid>`).
  local d out before tip
  d="$(gc_repo)" || return 1
  before="$(gc_branches "$d" | wc -l)"
  tip="$(git -C "$d" rev-parse feature/g-merged)" || return 1
  out="$(wt_cli "$d" worktree gc --dry-run --branches)" || return 1
  printf '%s\n' "$out"
  [ "$(gc_branches "$d" | wc -l)" -eq "$before" ] || { echo "dry-run --branches deleted a branch"; return 1; }
  [ -z "$(git -C "$d" tag --list)" ] || { echo "dry-run --branches created a tag"; return 1; }

  out="$(wt_cli "$d" worktree gc --branches)" || { echo "gc --branches failed: $out"; return 1; }
  printf '%s\n' "$out"
  git -C "$d" rev-parse -q --verify refs/tags/archive/g-merged >/dev/null \
    || { echo "the integrated branch was not tagged"; return 1; }
  [ "$(git -C "$d" rev-parse "archive/g-merged^{commit}")" = "$tip" ] \
    || { echo "archive/g-merged does not carry the branch tip — the history is not preserved"; return 1; }
  git -C "$d" rev-parse -q --verify refs/heads/feature/g-merged >/dev/null \
    && { echo "the archived branch was not deleted"; return 1; }
  # unintegrated branches survive untouched
  for keep in g-dirty g-live g-aged g-waiting g-ancient; do
    git -C "$d" rev-parse -q --verify "refs/heads/feature/$keep" >/dev/null \
      || { echo "gc --branches deleted the unintegrated feature/$keep"; return 1; }
    if grep -q "archived ${keep} " <<< "$out"; then
      echo "gc --branches archived the unintegrated feature/$keep"; return 1
    fi
  done
  grep -q "archived g-merged -> archive/g-merged" <<< "$out" || { echo "archive report line missing"; return 1; }
  grep -q "branches archived 1" <<< "$out" || { echo "summary lacks the archived count"; return 1; }
}

case_gc_stray_prune() {
  # A worktree directory deleted by hand leaves a stale registration; gc's prune
  # step clears it, the branch survives, and the registrations of checkouts that
  # still have their directory are left alone.
  local d out
  d="$(gc_repo)" || return 1
  rm -rf "$d/.worktrees/g-waiting" || return 1
  out="$(wt_cli "$d" worktree gc)" || { echo "gc failed after a manual rm -rf: $out"; return 1; }
  printf '%s\n' "$out"
  grep -q "prune: " <<< "$out" || { echo "no prune line"; return 1; }
  grep -q "registration" <<< "$out" || { echo "the stale registration was not pruned: $out"; return 1; }
  git -C "$d" worktree list | grep -q 'g-waiting' && { echo "the pruned worktree is still listed"; return 1; }
  # and the branch it carried is intact
  git -C "$d" rev-parse -q --verify refs/heads/feature/g-waiting >/dev/null \
    || { echo "pruning must never take the branch with it"; return 1; }
  git -C "$d" worktree list --porcelain | grep -q 'g-live' \
    || { echo "the live checkout's registration disappeared from git's list"; return 1; }
}

case_gc_doctor_agree() {
  # The two views come from ONE classifier: what doctor reports as reappable is
  # exactly what gc classifies as removable, and neither suggests a manual
  # `worktree remove` any more.
  local d doc dry out2
  d="$(gc_repo)" || return 1
  doc="$(wt_cli "$d" doctor)" || return 1
  dry="$(wt_cli "$d" worktree gc --dry-run)" || return 1
  printf 'doctor:\n%s\ngc:\n%s\n' "$doc" "$dry"
  grep -q "stale: g-merged (feature/g-merged is integrated" <<< "$doc" || { echo "doctor: integrated worktree not reported"; return 1; }
  grep -q "dirty: g-dirty" <<< "$doc" || { echo "doctor: dirty worktree not reported"; return 1; }
  grep -q "aged: g-aged" <<< "$doc" || { echo "doctor: aged worktree not reported"; return 1; }
  grep -q "aged: g-ancient" <<< "$doc" || { echo "doctor: the old stale-lock class is not simply aged any more"; return 1; }
  if grep -q "run: worktree remove" <<< "$doc"; then
    echo "doctor still tells the main agent to remove worktrees by hand"; return 1
  fi
  for fid in g-merged g-aged g-ancient; do
    grep -Eq "(would remove ${fid}|aged ${fid} \(would remove\))" <<< "$dry" \
      || { echo "gc does not class $fid as removable, but doctor does"; return 1; }
  done
  for fid in g-dirty g-live g-waiting; do
    if grep -Eq "(would remove ${fid}|aged ${fid} \(would remove\))" <<< "$dry"; then
      echo "gc would remove $fid, which doctor keeps"; return 1
    fi
  done
  # a brand-new area is live, not integrated: create + gc must not eat the child's
  # workspace before its first commit — its tip is main's tip and only main's
  # reflog could tell that apart from a fast-forward it just swallowed
  wt_cli "$d" worktree create --feature-id g-fresh >/dev/null || return 1
  dry="$(wt_cli "$d" worktree gc --dry-run)" || return 1
  grep -q "waiting g-fresh; .*reflog does not name it" <<< "$dry" \
    || { echo "gc treats a brand-new (empty) live area as merged: $dry"; return 1; }
  out2="$(wt_cli "$d" worktree gc)" || return 1
  [ -d "$d/.worktrees/g-fresh" ] || { echo "gc reaped a live, not-yet-committed area: $out2"; return 1; }
  return 0
}

case_gc_outside_repo() {
  # Not a repo: a parenthesised marker (the hook keys on it to skip injection),
  # exit 0, and nothing created.
  local d out rc=0
  d="$(mktemp -d)" || return 1
  TMP_DIRS+=("$d")
  out="$(cd "$d" && python3 "$SKILL_DIR/scripts/orch-lite" worktree gc)" || rc=$?
  [ "$rc" -eq 0 ] || { echo "gc outside a repo must exit 0, got $rc: $out"; return 1; }
  grep -q "^(gc: not a repo)" <<< "$out" || { echo "expected the (gc: not a repo) marker, got: $out"; return 1; }
  [ -z "$(ls -A "$d")" ] || { echo "gc created something outside a repo: $(ls -A "$d")"; return 1; }
}

case_gc_ff_only_reaped() {
  # THE bug the reflog rule fixes: `git merge --ff-only` leaves the feature tip
  # exactly on main's tip — ancestry alone cannot tell that checkout apart from a
  # freshly created one. main's REFLOG records the merge, so gc reaps it.
  local d out
  d="$(wt_repo)" || return 1
  wt_cli "$d" worktree create --feature-id g-ff >/dev/null || return 1
  printf 'ff work\n' > "$d/.worktrees/g-ff/a.txt" || return 1
  git -C "$d/.worktrees/g-ff" add a.txt || return 1
  git -C "$d/.worktrees/g-ff" -c user.name=g-ff -c user.email=g@l commit -q -m "ff work" || return 1
  ( cd "$d" && git merge -q --ff-only feature/g-ff ) || return 1
  [ "$(git -C "$d" rev-parse main)" = "$(git -C "$d" rev-parse feature/g-ff)" ] \
    || { echo "the --ff-only merge did not put main on the branch tip — fixture broken"; return 1; }
  out="$(wt_cli "$d" worktree gc --dry-run)" || return 1
  printf '%s\n' "$out"
  grep -q "would remove g-ff (integrated); feature/g-ff is integrated: main's reflog records the merge" <<< "$out" \
    || { echo "the ff-only integration is not read from main's reflog: $out"; return 1; }
  out="$(wt_cli "$d" worktree gc)" || return 1
  printf '%s\n' "$out"
  [ ! -d "$d/.worktrees/g-ff" ] || { echo "gc kept a checkout main already fast-forwarded into itself"; return 1; }
  grep -q "removed g-ff (integrated)" <<< "$out" || { echo "gc did not report the ff-only reaping"; return 1; }
  git -C "$d" rev-parse -q --verify refs/heads/feature/g-ff >/dev/null \
    || { echo "gc deleted the branch without --branches"; return 1; }
}

case_gc_fresh_at_tip_kept() {
  # The other half of the same rule: a freshly created checkout whose tip EQUALS
  # main's tip and whose fid is absent from main's reflog is a child that has not
  # committed yet — an in-flight checkout, kept.
  local d out
  d="$(wt_repo)" || return 1
  wt_cli "$d" worktree create --feature-id g-newborn >/dev/null || return 1
  [ "$(git -C "$d" rev-parse main)" = "$(git -C "$d" rev-parse feature/g-newborn)" ] \
    || { echo "the fresh branch does not sit on main's tip — fixture broken"; return 1; }
  if git -C "$d" log -g --format=%gs main | grep -q "g-newborn"; then
    echo "main's reflog already names g-newborn — fixture broken"; return 1
  fi
  out="$(wt_cli "$d" worktree gc --dry-run)" || return 1
  printf '%s\n' "$out"
  grep -q "waiting g-newborn; .*reflog does not name it" <<< "$out" \
    || { echo "the fresh at-tip checkout was not classified as in flight: $out"; return 1; }
  out="$(wt_cli "$d" worktree gc)" || return 1
  printf '%s\n' "$out"
  [ -d "$d/.worktrees/g-newborn" ] \
    || { echo "gc reaped a fresh checkout sitting on main's tip"; return 1; }
  git -C "$d" worktree list --porcelain | grep -q 'g-newborn' \
    || { echo "the fresh checkout lost its worktree registration"; return 1; }
}

case_gc_no_record_fail_safe() {
  # Fail-safe direction: with the integration record unavailable
  # (core.logAllRefUpdates=false and main's reflog gone), a checkout git's
  # ancestry cannot distinguish from a fast-forward is KEPT and REPORTED —
  # gc never reaps on a signal that is not there.
  local d out
  d="$(wt_repo)" || return 1
  git -C "$d" config core.logAllRefUpdates false || return 1
  rm -rf "$d/.git/logs" || return 1
  wt_cli "$d" worktree create --feature-id g-blind >/dev/null || return 1
  printf 'blind work\n' > "$d/.worktrees/g-blind/a.txt" || return 1
  git -C "$d/.worktrees/g-blind" add a.txt || return 1
  git -C "$d/.worktrees/g-blind" -c user.name=g-blind -c user.email=g@l commit -q -m "blind work" || return 1
  ( cd "$d" && git merge -q --ff-only feature/g-blind ) || return 1
  out="$(wt_cli "$d" worktree gc --dry-run)" || return 1
  printf '%s\n' "$out"
  grep -Eq "waiting g-blind; .*integration record is unreadable" <<< "$out" \
    || { echo "the missing record was neither honoured nor reported: $out"; return 1; }
  out="$(wt_cli "$d" worktree gc)" || return 1
  printf '%s\n' "$out"
  [ -d "$d/.worktrees/g-blind" ] \
    || { echo "gc reaped on a missing signal — the fail-safe direction must keep"; return 1; }
  git -C "$d" rev-parse -q --verify refs/heads/feature/g-blind >/dev/null \
    || { echo "gc deleted the branch of the kept checkout"; return 1; }
}

gc_path_locked() {  # $1=repo, $2=worktree path: does git still report a lock on it?
  git -C "$1" worktree list --porcelain \
    | grep -A3 "^worktree $2\$" | grep -q "^locked"
}

case_gc_locked_upgrade() {
  # The upgrade case: the published 1.4.0 `worktree create` LOCKED every checkout it
  # made, and git refuses to remove a locked tree. gc releases such a foreign lock,
  # reaps the integrated checkout, and reports it ONCE — never "removed" and "could
  # not remove" in the same run. A DIRTY locked tree is never removed and never
  # unlocked: the unlock belongs to the removal path only.
  local d out
  d="$(wt_repo)" || return 1
  wt_cli "$d" worktree create --feature-id g-oldlock >/dev/null || return 1
  printf 'old version work\n' > "$d/.worktrees/g-oldlock/a.txt" || return 1
  git -C "$d/.worktrees/g-oldlock" add a.txt || return 1
  git -C "$d/.worktrees/g-oldlock" -c user.name=g-oldlock -c user.email=g@l commit -q -m "1.4.0 work" || return 1
  # exactly the lock 1.4.0 put on it (its WORKTREE_LOCK_REASON was "orch-lite")
  git -C "$d" worktree lock "$d/.worktrees/g-oldlock" --reason orch-lite || return 1
  gc_path_locked "$d" "$d/.worktrees/g-oldlock" \
    || { echo "fixture broken: the checkout is not locked the way 1.4.0 locked it"; return 1; }
  ( cd "$d" && git -c user.name=t -c user.email=t@l merge -q --ff-only feature/g-oldlock ) || return 1

  # and a dirty one under the same lock, to be left completely alone
  wt_cli "$d" worktree create --feature-id g-dirtylock >/dev/null || return 1
  printf 'scratch\n' > "$d/.worktrees/g-dirtylock/scratch.txt" || return 1
  git -C "$d" worktree lock "$d/.worktrees/g-dirtylock" --reason orch-lite || return 1

  out="$(wt_cli "$d" worktree gc --dry-run)" || return 1
  grep -q "would remove g-oldlock (integrated)" <<< "$out" \
    || { echo "--dry-run does not class the locked checkout as removable: $out"; return 1; }
  [ -d "$d/.worktrees/g-oldlock" ] || { echo "--dry-run removed the locked checkout"; return 1; }
  gc_path_locked "$d" "$d/.worktrees/g-oldlock" \
    || { echo "--dry-run released a lock it only reported"; return 1; }

  out="$(wt_cli "$d" worktree gc)" || { echo "gc exited non-zero on a locked checkout: $out"; return 1; }
  printf '%s\n' "$out"
  [ ! -d "$d/.worktrees/g-oldlock" ] \
    || { echo "gc kept a locked checkout that main already integrated"; return 1; }
  [ "$(grep -c 'removed g-oldlock' <<< "$out")" -eq 1 ] \
    || { echo "the removed line must appear exactly once: $out"; return 1; }
  if grep -q "could not remove" <<< "$out"; then
    echo "gc still reports a failed removal for a locked tree"; return 1
  fi
  grep -q "^gc: removed 1 (integrated)" <<< "$out" \
    || { echo "the summary line does not count the reaped checkout: $out"; return 1; }
  if grep -q "failed" <<< "$out"; then
    echo "the summary counts a successfully reaped checkout as a failure: $out"; return 1
  fi
  git -C "$d" rev-parse -q --verify refs/heads/feature/g-oldlock >/dev/null \
    || { echo "gc deleted the branch without --branches"; return 1; }
  [ -d "$d/.worktrees/g-dirtylock" ] || { echo "gc removed a DIRTY locked tree"; return 1; }
  [ -f "$d/.worktrees/g-dirtylock/scratch.txt" ] || { echo "gc discarded uncommitted work"; return 1; }
  gc_path_locked "$d" "$d/.worktrees/g-dirtylock" \
    || { echo "gc unlocked the dirty tree it must never touch"; return 1; }
  return 0
}

# --- session-init: the SessionStart gc pass (1.4.0) -------------------------

case_si_gc_line() {
  # One summary line, injected verbatim, and the integrated checkout really is
  # reaped by the hook: this is the enforcement that replaced the T2 rule.
  local d json
  d="$(gc_repo)" || return 1
  json="$(cd "$d" && printf '{}' | env ORCH_LITE_GC=1 python3 "$SKILL_DIR/hooks/session-init.py")" || return 1
  python3 - "$json" "$d" <<'PY'
import json, pathlib, sys
ctx = json.loads(sys.argv[1])["additionalContext"]
lines = [l for l in ctx.splitlines() if l.startswith("gc: ")]
assert len(lines) == 1, f"expected exactly one gc summary line, got {len(lines)}: {lines}"
line = lines[0]
assert "integrated" in line, f"summary does not mention the integrated reaping: {line}"
assert "kept 1 (dirty)" in line, f"summary lost the dirty worktree: {line}"
assert "gc --branches" in line, f"summary does not offer the branch pass: {line}"
d = sys.argv[2]
assert not pathlib.Path(d, ".worktrees", "g-merged").exists(), "the hook did not reap the integrated worktree"
assert pathlib.Path(d, ".worktrees", "g-dirty", "scratch.txt").exists(), "the hook destroyed uncommitted work"
assert pathlib.Path(d, ".worktrees", "g-live").exists(), "the hook reaped a live, unintegrated checkout"
PY
}

case_si_gc_not_a_repo() {
  # Outside a repository the CLI prints the parenthesised marker; the hook must
  # inject NO gc line (a random session start is not a place to advertise it).
  local d json
  d="$(mktemp -d)" || return 1
  TMP_DIRS+=("$d")
  json="$(cd "$d" && printf '{}' | env ORCH_LITE_GC=1 python3 "$SKILL_DIR/hooks/session-init.py")" || return 1
  printf '%s\n' "$json" | python3 -c '
import json, sys
ctx = json.load(sys.stdin)["additionalContext"]
gc = [l for l in ctx.splitlines() if l.startswith("gc: ")]
assert not gc, f"a gc line leaked into a non-repo session: {gc}"
assert "not a repo" in ctx, "the Health section should still degrade to its marker"
'
}

case_si_gc_kill_switch() {
  # ORCH_LITE_GC=0 (what the harness exports globally) keeps the hook purely
  # observational even inside a repo full of reapable checkouts — the reason the
  # suite can run session-init against the real tree at all.
  local d json
  d="$(gc_repo)" || return 1
  json="$(cd "$d" && printf '{}' | env ORCH_LITE_GC=0 python3 "$SKILL_DIR/hooks/session-init.py")" || return 1
  python3 - "$json" "$d" <<'PY'
import json, pathlib, sys
ctx = json.loads(sys.argv[1])["additionalContext"]
gc = [l for l in ctx.splitlines() if l.startswith("gc: ")]
assert not gc, f"the kill switch did not silence the gc line: {gc}"
d = sys.argv[2]
assert pathlib.Path(d, ".worktrees", "g-merged").exists(), "a disabled gc pass still removed a worktree"
PY
}

case_si_gc_crash() {
  # A gc pass that explodes must not break SessionStart: the CLI is patched to
  # raise inside gc, and the payload must still be one valid JSON object with
  # the contract sections intact and a single human note where gc reported.
  local d json
  d="$(fresh_copy)" || return 1
  python3 - "$d/scripts/orch-lite" <<'PY'
import sys
path = sys.argv[1]
src = open(path).read()
needle = "    older_than = max(0, int(args.older_than))"
assert needle in src, "gc body anchor moved; update this case"
open(path, "w").write(src.replace(needle, '    raise RuntimeError("injected gc crash")\n' + needle, 1))
PY
  # The copy has to BE a repository: gc returns before classifying anything
  # outside one, and the injected raise sits past that guard.
  ( cd "$d" && git init -q . && git -c user.name=t -c user.email=t@t commit -q --allow-empty -m base ) || return 1
  json="$(cd "$d" && printf '{}' | env ORCH_LITE_GC=1 python3 hooks/session-init.py)" || return 1
  python3 - "$json" <<'PY'
import json, sys
raw = sys.argv[1]
ctx = json.loads(raw)["additionalContext"]
assert "[orch-lite]" in ctx
assert "Request Routing" in ctx, "a gc crash must not take the contract sections with it"
assert "Traceback" not in ctx and 'File "' not in ctx, "a traceback reached the payload"
gc = [l for l in ctx.splitlines() if l.startswith("gc: ")]
assert len(gc) == 1, f"expected exactly one human gc note, got {gc}"
assert "skipped" in gc[0], f"the crash note is not a human line: {gc[0]}"
PY
}

# --- CLI: `repo` — the code-enforced git-init rules ---

case_repo_new_project() {
  # A new project directory (has files, no repository anywhere) -> the repo
  # is initialized, .gitignore keeps its content and gains the .worktrees/
  # rule plus the secret safety net, and the user's project files ARE
  # committed as the baseline — so a work area checks them out and every
  # subsequent edit is trackable. Credential-like files (.env*) are kept out
  # by the safety net even when the user has no .gitignore of their own.
  local d out
  d="$(mktemp -d)" || return 1
  TMP_DIRS+=("$d")
  printf 'app code\n' > "$d/app.py"
  printf 'SECRET=1\n' > "$d/.env"
  printf 'node_modules\n' > "$d/.gitignore"
  out="$(cd "$d" && python3 "$SKILL_DIR/scripts/orch-lite" repo)" \
    || { echo "repo init failed: $out"; return 1; }
  grep -q "Repository initialized: $d" <<< "$out" || { echo "init line missing: $out"; return 1; }
  [ -d "$d/.git" ] || { echo "no repository was created"; return 1; }
  # .gitignore: the original content survives, the rules are appended
  grep -qxF "node_modules" "$d/.gitignore" || { echo "the original .gitignore content was lost"; return 1; }
  grep -qxF ".worktrees/" "$d/.gitignore" || { echo "the .worktrees/ rule was not added"; return 1; }
  grep -qxF ".env*" "$d/.gitignore" || { echo "the secret safety net was not written"; return 1; }
  # the user's project file IS tracked (the whole point: work areas can
  # check it out, and later edits are trackable)
  git -C "$d" ls-files --error-unmatch app.py >/dev/null 2>&1 \
    || { echo "the user's project file is NOT tracked — work areas would be empty of it"; return 1; }
  git -C "$d" show --stat --oneline HEAD | grep -q "app.py" \
    || { echo "the user's project file is missing from the baseline commit"; return 1; }
  # the credential file is kept out by the safety net
  git -C "$d" ls-files --error-unmatch .env >/dev/null 2>&1 \
    && { echo "the credential file was committed — the safety net failed"; return 1; }
  # a baseline commit exists (git worktree add needs a valid commit)
  git -C "$d" rev-parse --verify --quiet HEAD >/dev/null || { echo "no baseline commit"; return 1; }
  # the worktree checks out the user's code
  (cd "$d" && python3 "$SKILL_DIR/scripts/orch-lite" worktree create --feature-id probe-1 >/dev/null) \
    || { echo "worktree create failed"; return 1; }
  [ -f "$d/.worktrees/probe-1/app.py" ] \
    || { echo "the worktree is empty of the user's code — the baseline did not include it"; return 1; }
  [ ! -f "$d/.worktrees/probe-1/.env" ] \
    || { echo "the credential file leaked into the worktree"; return 1; }
  (cd "$d" && python3 "$SKILL_DIR/scripts/orch-lite" worktree remove --feature-id probe-1 --force >/dev/null) \
    || { echo "worktree cleanup failed"; return 1; }
}

case_repo_idempotent() {
  # Running it again reuses the repository and does NOT append a second
  # .worktrees/ rule.
  local d out
  d="$(wt_repo)" || return 1
  out="$(cd "$d" && python3 "$SKILL_DIR/scripts/orch-lite" repo)" \
    || { echo "repo on an existing repository failed: $out"; return 1; }
  grep -q "reused existing repository" <<< "$out" || { echo "reuse line missing: $out"; return 1; }
  [ "$(grep -c "^\.worktrees/$" "$d/.gitignore" 2>/dev/null || echo 0)" -le 1 ] \
    || { echo "the .worktrees/ rule was appended twice"; return 1; }
  out="$(cd "$d" && python3 "$SKILL_DIR/scripts/orch-lite" repo)" \
    || { echo "the second repo run failed: $out"; return 1; }
  grep -q "already present" <<< "$out" || { echo "the second run should not append the rule: $out"; return 1; }
  [ "$(grep -c "^\.worktrees/$" "$d/.gitignore" 2>/dev/null || echo 0)" -le 1 ] \
    || { echo "the .worktrees/ rule was appended twice"; return 1; }
}

case_repo_workspace_guard() {
  # A directory holding existing child repositories is a WORKSPACE, not a
  # project: no repository may be created there.
  local d out rc=0
  d="$(mktemp -d)" || return 1
  TMP_DIRS+=("$d")
  git -C "$d" init -q proj-a || return 1
  git -C "$d" init -q proj-b || return 1
  printf 'x\n' > "$d/README.md"
  out="$(cd "$d" && python3 "$SKILL_DIR/scripts/orch-lite" repo 2>&1)" || rc=$?
  [ "$rc" -ne 0 ] || { echo "a workspace must not be initialized: $out"; return 1; }
  grep -q "workspace" <<< "$out" || { echo "expected a workspace report: $out"; return 1; }
  [ ! -d "$d/.git" ] || { echo "a repository was created in a workspace — bug"; return 1; }
}

case_repo_empty_dir() {
  # An empty directory is not unambiguously a project root -> report, do not
  # initialize.
  local d out rc=0
  d="$(mktemp -d)" || return 1
  TMP_DIRS+=("$d")
  out="$(cd "$d" && python3 "$SKILL_DIR/scripts/orch-lite" repo 2>&1)" || rc=$?
  [ "$rc" -ne 0 ] || { echo "an empty directory must not be initialized: $out"; return 1; }
  grep -q "not clear" <<< "$out" || { echo "expected a 'not clear' report: $out"; return 1; }
  [ ! -d "$d/.git" ] || { echo "a repository was created in an empty dir — bug"; return 1; }
}

case_repo_parent_repo() {
  # A directory inside an existing repository -> that repository is reused;
  # NO nested repository is created.
  local d out
  d="$(wt_repo)" || return 1
  mkdir -p "$d/sub" || return 1
  printf 'x\n' > "$d/sub/file.txt"
  out="$(cd "$d/sub" && python3 "$SKILL_DIR/scripts/orch-lite" repo)" \
    || { echo "repo in a subdirectory of a repository failed: $out"; return 1; }
  grep -q "reused existing repository" <<< "$out" || { echo "the parent repository must be reused: $out"; return 1; }
  [ ! -d "$d/sub/.git" ] || { echo "a NESTED repository was created — bug"; return 1; }
}

case_repo_no_commit() {
  # A repository without any commit cannot host a worktree -> report clearly
  # instead of failing later in `worktree create`.
  local d out rc=0
  d="$(mktemp -d)" || return 1
  TMP_DIRS+=("$d")
  git -C "$d" init -q -b main || return 1
  printf 'x\n' > "$d/file.txt"
  out="$(cd "$d" && python3 "$SKILL_DIR/scripts/orch-lite" repo 2>&1)" || rc=$?
  [ "$rc" -ne 0 ] || { echo "a commit-less repository must be reported: $out"; return 1; }
  grep -q "no commit yet" <<< "$out" || { echo "expected a 'no commit yet' report: $out"; return 1; }
}

# --- CLI: project-root resolution (subdirectory + outside any repo) ---

case_wt_subdir_root() {
  # Invoked from a repository SUBDIRECTORY, the CLI must operate on the
  # repository root — the worktree lands in <repo>/.worktrees/, not in the
  # subdirectory, and the idempotent reuse recognizes it.
  local d out
  d="$(wt_repo)" || return 1
  mkdir -p "$d/sub/dir" || return 1
  out="$(cd "$d/sub/dir" && python3 "$SKILL_DIR/scripts/orch-lite" worktree create --feature-id login-fix)" \
    || { echo "create from a subdirectory failed: $out"; return 1; }
  grep -q "Worktree created: $d/.worktrees/login-fix" <<< "$out" \
    || { echo "the worktree must be created at the repo root: $out"; return 1; }
  [ -d "$d/.worktrees/login-fix" ] || { echo "worktree dir missing at the repo root"; return 1; }
  [ ! -d "$d/sub/dir/.worktrees" ] || { echo "a .worktrees dir was created in the subdirectory"; return 1; }
  # a second call from the subdirectory must be the idempotent reuse
  out="$(cd "$d/sub/dir" && python3 "$SKILL_DIR/scripts/orch-lite" worktree create --feature-id login-fix)" \
    || { echo "reuse from a subdirectory failed: $out"; return 1; }
  grep -q "^reused: $d/.worktrees/login-fix" <<< "$out" \
    || { echo "reuse from a subdirectory did not find the worktree: $out"; return 1; }
  # list from the subdirectory sees the same worktree
  out="$(cd "$d/sub/dir" && python3 "$SKILL_DIR/scripts/orch-lite" worktree list)" \
    || { echo "list from a subdirectory failed: $out"; return 1; }
  grep -q "login-fix  $d/.worktrees/login-fix" <<< "$out" \
    || { echo "list from a subdirectory did not see the worktree: $out"; return 1; }
}

case_wt_outside_repo() {
  # Outside any repository the CLI must fail with an explicit error and must
  # NOT create anything (no .git, no .worktrees) — it never guesses a project
  # root and never initializes a repository.
  local d out rc=0
  d="$(mktemp -d)" || return 1
  TMP_DIRS+=("$d")
  out="$(cd "$d" && python3 "$SKILL_DIR/scripts/orch-lite" worktree create --feature-id x 2>&1)" || rc=$?
  [ "$rc" -ne 0 ] || { echo "create outside a repo must fail: $out"; return 1; }
  grep -q "not inside one" <<< "$out" || { echo "expected an explicit 'not inside a repository' error: $out"; return 1; }
  [ -z "$(ls -A "$d")" ] || { echo "the CLI must not create anything outside a repo, found: $(ls -A "$d")"; return 1; }
}

case_wt_prepare_failure() {
  # A worktree that cannot be prepared must be an explicit, non-zero failure
  # with a "do not dispatch" guidance — never a silent success and never a
  # fallback to the primary tree.
  local d out rc=0
  d="$(wt_repo)" || return 1
  # a plain file where the worktree directory must go -> git worktree add fails
  printf 'blocker\n' > "$d/.worktrees" || return 1
  out="$(cd "$d" && python3 "$SKILL_DIR/scripts/orch-lite" worktree create --feature-id login-fix 2>&1)" || rc=$?
  [ "$rc" -ne 0 ] || { echo "a failed worktree preparation must exit non-zero: $out"; return 1; }
  grep -qi "worktree" <<< "$out" || { echo "expected a worktree failure message: $out"; return 1; }
  # the primary tree must be untouched: no feature branch, no worktree added
  git -C "$d" rev-parse -q --verify refs/heads/feature/login-fix >/dev/null \
    && { echo "a failed preparation must not create the feature branch"; return 1; }
  [ "$(git -C "$d" worktree list --porcelain | grep -c '^worktree ')" -eq 1 ] \
    || { echo "a failed preparation must not register a worktree"; return 1; }
}

# --- Python >= 3.9 parseability (the version guards' advertised minimum) ---

case_py39_parse() {
  # Every *.py (both hooks included) plus the extensionless scripts/orch-lite
  # must parse under the Python 3.9 grammar — older interpreters must hit the
  # hooks' one-line stderr guard / CLI's non-zero guard, never a SyntaxError
  # traceback. feature_version checks syntax only, which is exactly the guard
  # contract: the guard lines themselves run before any 3.10+ API use.
  python3 - <<'PY'
import ast, pathlib, sys
paths = sorted(set(pathlib.Path(".").glob("*/*.py")))
paths.append(pathlib.Path("scripts/orch-lite"))
names = {p.name for p in paths}
assert {"dispatch-validate.py", "session-init.py"} <= names, f"hooks missing from collection: {names}"
for p in paths:
    try:
        ast.parse(p.read_text(), filename=str(p), feature_version=(3, 9))
    except SyntaxError as e:
        sys.exit(f"{p}: not Python-3.9 parseable: {e}")
print(f"{len(paths)} files parse under the Python 3.9 grammar")
PY
}

# --- 1.3.0 deleted-mechanism sweep over the user-facing artifacts ---

case_no_deleted_mechanism_refs() {
  # 1.3.0 deleted the state file (.orch-lite/index.json, features.json,
  # memory.json, hook-policy.json), the index/memory/init CLI groups, the
  # task_id field, the dispatch role/reuses fields, the SubagentStart hook,
  # doctor's --compare-dir check and references/01-judgment.md. A surviving
  # mention in a user-facing artifact is rot: it advertises a mechanism that
  # no longer exists. Three such drifts reached the 1.3.2 line before this
  # pin existed -- maintenance.md's session-init row ("idempotent `init` +
  # inject `index list`") and its --compare-dir paragraph, plus the Codex
  # defaultPrompt's "index + worktrees" -- all the same failure family as the
  # manifest descriptions advertising three routing states.
  #
  # Later removal swept here too: the non-Claude host plugin manifest
  # directories (.codex-plugin/, .qoder-plugin/) are deleted; installs
  # create/adapt those host manifests per INSTALL.md. Neither directory nor
  # references to them may return. The .claude-plugin/ marketplace/plugin
  # manifest ships for ZCode/Claude-style discovery and must stay present.
  #
  # Dated history is NOT swept: DEVLOG.md, CHANGELOG.md and
  # docs/plan-1-3-0.md describe 1.3.0 in the past tense and must stay true to
  # their dates. Everything else that ships to a reader is.
  #
  # DELIBERATELY NOT PINNED. Each of these has a legitimate live mention, so a
  # pattern for it would fail on correct prose -- reported, not forced:
  #   * `reuses` -- SKILL.md states "no `reuses` field" as active protocol, and
  #     uses the plain English verb ("the child reuses conclusions"; "reuses an
  #     existing .worktrees/<fid>/") for the idempotent worktree create.
  #   * `.orch-lite/`, "state file", "memory" -- SKILL.md
  #     SKILL.md assert their absence in the present tense ("is never created").
  #   * bare `index` -- an ordinary English word ("indexed").
  #     Only the deleted CLI group and the deleted file names are pinned.
  # If a NEW dated-history doc is added later, add it to DATED_HISTORY here
  # rather than weakening a pattern.
  python3 - <<'PY'
import glob, pathlib, re, sys

DATED_HISTORY = {"DEVLOG.md", "CHANGELOG.md", "docs/plan-1-3-0.md"}

ARTIFACTS = sorted(
    (
        set(glob.glob("docs/*.md"))
        | set(glob.glob(".claude-plugin/*.json"))
        | set(glob.glob("skills/*/SKILL.md"))
        | {"README.md", "INSTALL.md"}
    )
    - DATED_HISTORY
)

for d in sorted(DATED_HISTORY):
    if not pathlib.Path(d).is_file():
        sys.exit(f"dated-history exclusion names a missing file: {d}")
missing = [a for a in ARTIFACTS if not pathlib.Path(a).is_file()]
if missing:
    sys.exit(f"artifact list is stale (missing): {missing}")
for rel in (".claude-plugin/marketplace.json", ".claude-plugin/plugin.json"):
    if not pathlib.Path(rel).is_file():
        sys.exit(f"shipped .claude-plugin manifest is missing: {rel}")
for rel in (".codex-plugin", ".qoder-plugin"):
    if pathlib.Path(rel).exists():
        sys.exit(f"deleted host plugin manifest directory is back: {rel}")

DEAD = {
    "state file .orch-lite/index.json": r"index\.json",
    "state file features.json": r"features\.json",
    "state file memory.json": r"memory\.json",
    "state file hook-policy.json": r"hook-policy\.json",
    "index CLI group (list|show|create|update)": r"\bindex\s+(list|show|create|update)\b",
    "task_id field": r"\btask_id\b",
    "\"index + worktrees\" phrasing": r"\bindex\s*\+\s*worktrees?\b",
    "SubagentStart hook": r"SubagentStart",
    "doctor --compare-dir check": r"--compare-dir",
    "deleted reference 01-judgment.md": r"01-judgment",
    "deleted reference 02-protocol.md": r"02-protocol",
    "deleted reference 03-state.md": r"03-state",
    "deleted references/ directory": r"references/",
    "deleted .codex-plugin directory": r"\.codex-plugin\b",
    "deleted .qoder-plugin directory": r"\.qoder-plugin\b",
}

hits = []
for name in ARTIFACTS:
    lines = pathlib.Path(name).read_text(encoding="utf-8").splitlines()
    for i, line in enumerate(lines, 1):
        for label, pat in DEAD.items():
            if re.search(pat, line):
                hits.append(f"{name}:{i} [{label}] {line.strip()[:110]}")

if hits:
    sys.exit(
        "mechanism(s) deleted in 1.3.0 still referenced in a user-facing "
        "artifact:\n  " + "\n  ".join(hits)
    )
print(f"{len(ARTIFACTS)} user-facing artifacts: no 1.3.0 deleted-mechanism token")
PY
}

# --- hook launcher (bin/orch-lite, 1.4.0) ---

# Run the launcher with PATH reduced to $1 (command-prefix assignment:
# bash resolves the command WORD in the unmodified environment, so first
# capture the sh path; the child `sh` and everything it looks up via
# `command -v` then see only the sandbox PATH — no python, no uv).
launcher_sandboxed() {  # $1=sandbox bin dir, $2=subcommand
  local sb_sh
  sb_sh="$(command -v sh)" || return 1
  PATH="$1" ORCH_LITE_PYTHON= "$sb_sh" bin/orch-lite "$2"
}

launcher_stub_dir() {  # echo a fresh empty dir registered for cleanup
  local d
  d="$(mktemp -d)" || return 1
  TMP_DIRS+=("$d")
  mkdir -p "$d/stub" || return 1
  printf '%s\n' "$d/stub"
}

launcher_make_stub() {  # $1=dir, $2=interpreter name — echoes a marker, ignores args
  printf '#!/bin/sh\necho STUB_INTERP=%s\n' "$2" > "$1/$2" || return 1
  chmod +x "$1/$2"
}

case_ln_syntax() {
  sh -n bin/orch-lite
}

case_ln_no_cr() {
  if grep -q $'\r' bin/orch-lite; then
    printf 'bin/orch-lite contains CR bytes (must be LF-only)\n'
    return 1
  fi
}

case_ln_stub_python3() {
  local bin out
  bin="$(launcher_stub_dir)" || return 1
  launcher_make_stub "$bin" python3 || return 1
  out="$(launcher_sandboxed "$bin" session-start)" || return 1
  case "$out" in
    *STUB_INTERP=python3*) : ;;
    *) printf 'python3 stub was not chosen: %s\n' "$out"; return 1 ;;
  esac
}

case_ln_stub_python() {
  local bin out
  bin="$(launcher_stub_dir)" || return 1
  launcher_make_stub "$bin" python || return 1
  out="$(launcher_sandboxed "$bin" session-start)" || return 1
  case "$out" in
    *STUB_INTERP=python*) : ;;
    *) printf 'python stub was not chosen: %s\n' "$out"; return 1 ;;
  esac
}

case_ln_fail_open() {
  local bin out rc
  bin="$(launcher_stub_dir)" || return 1  # empty PATH: no python3/python/uv
  out="$(launcher_sandboxed "$bin" session-start 2>/dev/null)" && rc=0 || rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'missing interpreter must fail open with exit 0, got %s\n' "$rc"
    return 1
  fi
  printf '%s' "$out" | python3 -c '
import json, sys
d = json.load(sys.stdin)
ctx = d["hookSpecificOutput"]["additionalContext"]
assert ctx.strip(), "fail-open warning has empty additionalContext"
'
}

case_ln_hooks_manifest_launcher() {
  # Regression guard: a bare interpreter command in the manifest is exactly
  # the 1.3.x failure mode (exit 127 on hosts whose bash PATH has no python).
  if grep -nE '"command[Ww]*"[[:space:]]*:[[:space:]]*"(/usr/bin/)?python[3]?[[:space:]]' hooks/hooks.json; then
    printf 'hooks/hooks.json still names a bare interpreter command\n'
    return 1
  fi
  grep -F 'orch-lite\" session-start' hooks/hooks.json >/dev/null || {
    printf 'SessionStart does not call the launcher\n'; return 1; }
  grep -F 'orch-lite\" pre-tool-use' hooks/hooks.json >/dev/null || {
    printf 'PreToolUse does not call the launcher\n'; return 1; }
  # 1.4.0: the janitor is a hook event too, so cleanup needs no memorized step.
  python3 - hooks/hooks.json <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
groups = d["hooks"].get("SubagentStop")
assert groups, "SubagentStop is not in the manifest (gc must run without being asked)"
hooks = groups[0]["hooks"]
assert len(groups) == 1 and len(hooks) == 1, "SubagentStop must hold exactly one hook"
h = hooks[0]
assert h["type"] == "command"
assert h["command"].endswith('bin/orch-lite" gc'), h["command"]
assert h["command"].startswith('sh "'), h["command"]
assert h["commandWindows"].endswith('bin/orch-lite.cmd" gc'), h["commandWindows"]
assert h["timeout"] == 15, h["timeout"]
assert "matcher" not in groups[0], "SubagentStop fires on every child stop; a matcher narrows it"
PY
}

case_ln_launcher_e2e() {
  # Real interpreter end-to-end: the deny exit code (2) must survive exec.
  local ev rc
  ev="$(agent_event Agent "$(fenced_prompt "$PKG_OK")" true)"
  printf '%s' "$ev" | sh bin/orch-lite pre-tool-use >/dev/null 2>&1 && rc=0 || rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'valid package via launcher: expected exit 0, got %s\n' "$rc"
    return 1
  fi
  ev="$(agent_event Agent "$(fenced_prompt '{"objective": "o", "acceptance_criteria": ["a"]}')" true)"
  printf '%s' "$ev" | sh bin/orch-lite pre-tool-use >/dev/null 2>&1 && rc=0 || rc=$?
  if [ "$rc" -ne 2 ]; then
    printf 'invalid dispatch (missing feature_id) via launcher: expected exit 2, got %s\n' "$rc"
    return 1
  fi
}

case_ln_gc_passthrough() {
  # The third subcommand is a front door to the CLI, not a second
  # implementation: `launcher gc --dry-run` must reach
  # `scripts/orch-lite worktree gc --dry-run` through the same interpreter
  # search, keep the flags, and propagate the exit code.
  local d out rc
  d="$(wt_repo)" || return 1
  out="$(cd "$d" && sh "$SKILL_DIR/bin/orch-lite" gc --dry-run)" || rc=$?
  rc="${rc:-0}"
  [ "$rc" -eq 0 ] || { printf 'launcher gc exited %s: %s\n' "$rc" "$out"; return 1; }
  printf '%s\n' "$out" | grep -q "DRY RUN, nothing changes" \
    || { printf 'the --dry-run flag did not survive the launcher: %s\n' "$out"; return 1; }
  printf '%s\n' "$out" | grep -q "^gc (dry-run): " \
    || { printf 'no gc summary reached the caller: %s\n' "$out"; return 1; }
  # and the flags really are forwarded, not swallowed: --branches changes the
  # branch sentence in the dry-run output
  out="$(cd "$d" && sh "$SKILL_DIR/bin/orch-lite" gc --dry-run --branches)" || return 1
  printf '%s\n' "$out" | grep -q "archiv" \
    || { printf '--branches did not reach the CLI: %s\n' "$out"; return 1; }
}

case_ln_cmd_twin() {
  # bin/orch-lite.cmd is the same contract on cmd.exe: it must stay CRLF-pure
  # (goto/label parsing breaks on LF), carry the same three subcommands, and
  # route gc to scripts\orch-lite exactly like the sh launcher.
  local cmd total crlf
  cmd="bin/orch-lite.cmd"
  total="$(wc -l < "$cmd")"
  crlf="$(grep -c "$(printf '\r$')" "$cmd" || true)"
  [ "${crlf:-0}" -eq "$total" ] || {
    printf '%s is not CRLF-pure (%s of %s lines)\n' "$cmd" "$crlf" "$total"; return 1; }
  local sub
  for sub in session-start pre-tool-use gc; do
    grep -qi "if /I \"%~1\"==\"$sub\"" "$cmd" || {
      printf 'cmd launcher is missing the %s subcommand\n' "$sub"; return 1; }
  done
  grep -qi 'scripts\\orch-lite' "$cmd" || {
    printf 'cmd launcher does not route gc to scripts\\orch-lite\n'; return 1; }
  grep -q 'EXTRA' "$cmd" || {
    printf 'cmd launcher drops the extra gc flags\n'; return 1; }
  # The sh twin must carry the same map; the two files drift together or not at all.
  for sub in session-start pre-tool-use gc; do
    grep -q "  $sub)" bin/orch-lite || {
      printf 'sh launcher is missing the %s subcommand\n' "$sub"; return 1; }
  done
}

# --- run everything ---

run_case "FM.1   SKILL.md YAML frontmatter parses"        case_fm_parse
run_case "HK.1    hooks.json strict schema: parses, no extra top-level keys" case_hooks_manifest
run_case "1.1    standard JSON package complete -> pass"   case_1_1
run_case "1.2    non-JSON text with feature_id + handbook -> pass" case_1_2
run_case "1.3    malformed JSON with recognizable info -> pass" case_1_3
run_case "1.4    missing feature_id -> block"             case_1_4
run_case "1.5    invalid feature_id slug -> block"        case_1_5
run_case "1.6    missing handbook path -> block"          case_1_6
run_case "1.7    handbook not first instruction -> pass"  case_1_7
run_case "1.8    read-only task with no worktree -> pass" case_1_8
run_case "1.9    worktree path mismatch -> block"         case_1_9
run_case "1.10   worktree dir missing -> block"           case_1_10
run_case "1.11   worktree branch mismatch -> block"       case_1_11
run_case "1.12   worktree dir exists + branch matches -> pass" case_1_12
run_case "1.13   repo subdirectory with worktree at root -> pass" case_1_13
run_case "1.14   incidental IDs/paths in prose not config -> block" case_1_14
run_case "1.15   background flag absent/false/true ignored -> pass" case_1_15
run_case "1.16   retired instance_id ignored -> allow"    case_1_16
run_case "1.17   Task alias + valid package -> allow"     case_1_17
run_case "1.18   description != feature_id / absent -> allow" case_1_18
run_case "1.19   malformed stdin -> fail-open exit 0"     case_1_19
run_case "1.20   dispatch-validate broken shapes"         case_1_20
run_case "1.21   key/value fallback extracts worktree -> pass" case_1_21
run_case "GATE   GATE_NOTICE describes real checks, no format enforcement" case_gate_notice
run_case "ROUTE  Step 0 routing line is a MUST (B), three states" case_route_must
run_case "ISO    write task -> worktree; read-only -> none; no primary-tree fallback" case_isolation_rules
run_case "GIT    executor bootstrap: reuse-first, safe init, no .gitignore overwrite" case_git_bootstrap_rules
run_case "3.3    missing Request Routing -> fallback"     case_3_3
run_case "3.6    missing Dispatch Package -> fallback"    case_3_6
run_case "3.5    contract sections byte-identical + Main Agent Loop injected" case_3_5
run_case "audit  session-init garbage stdin -> exit 0"    case_si_garbage_stdin
run_case "audit  session-init empty stdin -> exit 0"      case_si_empty_stdin
run_case "audit  session-init missing CLI -> exit 0"      case_si_audit_no_cli
run_case "audit  session-init missing SKILL.md -> exit 0" case_si_audit_no_skillmd
run_case "3.7    session-init unwritable cwd -> fallback, exit 0" case_si_unwritable_cwd
run_case "3.8    CLI unwritable cwd: doctor human line"   case_cli_unwritable_cwd
run_case "doctor main-violation: direct flagged, merged clean" case_doctor
run_case "doctor main-violation: CURRENT slug shape flagged, human not flagged" case_doctor_slug_author
run_case "PY39  every python file parses as 3.9 (hooks + CLI)"  case_py39_parse
run_case "DRIFT 1.3.0 deleted mechanisms absent from user-facing artifacts" case_no_deleted_mechanism_refs
run_case "WT.1   worktree create: new worktree + branch from main" case_wt_create_new
run_case "WT.2   worktree create: idempotent reuse (reused + real path + note)" case_wt_create_idempotent
run_case "WT.3   worktree create: branch checked out elsewhere -> feature busy" case_wt_create_busy
run_case "WT.4   worktree list: grouped rows, clean/dirty (pure git)" case_wt_list
run_case "WT.5   worktree remove: refuses dirty, --force removes, branch kept" case_wt_remove
run_case "WT.6   worktree merge: clean merge into main, branch kept, gc reaps the integrated checkout" case_wt_merge
run_case "WT.6b  worktree merge is pure: reflog witness recorded, checkout kept" case_wt_merge_reflog_witness
run_case "WT.6c  worktree merge on a dirty checkout: uncommitted work survives" case_wt_merge_dirty_kept
run_case "GC.1   gc --dry-run: every class classified, nothing changes" case_gc_dry_run
run_case "GC.2   gc: integrated+aged reaped, dirty/waiting/stray kept, no branch deleted, ends with prune" case_gc_removes_only_disposable
run_case "GC.3   gc --older-than moves the retention window (unintegrated checkouts only)" case_gc_retention_window
run_case "GC.4   gc --branches: integrated branch -> archive/<fid> tag + delete, opt-in only" case_gc_branches
run_case "GC.5   gc prunes a hand-deleted checkout registration, branch untouched" case_gc_stray_prune
run_case "GC.6   doctor and gc agree (one classifier) and no manual-remove advice" case_gc_doctor_agree
run_case "GC.7   gc outside a repo: exit 0, marker line, nothing created" case_gc_outside_repo
run_case "GC.8   gc reaps a --ff-only integration: main's reflog is the witness" case_gc_ff_only_reaped
run_case "GC.9   gc keeps a fresh checkout on main's tip: absence from the reflog means in flight" case_gc_fresh_at_tip_kept
run_case "GC.10  gc fail-safe: an unavailable integration record never reaps" case_gc_no_record_fail_safe
run_case "GC.11  gc reaps a checkout the published 1.4.0 left locked, reported once" case_gc_locked_upgrade
run_case "SI.9   session-init runs gc at session start: one summary line, worktrees reaped" case_si_gc_line
run_case "SI.9b  ORCH_LITE_GC=0 keeps session-init read-only" case_si_gc_kill_switch
run_case "SI.10  session-init outside a repo injects no gc line" case_si_gc_not_a_repo
run_case "SI.11  a crashing gc pass cannot break session-init" case_si_gc_crash
run_case "WT.7   CLI from a repo subdirectory resolves the repo root" case_wt_subdir_root
run_case "WT.8   CLI outside any repo: explicit error, nothing created" case_wt_outside_repo
run_case "WT.9   worktree preparation failure: non-zero, primary tree untouched" case_wt_prepare_failure
run_case "REPO.1 repo: new project -> init, .gitignore preserved, user files committed as baseline, secrets kept out" case_repo_new_project
run_case "REPO.2 repo: idempotent, no duplicate .worktrees/ rule" case_repo_idempotent
run_case "REPO.3 repo: workspace of child repos -> not initialized" case_repo_workspace_guard
run_case "REPO.4 repo: empty dir (unclear root) -> not initialized" case_repo_empty_dir
run_case "REPO.5 repo: inside a parent repo -> reused, no nested repo" case_repo_parent_repo
run_case "REPO.6 repo: no commit yet -> reported, not silently accepted" case_repo_no_commit
run_case "LN.1   launcher: sh -n POSIX syntax clean"                  case_ln_syntax
run_case "LN.2   launcher: bin/orch-lite has no CR bytes"              case_ln_no_cr
run_case "LN.3   launcher: PATH with only python3 -> python3 chosen"  case_ln_stub_python3
run_case "LN.4   launcher: PATH with only python -> python chosen"    case_ln_stub_python
run_case "LN.5   launcher: no interpreter -> fail-open JSON, exit 0"  case_ln_fail_open
run_case "LN.6   hooks.json: launcher wired, no bare interpreter cmd" case_ln_hooks_manifest_launcher
run_case "LN.7   launcher e2e: valid package exit 0, invalid exit 2"  case_ln_launcher_e2e
run_case "LN.8   launcher gc: flags reach scripts/orch-lite worktree gc" case_ln_gc_passthrough
run_case "LN.9   launcher twins: same subcommand map, .cmd stays CRLF-pure" case_ln_cmd_twin

printf '%s\n' "${SUMMARY[@]}"
echo
printf '%d/%d cases passed\n' "$PASS_COUNT" "$CASE_COUNT"
if [ "$PASS_COUNT" -eq "$CASE_COUNT" ]; then
  echo "ALL PASS"
  exit 0
fi
echo "FAILURES: $((CASE_COUNT - PASS_COUNT))"
exit 1
