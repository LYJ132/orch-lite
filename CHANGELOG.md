# Changelog

## Unreleased

### Changed
- **Remote bookkeeping is now main-agent work.** The main session's BOOKKEEPING
  carve-out allows `git push`, `git fetch`, and read-only remote-state
  inspection (`git ls-remote`, `git log origin/...`, `git status -sb`,
  `git diff origin/main..main`) after bookkeeping — they create no new content.
  Pushing is no longer a dispatched/user action; anything that modifies project
  file content or the working tree (content edits, content commits, `git pull`
  into a dirty tree, `gh`, `rm`, `mv`, installs) still MUST be dispatched.

### Removed
- **Non-Claude host plugin manifests** (`.codex-plugin/`, `.qoder-plugin/`)
  are deleted. Installation for other hosts goes through the README install
  prompt + `INSTALL.md`: the installing agent looks up the target host's
  current format and creates/adapts the plugin manifest and hook wiring
  locally. The `.claude-plugin/` marketplace and plugin manifest
  (`marketplace.json` + `plugin.json`) is retained so ZCode/Claude-style
  plugin discovery still finds it. README, `INSTALL.md`,
  `docs/maintenance.md`, `docs/codex-setup.md` and the DRIFT test were updated
  accordingly (`hooks/hooks.json` and `bin/` remain part of the hook
  launcher). `doctor` still reports 1.4.0 (prefers
  `.claude-plugin/plugin.json`, falls back to the CLI banner).
- **The top-level `references/` directory** (`references/02-protocol.md`,
  `references/03-state.md`) is deleted; the two `SKILL.md` files are now the
  only runtime-injected documents, and nothing links to the directory any
  more. What was folded into `skills/orch-lite/SKILL.md`: the communication
  model (star topology, path table, `CONFLICT` and `HANDOFF_PLAN` lines), the
  root layout, the `.gitignore` rules and the `repo` root-decision table.
  What was dropped as already stated there or in the executor skill: the
  dispatch-package field pointer (a cross-reference, not content), the §4/§5
  "moved to" notes, and the prose restatements of the worktree model, merge
  flow and CLI table. The DRIFT test now pins the three deleted reference
  names and the `references/` path in user-facing artifacts.

## 1.4.0 (2026-12-08)

### Added
- **`bin/orch-lite` — the hook launcher.** The hooks no longer name an
  interpreter; both `hooks/hooks.json` entries call
  `sh "${CLAUDE_PLUGIN_ROOT}/bin/orch-lite" <subcommand>`, and the launcher
  resolves the plugin root from its own location and the interpreter at run
  time (`ORCH_LITE_PYTHON`, then `python3`, `python`, then `uv run --python
  3.12`). Unknown/missing subcommand prints usage on stderr and exits 0;
  when no interpreter exists the launcher fails open with a single warning
  JSON on stdout (exit 0) naming the search order, so an inactive hook is
  visible in session context instead of a silent exit 127. `bin/orch-lite.cmd`
  is the same contract for hosts that execute hook commands through cmd.
  Exit codes pass through unmodified (`exec`): the dispatch gate's deny (2)
  still reaches the host.
