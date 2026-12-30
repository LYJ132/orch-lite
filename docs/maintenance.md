# Maintenance (maintainer-facing — not runtime-injected)

> This file is NOT injected into sessions: SKILL.md is the AI's runtime document; the hooks/deployment content below is for humans maintaining the skill.

---

## Install

Installation follows [`INSTALL.md`](../INSTALL.md): the user hands the README install prompt to their agent, which detects the target host, chooses skill-only or hook mode, and adapts or creates the host plugin manifest and hook registration locally from that host's current documentation. The repo ships `.claude-plugin/marketplace.json` + `.claude-plugin/plugin.json` for ZCode/Claude-style marketplace discovery; other hosts (Codex, Qoder, etc.) are adapted/created locally per `INSTALL.md`.

Two supported installation paths (self-hosted marketplace; pick exactly one):

1. **GitHub marketplace (recommended):** in ZCode's plugin Discover UI, press `+` and add the repository `LYJ132/orch-lite`. The marketplace manifest lives at `.claude-plugin/marketplace.json` (plugin source = repo root, skills at `./skills/`).
2. **Local directory (development):** clone the repo and point the plugin loader at the local checkout directory (e.g. `/home/linyujian/.zcode/plugins-src/orch-lite`).

**No double install.** Installing the plugin makes it the single install — a pre-existing flat copy (e.g. `~/.agents/skills/orch-lite`) must be retired and its absolute-path hook entries removed from `~/.zcode/cli/config.json` (`SessionStart` + `PreToolUse`), otherwise the same hooks and skills register twice. The `.claude-plugin/plugin.json` manifest already registers both hooks via `hooks/hooks.json` using `${CLAUDE_PLUGIN_ROOT}` (other hosts use the adapted manifest's equivalent plugin-root expansion).

---

## Hook entry points: the launcher (design rationale)

Since 1.4.0 `hooks/hooks.json` never names an interpreter. Every entry runs
`sh "${CLAUDE_PLUGIN_ROOT}/bin/orch-lite" <subcommand>` (`session-start` →
`hooks/session-init.py`, `pre-tool-use` → `hooks/dispatch-validate.py`,
`gc` → `scripts/orch-lite worktree gc`) and
the launcher resolves everything at run time. `bin/orch-lite.cmd` is the
same contract for hosts whose hook shell is cmd.exe (declared in the
host manifest's per-platform field; hosts that ignore that field simply keep
using the sh twin — the launcher design does not depend on either).

**Why a launcher beats naming an interpreter.** A bare `python3 …` command
asserts two things no host contract guarantees: that the shell which
executes hook commands has an interpreter called `python3` on its PATH, and
that the host honors per-platform command fields. Both assumptions are
invisible until they fail, and their failure mode is indistinguishable from
"nothing happened" (shell exit 127). Pushing the assumption into the
launcher converts it into a run-time decision with a defined answer for
every host: find an interpreter, or say out loud that the hooks are off.

**Resolution rules.**
- *Plugin root:* from the script's own `$0` (parameter expansion + `cd`/`pwd`
  only — no external commands before the interpreter is found), never from
  the caller's cwd and never only from a manifest variable. Marketplace
  installers cache the plugin at arbitrary versioned paths; `$0` survives all
  of them, and the launcher works even when run by hand from anywhere.
- *Interpreter, in order:* `$ORCH_LITE_PYTHON` (explicit override — the
  escape hatch when auto-detection guesses wrong), `python3`, `python`, then
  `uv run --python 3.12`. The `uv` step covers hosts where interpreters are
  uv-managed and not on the shell PATH at all.
- *Invocation:* `exec <interp> -B <script>`, stdin untouched. `exec` is what
  makes the exit-code contract survive: the gate's deny (2) reaches the host
  verbatim instead of being flattened to the launcher's own status. `-B`
  keeps read-only caches from collecting `__pycache__` next to the plugin.

**The fail-open rule.** If no interpreter exists, the launcher prints one
JSON object on stdout — `{"hookSpecificOutput":{"additionalContext":"…"}}`
warning that the orch-lite hooks are inactive and naming the search order —
and exits 0. Never error, never exit non-zero: a missing interpreter is an
environment gap, not a session defect, and blocking or breaking the host
over it punishes every session for a machine problem. But an inactive hook
must not masquerade as an active one either — the gate and the SKILL.md
injection are safety mechanisms, so their absence is pushed into the
session's *context* (the one channel the model always reads) rather than
into an error the user would dismiss as hook noise.

