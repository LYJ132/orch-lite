#!/usr/bin/env bash
# tests/run.sh — executable counterpart of the manual matrix in tests/hooks.md.
#
# Self-contained: no network, no writes outside mktemp -d sandboxes (1.3.0 has
# no state file at all; session-init writes nothing and doctor is a pure read,
# so running session-init inside the repo is side-effect free).
#
# Git discovery is ceiling-restricted so the sandboxes are HERMETIC: a repo at
# an ancestor of $TMPDIR (e.g. a stray /tmp/.git left by an init run whose cwd
# was reset) must never be discovered inside a temp project — that exact leak
# is what broke 3.1 ("git not bootstrapped": init saw /tmp's repo and skipped
# bootstrapping). The ceiling dir itself is excluded from the upward walk.
export GIT_CEILING_DIRECTORIES="${TMPDIR:-/tmp}"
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

# Target contract (1.3.0): required fields are feature_id / objective /
# acceptance_criteria — role and reuses are deleted, task_id is gone.
PKG_OK='{"feature_id": "probe-1", "objective": "o", "acceptance_criteria": ["a"]}'
PKG_FID="probe-1"

# Handbook-first line every dispatch prompt must carry (v5 gate).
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
  ( cd "$1" && printf '%s' "$2" | python3 "$SKILL_DIR/hooks/dispatch-validate.py" 2>"$DV_ERR_FILE" )
  DV_RC=$?
  DV_STDOUT=""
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

# --- Hook 1: dispatch-validate (matrix 1.1–1.12, v4 exit-code contract) ---

case_1_1() { dv_run "$(agent_event Agent "$(fenced_prompt "$PKG_OK")" true)"; expect_pass; }

case_1_2() {
  local pkg='{"feature_id": "probe-1", "acceptance_criteria": ["a"]}'
  dv_run "$(agent_event Agent "$(fenced_prompt "$pkg")" true)"
  expect_deny "required field(s): objective"
}

case_1_3() {
  # 1.3.0: the slug rule is enforced — feature_id names the feature/<fid>
  # branch and the .worktrees/<fid> worktree, so a bad format denies.
  local pkg="{\"feature_id\": \"Bad_Branch!\", \"objective\": \"o\", \"acceptance_criteria\": [\"a\"]}"
  dv_run "$(agent_event Agent "$(fenced_prompt "$pkg")" true)"
  expect_deny "must match"
}

case_1_4() {
  dv_run "$(agent_event Agent "just prose, no fences here" true)"
  expect_deny "no \`\`\`json fenced block"
}

case_1_5() {
  dv_run "$(agent_event Agent "$(fenced_prompt '{"task_id": broken,,,}')" true)"
  expect_deny "not valid JSON"
}

case_1_6() {
  local pkg="{\"feature_id\": \"probe-1\", \"objective\": \"o\", \"acceptance_criteria\": [\"a\"], \"instance_id\": \"retired-ignorer\"}"
  dv_run "$(agent_event Agent "$(fenced_prompt "$pkg")" true)"
  expect_pass
}

case_1_7() {
  # Real-shaped Agent tool_input (description/prompt/subagent_type;
  # pre-3.19.1 runtimes also carried run_in_background),
  # no fenced JSON → deny, never crash.
  local ev
  ev="$(agent_event Agent 'Dispatch the login fix.
No package here — this shape is what the platform actually sends.' true)"
  dv_run "$ev"
  expect_deny "no \`\`\`json fenced block"
}

case_1_8() {
  # Malformed stdin → fail-open: exit 0, empty stdout, one-line stderr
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

case_1_9() {
  dv_run "$(agent_event Task "$(fenced_prompt "$PKG_OK")" true)"
  expect_pass
}

case_1_10() {
  # slug-legal feature_id (payment) + matching description -> allow
  local pkg='{"feature_id": "payment", "objective": "o", "acceptance_criteria": ["a"]}'
  dv_run "$(agent_event Agent "$(fenced_prompt "$pkg")" true payment)"
  expect_pass
}

case_1_11() {
  # The >=3.19.1 shape (no flag in tool_input): passes — the gate never
  # inspects the flag (1.3.4).
  dv_run "$(agent_event Agent "$(fenced_prompt "$PKG_OK")" absent)"
  expect_pass
}

case_1_12() {
  # The legacy foreground shape passes too: the gate never inspects the flag
  # (1.3.4, owner decision "inform, not restrict" — backgroundness is
  # described in SKILL.md, not enforced here).
  dv_run "$(agent_event Agent "$(fenced_prompt "$PKG_OK")" false)"
  expect_pass
}

case_1_15() {
  # no handbook-first instruction -> deny
  dv_run "$(agent_event Agent "$(fenced_prompt_nohb "$PKG_OK")" true)"
  expect_deny "handbook-first instruction"
  case "$DV_STDERR" in *skills/orch-lite-executor/SKILL.md*) : ;; *) printf 'deny must name the handbook path\n'; return 1 ;; esac
}

