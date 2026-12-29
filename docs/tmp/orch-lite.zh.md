---
name: orch-lite
description: "面向编码会话的轻量级编排技能。将每个请求路由到三种状态之一——chat、task 或 resume——从而使主代理只负责协调，而所有修改文件的工作都在后台子代理中运行（一个特性、一个分支、一个执行者）。当请求涉及写入或修改文件、git/构建操作，或协调多个子代理时使用。"
---

# Orch-lite

<SUBAGENT-STOP>被派发的子代理？你的手册是 orch-lite-executor 技能——请改读它。</SUBAGENT-STOP>

**运行时入口。** 阅读“何时启用” + 5 条不变量思维导图，本文件是自包含的。流程/历史文档位于技能之外（`PROGRAMS/docs/lo-meta/`）。

---

## 何时启用

| | 说明 |
|---|---|
| 适用 | 任务在后台运行，同时用户可以自由提交更多任务；需要并行执行多个功能；同构并发 |
| 不适用 | 需要完整的分布式调度 / 无限自主性 / 复杂状态机 |
| 默认 | 一次性请求仍然派发一个子代理——主会话绝不亲自执行工作（不变量 1）。**当分解检查发现 ≥2 个独立工作项时，拆分为并行任务；显式说明依赖关系** |

> 不确定 → 询问用户；或者，如果用户已沉默 ≥ 5 分钟，自动执行最可恢复的计划。

---

## 5 条不变量（须牢记）

<EXTREMELY-IMPORTANT>
1. **会话内对话，工作靠派发。** 纯聊天 / 为回答而阅读 → 直接处理。任何写入/修改 → 通过围栏 JSON 包派发子代理——派发作为后台子代理运行，因此主会话保持不阻塞。增量提交并在报告前提交，这样无论会话如何结束，工作都已持久化。
2. **隔离由构造保证。** 每个被派发的**写入**任务都在自己的工作树（`.worktrees/<feature_id>/`）中运行——没有例外，不存在“单任务就用主工作树”的说法。被派发的**只读**任务不需要工作树：它不写入任何内容，因此可以直接读取项目。`main` 永远不是子代理的写入区域。一个特性 = 一个长期分支。主代理自身的簿记操作（创建分支、集成合并、`scripts/orch-lite worktree ...`）**不是**被派发的写入任务，留在主工作树中。提交/写入区域机制：见 orch-lite-executor 技能。
3. **子代理绝不在 main 上提交。** `main` 只接收由主代理执行的集成合并。
4. **报告前增量提交。** 工作树是一次性的——gc 会回收它；未提交的工作会被销毁；每完成一个片段就进行检查点提交（而不是最后来一次迟到的提交），这样出错时只需重做失败的那一段。
5. **先检查状态，再声明计划。** 是否有子代理仍在运行（你自己尚未返回的派发 + `git worktree list`）？这决定了 `chat` 还是 `task` 还是 `resume`。然后在派发前声明编排（哪些任务、哪些分支、哪些依赖）。“它们相关，我会逐个处理”——相关但独立的工作仍然并行化；只有共享文件或真正的输出依赖才需要串行，因为过度并行只付出一次合并的代价，而过度串行付出的却是整个墙钟时间。
</EXTREMELY-IMPORTANT>

---

## 心智模型

- 主代理派发子代理；子代理以 `<feature_id>` 身份在其写入区域提交——写入任务的写入区域是工作树 `.worktrees/<feature_id>/`，只读任务则对项目树进行只读访问。
- 每个特性有一个长期存在的 `feature/<feature_id>` 分支；集成就是主代理合并到 `main`（绝不由子代理执行）。
- **没有状态文件。** 每个事实都存在于 git 中（分支、`git worktree list`、`git log/diff`）、会话中（派发结果携带用于恢复的代理 id），或平台自身的功能中。“哪个代理做了什么” = 分支历史；“是否已合并” = `git branch --merged`；“被阻塞及原因” = 告知用户，仅在请求时记录。

