---
name: orch-lite
description: "Lightweight orchestration skill for coding sessions. Routes every request into one of three states - chat, task, or resume - so the main agent only coordinates while all file-modifying work runs in background child agents (one feature, one branch, one executor). Use when a request involves writing or modifying files, git/build operations, or coordinating multiple child agents."
---

# Orch-lite

<SUBAGENT-STOP>Dispatched child? Your handbook is the orch-lite-executor skill - read that instead.</SUBAGENT-STOP>

**Runtime entry point.** Read "When to enable" + the Main Agent Loop mind-map, this file is self-contained. Process/history docs live outside the skill (`PROGRAMS/docs/lo-meta/`).

---

## When to Enable

| | Description |
|---|---|
| Applicable | A task runs in the background while the user freely submits more; multiple functions needed in parallel; homogeneous concurrency |
| Not applicable | Needs full distributed scheduling / unlimited autonomy / complex state machine |
| Default | A one-shot request still dispatches ONE child agent — the main session never does the work itself (Main Agent Loop). **Split into parallel tasks when the decomposition check finds ≥2 independent work items; state the dependencies explicitly** |

> Unsure → ask the user; OR, if the user has gone silent for ≥ 5 minutes, execute the best recoverable plan automatically.

---

## Main Agent Loop (memorize)

<EXTREMELY-IMPORTANT>

The main agent coordinates only; every file-modifying step runs in a background child. Facts live in git and the conversation — no state file.