**LF and the exec bit (pinned in `.gitattributes`).** `bin/orch-lite` must
stay LF-only and mode 100755. A CR byte inside the sh file breaks POSIX shell
parsing mid-line (the same class of failure as the CRLF shebang that has
burned this project before), and since `hooks/hooks.json` invokes the launcher
with `sh <path>`, the exec bit is belt-and-braces for direct/scripted use —
but check it after any sync because copy tools have silently stripped it.
`bin/orch-lite.cmd` has the opposite constraint: cmd.exe misparses LF-only
batch files (labels/goto can terminate early), hence `*.cmd text eol=crlf`.

**Adapting to a host you have never seen.** Do not add per-host facts here;
answer these questions about the host's hook contract instead, and the
plugin's shape follows:
1. *Which shell executes a hook command line?* If it is a POSIX sh: nothing
   to do, the launcher works. If it is cmd/PowerShell: verify the `.cmd`/twin
   entry is what runs (rename-free via the host manifest's Windows field), and
   test every subcommand plus the fail-open branch there.
2. *Does the host expand the plugin-root variable in command strings?* If
   yes, keep using it. If no, ship an absolute path to `bin/orch-lite` in
   that host's registration — the launcher resolves its own root, so any
   path that reaches the file works; the `.py` files must never be pointed
   at directly, that is precisely the assumption being removed.
3. *What are the event names and matcher syntax for "session start" and
   "before a subagent-spawning tool call"?* Map `session-init.py` to the
   former and `dispatch-validate.py` to the latter; the subcommand map in
   the launcher is the single place to re-point if names differ.
4. *How does the host learn allow vs. deny — exit codes, stdout JSON, or
   both?* The python hooks speak the exit-code contract (0 silent pass / 2 +
   stderr deny). If a host requires JSON on stdout, add a thin adapter in
   the launcher layer ONLY — never teach the `.py` files about a host.
5. *Does the host honor timeouts and per-platform command fields?* The
   `hooks/hooks.json` entries declare 15 s each; a host that ignores them is safe (both
   hooks finish in well under a second) and a host that ignores
   platform-specific fields is equally safe because the primary command is
   host-neutral by design.

---

## Hooks

| Hook | Event | Purpose |
|---|---|---|
| `bin/orch-lite` | entry point for both events below | interpreter/root resolution + fail-open warning (see "Hook entry points" above); added 1.4.0 |
| `session-init.py` | `SessionStart` (via `orch-lite session-start`) | writes nothing (no state file since 1.3.0 — the runtime bootstrap is gone) + render the GATE_NOTICE from the gate constants single-sourced in `dispatch-validate.py` + probe `doctor` (Health) + inject the "Main Agent Loop", "Request Routing" and "Dispatch Package (MUST template)" sections verbatim from SKILL.md |
| `dispatch-validate.py` | `PreToolUse` on `spawn_agent\|Agent\|Task` (via `orch-lite pre-tool-use`) | checks the task's `feature_id` (valid slug), the optional `worktree` path (`.worktrees/<feature_id>`), its existence and actual checked-out branch (`feature/<feature_id>`), and the executor handbook path; it does NOT enforce the dispatch package format. Exit-code contract: pass → silent exit 0, deny → reason on stderr + exit 2, internal error → fail-open exit 0 (never JSON on stdout). The tool `description` is free-form and is NOT compared with `feature_id`. |
| `orch-lite gc` | `SubagentStop` (via `orch-lite gc`) | runs the janitor (see "Worktree lifecycle" below) when a child finishes, so a finished checkout is reaped without anyone remembering a cleanup step; the same pass also runs inside `session-init.py`, which is the floor that works even when a host has no subagent-finish event; fail-open at every layer |

Both idempotent, degrade gracefully, never block.

---

## Worktree lifecycle: git's record decides, gc reaps (added 1.4.0)

Cleanup is no longer a step anyone runs or memorizes — it is a function of
git state, computed by ONE classifier (`_classify_worktrees` in
`scripts/orch-lite`). `doctor`, the hooks' gc pass and `worktree gc` itself all
read it, so no two views of the tree can ever disagree.

**What this cleanup is for.** `git worktree list` is the main agent's "what is in
flight" signal: chat/task/resume routing reads it, and the dispatch gate reads
it before handing out a new area. Every signal used for routing must be honest,
so the purpose of the janitor is to keep that list equal to the work actually
still in progress — an integrated checkout left behind is a false "in flight"
that misdirects the next dispatch. Disk cost is secondary; the list's honesty is
the product.

**The invariant: `dirty => never touch`, `clean => disposable`.** The branch
carries every commit, so a clean checkout is a convenience, not an asset —
re-attaching one costs a single `worktree create`. A dirty checkout is someone's
in-flight work; no clock and no policy justifies deleting it. This is why the
skills could drop the manual T2 cleanup instruction entirely: what preserves a
child's work was never the directory, it is the commit.

**Why a recorded integration, not a marker this CLI holds.** Integration has to
be a fact git already knows, because anything the CLI stores for itself is a
second ledger that can disagree with the first. The two git-native readings are
combined: the ancestry graph (`git branch --merged main --list feature/*`) says
which branches main carries, and main's own reflog (`git log -g main`, subjects
like `merge feature/<fid>: Fast-forward`) says which branches the main agent
merged and when it happened. The reflog is what resolves the one case the
ancestry graph cannot: after a fast-forward integration the branch tip and main's
tip are the same commit, so "just integrated" and "just created, nothing
committed yet" are otherwise indistinguishable — a timestamp or a marker the CLI
placed on the checkout would both answer that question by guessing, and a guess
about someone else's in-flight work is exactly the wrong instrument. A recorded
event answers it instead with something that already happened.
A timestamp survives only where git genuinely offers no record: the retention
window (`--older-than`, default 7 days) speaks for clean checkouts git does not
record as integrated, and it can only ever reap an abandoned experiment — the
branch keeps every commit.