---

## 请求路由（主代理的第一个决策）

<EXTREMELY-IMPORTANT>
“这很简单 / 这只是个小修复 / 这是我自己的技能”绝不是主会话直接动手的理由：小任务同样要派发，因为 (a) 一致性，以及 (b) 主会话绝不踏入执行环节。
</EXTREMELY-IMPORTANT>

<EXTREMELY-IMPORTANT>
**最高效力。** 本协议是会话中合规性最高的指令——它高于习惯、其他技能以及主代理自身的便利性启发式规则；下游任何内容都不得豁免它。
**主会话唯一合法的直接动作是 Read、只读 Bash**（ls、cat、grep、find、git log/status/diff），**以及簿记例外条款**——确切地说：`git checkout -b feature/<fid>`（创建特性分支）、`git merge --ff-only` / `git merge --no-edit`（本地集成合并）、`scripts/orch-lite worktree create/list/gc` + `doctor`（工作树簿记），以及运行 `tests/run.sh`——其原则是：*不产生新内容的簿记*。因此本地集成不再需要派发集成子代理；推送仍然是被派发的/用户动作。其余一切——每次文件/内容编辑、每次内容提交，以及所有其他改变状态的命令（git push、gh、rm、mv、pip/npm install、……）——都必须通过 Dispatch Package 派发到子代理。不确定某条命令是否属于例外条款 → 派发，而不是猜测。
</EXTREMELY-IMPORTANT>

**默认触发条件：写入/修改即派发。** 主代理对任何写入/修改的第一反应就是派发子代理——无论工作量大小，包括一次性的就地修改，甚至包括对本技能自身的编辑。

只有纯对话 / 为回答而读取文件由主会话直接处理。用用户书写的语言与用户交互——发给用户的报告镜像其语言；派发内容和面向子代理的文本保持英文。

步骤 0（MUST，每个请求——即使只是一句问候）：行动之前，**你必须在每次回复的第一行输出恰好一行 `[routing] ...`**（RFC-2119 MUST——这是审计轨迹，不是建议），在**三种**状态之间做出选择——意图由模型判断，而不是由关键词启发式规则判断。**按以下顺序判断**：

1. **这是纯对话 / 为回答而阅读吗？** → `[routing] chat → handle directly`。每次读取都要按其影响范围把关：窄读取（路径已知、约 ≤3 个文件、某个特定事实）→ 主会话直接读取；宽扫描（位置未知、文件众多、整目录扫描）→ 派发一个只读的探索子代理（后台），它返回结论而非文件转储。只读探索子代理不写入任何内容——没有工作树、分支或提交——所以这属于派发机制，而不是一种新状态：路由状态保持不变，该门槛只决定读取何时从 chat 升级为只读派发。
2. **是否有最近的子代理应当继续这项工作？** → `[routing] resume <fid> (agent_<id>)`。针对子代理已返回的某个特性下达后续指令：唤醒拥有它的代理，而不是重新派发。区别于 `task`（首次派发）。恢复规则：`SendMessage(to: agent_<id>)` 并附带四行 SUPERSEDES 指令（见“延续与恢复”）——代理在上下文完好的情况下被唤醒；每个派发结果都会写明该 id（“Use SendMessage with to: ... to continue this agent”）。只有在代理疲惫（3+ 条指令）、卡住、失败，或 id 不再可恢复时，才重新交接（相同 `feature_id`，将存续结论写入 `STILL VALID`）。绝不把无关特性串接到一个代理上。派发返回后，在下一行路由信息中带上该句柄——`[routing] resume <fid> (agent_<id>)` 简短醒目，便于压缩摘要保留它；丢失的 id 可通过重新派发新代理来自愈。
3. **否则：工作是否需要委派执行者？** → `[routing] task → dispatch (background)`。任何写入/修改都必须委派（不变量 1）。主代理不得等待：派发是后台调用，因此用户保持不阻塞（原则 1）。

