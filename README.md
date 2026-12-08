# Orch-lite

[English](#english) · [中文](#中文)

<a id="english"></a>

## English

**Your Agent is working. Why should you stop?**

**Let agents work. Keep the human workflow moving.**

Orch-lite is a lightweight background-execution skill for Coding Agents.

It solves a simple problem: **when an Agent is working, the human should not have to stop working too.**

You can send a task, let it run in the background, and keep thinking, asking questions, refining requirements, making decisions, or starting another task. When the Agent reaches a meaningful checkpoint, you review the result and decide what happens next.

> **What Orch-lite decouples is not task dependency. It decouples Agent execution time from human waiting time.**

---

## The Problem

Coding Agents are good at doing work.

But while they work, you often have to wait.

A typical interaction looks like this:

```text
Human → request A → Agent executes A → Human waits → review → next request
```

The problem is not that A takes time. The problem is that the human workflow is forced to follow the Agent's execution time.

That creates two unnecessary constraints:

- **Your time is coupled to the Agent's execution time.** A long test, build, debugging session, or documentation task can block your next thought.
- **Your conversation becomes an execution log.** Requirements and decisions get mixed with shell output, diffs, test results, and debugging details.

Orch-lite changes the time structure instead:

```text
Human workflow ─────────────────────────────────→
Agent A       ───────────────→
Agent B             ───────────────→
Agent C                    ───────────────→
```

The Agent keeps working. The human keeps moving.

![Orch-lite: two decoupled timelines](docs/orch-lite.png)

---

## The Idea

Orch-lite gives the human workflow and Agent execution **independent timelines**.

A typical workflow becomes:

1. You send task A.
2. Orch-lite dispatches A to background execution.
3. You continue the conversation or start thinking about B.
4. A finishes and waits at a meaningful checkpoint.
5. You review A and decide whether to continue, revise, or integrate.
6. Meanwhile, other independent work can keep moving.

The important distinction is:

```text
Not this:
    decouple task A from task B

But this:
    decouple Agent execution time
                 from
          human waiting time
```

**Logical dependencies remain. Human decisions remain. Waiting is what changes.**

---

## Why Orch-lite?

### Keep working

An Agent can spend minutes running tests or debugging without occupying your entire interaction loop. You can continue with another thought instead of watching the Agent work.

### Keep deciding

Background execution does not mean autonomous decision-making. When a result requires review, revision, integration, or a direction choice, the decision comes back to the human.

**What changes is waiting. What does not change is human control.**

### Keep conversations clean

The main conversation is for requirements, ideas, questions, decisions, and review — not a continuous stream of execution logs. Background Agents carry the operational detail while the main session stays focused on intent and direction.

---

## Quick Start

Orch-lite installs as two skills and two hooks — nothing else. Instead of a per-platform install table that goes stale the moment a vendor renames an event, the method below is a procedure your host's own agent can follow: it reads your host's hook documentation, adapts the wiring, and verifies it. On a new platform, paste the prompt from "Hand This to Your Agent" and let it work.

### What the Plugin Needs

- One hook slot that fires at **session start** and injects the protocol into context.
- One hook slot that fires **before a sub-agent dispatch** and validates the dispatch package.
- Both call **one entry command**: `bin/orch-lite session-start` and `bin/orch-lite pre-tool-use` (or `bin/orch-lite.cmd` when the host's shell cannot run sh). The entry point finds the interpreter itself and fails open, so the only thing to adapt is the manifest wiring.

### Questions to Answer About Your Host

Answer these from the host's own plugin/hook docs — not from a table:

1. Where does a plugin manifest live, and what is it called?
2. What are the hook event names, and what casing do they use?
3. Is the hook command run through a shell, and which shell on this OS?
4. Does the host expand a plugin-root variable? If not, use an absolute path.
5. Is there a separate per-OS command field? If so, never rely on it alone.
6. What is the dispatch/child-agent tool name that the pre-dispatch matcher must match on this host?
7. Does the host require trusting or approving the hook config after an edit?
8. Is the hook output contract the same: exit 2 blocks the tool with the stderr reason, and `hookSpecificOutput.additionalContext` injects text?

### Decision Rules

- The host runs hooks through a sh-compatible shell → wire `sh <plugin-root>/bin/orch-lite <subcommand>`.
- The host runs PowerShell or cmd → use `bin/orch-lite.cmd`.
- The host has a process/argv mode that skips the shell → prefer it, passing the script path as argv.
- The host has no hook runner at all → install the skill alone, and state plainly which guarantee is lost: dispatch gating and automatic injection degrade to model-layer discipline, not enforced constraints.
- After editing hook config, always re-trust/reload it — otherwise the host skips the hooks silently.

### Hand This to Your Agent

```text
Install the Orch-lite plugin (github.com/LYJ132/orch-lite) on this host. You
know this host better than any list can: read its own plugin and hook
documentation and answer for it — manifest location and name; hook event names
and their casing; which shell (if any) runs hook commands on this OS; whether a
plugin-root variable is expanded; whether per-OS command fields exist; the tool
name that dispatches a child agent; whether hook config must be re-trusted
after an edit; whether exit 2 blocks a tool and hookSpecificOutput.additionalContext
injects context. Then wire exactly two hooks to one entry command,
<root>/bin/orch-lite, with the subcommands session-start and pre-tool-use
(matching the dispatch tool name), re-trust the config, and run the self-check:
a new session must show the orch-lite protocol text injected, and a
deliberately malformed dispatch package must be rejected. Report which checks
passed and where this host logs hook failures.
```

### Self-Check

- In a **new session**, dispatch something trivial and confirm the protocol text was actually injected; then ask for a deliberately malformed dispatch package and confirm it is rejected.
- No sign the hooks ever ran → the wiring is **inactive**: wrong event name or casing, or the config was never trusted or loaded. The host logged a hook failure → the wiring is **broken**: read the host's hook/debug log for the command's stderr and exit code — usually a shell or path problem, not the plugin's.

One worked example ships in this repo: `.qoder-plugin/` shows what the two pointer files — manifest plus hook wiring — look like for one host. The repo carries manifests for more than one host; read the closest one and adapt it rather than pasting blindly.

---

## Orch-lite vs. Multi-Agent

Orch-lite uses multiple agents where background execution benefits from them, but **Multi-Agent is a means, not the product goal.**

| | Multi-Agent systems | Orch-lite |
|---|---|---|
| Primary concern | Agent collaboration | Human-Agent workflow |
| Main question | How should agents work together? | Why must humans wait while an Agent works? |
| Main mechanism | Multiple agents and coordination | Background execution and task continuity |
| Human role | Depends on the system | Remains responsible for meaningful decisions |

Orch-lite is not trying to maximize agent count, build an agent swarm, or create a general-purpose distributed scheduler.

Its question is much simpler:

> **Why should your work stop because your Agent is busy?**

---

## Design Principles

### 1. Decoupling

**The human and the Agent do not have to work on the same clock.**

The goal is not to remove task dependencies. If B depends on A, B still depends on A's result. The goal is to prevent that dependency from unnecessarily turning into human waiting time.

### 2. Decisions Stay with the Human

Machines can execute work in parallel; meaningful decisions remain with the human.

```text
Agent executes
      ↓
needs direction / review
      ↓
human decides
      ↓
Agent continues
```

Background execution does not mean handing over control. It means the Agent can work while the human continues their own workflow.

### 3. Multi-Agent Is a Means, Not the Goal

Background agents, task state, Git, and worktrees exist to support the workflow above. They are implementation mechanisms, not the reason Orch-lite exists.

---

## How It Works

At a high level, Orch-lite does four things:

1. **Dispatches execution** — the main session handles intent, conversation, routing, and decisions; concrete write/execution work is dispatched to background Agents.
2. **Keeps state in git** — feature branches, worktrees, and branch history track background work independently of any single session (no state file).
3. **Isolates write work by construction** — every write task runs in its own Git worktree, so concurrent tasks cannot interfere with each other.
4. **Reuses work and conclusions** — existing Agent sessions and historical task conclusions can be reused instead of repeatedly starting from zero.

<details>
<summary>Technical architecture</summary>

### Main session and child Agents

Orch-lite defines responsibilities through two skills:

| Skill | Audience | Responsibility |
|---|---|---|
| `orch-lite` | Main session | Understand intent, route requests, dispatch tasks, coordinate state, and integrate results |
| `orch-lite-executor` | Child Agent | Execute the dispatched task within workspace, commit, and reporting boundaries |

The main session focuses on the human-facing workflow. The child Agent handles the concrete execution.

### Task tracking: git branches

Background work state lives in git rather than inside one conversation. Each feature gets one long-lived `feature/<feature-id>` branch; branch history, `git worktree list`, and merged-branch state make work status queryable and resumable even when a session ends or an Agent changes.

The branch IS the record: commits (authored by the feature id), products, and integration state.

### Isolation and parallelism

Git isolation is applied to every write task by construction:

- A write task always runs in its own Git worktree, prepared before the dispatch;
- A read-only task needs no worktree — it writes nothing;
- If the worktree cannot be prepared, the dispatch stops and is reported — there is no fallback to writing in the primary tree;
- The repository is prepared by code, not by prose: an existing one is reused, a new one is created only when the project root is unambiguous, `.gitignore` is never overwritten, and the user's files are never staged to manufacture a baseline;
- Child Agents do not integrate directly into `main`; integration remains a controlled step;
- If integration encounters a conflict, the decision can be handed back to the human.

```text
          Repository
   ┌──────────┼──────────┐
   ↓          ↓          ↓
 Task A     Task B     Task C
 worktree   worktree   worktree
   │          │          │
   ↓          ↓          ↓
 Agent A    Agent B    Agent C
```

### Reuse

Before dispatching new work, Orch-lite can inspect the feature's branch history (`git log feature/<fid>`) and reuse prior conclusions. When an existing Agent context is still useful, continuation can avoid rebuilding context from scratch.

</details>

---

## What Orch-lite Does Not Do

Orch-lite is deliberately not trying to solve everything:

- It does **not** remove logical task dependencies.
- It does **not** make every task parallelizable.
- It does **not** make Agents fully autonomous.
- It does **not** eliminate human review or decision-making.
- It does **not** exist to maximize the number of Agents.
- It does **not** replace the human workflow with an autonomous swarm.

It changes **when the human has to wait**, not **what the work depends on**.

---

## FAQ

### Is Orch-lite another Multi-Agent framework?

Not primarily. Multi-Agent execution is one mechanism Orch-lite can use. The product problem is the coupling between Agent execution time and human waiting time.

### Does background execution mean Agents become autonomous?

No. Background execution separates execution from waiting; it does not remove human decision points.

### Can dependent tasks run in parallel?

Only when their logical dependencies allow it. Orch-lite does not pretend that background execution removes dependencies. If B needs A's result, B still needs A's result.

### Where do execution details go?

Execution happens in the background task's context and workspace. The main conversation can stay focused on requirements, decisions, and review instead of carrying every execution detail.

---

## Closing

Orch-lite does not try to make humans unnecessary.

It makes waiting unnecessary **when waiting isn't required by the work itself.**

```text
Agent works.
Human keeps moving.
```

**Let agents work. Keep the human workflow moving.**

---

<a id="中文"></a>

## 中文

**Agent 在工作，为什么你也必须停下来？**

**让 Agent 去工作，让人的工作流继续。**

Orch-lite 是一个面向 Coding Agent 的轻量级后台执行 Skill。

它解决的是一个很简单的问题：**Agent 在执行任务时，人不应该也被迫停下来等待。**

你可以提出任务，让它在后台执行；与此同时，你继续思考、提问、补充需求、调整方向，甚至开始另一个任务。Agent 到达需要关注的检查点后，再由你审核结果并决定下一步。

> **Orch-lite 解耦的不是任务依赖，而是 Agent 的执行时间与人的等待时间。**

---

## 问题是什么？

Coding Agent 很擅长做事情。

但 Agent 工作的时候，人往往必须等。

传统交互通常是：

```text
人 → 提出 A → Agent 执行 A → 人等待 → 审核 → 下一个需求
```

问题并不是 A 需要时间，而是**人的工作流被迫跟着 Agent 的执行时间走。**

于是产生两个不必要的限制：

- **人的时间与 Agent 的执行时间绑定。** 测试、构建、调试、文档生成等耗时工作，都可能阻塞人的下一个想法。
- **对话逐渐变成执行日志。** 需求和决策与命令输出、diff、测试结果、调试细节混在一起。

Orch-lite 改变的是时间结构：

```text
人的工作流 ─────────────────────────────────→
Agent A       ───────────────→
Agent B             ───────────────→
Agent C                    ───────────────→
```

Agent 持续工作，人也持续前进。

![Orch-lite：两条时间线解耦](docs/orch-lite.png)

---

## 核心思路

Orch-lite 让**人的工作流与 Agent 的执行拥有独立的时间线。**

典型流程变成：

1. 你提出任务 A。
2. Orch-lite 将 A 派发到后台执行。
3. 你继续聊天、思考，或者开始考虑 B。
4. A 完成后停在需要关注的检查点。
5. 你审核 A，并决定继续、修改还是整合。
6. 与此同时，其他不存在逻辑依赖的工作可以继续推进。

最重要的区别是：

```text
不是：
    解耦任务 A 与任务 B

而是：
    解耦 Agent 的执行时间
              与
          人的等待时间
```

**逻辑依赖仍然存在，人的决策权仍然存在，改变的是等待。**

---

## 为什么是 Orch-lite？

### 人可以继续工作

Agent 可以花几分钟运行测试、调试，而不必占住整个交互循环。你不需要盯着 Agent 工作，可以继续思考自己的事情。

### 人仍然掌握决策权

后台执行不等于自主决策。当结果需要审核、修改、整合或方向判断时，决策仍然回到人手中。

**改变的是等待，不是人的决策权。**

### 对话保持干净

主会话应该承载需求、想法、问题、决策与审核，而不是持续堆积执行日志。后台 Agent 负责操作细节，主会话保持对目标与方向的关注。

---

## 快速开始

Orch-lite 的安装只涉及两个 Skill 与两个 Hook，没有别的。这里不提供按平台罗列的安装表——厂商一改事件名，表格就会过期。下面是一套你的宿主的 Agent 自己能执行的方法：让它阅读所在宿主的 hook 文档，自行完成接线并验证。换到新平台时，把"把这段提示交给你的 Agent"中的内容粘贴给它即可。

### 插件需要宿主提供什么

- 一个在**会话开始时**触发的 hook 槽位，把协议注入上下文。
- 一个在**子 Agent 派发之前**触发的 hook 槽位，校验派发包。
- 两者都调用**同一个入口命令**：`bin/orch-lite session-start` 与 `bin/orch-lite pre-tool-use`（宿主 shell 无法运行 sh 时使用 `bin/orch-lite.cmd`）。入口会自行寻找解释器、内部出错时 fail-open，需要适配的只有清单接线。

### 需要回答的宿主问题

从宿主自己的插件/hook 文档里找答案，而不是从表格里：

1. 插件清单放在哪里、叫什么名字？
2. hook 事件名是什么、大小写风格如何？
3. hook 命令是否经由 shell 执行？在这个操作系统上是哪个 shell？
4. 宿主是否展开插件根目录变量？不展开就改用绝对路径。
5. 是否存在单独的按操作系统区分的命令字段？如果有，绝不能只依赖它。
6. 本宿主上派发子 Agent 的工具名是什么——pre-dispatch 的 matcher 必须匹配它？
7. 修改 hook 配置后，宿主是否需要重新信任或重载？
8. hook 输出契约是否相同：exit 2 阻断工具并回传 stderr 原因，`hookSpecificOutput.additionalContext` 注入上下文？

### 决策规则

- 宿主经由 sh 兼容 shell 执行 hook → 接成 `sh <插件根目录>/bin/orch-lite <子命令>`。
- 宿主运行 PowerShell 或 cmd → 使用 `bin/orch-lite.cmd`。
- 宿主有不经过 shell 的进程/argv 模式 → 优先使用它，把脚本路径作为 argv 传入。
- 宿主完全没有 hook 运行器 → 只安装 Skill，并明确说出失去的保证：派发包门禁与自动注入退化为模型层自律，不再是强制约束。
- 任何 hook 配置修改后，务必重新信任/重载，否则宿主会静默跳过 hook。

### 把这段提示交给你的 Agent

```text
请在本宿主安装 Orch-lite 插件（github.com/LYJ132/orch-lite）。你比任何平台列表
都更了解你所运行的宿主：阅读本宿主的插件与 hook 文档，并回答——插件清单的位置
与名称；hook 事件名及其大小写；hook 命令在本系统经由哪个 shell（若有）执行；
是否展开插件根目录变量；是否存在按操作系统区分的命令字段；派发子 Agent 所用的
工具名；hook 配置修改后是否需要重新信任；exit 2 是否阻断工具、
hookSpecificOutput.additionalContext 是否注入上下文。然后把恰好两个 hook 接到
同一个入口命令 <root>/bin/orch-lite，子命令分别为 session-start 与
pre-tool-use（matcher 匹配本宿主的派发工具名），重新信任配置，并完成自检：新
会话必须出现被注入的 orch-lite 协议文本，一个故意构造错误的派发包必须被拒绝。
报告各项结果，并说明本宿主的 hook 失败记录在哪里查看。
```

### 自检

- 在**新会话**里派发一个简单任务，确认协议文本确实被注入；再故意派发一个格式错误的派发包，确认它被拒绝。
- 完全看不到 hook 运行过的痕迹 → 接线**未生效**：事件名或大小写不对，或配置从未被信任/加载。宿主记录了 hook 失败 → 接线**已损坏**：去宿主的 hook/调试日志里查命令的 stderr 与退出码——通常是 shell 或路径问题，而不是插件本身。

本仓库里有一份完整示例：`.qoder-plugin/` 展示了其中一个宿主的两个指针文件（清单与 hook 接线）的样子。仓库为不止一个宿主提供清单；请读出最接近的那份再适配，而不是盲目照抄。

---

## Orch-lite 与 Multi-Agent

Orch-lite 会在后台执行适合的场景中使用多个 Agent，但 **Multi-Agent 是手段，不是产品目标。**

| | Multi-Agent 系统 | Orch-lite |
|---|---|---|
| 主要关注 | Agent 之间如何协作 | 人与 Agent 如何共同工作 |
| 核心问题 | Agent 应该如何一起工作？ | Agent 工作时，人为什么必须等待？ |
| 主要机制 | 多 Agent 与协作机制 | 后台执行与任务连续性 |
| 人的角色 | 因系统而异 | 仍然负责重要决策 |

Orch-lite 不追求 Agent 数量，不以 Agent swarm 为目标，也不是一个通用的分布式调度系统。

它真正想问的是：

> **Agent 在工作，为什么你的工作也必须停下来？**

---

## 设计原则

### 1. 解耦

**人和 Agent 不必按照同一只时钟工作。**

这里解耦的不是任务依赖。如果 B 依赖 A，那么 B 仍然依赖 A 的结果。我们要做的是防止这种依赖不必要地变成人的等待时间。

### 2. 决策权始终在人手中

机器可以并行执行，人仍然掌握重要决策：

```text
Agent 执行
    ↓
需要方向 / 审核
    ↓
人做决定
    ↓
Agent 继续
```

后台执行并不意味着把控制权交出去，而是让 Agent 工作时，人也可以继续自己的工作流。

### 3. Multi-Agent 是手段，不是目的

后台 Agent、任务状态、Git、worktree 等机制，都是为了支持上述工作方式而存在的实现手段，而不是 Orch-lite 本身的最终目标。

---

## 它是怎么工作的？

从用户视角看，Orch-lite 主要做四件事：

1. **派发执行** — 主会话负责理解意图、对话、路由与决策；具体写入和执行工作交给后台 Agent。
2. **状态落在 git** — feature 分支、worktree 与分支历史独立记录后台工作，不依赖某一次会话（无状态文件）。
3. **按构造隔离写入工作** — 每个写入任务都在独立的 Git worktree 中执行，并发任务因此不会互相干扰。
4. **复用已有工作与结论** — 优先利用已有 Agent 上下文和历史任务结论，减少重复劳动。

<details>
<summary>技术架构</summary>

### 主会话与子 Agent

Orch-lite 通过两份 Skill 划分职责：

| Skill | 面向 | 职责 |
|---|---|---|
| `orch-lite` | 主会话 | 理解意图、路由请求、派发任务、协调状态、整合成果 |
| `orch-lite-executor` | 子 Agent | 在工作区、提交和报告边界内执行被派发的任务 |

主会话聚焦人与 Agent 的交互工作流，子 Agent 负责具体执行。

### 任务追踪：git 分支

后台工作的状态落在 git 里，而不是某一次对话里。每个 feature 对应一条长期存在的 `feature/<feature-id>` 分支；分支历史、`git worktree list` 与合并状态使得即使会话结束或 Agent 发生变化，工作状态仍然可以被查询和恢复。

分支本身就是记录：提交（以 feature id 署名）、产物与整合状态。

### 隔离与并行

Git 隔离对每个写入任务都是构造性保证：

- 写入任务始终在独立的 Git worktree 中执行，派发前准备好隔离工作区；
- 只读任务不需要 worktree——它不写任何东西；
- 隔离工作区准备失败时，派发会停止并上报，不会退回主工作区写入；
- 仓库准备由代码保证而非文字约定：优先复用已有仓库，只有项目根目录明确时才初始化，不覆盖 `.gitignore`，也不会为了造基线而暂存用户文件；
- 子 Agent 不直接把结果整合进 `main`，整合保持为受控步骤；
- 如果整合发生冲突，可以把决策交还给人。

```text
          Repository
   ┌──────────┼──────────┐
   ↓          ↓          ↓
 Task A     Task B     Task C
 worktree   worktree   worktree
   │          │          │
   ↓          ↓          ↓
 Agent A    Agent B    Agent C
```

### 复用

派发新任务前，Orch-lite 可以检查该 feature 的分支历史（`git log feature/<fid>`）并复用已有结论。如果已有 Agent 上下文仍然有价值，也可以继续使用，而不是重新建立上下文。

</details>

---

## Orch-lite 不做什么

Orch-lite 有意不试图解决所有问题：

- **不会**消除逻辑任务依赖；
- **不会**让所有任务都可以并行；
- **不会**让 Agent 完全自主；
- **不会**取消人的审核与决策；
- **不会**以增加 Agent 数量为目标；
- **不会**用自主 Agent swarm 取代人的工作流。

它改变的是**人在什么时候需要等待**，而不是**工作本身依赖什么**。

---

## 常见问题

### Orch-lite 是另一个 Multi-Agent 框架吗？

不是以此为主要目标。Multi-Agent 是 Orch-lite 可以使用的一种实现机制，真正要解决的是 Agent 执行时间与人的等待时间之间的绑定。

### 后台执行是不是意味着 Agent 更加自主？

不是。后台执行只是把执行与等待分离，并没有取消人的决策节点。

### 有依赖关系的任务也可以并行吗？

只有在逻辑依赖允许的情况下才可以。如果 B 必须依赖 A 的结果，那么 B 仍然需要等待 A 的结果。Orch-lite 不会因为后台执行而消除真实的任务依赖。

### 执行细节去哪了？

执行发生在后台任务自己的上下文和工作区中。主会话可以主要承载需求、决策与审核，而不必承载全部执行细节。

---

## 结语

Orch-lite 不试图让人变得不再重要。

它只是让**那些并非工作本身所要求的等待，不再阻塞人的工作流。**

```text
Agent 去工作。
人继续前进。
```

**让 Agent 去工作，让人的工作流继续。**