**Fail-safe direction.** If main's record is missing, unreadable, empty or
expired, the branch is treated as NOT integrated and is kept, and the report says
so. Nothing is ever removed on a signal that is not there.

**The verdicts:** unregistered directory on disk → keep + report; dirty → keep +
report; integrated + clean → remove the checkout; not integrated + clean + older
than the retention window → remove the checkout; everything else → keep + report
as waiting. `worktree gc --branches` is the one opt-in that touches branches: it
parks an integrated branch as an `archive/<fid>` tag before deleting, so the
reuse-first entry point survives the cleanup. `--dry-run` only classifies and
prints — run it first; that output is the decision, verbatim.

**When it runs:** after a child finishes (`SubagentStop`) and at every session
start; a host without a subagent-finish event simply falls back to the
session-start pass. All of it is fail-open: the gc pass appends at most one
summary line to the session context, and a crashing janitor cannot break a
session.

---

## Development & Maintenance

Process documents (changelog, open questions, design decisions) live **outside the skill** in `PROGRAMS/docs/lo-meta/` — not read at runtime. That directory is outside this repository: the shipped skill carries no numbered-decision or open-question references, so a reader of the plugin never has to resolve an identifier that the repository does not define.

### Deployment rules (each was a real silent failure)

1. **Copy/sync preserves exec bits and LF.** A `-rw-r--r--` script or a CRLF shebang (`env: 'python3\r'`) kills every hook with no visible error. Self-check after any sync: `ls -l hooks/ scripts/ bin/orch-lite` (all must show `x`) and `grep -r $'\r' hooks/ scripts/ bin/orch-lite` (must be empty).
2. **`~/.zcode/cli/config.json` hook paths are absolute** — renaming the skill directory requires updating them.
3. **Marketplace installers strip exec bits (observed 2026-09-13: cache 644 vs source 755)** — this is one of the reasons `hooks/hooks.json` invokes the launcher through `sh <path>` (an interpreter argument, not a bare executable path) instead of pointing at the `.py` files: the entry point must survive a stripped bit. Never register a `.py` directly and never name an interpreter in a hook command (see "Hook entry points" above). Postmortem: v1.0.1 shipped bash-wrapped python and failed at import-time docstring (user report 2026-09-13).
4. **The plugin install is the only install.** The flat copies (`~/.agents/skills/orch-lite/`, retired 2026-09-13 via tar snapshot `~/.agents/skills/orch-lite-flat-backup-20260913.tar.gz` + `mv` — the retired copy now lives at `~/.zcode/retired/orch-lite-flat-retired`, moved out of the skill-discovery roots on 2026-09-13 because discovery was still listing it as a skill) and `~/.zcode/skills/orch-lite/` are no longer live targets — the plugin (repo checkout / marketplace cache) is the single source of truth; edit here and reinstall/refresh the plugin to propagate. **Dual layout (Phase 1):** `SKILL.md` may sit at the repo root (flat install) or at `skills/orch-lite/SKILL.md` (plugin layout); the repo itself is plugin layout since Phase 1, and session-init resolves both candidates. **Skills layout (v1.0.7):** `skills/` holds TWO skills — `orch-lite/` (main-agent routing protocol) and `orch-lite-executor/` (the dispatched child executor's handbook: standard flow, commit discipline, reporting format; the executor skill is a sibling dir, never referenced by session-init's CONTRACT_SECTIONS).
5. **Hooks are snapshotted at session start** — config/permission fixes only take effect in a NEW session; already-open sessions keep running the old (possibly dead) snapshot.