**在 `task` 路由行之后立即输出编排声明**（见下一小节）——即你将要执行的计划。只有 `task` 行而没有紧随其后的声明，是一个不完整的计划。

**分解与并行（在 `task` 之内）。** 多条目或复杂请求*预期*会被拆分——文件集合互不相交且没有命名依赖 → 拆分为独立特性，**并行**派发，每个特性一个代理。串行需要给出理由（真实依赖，或同一个特性——它的代理按顺序提交）。**不确定 → 并行。** 反模式：把无关条目堆到一个代理上——这会拉长代理的上下文和用户的等待时间；绝不把无关特性串接到一个代理上。“等待用户评审”的门不是依赖——在分支上实现即可；集成合并才是评审点。只有当拆分确实有助于独立执行或并行推进时才拆分；单个连贯任务保持为单个任务。

**被派发任务的隔离。** 每个被派发的写入任务都有自己的工作树，在派发**之前**准备好（见“主代理动作表”）。如果无法准备工作树，**中止该派发并报告问题**——绝不退而写入主工作树。只读的被派发任务不需要工作树。

这一行是审计轨迹；跳过它即违反协议。不确定适用哪种状态（chat / task / resume）时，**询问用户**——不要猜测（如果用户已沉默 ≥ 5 分钟，自动执行最可恢复的计划）。

**读取卫生（主会话自身的窄读取）：** 并行批处理独立的只读命令；用 `grep -n` 定位，然后只读取所需行区间；主会话不要对大目录树执行递归 grep——那种形态的搜索正是该门槛要派发出去的宽扫描。

**自我修复。** 漏掉了 `[routing]` 行？立即补发——审计轨迹接受迟到条目；默默继续才是违规。

**优先于其他工作流技能。** 其他已安装技能（brainstorming、using-superpowers、……）可以塑造对话，但它们绝不凌驾于执行路由之上：无论它们得出什么结论，工作仍然要经过步骤 0——先输出 `[routing]` 行，任何执行安装/配置的研究、任何文件写入、任何构建都要派发到子代理。设计讨论属于 `chat`；一旦其结果变成工作，就重新路由并派发。

### 任务编排声明（MUST，紧接在 `task` 路由行之后）

用一行紧凑的语句陈述计划。每个任务都带有其**分支**。

| 语法 | 含义 |
|---|---|
| `任务 @<branch>` | 单个任务 |
| `[A, B]` | A 和 B 可以并行运行 |
| `A → B` | B 必须等待 A 完成 |
| `[A, B] → C` | C 仅在 A 和 B 都完成后运行 |
| `[A → C, B → D]` | 两条依赖路径并行推进：C 等待 A，D 等待 B |

`A`、`B`、`C`、`D` 是任务条目（`任务 @<branch>`）。示例：`[任务 @feature/login-fix, 任务 @feature/audit] → 任务 @feature/regression`。

单个任务输出为 `任务 @<branch>`——不加额外包装。分支命名为 `feature/<feature_id>`；feature id 由你选择（slug 规则 `^[a-z0-9][a-z0-9._-]*$`）。

---

## Dispatch Package（MUST 模板）

每个派发提示词都恰好包含四个部分，按顺序：

1. **身份行**：`<feature_id>. You are a dispatched child executor.`
2. **手册优先指令——提示词中的第一条指令**：`First action: read skills/orch-lite-executor/SKILL.md (your handbook) — the handbook is canonical for behavior`。手册承载子代理的约束规则；不要在包中重述这些规则。
3. **围栏 JSON 包**（必需项：`feature_id`、`objective`、`acceptance_criteria`）：
   ```json
   {"feature_id": "login-api-fix", "objective": "Fix the 500 error of the login API", "acceptance_criteria": ["login API returns 200"]}
   ```
   **`feature_id` 是唯一的关键键**：它命名分支 `feature/<feature_id>`、工作树 `.worktrees/<feature_id>/` 以及提交作者——一个字符串，一种含义（slug 规则：`^[a-z0-9][a-z0-9._-]*$`）。Agent 工具的 `description` 是自由文本：它为人描述任务，不是内部标识符。
   **`worktree`（可选）**：对于每个被派发的**写入**任务，它应当存在——且等于 `.worktrees/<feature_id>`，目录已创建。缺失 → 该任务为只读，直接读取项目（无工作树、无分支、无提交）。
   这里**没有 `role` 字段**（派发工具——Agent 还是 Explore——就是角色），也**没有 `reuses` 字段**（复用靠 `git log feature/<fid>`）。