- **Worktree lifecycle is now a function of git state (`worktree gc`).**
  Integration is read from git's own record instead of from a marker this CLI
  holds: a branch counts as integrated when its tip is an ancestor of main or
  main's reflog names the merge (`git log -g main`), which is what lets a
  fast-forward-integrated checkout — branch tip equal to main's tip — be told
  apart from a freshly created one. One classifier (`_classify_worktrees`)
  decides every worktree's fate with the invariant `dirty => never touch, clean
  => disposable` — integrated+clean and aged-unintegrated checkouts are removed,
  dirty ones and unregistered directories never touched, everything else reported
  as waiting; a missing or unreadable integration record keeps the checkout.
  `worktree gc [--dry-run] [--older-than N] [--branches]` exposes it;
  `--branches` is the only opt-in that touches branches, and it parks each
  integrated branch as an `archive/<fid>` tag first. `doctor` now reads the same
  classifier, so the report and the janitor can never disagree.
- **The janitor runs on its own.** `hooks/session-init.py` executes a gc pass
  at session start (one appended summary line, fail-open), `hooks/hooks.json`
  registers `SubagentStop` for a pass whenever a child finishes, and
  `worktree merge` is a pure merge — reaping has exactly one owner, `worktree gc`.
  Hosts without a subagent-finish event simply fall back to the session-start pass.
- **`gc` subcommand in both launcher twins** (`bin/orch-lite`,
  `bin/orch-lite.cmd`): rewrites to `scripts/orch-lite worktree gc`, forwards
  flags, propagates the exit code; the interpreter search is untouched.
  Tests: LN.8 (passthrough), LN.9 (twin map parity + CRLF purity), SI.9–11.

### Fixed
- **Hooks died with `python3: command not found` (exit 127) on hosts whose
  hook shell PATH carries no interpreter** (observed on Windows via a host
  that runs `command` through bash and ignores `commandWindows`): the
  SessionStart injection vanished and the PreToolUse dispatch gate silently
  stopped enforcing. The launcher removes the bare-`python3` assumption from
  `hooks/hooks.json` entirely.
- **Exec bits restored.** `scripts/orch-lite`, `hooks/session-init.py` and
  `tests/run.sh` had silently lost mode 100755 to a Windows-side rewrite
  (the `.gitattributes` warning made real yet again); a full mode audit
  against `main` now passes, so `./scripts/orch-lite --help` runs again.
  Version fields unified at 1.4.0 across `.claude-plugin`, `.codex-plugin`
  and `.qoder-plugin` (the last from 1.3.4).
- **gc reaps the checkouts the previously published build left locked.** That
  build's `worktree create` marked a live area with
  `git worktree lock --reason orch-lite`, and git will not remove a locked tree:
  the classifier reported such a directory as integrated, then failed to reap it,
  printing `removed <fid> (integrated)` and `could not remove <fid>` in one run.
  The removal path now releases a pre-existing lock first (a one-time migration
  affordance for those trees, not the lock lifecycle returning) and still never
  uses `--force` — a dirty tree is neither unlocked nor touched — while the
  `removed` line is printed only once the removal actually succeeded.
  Tests: GC.11.

### Changed
- `hooks/hooks.json`: explicit `timeout` 15 on both hook entries;
  `.gitattributes` pins `bin/orch-lite` to LF and adds `*.cmd text eol=crlf`.
- `tests/run.sh`: new LN.1–LN.7 matrix — POSIX syntax (`sh -n`), no CR
  bytes, interpreter selection under PATH sandboxes (stub `python3` only,
  stub `python` only, neither and no `uv` → fail-open JSON), the bare-
  interpreter regression grep on the manifest, and launcher end-to-end exit
  codes (valid package → 0, invalid → 2).
- Version 1.3.4 → 1.4.0 in `.claude-plugin/plugin.json` and
  `.codex-plugin/plugin.json`; `docs/maintenance.md` now documents the hook
  entry point as launcher design rationale instead of an interpreter
  assumption.
- **The manual T2 cleanup step is gone from both skills.** The DONE action is
  now one line (report to user — gc reaps the checkout), the CLI table
  advertises `worktree gc` instead of `worktree remove`, and the invariant-4 /
  commit-discipline rationale states the stronger truth: the worktree is
  disposable, only the branch survives. No new rules were added; both files
  shrank. `docs/maintenance.md` documents the classifier, the recorded-
  integration-over-timestamp choice, and the run points.

### Verified
- Windows host-path matrix (release-verify, 2026-12-09): `bin/orch-lite` now
  tolerates backslash separators in `$0` (a Windows host expands the plugin
  root to `C:\...\bin\orch-lite`, where the old `*/*` anchor missed and the
  root resolved from the caller's cwd); `bin/orch-lite.cmd` jumps to its
  interpreter search instead of falling through into the empty-override
  branch and probes each candidate with a trivial `-c` (a registered-but-
  unconfigured `py.exe` exits 103 before any hook runs). From Git Bash with
  a Windows backslash path and from cmd.exe: session-start → 0 with context,
  pre-tool-use valid → 0 / malformed → 2, unknown subcommand → 0 with usage
  on stderr; `uv run --python 3.12 python` executes in the incident
  environment. `tests/run.sh` still 62/62.

## 1.3.4 (2026-11-23)

### Changed
- **The dispatch gate no longer inspects the background flag at all** (owner
  decision: inform, not restrict — 告知，而非限制). 1.3.3 had made
  `run_in_background` optional (absent = compliant); this release removes the
  flag from the contract entirely: `BACKGROUND_FLAG`, `BACKGROUND_CLAUSE`
  and `FOREGROUND_REASON` are deleted from `hooks/dispatch-validate.py`, the
  evaluate() check and its tool_input plumbing are gone, and the SessionStart
  GATE_NOTICE no longer names the flag. Background-ness stays as a
  DESCRIPTION the agent is told — SKILL.md invariant 1 states a dispatch
  runs as a background subagent so the main session stays unblocked — and
  the platform owns whether a dispatch is background; the hook carries no
  trace of the parameter.
- **Test matrix updated**: 1.11 (absent) and 1.12 (explicit `false`) both
  expect exit 0 now — the gate ignores the flag in every shape; the GATE
  notice regression pin no longer requires the flag name.

## 1.3.3 (2026-11-23)

### Fixed
- **P0: the dispatch gate rejected every dispatch on ZCode runtime 3.19.1.**
  The runtime dropped `run_in_background` from the Agent tool's `tool_input`
  (subagents are always background there), while the gate still required the
  flag to be exactly `true` — every Agent/Task call was denied before it
  spawned ("run_in_background must be exactly true"), and no dispatch could
  run at all. The flag is now OPTIONAL: absent = compliant (the platform
  contract guarantees background); a flag explicitly sent as non-`true` (the
  legacy foreground call) still denies. `FOREGROUND_REASON` and the module
  docstring state the new rule; the SessionStart GATE_NOTICE states it via
  the new `BACKGROUND_CLAUSE` constant, single-sourced in
  `hooks/dispatch-validate.py` so the notice cannot drift from the enforcer.

### Changed
- **SKILL.md wording no longer instructs the model to pass
  `run_in_background: true`.** Invariant 1, the routing states that mention
  the flag and NEW_TASK step 5 now describe dispatches as background calls
  and mention the flag only for runtimes that still expose it. The dispatch
  matrix (tests/hooks.md 1.11) flipped accordingly: background absent →
  allow; `run_in_background: false` → deny (unchanged).

## 1.3.2 (2026-10-20)

### Changed
- **Routing converged to three states: `chat`, `task`, `resume`.** The
  retired `orchestration` state is gone — single-task, multi-task and complex
  dependencies are all handled by `task`, which is judged in a fixed order
  (pure conversation → an existing child agent to continue → a delegated
  executor). The routing line is followed by the orchestration declaration
  (`任务 @branch`, `[A, B]`, `A → B`, `[A, B] → C`, `[A → C, B → D]`), so
  parallelism and dependencies are stated explicitly instead of being encoded
  in a separate routing state. Each task shows its branch.
- **Isolation is now by construction: every dispatched write task runs in its
  own worktree.** The retired rule ("dispatch into the primary tree when
  nothing else is running") is removed. A dispatched read-only task needs no
  worktree — it writes nothing. The main agent prepares the worktree before
  the dispatch; if the preparation fails, the dispatch stops and the problem
  is reported — there is no fallback to writing in the primary tree. The main
  agent's own bookkeeping (branch creation, integration merges, the worktree
  CLI) is not a dispatched write task and stays in the primary tree.
- **The Agent tool's `description` is no longer bound to `feature_id`.** The
  description describes the task; it is not an internal task identifier.
  `DESCRIPTION_BINDING`, its validation and its error message are deleted
  from `hooks/dispatch-validate.py`, and the SessionStart GATE_NOTICE no
  longer mentions the binding. Resume stays a platform concern — the skill
  states the intent, not the underlying mechanism.
- **The executor's git bootstrap is bounded, and enforced by code.** It now
  reuses an existing repository first (via `git rev-parse --show-toplevel`) and
  never re-initializes inside a repository subdirectory. A repository is
  initialized only when the project root is unambiguous and nothing would be
  overwritten; `.gitignore` keeps its existing content and gains the
  `.worktrees/` rule only when it is missing; the user's existing project
  files are never staged or committed to manufacture a baseline. An unclear
  project root stops the executor and reports — it no longer initializes a
  repository by guesswork. (These rules moved into the `repo` command — see
  below; the executor handbook now verifies its workspace instead of
  hand-rolling a bootstrap.)
- **The CLI resolves the repository root instead of trusting the current
  directory.** `PROJECT_ROOT` was `Path.cwd()`, so a CLI call from a
  repository subdirectory created the worktree in the wrong place. It is now
  the repository's MAIN working tree (resolved through
  `git worktree list --porcelain`, with `--show-toplevel` as a fallback), so
  create / list / remove / merge all act on the right repository from any
  subdirectory. Outside any repository the CLI fails with an explicit error
  and creates nothing — it never guesses a project root and never initializes
  a repository. A failed `git worktree add` no longer leaves a stray feature
  branch behind, and its message states that the write task must not be
  dispatched.
- **The Git-init rules are now code-enforced by a new `repo` CLI command.**
  The plan's rules were prose in the executor handbook; they are now the
  behaviour of `scripts/orch-lite repo` (idempotent, runs before
  `worktree create`): an existing repository is always reused (the main
  working tree is the root — a nested repository is never created); a
  repository is initialized only when the project root is unambiguous (the
  directory holds files, no parent directory holds a repository, and it is
  not a workspace of existing child repositories); `.gitignore` keeps its
  content and gains the `.worktrees/` rule plus a secret safety net
  (`.env*`, `*.pem`, `*.p12`, `id_rsa*`, `id_ed25519*`) only when missing;
  the user's project files ARE the baseline (staged with `git add -A`), so
  a work area checks them out and every subsequent edit is trackable — a
  baseline of `.gitignore` alone left worktrees empty of user code; an
  ambiguous project root (an empty directory, a workspace of child
  repositories) is reported, not guessed. The executor handbook now
  *verifies* the workspace it was given instead of hand-rolling a
  bootstrap.
- **The Git-init rules also had to move earlier in the flow.** With the
  worktree now prepared by the main agent *before* the dispatch, the
  repository must already exist at that point — but the bootstrap still
  lived in the executor handbook, where it ran too late. `repo` closes the
  gap: the main agent runs it as part of the isolation preparation.
- **A worktree holds the committed tree only.** Files that are not
  committed yet do not exist inside a new worktree, so the write task would
  find them missing. `worktree create` now reports the uncommitted paths in
  the primary tree instead of letting the child discover the gap mid-task.
- **The dispatch gate resolves the worktree path against the repository
  root**, not the process cwd. A session started in a repository
  subdirectory used to be denied ("worktree does not exist") even though the
  worktree existed at the root — the same bug class the CLI had. The deny
  reason now names the project root and states that a write task must have
  its isolation workspace before it is dispatched.

### Added
- **New `repo` CLI command** — the code-level guarantee behind the Git-init
  rules (see Changed above). Idempotent; runs before `worktree create`.
- Executor handbook workspace guard: immediately before the git bootstrap step,
  the child lists the immediate subdirectories (skipping `node_modules`,
  `.venv`, `venv`, `vendor`, `target`, `build`, `dist`, `.git`, `.cache`). If any
  contains a `.git`, the directory is a workspace of existing repos, not a
  project: do NOT `git init` -- report the project paths to the main session and
  stop. Rationale: `git rev-parse --is-inside-work-tree` only looks UP the tree,
  so bootstrapping at a workspace root succeeds and wraps the existing child
  repos in a new parent repo -- the same family as the stray `/tmp/.git`
  incident recorded in `DEVLOG.md`. Handbook rule only; no CLI/hook code.
  (Superseded by the `repo` command, which now enforces the same rule in
  code; the handbook keeps a verification step instead of a hand-rolled
  bootstrap.)

### Removed
- The `description == feature_id` gate check and the `orchestration` routing
  state.

### Fixed
- **`doctor`'s main-violation detection was blind to the current feature_id
  shape (P0).** The scan matched `^[a-z]+-[0-9]{8}-[0-9]+$` — the pre-1.3.0
  `{role}-{YYYYMMDD}-{seq}` task_id shape. Since 1.3.0 the feature_id is a
  slug (`^[a-z0-9][a-z0-9._-]*$`), so the pattern matched NOTHING and a
  child committing straight to `main` was reported as `doctor: all clear`:
  a branch-discipline violation passed the hygiene scan. The scan now uses
  the feature_id slug rule and separates a child's commit from a human's by
  three signals instead of one: a merge commit (more than one parent) is
  never a violation; the repository owner's own git identity is never a
  violation; and the slug shape alone is not enough — a plain name like
  `linyujian` matches the slug rule too. On this repository the scan now
  reports the 26 real direct-to-main commits and flags no human commit.
- **The `doctor` test could not catch the above.** It used the OLD author
  shape, so it passed while the real shape failed. A new case
  (`case_doctor_slug_author`) covers the current slug shape, the no-false-
  positive case (a human's own commit) and the legitimate `--no-ff`
  integration case.
- **Dead code in `tests/run.sh`:** `case_1_10` was defined twice — the first
  definition called an undefined `fresh_git_repo` and carried the deleted
  `task_id` / `role` fields, and the second silently overwrote it. The
  dead definition is removed.

### Changed
- **Dangling references removed.** `N1` / `N11` / `P1–P8` pointed at
  documents that live outside the repository (`PROGRAMS/docs/lo-meta/`), so
  a reader of the plugin could not resolve them. The two `N1` mentions now
  state the rule inline, and `docs/maintenance.md` no longer cites the
  open-question numbering.

## 1.3.1 (2026-10-04)

### Added
- Agent reuse across follow-ups: when a follow-up order for `feature/<fid>`
  finds the owning child agent still alive, the main agent resumes that agent
  via SendMessage with a four-line SUPERSEDES order (`SUPERSEDES` /
  `STILL VALID` / `ACCEPTANCE` / `READ FIRST`) instead of dispatching a fresh
  one. A fresh hand-off is used only when the agent is worn, stuck, failed, or
  its id was lost. This adds a fourth routing state
  (`[routing] resume <fid> (agent_<id>)`) and codifies the
  `agent_<id>` id-handle convention: dispatch receipts report the agent id,
  and it is the only durable handle to a live child agent.

## 1.3.0 (2026-10-03)

Minimal, platform-agnostic release: **no state file** — every fact lives in
git, in the conversation, or in the platform's own affordances. Back-ports
the decisions validated in `dsh-orch-lite` and deletes everything that did
not pay for itself. Full design rationale: `docs/plan-1-3-0.md` and
`DEVLOG.md`.

### Added
- Four-line resume template (SUPERSEDES / STILL VALID / ACCEPTANCE / READ
  FIRST) for cross-session continuation with a fresh agent on the same
  `feature_id` (back-ported from dsh as new text).
- `DONE <fid>` / `STUCK <fid>` report states for child executors; STUCK is a
  clean end state — the main session informs the user, no write anywhere.
- Idempotent `worktree create`: an existing registered `.worktrees/<fid>/` is
  reused (real path printed, `reused:` + note, exit 0); it refuses only when
  the branch is checked out elsewhere (`feature busy`); writes no state
  (back-ported from dsh).
- Parallelism-by-default decomposition check: disjoint file sets and no named
  dependency → separate features, dispatched in parallel; serial needs a
  stated reason; unsure → parallel (prose discipline, no gate).
- One-sentence isolation rule (prose discipline, no gate): dispatch into the
  primary tree only when nothing else is running — no unreturned dispatch
  this session and a clean `git worktree list`; otherwise a worktree.
- Git bootstrap steps in the executor handbook (the child ensures a repo
  exists; replaces the retired `init` group).
- Dedicated worktree test coverage (create / idempotent reuse / feature-busy
  / list / remove / merge) — worktree is 1.3.0's load-bearing wall.

### Changed
- `feature_id` replaces `task_id` everywhere: branch `feature/<fid>`,
  worktree `.worktrees/<fid>/`, dispatch package field, Agent tool
  `description` (the gate now enforces `description == feature_id`), commit
  author. One string, one meaning.
- Dispatch package (final): required `feature_id` / `objective` /
  `acceptance_criteria`; optional `worktree`. `role` and `reuses` are
  deleted — the dispatch tool (Agent vs Explore) IS the role; reuse is
  `git log feature/<fid>`.
- Gate contract single-sourced in `hooks/dispatch-validate.py` (the
  enforcer): required fields, handbook path, background flag, slug rule,
  description binding, worktree shape/existence rules, every deny message.
  `session-init.py` renders the SessionStart GATE_NOTICE from those
  constants via importlib — the 1.2.1 notice/requirement drift is structurally
  impossible now, pinned by a regression test.
- `doctor` reads git only: running version, worktree hygiene (dirty +
  stale-when-merged via `git worktree list` and merged-branch state), the
  main-violation first-parent scan. `--compare-dir` install-drift check
  removed (~110 lines).
- References consolidated: rules are canonical in SKILL.md, rationale moved
  to DEVLOG.md; `references/01-judgment.md` deleted.

### Removed
- **No state file**: `.orch-lite/` is never created — no `index.json`, no
  `features.json`, no `memory.json`, no `hook-policy.json`. A legacy
  `.orch-lite/` is ignored, not migrated. Blocked-why is told to the user,
  recorded only on request (its loss self-heals via re-dispatch).
- The `index`, `memory` and `init` CLI groups; the CLI is `worktree` +
  `doctor` only.
- `session-init` runtime bootstrap (the hook writes nothing at session
  start).
- **SubagentStart hook** (owner decision 2026-10-03): `subagent-start.py`,
  its hooks.json entry, tests, docs — a never-runtime-validated Codex
  adaptation; the dispatch gate's handbook pointer makes it redundant.
