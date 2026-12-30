# INSTALL.md — Orch-lite Installation & Host Adaptation

Audience: **the agent performing the installation** on the user's machine. Follow the steps **in order** — check hook support **first**, because the hook code, launcher and Python runtime are only needed on the hook path.

Orch-lite ships **two skills** (`skills/orch-lite` for the main session, `skills/orch-lite-executor` for dispatched child agents) and **optional hooks** (routed through one launcher: `bin/orch-lite` for POSIX `sh`, `bin/orch-lite.cmd` for Windows).

Non-negotiable rules throughout this file:
1. **Never point a hook at a `.py` file directly or write a bare `python3 ...py` command.** Hooks call `sh <plugin-root>/bin/orch-lite <subcommand>` (`session-start`, `pre-tool-use`, `gc`), or `bin/orch-lite.cmd` on Windows. Never edit `hooks/*.py` or `scripts/orch-lite` to fit a host — adapt the host's manifest / hook registration (or add a thin wrapper script) instead.
2. **Ask before installing software or editing user config.** Dependency installation, host config edits, and removal of pre-existing skill/hook entries all require explicit user consent, and config files must be backed up before editing.
3. **No double install.** Either one plugin/hook install or one skill-only install is live at a time — never both.

---

## Step 1 — Scan platforms and check hook support FIRST

1. Non-invasively scan common host directories and CLIs on the user's machine — e.g. `~/.claude`, `~/.zcode`, `~/.codex`, `~/.qoder`, `~/.agents`, plus CLIs on PATH (`claude`, `zcode`, `codex`, `qoder`, etc.).
2. **Confirm the target platform with the user** if more than one host is found (and ask which host if none is auto-detected). Never write into a host the user did not pick.
3. Check the target host's **current official plugin/hook documentation** to decide: **does this host support hooks (and are they enabled)?** Do not rely on a hardcoded platform table — event names and plugin formats change across versions.

### Branch A — Host has no hook support (or user keeps hooks off): skill-only install

In skill-only mode the hook scripts and launcher are not used, so **do not install Python or hook dependencies and do not write hook configurations**.

1. Obtain the repo (clone or download), then copy both skill directories into the host's skill discovery folder, keeping them as **siblings**:
   - `skills/orch-lite/` → `<skills-root>/orch-lite/`
   - `skills/orch-lite-executor/` → `<skills-root>/orch-lite-executor/`
2. **Tell the user explicitly what changes without hooks:**
   - Automatic session-start protocol injection and pre-dispatch package gating are **off**. Routing and dispatch compliance rely on model discipline (Git worktrees can still isolate branches when the user uses them).
   - **The skill does not start itself.** Without a `SessionStart` hook, **the user must explicitly specify/trigger it in every new session** — e.g. by writing `Use the orch-lite skill to orchestrate this task` in the first message, or via the host's skill selector.
   - Child agents only follow the handbook if they load `orch-lite-executor`; without a gate, the user can state in the request that sub-agents must read that skill.

**Stop here.** Skip Steps 2 and 3 and go to Step 4 for the hand-off summary.

### Branch B — Host supports hooks

Continue to Step 2.

---

## Step 2 — Detect hook dependencies: Git and Python 3

Run read-only checks first:

- **Git:** `git --version` (needed for worktree isolation and `feature/<fid>` branches).
- **Python 3 (>= 3.9, stdlib only — nothing to `pip install`):**
  - Check in launcher order: `"$ORCH_LITE_PYTHON"` → `python3` → `python` (also `uv run --python 3.12 python` if `uv` is present).
  - On Windows also probe `py -3 -c "pass"` (a Store stub may exist without real Python) and `py -3 --version` first.

If either dependency is missing:
1. **Tell the user plainly what is missing and what it affects:** missing Git → worktree/branch isolation cannot run; missing Python → hooks cannot run.
2. **Ask the user whether they want you to install it**, offering OS-appropriate options (for example: Windows `winget install Git.Git` / `winget install Python.Python.3.12`; macOS `brew install git python@3.12`; Debian/Ubuntu `sudo apt install git python3`). **Do not run any install command before the user says yes.**
3. Re-run the read-only checks after installation to confirm they are on PATH.
4. If the user declines Python, fall back to **Step 1 → Branch A (skill-only)** and state that downgrade explicitly.

---

## Step 3 — Adapt hook/plugin format to the platform

Perform the adaptation yourself — do not dispatch a sub-agent:

> 请查看 `<目标平台>` 当前的 hook 与插件注册格式（以该平台官方最新文档为准），据此为该平台创建并适配本仓库的插件清单与 hook 配置，使其符合该平台的插件格式。

The repository ships only the `.claude-plugin/` marketplace/plugin manifest (for ZCode/Claude-style plugin discovery); other hosts are not pre-shipped — create/adapt the manifest and hook wiring for the target host in this step. Do not rely on hardcoded per-platform tables — look up the platform's live documentation, and follow the repo's global rules above (hooks point to `bin/orch-lite` / `bin/orch-lite.cmd` via the launcher, matcher matches the host's actual sub-agent dispatch tool name, back up configs and get consent before editing, complete host trust/approval if required). Report what you changed to the user.

---

## Step 4 — Reload, verify, and hand off

1. Open a **new session** (hook snapshots load at session start) and complete any host trust/approval step required after hook edits.
2. Run the behavioral checks:
   - **Injection check:** a new session shows the injected orch-lite sections. If missing, hooks are inactive — do not report installation as enforcing.
   - **Gate check (hooks mode only):** a deliberately malformed dispatch package is denied with a reason.
   - **Single-install check:** skills and hooks are registered once (no doubled injections or duplicate skill names).
3. Give the user a short summary: install mode (full hooks vs skill-only), backup paths for edited configs and how to roll back, and — if skill-only — the exact trigger phrase they must paste to start the skill.