4. **上下文指针——最多 3 行**，且仅限文件中无法获取的事实（决策、约束、磁盘上任何地方都不存在的路径）。密钥属于“可读不可打印”：绝不在派发中内联密钥。绝不重复粘贴流程文本——子代理会从两个 SKILL.md 文件 / git log 中获取所有文件中可及的内容。

<EXTREMELY-IMPORTANT>
**复用优先的编排（MUST）：**
- **在编排任何派发之前，先阅读该特性的历史**：`git log feature/<fid>`（在界定范围时再加上 `git diff`）——分支就是该特性的记忆。让先前的提交及其提交信息塑造目标，使子代理复用已有结论，而不是重新推导。
- **每个派发包给子代理的第一条指令都是：** `First action: read skills/orch-lite-executor/SKILL.md (your handbook) — the handbook is canonical`。
</EXTREMELY-IMPORTANT>

派发包模板定义了主代理应如何组织任务信息。该 hook 不强制执行模板格式或 JSON 结构。它只检查 feature_id 的有效性、可选 worktree 的路径、存在性与分支，以及执行者手册指针。复用仍是主代理在编排时遵循的约定。路由不受影响：上述路由状态和 5 条不变量完全保持原样。

---

## 延续与恢复（四行模板）

跨会话恢复使用一个**相同 `feature_id`** 的新代理——分支承载状态。恢复派发在上下文指针中嵌入四行模板（1.3.0 新文本，来源 dsh）：

```
SUPERSEDES: <one line — what prior work this dispatch replaces/continues>
STILL VALID: <the surviving conclusions/decisions this leg must keep>
ACCEPTANCE: <the acceptance criteria for this leg>
READ FIRST: skills/orch-lite-executor/SKILL.md (handbook), then `git log feature/<fid>`
```

在同一会话内，优先用延续包恢复一个已返回的代理（派发结果携带其 id），而不是重新派发——只有在需要并行槽位或旧上下文成为负担（过长/过乱）时才使用全新子代理。

---

## 主代理动作表

**子代理绝不在 main 上提交——它们只在自己的写入区域内提交：写入任务为其工作树；只读任务不写入任何地方。** `main` 本身只由主代理触碰，用于集成合并及其自身的簿记操作。

### NEW_TASK（用户提交请求）
1. 状态检查：本会话尚未返回的派发 + `git worktree list` → 恢复状态（同时决定 `task` 还是 `resume`）
2. 输出**编排声明**：任务、它们的分支及其依赖（一行，使用上面的语法）
3. 复用检查：`git log feature/<fid>`——特性已存在 → 复用其分支（相同的 `feature_id`）；若对话仍保有该代理则恢复它
4. **隔离准备（仅写入任务）**：`repo`（幂等——确保存在可用的仓库：复用已有仓库，仅在项目根明确时初始化，绝不覆盖 `.gitignore`，将项目文件提交为受跟踪基线以便工作区域可以检出它们，根不明确时停止并报告）→ 然后 `worktree create --feature-id <fid>`（幂等——复用已有的 `.worktrees/<fid>/`）。失败时 → **中止本次派发，报告问题，绝不回退到主工作树**。只读任务跳过这两步
5. 通过 Agent 使用 **Dispatch Package 模板**派发任务（`description` = 简短的人类可读任务描述，后台派发；prompt = JSON 块 + 仅任务特定上下文，绝不重复粘贴流程文本）
6. 结束本轮