# --- worktree checks (the description binding is GONE) ---

case_1_26() {
  # description != feature_id -> ALLOW: the description describes the task,
  # it is not an internal task identifier, so it is not bound to feature_id.
  dv_run "$(agent_event Agent "$(fenced_prompt "$PKG_OK")" true some-other-desc)"
  expect_pass
}

case_1_27() {
  # description absent from tool_input -> ALLOW (no binding to violate)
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

case_1_28() {
  # worktree field of the wrong shape -> deny
  local pkg="{\"feature_id\": \"probe-1\", \"objective\": \"o\", \"acceptance_criteria\": [\"a\"], \"worktree\": \".worktrees/some-other-fid\"}"
  dv_run "$(agent_event Agent "$(fenced_prompt "$pkg")" true)"
  expect_deny "worktree field must be"
}

case_1_29() {
  # worktree shape right but directory absent -> deny
  local d pkg
  d="$(mktemp -d)" || return 1
  TMP_DIRS+=("$d")
  pkg="{\"feature_id\": \"probe-1\", \"objective\": \"o\", \"acceptance_criteria\": [\"a\"], \"worktree\": \".worktrees/probe-1\"}"
  dv_run_in "$d" "$(agent_event Agent "$(fenced_prompt "$pkg")" true)"
  expect_deny "does not exist"
}

case_1_30() {
  # worktree shape right + directory exists -> allow
  local d pkg
  d="$(mktemp -d)" || return 1
  TMP_DIRS+=("$d")
  mkdir -p "$d/.worktrees/probe-1" || return 1
  pkg="{\"feature_id\": \"probe-1\", \"objective\": \"o\", \"acceptance_criteria\": [\"a\"], \"worktree\": \".worktrees/probe-1\"}"
  dv_run_in "$d" "$(agent_event Agent "$(fenced_prompt "$pkg")" true)"
  expect_pass
}

case_1_31() {
  # The worktree path is resolved against the REPOSITORY ROOT, not the
  # process cwd: a session started in a repository subdirectory must still
  # find <repo>/.worktrees/probe-1.
  local d pkg
  d="$(wt_repo)" || return 1
  mkdir -p "$d/sub/dir" || return 1
  mkdir -p "$d/.worktrees/probe-1" || return 1
  pkg="{\"feature_id\": \"probe-1\", \"objective\": \"o\", \"acceptance_criteria\": [\"a\"], \"worktree\": \".worktrees/probe-1\"}"
  dv_run_in "$d/sub/dir" "$(agent_event Agent "$(fenced_prompt "$pkg")" true)"
  expect_pass
}

case_1_25() {
  # feature_id is REQUIRED: a package without it denies (role/reuses/task_id
  # are deleted fields, not optional ones)
  local pkg='{"objective": "o", "acceptance_criteria": ["a"]}'
  dv_run "$(agent_event Agent "$(fenced_prompt "$pkg")" true)"
  expect_deny "required field(s): feature_id"
}

case_gate_notice() {
  # Regression pin: the SessionStart GATE_NOTICE is rendered from the gate
  # constants in dispatch-validate.py and names NO field outside them — the
  # deleted fields (reuses / task_id / role) must never reappear.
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
for required in ("feature_id", "objective", "acceptance_criteria"):
    assert required in notice, f"notice misses gate constant: {required}"
assert "skills/orch-lite-executor/SKILL.md" in notice, "notice misses the handbook path"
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

# Fail-soft audit probe: structurally broken tool_input payloads must yield
# the pass shape (exit 0, silent) or a clean deny — never a traceback.
case_1_audit_shapes() {
  dv_run "$(printf '%s' '{"tool_name": "Agent", "tool_input": ["not","a","dict"]}')"
  expect_pass
  dv_run "$(printf '%s' '{"tool_name": "Agent", "tool_input": {"prompt": 42, "run_in_background": "true"}}')"
  expect_deny "no \`\`\`json fenced block"  # non-str prompt coerced; still a deny, no crash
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
  # Runs in the repo — session-init is idempotent/read-only there by design.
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
    ("## 5 Invariants (memorize)", "5 Invariants (memorize)"),
    ("## Request Routing", "Request Routing"),
    ("## Dispatch Package (MUST template)", "Dispatch Package (MUST template)"),
):
    h, s = hook_segment(label), skill_slice(lines, prefix)
    hh, sh = hashlib.sha256(h.encode()).hexdigest(), hashlib.sha256(s.encode()).hexdigest()
    if h != s or hh != sh:
        sys.exit(f"{label} not byte-identical (hook {hh[:12]} vs skill {sh[:12]})")
print("all three segments byte-identical")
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
  grep -q "Merged feature branches" <<< "$out" || { echo "(b) expected the merged-branch state"; return 1; }

  # (c) stale: a worktree whose feature branch is already merged into main
  # (git-native stale check: git worktree list + merged-branch state)
  dir="$(wt_repo)" || return 1
  wt_cli "$dir" worktree create --feature-id login-fix >/dev/null || return 1
  printf 'work\n' > "$dir/.worktrees/login-fix/work.txt"
  git -C "$dir/.worktrees/login-fix" add work.txt || return 1
  git -C "$dir/.worktrees/login-fix" -c user.name=login-fix -c user.email=login-fix@local commit -q -m work || return 1
  wt_cli "$dir" worktree merge --feature-id login-fix >/dev/null || return 1
  out="$(cd "$dir" && python3 "$SKILL_DIR/scripts/orch-lite" doctor)" || { echo "doctor exited non-zero"; return 1; }
  printf '%s\n' "$out"
  grep -q "stale: login-fix (feature/login-fix is merged into main" <<< "$out" || { echo "(c) expected stale finding for the merged worktree"; return 1; }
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
        | {"README.md", ".codex-plugin/plugin.json"}
    )
    - DATED_HISTORY
)