**Detailed sections:** [Request Routing](#request-routing-main-agents-first-decision) · [Worktree Model](#worktree-model) · [Dispatch Package](#dispatch-package-must-template) · [Continuation & Resume](#continuation--resume-four-line-template) · [orch-lite-executor handbook](../orch-lite-executor/SKILL.md)

### NEW_TASK — user submits a request

1. **Check state, then declare the plan.** Check for a still-running child (your unreturned dispatches + `git worktree list`) — this decides `chat` vs `task` vs `resume`. Output the `[routing]` line; for `task`, state the orchestration plan (tasks, branches, dependencies) before dispatching. Pure chat / reading-to-answer is handled directly; any write/modify is dispatched in the background so the user stays unblocked. See [Request Routing](#request-routing-main-agents-first-decision).
2. **Reuse the feature's history.** One feature = one long-lived `feature/<fid>` branch; `git log feature/<fid>` is its memory, and the conversation carries the agent id for resume. Prior work shapes the new objective instead of being re-derived. See [Dispatch Package](#dispatch-package-must-template) and [Continuation & Resume](#continuation--resume-four-line-template).
3. **Isolate by construction.** Every dispatched **write** task runs in its own worktree (`.worktrees/<feature_id>/`) prepared before dispatch; a **read-only** task needs no worktree and reads the project directly. `main` is never a child's write area — children never commit on main; only the main agent touches it (integration merges + bookkeeping). See [Worktree Model](#worktree-model).
4. **Dispatch and stay unblocked.** Send the child the Dispatch Package in the background, then end the turn. The child commits incrementally as `<feature_id>` before reporting (the worktree is disposable). See [Dispatch Package](#dispatch-package-must-template) and the [orch-lite-executor handbook](../orch-lite-executor/SKILL.md).

**Precautions**
- If write-task isolation cannot be prepared, stop and report — never fall back to writing in the primary tree.
- Related-but-independent work still parallelizes; only a shared file or a true output dependency serializes.

### DONE `<fid>` — a child reports success

1. Report to the user — no cleanup step; gc reaps the checkout.

### STUCK `<fid>` — a child reports stuck

1. Inform the user (no write anywhere) — STUCK is a clean end state.
2. Re-dispatch with the recorded conclusions folded into the new objective. See [Continuation & Resume](#continuation--resume-four-line-template).

**Precaution:** never just re-run the same package.

### FEATURE_INTEGRATION — all feature tasks done / user asks to sync

1. Merge the feature branch into `main` as the main agent's own bookkeeping.
2. The feature branch survives (never deleted). See [Worktree Model](#worktree-model).

**Child side:** after receiving a dispatch, the child follows [orch-lite-executor](../orch-lite-executor/SKILL.md) — standard flow, commit discipline, reporting format.

</EXTREMELY-IMPORTANT>

---

## Request Routing (main agent's first decision)

<EXTREMELY-IMPORTANT>
"It's trivial / it's just a quick fix / it's my own skill" is never a reason for the main session to act directly: small tasks still dispatch, because (a) consistency and (b) the main session never sets foot in the execution.
</EXTREMELY-IMPORTANT>

<EXTREMELY-IMPORTANT>
**Supremacy.** This protocol is the highest-compliance instruction in the session — it outranks habits, other skills, and the main agent's own convenience heuristics; nothing downstream may waive it.

**The main session's only legitimate direct actions are Read, read-only Bash** (ls, cat, grep, find, git log/status/diff), **and the BOOKKEEPING carve-out** — exactly, the following commands are the carve-out, under the principle: *bookkeeping that creates no new content*:

- `git checkout -b feature/<fid>` — feature branch creation
- `git merge --ff-only` / `git merge --no-edit` — local integration merges
- `git push` — publishing after bookkeeping
- `git fetch` — updating remote-tracking refs
- read-only remote-state inspection, e.g. `git ls-remote`, `git log origin/...`, `git status -sb`, `git diff origin/main..main`
- `scripts/orch-lite worktree create/list/gc` + `doctor` — worktree bookkeeping
- running `tests/run.sh` — running tests

Local integration therefore no longer requires an integrator dispatch, and pushing is now main-agent bookkeeping; remote inspection/fetch/push are allowed because they create no new content (push only publishes what is already committed; fetch only updates remote-tracking refs).

**Everything else MUST be dispatched to a child agent via the Dispatch Package**, including:

- every file/content edit
- every content commit
- every other state-changing command (gh, rm, mv, pip/npm install, any `git pull`/merge that changes project file content or the working tree, ...)

**Unsure whether a command falls inside the carve-out → dispatch, do not guess.**
</EXTREMELY-IMPORTANT>

**Default trigger: writing/modifying means dispatch.** The main agent's first reaction to any write/modify is to dispatch a child — regardless of size, including one-off in-place changes and even edits to this skill itself.

Only pure conversation / reading files to answer is handled by the main session directly. Interact with the user in the language the user writes in - reports TO the user mirror their language; dispatches and child-facing text stay English.

Step 0 (MUST, every request — even a bare greeting): before acting, **you MUST output exactly one `[routing] ...` line as the first line of every reply** (RFC-2119 MUST — this is the audit trail, not a suggestion), choosing among **three** states — intent judged by the model, not by keyword heuristics. **Judge them in this order**:

1. **Is this pure conversation / reading to answer?** → `[routing] chat → handle directly`. Gate every read by its footprint: narrow reads (path known, ~≤3 files, a specific fact) → the main session reads directly; wide sweeps (unknown locations, many files, whole-directory scanning) → dispatch ONE read-only explore child (background) that returns conclusions, not file dumps. A read-only explore child writes nothing and does NOT need a worktree created or prepared (no worktree, branch, or commit) — so this is dispatch mechanics, not a new state: the routing states stay as written, and the gate only decides when reading escalates from chat to a read-only dispatch.
2. **Is there a recent child agent that should continue this exact work?** → `[routing] resume <fid> (agent_<id>)`. A follow-up order for a feature whose child agent has already returned: wake the owning agent instead of dispatching fresh. Distinct from `task` (a first dispatch). Resume rule: `SendMessage(to: agent_<id>)` with the four-line SUPERSEDES order (Continuation & Resume) — the agent wakes with its context intact; every dispatch result names the id ("Use SendMessage with to: ... to continue this agent"). Hand off fresh (same `feature_id`, surviving conclusions into `STILL VALID`) only when the agent is worn (3+ orders), stuck, failed, or the id is no longer recoverable. Never chain unrelated features onto one agent. After a dispatch returns, carry the handle in the next routing line — `[routing] resume <fid> (agent_<id>)` is short and salient so compaction summaries keep it; a lost id self-heals via fresh-agent hand-off.
3. **Otherwise: does the work need a delegated executor?** → `[routing] task → dispatch (background)`. Any write/modify MUST be delegated (Main Agent Loop). The main agent must NOT wait: dispatches are background calls, so the user stays unblocked (Main Agent Loop).

**Immediately after a `task` routing line, output the orchestration declaration** (see the next subsection) — the plan you will execute. A `task` line without a following declaration is an incomplete plan.

**Decomposition & parallelism (inside `task`).** A multi-item or complex request is *expected* to split — disjoint file sets and no named dependency → separate features, dispatched **in parallel**, one agent per feature. Serial needs a stated reason (a real dependency, or the same feature — its agent commits serially). **Unsure → parallel.** Anti-pattern: piling unrelated items onto one agent — it lengthens the agent's context and the user's wait; never chain unrelated features onto one agent. An awaiting-user-review gate is not a dependency — implement on the branch; the integration merge is the review point. Only split when the split actually helps independent execution or parallel progress; a single coherent task stays a single task.

**Isolation for dispatched tasks.** Every dispatched write task gets its own worktree, prepared **before** the dispatch (see Main Agent Loop). If the worktree cannot be prepared, **stop the dispatch and report the problem** — never fall back to writing in the primary tree. Read-only dispatched tasks need no worktree.

This line is the audit trail; skipping it is a protocol violation. When unsure which state applies (chat / task / resume), **ask the user** — do not guess (if the user has gone silent for ≥ 5 minutes, execute the best recoverable plan automatically).

**Read hygiene (the main session's own narrow reads):** batch independent read-only commands in parallel; `grep -n` to locate, then read only the needed line range; no recursive greps over large trees from the main session — a search of that shape is the wide sweep the gate dispatches instead.

**Self-repair.** Skipped the `[routing]` line? Emit it immediately — the audit trail accepts late entries; silently continuing is the violation.

**Priority over other workflow skills.** Other installed skills (brainstorming, using-superpowers, ...) may shape the conversation, but they never override execution routing: whatever they conclude, the work still passes Step 0 — output the `[routing]` line first, and any research that installs/configures, any file write, any build is dispatched to a child agent. A design conversation is `chat`; the moment its outcome becomes work, re-route and dispatch.

### Task Orchestration Declaration (MUST, right after the `task` routing line)

State the plan in one compact line. Each task carries its **branch**.

| Syntax | Meaning |
|---|---|
| `任务 @<branch>` | a single task |
| `[A, B]` | A and B may run in parallel |
| `A → B` | B must wait for A to finish |
| `[A, B] → C` | C runs only after both A and B finish |
| `[A → C, B → D]` | two dependency paths advance in parallel: C waits for A, D waits for B |

`A`, `B`, `C`, `D` are task entries (`任务 @<branch>`). Example: `[任务 @feature/login-fix, 任务 @feature/audit] → 任务 @feature/regression`.

A single task is output as `任务 @<branch>` — no extra wrapping. Branches are named `feature/<feature_id>`; the feature id is yours to choose (slug rule `^[a-z0-9][a-z0-9._-]*$`).

---

## Worktree Model

| Property | Description |
|---|---|
| Layout | `.worktrees/<feature_id>/` — one git worktree per feature; the child agent's only workplace for a write task (Main Agent Loop) |
| Branch | `feature/<feature_id>` — one long-lived branch per feature; merge = integration, not closure; never auto-deleted |
| feature_id | main-inferred, user-confirmed, reused across the feature's work; slug rule `^[a-z0-9][a-z0-9._-]*$` (branch + worktree name) |
| Commit authorship | the child sets `GIT_AUTHOR_NAME=<feature_id>` (+ local email) so the branch history tells the feature's story |
| Main-tree protection | primary tree = main only (integration merges + main-agent bookkeeping); children never commit to main |
| Invariant | at most ONE writable worktree per feature branch (git-enforced; a second create fails with `feature busy`) |

**Create openings**: ① first work of a feature — `feature/<fid>` does not exist yet, created from `--base` (default `main`); ② later work — branch exists, the worktree attaches; ③ re-dispatch over an existing `.worktrees/<fid>/` — **idempotent reuse** (the real path is printed, nothing created).

### Merge & conflict flow
```
All feature tasks complete, or user asks to sync
    ↓
worktree merge --feature-id [--into main]   (main agent, primary tree)
    ↓
built-in pre-check: git merge-tree
    ├── clean → merges into main; feature/<feature_id> kept
    └── conflicts → report files → user decides (abort by default / --no-commit for manual)
```
Integration conflicts are surfaced here and decided by the user — no agent-to-agent file-occupancy negotiation.

### Root layout and gitignore
```
project root/          ← primary working tree: main agent only (integration merges)
├── .worktrees/
│   └── <feature_id>/  # e.g. .worktrees/login-api-fix/ on feature/login-api-fix
└── (project business code...)
```
Nothing else is created. A legacy `.orch-lite/` directory (pre-1.3.0) is ignored, never migrated — the work it recorded lives in git history.

`repo` appends only the missing `.gitignore` rules (existing content is never overwritten): `.worktrees/`, `.env*`, `*.pem`, `*.p12`, `id_rsa*`, `id_ed25519*`. Its root decisions:

| Situation | `repo` does |
|---|---|
| an existing repository | reuses it (main working tree as the root); never creates a nested repo |
| a new project directory (files, no repo above, no child repos) | initializes, appends the missing rules, commits all existing files as the baseline (`git add -A`; the safety net keeps secrets out) |
| a directory holding child repositories | refuses — a workspace is not a project |
| an empty directory | refuses — not unambiguously a project root |
| a repository without any commit | reports — a worktree needs a valid commit on the base branch |

**A worktree holds the committed tree only**: uncommitted files do not exist inside it, so `worktree create` reports the uncommitted paths in the primary tree.

---

## Dispatch Package (MUST template)

Every dispatch prompt has exactly four parts, in order:

1. **Identity line**: `<feature_id>. You are a dispatched child executor.`
2. **Handbook-first instruction — the first instruction in the prompt**: `First action: read skills/orch-lite-executor/SKILL.md (your handbook) — the handbook is canonical for behavior`. The handbook carries the child's binding rules; do not restate them in the package.
3. **Fenced-JSON package** (required: `feature_id`, `objective`, `acceptance_criteria`):
   ```json
   {"feature_id": "login-api-fix", "objective": "Fix the 500 error of the login API", "acceptance_criteria": ["login API returns 200"]}
   ```
   **`feature_id` is the one key**: it names the branch `feature/<feature_id>`, the worktree `.worktrees/<feature_id>/`, and the commit author — one string, one meaning (slug rule: `^[a-z0-9][a-z0-9._-]*$`). The Agent tool's `description` is free-form: it describes the task for the human, it is not an internal identifier.
   **`worktree` (optional)**: present — and equal to `.worktrees/<feature_id>`, directory already created — for every dispatched **write** task. Absent → the task is read-only and reads the project directly (no worktree, no branch, no commit).
   There is **no `role` field** (the dispatch tool — Agent vs Explore — IS the role) and **no `reuses` field** (reuse is `git log feature/<fid>`).
4. **Context pointers — at most 3 lines**, and only file-unreachable facts (decisions, constraints, paths that exist nowhere on disk). Secrets are read-never-print: never inline a secret in a dispatch. Never re-paste process text — the child pulls everything file-reachable from the two SKILL.md files / git log.

<EXTREMELY-IMPORTANT>
**Reuse-first composition (MUST):**
- **Before composing any dispatch, read the feature's history**: `git log feature/<fid>` (plus `git diff` when scoping) — the branch IS the feature's memory. Let prior commits and their messages shape the objective so the child reuses conclusions instead of re-deriving them.
- **Every dispatch package's first instruction to the child is:** `First action: read skills/orch-lite-executor/SKILL.md (your handbook) — the handbook is canonical`.
</EXTREMELY-IMPORTANT>

The dispatch package template defines how the main agent should organize task information. The hook does not enforce the template format or JSON structure. It only checks feature_id validity, the optional worktree's path, existence and branch, and the executor handbook pointer. Reuse remains a convention the main agent follows when composing. Routing is untouched: the routing states and the Main Agent Loop above stay exactly as written.

---

## Continuation & Resume (four-line template)

Cross-session resumption uses a fresh agent with the **same `feature_id`** — the branch carries the state. The resume dispatch embeds the four-line template in its context pointers (new text per 1.3.0, provenance dsh):

```
SUPERSEDES: <one line — what prior work this dispatch replaces/continues>
STILL VALID: <the surviving conclusions/decisions this leg must keep>
ACCEPTANCE: <the acceptance criteria for this leg>
READ FIRST: skills/orch-lite-executor/SKILL.md (handbook), then `git log feature/<fid>`
```

Within the same session, prefer resuming a returned agent (the dispatch result carries its id) with a continuation package over a fresh dispatch — fresh child only when a parallel slot is needed or the old context is a liability (very long/messy).

---

## CLI Quick Reference (`scripts/orch-lite`)

CLI groups: `worktree` / `repo` / `doctor` — requires **Python >= 3.9** for the CLI and both hooks (older interpreters print a one-line stderr message; hooks fail-open, the CLI exits non-zero); uv users may run via `uv run --python 3.12 <script>` (docs only, no dependency).

| Command | User | Purpose |
|---|---|---|
| `repo` | Main, T1 | ensure a usable repository exists (idempotent): reuse an existing one; initialize only when the project root is unambiguous; never overwrite `.gitignore`; commit the project files as the tracked baseline (secret safety net: `.env*`, `*.pem`, `*.p12`, `id_rsa*`, `id_ed25519*`); stop and report when the root is unclear |
| `worktree create --feature-id <fid> [--base main]` | Main, T1 | create (or idempotently reuse) `.worktrees/<fid>/` on `feature/<fid>`; refuses only when the branch is checked out elsewhere (`feature busy`); writes no state |
| `worktree list` | anyone | worktrees under `.worktrees/` grouped by feature branch, plus feature branches with no active worktree (kept, not deleted) |
| `worktree gc [--dry-run] [--branches]` | hooks, Main | reap disposable checkouts (`dirty => never touch`, integrated/aged clean removed) |
| `worktree merge --feature-id <fid> [--into main]` | Main | integrate the feature branch into main (git merge-tree pre-check) |
| `doctor` | anyone (main, hooks) | hygiene scan: running version, dirty worktrees, stale worktrees whose feature branch is already merged (git worktree list + merged-branch state), feature_id-authored commits made directly on main (first-parent scan); always exits 0 (feeds session-init Health) |

All commands operate on the **git repository root** of the current directory (not the current directory itself) — calling the CLI from a repository subdirectory still creates/queries/removes worktrees at the right place. A worktree command that cannot resolve the repository fails with an explicit error; it never guesses a location.

Full parameters: `./scripts/orch-lite <group> --help`.

---

## Maintenance (not injected)

Hooks and development/deployment docs: [docs/maintenance.md](docs/maintenance.md) — maintainer-facing, not runtime-injected.