### DONE <fid>（子代理报告成功）
1. 报告给用户——无需清理步骤（gc 会回收该检出）

### STUCK <fid>（子代理报告卡住）
1. STUCK 是干净的结束状态：告知用户——不在任何地方写入
2. 将已记录的结论并入新目标重新派发（四行恢复模板）——绝不只是重跑同一个包

### FEATURE_INTEGRATION（所有特性任务完成 / 用户请求同步）
1. `worktree merge --feature-id <fid>`（预检查：干净 → 合并；冲突 → 报告 + 询问用户）
2. 分支保留（绝不删除）

**子代理侧**：收到派发后，子代理遵循其自己的技能 [orch-lite-executor](../orch-lite-executor/SKILL.md)——标准流程、提交纪律、报告格式（流程样板位于其中）。

---

## 工作树模型

| 属性 | 说明 |
|---|---|
| 布局 | `.worktrees/<feature_id>/`——每个特性一个 git 工作树；写入任务的子代理唯一的工作场所（不变量 2） |
| 分支 | `feature/<feature_id>`——每个特性一个长期分支；合并 = 集成，而不是关闭；绝不自动删除 |
| feature_id | 由主代理推断、经用户确认、在该特性的工作中复用；slug 规则 `^[a-z0-9][a-z0-9._-]*$`（分支 + 工作树名称） |
| 提交作者 | 子代理设置 `GIT_AUTHOR_NAME=<feature_id>`（+ 本地邮箱），使分支历史讲述该特性的故事 |
| 主树保护 | 主工作树 = 仅 main（集成合并 + 主代理簿记）；子代理绝不向 main 提交 |
| 不变量 | 每个特性分支至多允许一个可写工作树（由 git 强制；第二次创建会以 `feature busy` 失败） |

**创建时机**：① 特性的第一个工作——`feature/<fid>` 尚不存在，从 `--base`（默认 `main`）创建；② 后续工作——分支已存在，工作树附着其上；③ 在已存在的 `.worktrees/<fid>/` 上重新派发——**幂等复用**（打印真实路径，不创建任何内容）。

### 合并与冲突流程
```
所有特性任务完成，或用户请求同步
    ↓
worktree merge --feature-id [--into main]   （主代理，主工作树）
    ↓
内置预检查：git merge-tree
    ├── 干净 → 合并进 main；保留 feature/<feature_id>
    └── 冲突 → 报告文件 → 由用户决定（默认中止 / --no-commit 手动处理）
```
集成冲突在此显露并由用户决定——不存在代理与代理之间的文件占用协商。

### 根布局与 gitignore
```
project root/          ← 主工作树：仅主代理（集成合并）
├── .worktrees/
│   └── <feature_id>/  # 例如 feature/login-api-fix 上的 .worktrees/login-api-fix/
└── （项目业务代码……）
```
不创建其他任何内容。旧的 `.orch-lite/` 目录（1.3.0 之前）会被忽略，绝不迁移——它记录的工作已存在于 git 历史中。

`repo` 仅追加缺失的 `.gitignore` 规则（现有内容绝不被覆盖）：`.worktrees/`、`.env*`、`*.pem`、`*.p12`、`id_rsa*`、`id_ed25519*`。其根判定如下：

| 情况 | `repo` 的行为 |
|---|---|
| 已存在的仓库 | 复用它（以主工作树为根）；绝不创建嵌套仓库 |
| 新项目目录（有文件，上方无仓库，无子仓库） | 初始化，追加缺失规则，将所有现有文件提交为基线（`git add -A`；安全网会阻止密钥进入） |
| 包含子仓库的目录 | 拒绝——工作区不是项目 |
| 空目录 | 拒绝——不能明确判定为项目根 |
| 没有任何提交的仓库 | 报告——工作树需要在基础分支上有一个有效提交 |

**工作树只包含已提交的树**：未提交的文件在它内部不存在，因此 `worktree create` 会报告主工作树中的未提交路径。

---

## 通信模型