for d in sorted(DATED_HISTORY):
    if not pathlib.Path(d).is_file():
        sys.exit(f"dated-history exclusion names a missing file: {d}")
missing = [a for a in ARTIFACTS if not pathlib.Path(a).is_file()]
if missing:
    sys.exit(f"artifact list is stale (missing): {missing}")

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
  ev="$(agent_event Agent "$(fenced_prompt '{"feature_id": "probe-1", "acceptance_criteria": ["a"]}')" true)"
  printf '%s' "$ev" | sh bin/orch-lite pre-tool-use >/dev/null 2>&1 && rc=0 || rc=$?
  if [ "$rc" -ne 2 ]; then
    printf 'invalid package via launcher: expected exit 2, got %s\n' "$rc"
    return 1
  fi
}

# --- run everything ---

run_case "FM.1   SKILL.md YAML frontmatter parses"        case_fm_parse
run_case "HK.1    hooks.json strict schema: parses, no extra top-level keys" case_hooks_manifest
run_case "1.1    valid fenced package + background"       case_1_1
run_case "1.2    missing objective -> deny"               case_1_2
run_case "1.3    bad-format feature_id -> deny (slug rule)" case_1_3
run_case "1.4    no fenced block -> deny"                 case_1_4
run_case "1.5    malformed fenced JSON -> deny"           case_1_5
run_case "1.6    retired instance_id ignored -> allow"    case_1_6
run_case "1.7    real-shaped no-fence input -> deny"      case_1_7
run_case "1.8    malformed stdin -> fail-open exit 0"        case_1_8
run_case "1.9    Task alias + valid package -> allow"     case_1_9
run_case "1.10   slug-legal feature_id + matching description -> allow" case_1_10
run_case "1.11   background absent -> allow (flag not inspected)" case_1_11
run_case "1.12   run_in_background=false -> allow (flag not inspected)" case_1_12
run_case "1.15   handbook-first missing -> deny"          case_1_15
run_case "1.25   feature_id missing -> deny (required)"   case_1_25
run_case "1.26   description != feature_id -> allow (binding removed)" case_1_26
run_case "1.27   description absent -> allow (binding removed)"      case_1_27
run_case "1.28   worktree wrong shape -> deny"            case_1_28
run_case "1.29   worktree dir missing -> deny"            case_1_29
run_case "1.30   worktree shape + dir exist -> allow"     case_1_30
run_case "1.31   worktree path resolved against the repo root (not the cwd)" case_1_31
run_case "GATE   GATE_NOTICE rendered from gate constants, no deleted fields" case_gate_notice
run_case "ROUTE  Step 0 routing line is a MUST (B), three states" case_route_must
run_case "ISO    write task -> worktree; read-only -> none; no primary-tree fallback" case_isolation_rules
run_case "GIT    executor bootstrap: reuse-first, safe init, no .gitignore overwrite" case_git_bootstrap_rules
run_case "audit  dispatch-validate broken shapes"         case_1_audit_shapes
run_case "3.3    missing Request Routing -> fallback"     case_3_3
run_case "3.6    missing Dispatch Package -> fallback"    case_3_6
run_case "3.5    contract sections byte-identical"        case_3_5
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
run_case "WT.6   worktree merge: clean merge into main, branch kept" case_wt_merge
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

printf '%s\n' "${SUMMARY[@]}"
echo
printf '%d/%d cases passed\n' "$PASS_COUNT" "$CASE_COUNT"
if [ "$PASS_COUNT" -eq "$CASE_COUNT" ]; then
  echo "ALL PASS"
  exit 0
fi
echo "FAILURES: $((CASE_COUNT - PASS_COUNT))"
exit 1