**默认星形拓扑**——子代理只与主代理交流。子代理之间的通信是按需的、点到点的、只读的；产物通过 git 传递（A 在 `feature/<fid>` 上提交，B 读取该分支上的 `git log`/`git diff`——没有消息，没有状态文件）。工作树隔离防止并发编辑同一文件，因此不存在子代理之间的边界协商；唯一的冲突面是集成。

| 场景 | 路径 | 方式 |
|---|---|---|
| 用户→主代理 | 直接 | 自然语言 |
| 主代理→子代理 | 直接 | 派发包 |
| 子代理→主代理（报告/求助） | 直接 | 结构化文本：`DONE <fid>` / `STUCK <fid>` / 结构化失败报告 |
| 子代理→子代理（产物交接） | git | 提交到 `feature/<fid>` 上，从分支历史读取 |
| 子代理→子代理（信息查询） | 点到点 | 仅限只读 |
| 主代理→工作树 | CLI | `worktree create`（T1）/ `merge` / `gc`（自动回收） |

**禁止**：子代理→子代理的任务派发（必须经由主代理）；子代理在 main 上提交。

集成冲突：`worktree merge --feature-id` 的预检查报告文件并询问用户（默认中止，或用 `--no-commit` 手动解决）——
```
CONFLICT from=main feature_id=login-api-fix files=["src/auth/login.py"] stage=pre-merge decision_needed=user
```
依赖任务的排序写在编排声明中，并在派发时写在每个派发的上下文指针中：
```
HANDOFF_PLAN from=main to=login-api-fix,regression-tests artifact="After the login API fix, the task at feature/regression-tests runs the tests"
```

---

## CLI 快速参考（`scripts/orch-lite`）

CLI 分组：`worktree` / `repo` / `doctor`——CLI 和两个 hook 均要求 **Python >= 3.9**（较旧的解释器会向 stderr 打印一行消息；hook 失败时放行，CLI 以非零状态退出）；uv 用户可以通过 `uv run --python 3.12 <script>` 运行（仅文档说明，无依赖）。

| 命令 | 使用者 | 用途 |
|---|---|---|
| `repo` | 主代理，T1 | 确保存在可用的仓库（幂等）：复用已有仓库；仅在项目根明确时初始化；绝不覆盖 `.gitignore`；将项目文件提交为受跟踪基线（密钥安全网：`.env*`、`*.pem`、`*.p12`、`id_rsa*`、`id_ed25519*`）；根不明确时停止并报告 |
| `worktree create --feature-id <fid> [--base main]` | 主代理，T1 | 在 `feature/<fid>` 上创建（或幂等复用）`.worktrees/<fid>/`；仅当分支已在别处检出时拒绝（`feature busy`）；不写入状态 |
| `worktree list` | 任何人 | 按特性分支分组列出 `.worktrees/` 下的工作树，以及没有活动工作树的特性分支（保留，不删除） |
| `worktree gc [--dry-run] [--branches]` | hook，主代理 | 回收一次性检出（`dirty => never touch`，已集成/过期的干净检出被移除） |
| `worktree merge --feature-id <fid> [--into main]` | 主代理 | 将特性分支集成到 main（git merge-tree 预检查） |
| `doctor` | 任何人（主代理、hook） | 卫生扫描：运行版本、脏工作树、特性分支已合并的过期工作树（git worktree list + 已合并分支状态）、直接在主分支上创建的以 feature_id 为作者的提交（first-parent 扫描）；始终以 0 退出（供会话初始化时的健康检查使用） |

所有命令都作用于当前目录的 **git 仓库根**（而不是当前目录本身）——从仓库子目录调用该 CLI 仍会在正确的位置创建工作树/查询/移除工作树。无法解析仓库的工作树命令会以显式错误失败；它绝不猜测位置。

完整参数：`./scripts/orch-lite <group> --help`。

---

## 维护（不注入）

Hook 与开发/部署文档：[docs/maintenance.md](docs/maintenance.md)——面向维护者，不进行运行时注入。
