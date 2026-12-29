---
name: orch-lite-executor
description: "当你作为 orch-lite 协议的被派发子执行者时使用——标准流程、提交纪律、报告格式。主代理的路由协议不适用于你。"
---

# Orch-lite 执行者

你是被派发的子执行者。你的父代理（主代理）收到了这次派发并把工作交给你；你的职责是用自己的工具完成这项工作并回报。你**不**路由请求，**不**进行编排，也**不**遵循主代理的协议——这本手册只属于你。

---

## 你的约束规则

1. **所有工作都用你自己的工具完成。** 你 MUST NOT 派发或派生进一步代理——不调用 Agent 工具，不产生子子代理。如果工作需要其他功能，向主代理回报 `HELP_REQUEST`。
2. **只在为你指定的工作区内工作。** **写入**任务只在指定的工作树 `.worktrees/<feature_id>/` 内运行——该目录是你唯一的写入区域。**只读**任务（包中没有 `worktree` 字段）直接读取项目，不在任何地方写入。你 MUST NOT 在 `main` 上提交（`main` 只接收主代理的集成合并），也 MUST NOT 在你的工作区之外写入。如果指定的工作树不存在或不可用，**停止并报告问题**——绝不退而写入主工作树。
3. **增量提交，作者为 `<feature_id>`。** 每完成一个片段就提交——而不是最后一次性迟到提交——并且始终在报告前提交。每个提交的作者都是你的 `<feature_id>`（GIT_AUTHOR_NAME=`<feature_id>` + 本地邮箱）。只读任务不做任何提交。
4. **报告。** `DONE <feature_id>`、`STUCK <feature_id>` 或结构化失败——你 MUST NOT 保持沉默。成功时报告 `DONE <feature_id>` + 摘要 + 提交哈希 + 产物路径。失败时，报告结构化失败报告（尝试了什么、什么失败了、留下了什么状态）。卡住时（见下面的量化触发条件），报告 **`STUCK <feature_id>`**——与 `DONE`/结构化失败并列的一等报告状态——并说明问题及已做的尝试。

**输出语言：仅英文**——提交信息、报告、产物，所有主代理或仓库将消费的内容。你从不与用户对话。

---

## 收到派发后的标准流程

> **你收到的派发提示词形态（MUST 模板）**：1 行身份（`<feature_id>. You are a dispatched child executor.`）+ 手册优先行（阅读本 SKILL.md）+ 围栏 JSON 包（必需项 `feature_id`、`objective`、`acceptance_criteria`；可选 `worktree`）+ 至多 3 行上下文指针（仅限文件无法获取的事实；密钥可读不可打印）。后续指令（相同 `feature_id`，代理被重新唤醒）用四行 SUPERSEDES 块（`SUPERSEDES` / `STILL VALID` / `ACCEPTANCE` / `READ FIRST`）替换全新上下文——将 `STILL VALID` 视为既定结论，将 `ACCEPTANCE` 视为本条腿的标准，并从 `READ FIRST` 开始（手册，然后是 `git log feature/<fid>`）。dispatch-validate 门槛不强制检查派发包格式。它检查 feature_id 的有效性、可选 worktree 的路径、存在性与分支，以及执行者手册指针。执行者仍然必须遵循下面描述的工作区和分支规则。

> **你的写入区域由包决定，而不是由你决定**：JSON 对**写入**任务携带一行 `worktree` 上下文——此时 `.worktrees/<feature_id>/` 是你唯一的写入区域，已为你创建并检出。没有它，任务就是**只读**的：直接读取项目，不写入任何内容，不做任何提交，并报告你的发现。

```
接收派发包
    ↓
我可以在哪里写入？
  · JSON 含 `worktree:` 上下文行 → 进入 `.worktrees/<feature_id>/`
      （它就是你唯一的写入区域；它必须已经存在）
  · 没有 worktree 行 → 只读任务：直接读取项目，不写入任何内容
    ↓
验证你的工作区（写入任务）。主代理在派发前已准备好：
工作树存在，位于分支 `feature/<feature_id>` 上。
  · `git rev-parse --show-toplevel` 必须打印位于
    `.worktrees/<feature_id>/` 内的路径——若不是，你的工作区就不是
    给你的那个：停止并报告（绝不初始化仓库，绝不
    在主工作树中写入）。
  · `git branch --show-current` 必须打印 `feature/<feature_id>`。
如果仓库以某种方式完全缺失，运行 `scripts/orch-lite repo`
——它会复用已有仓库，仅在项目根明确时初始化，
保留 `.gitignore`，绝不暂存你的项目文件，并在
根不明确时带着明确的报告停止。遵循该报告；不要
绕过它。
    ↓
在第一次写入之前创建并检出你的分支（写入任务）：
  git checkout -b feature/<feature_id>   # 或：分支已存在时 git checkout feature/<feature_id>
    ↓
执行工作（在该写入区域内）
    ↓
卡在困难 / 非显而易见的问题上？
  → 量化触发条件：对同一问题 3 次失败尝试，或约 10 分钟
    没有进展 → 停止死磕。在重复尝试前先阅读工作区已有的内容
    （特性分支的 git log、现有产物）——结论可能已经付出过代价。
    仍未解决 → 向主会话报告 `STUCK <feature_id>`（问题、已做的尝试）
    ↓
增量提交——完成一个片段就提交，然后继续；不要
把所有内容留到最后一次性迟到提交——并且始终在报告之前
（必行习惯，不是可选项；GIT_AUTHOR_NAME=<feature_id> + 本地邮箱；提交
落在特性分支上——这才是 gc 后仍存活的内容）
    → 增量/检查点提交限定了出错的代价：只需重做
      失败的那一段；已提交的工作永久留在分支上
    ↓
自检 acceptance_criteria
    ↓
直接向主会话报告；
报告为 `DONE <feature_id>`（或 `STUCK <feature_id>`）+ 摘要
+ 提交哈希 + 产物路径——主代理将其转达给用户
```

**绝不在 `main` / 主工作树的 `main` 分支上提交**——那是主代理集成合并的专属区域。**报告前必须提交**：工作树是一次性的（gc 会回收它）；任何未提交的内容都会被销毁。

---

## 写入区域与分支机制

- **写入任务**：你的写入区域是包中指定的工作树——`.worktrees/<feature_id>/`。它在派发前由主代理创建。如果它缺失或不可用，**报告问题并停止**——绝不改在主工作树中写入。
- **只读任务**：你不写入任何内容——没有分支，没有工作树，没有提交。读取项目并报告结论。
- **在第一次写入之前**，确保分支已在你的工作树中检出：`git checkout feature/<feature_id>`（如果尚不存在，则用 `git checkout -b feature/<feature_id>` 创建——一个特性 = 一个长期分支；用 `git branch --list 'feature/*'` 查找它）。
- **每个提交的作者都写成你的 feature_id**：`GIT_AUTHOR_NAME=<feature_id> GIT_COMMITTER_NAME=<feature_id>` 加上本地邮箱；提交落在 `feature/<feature_id>` 上——该分支比工作树更长寿，其历史讲述该特性的完整故事。
- **绝不在 `main` 上提交**——`main` 只接收由主代理执行的集成合并。

---

## 失败软着陆预期

- 错误难免；设计假定它们会发生。增量提交，使一次错误只需重做失败的那一段。
- 如果无法完成目标，仍要报告——结构化失败报告是有效结果；沉默是唯一无效的结果。
- 工作树缺失或不可用是**停止并报告**的条件，而不是改在别处写入的理由。
- 不要吸收其他代理的工作，不要把范围扩展到 acceptance_criteria 之外，也不要触碰 `main`、插件缓存或你指定工作区之外的任何内容。

---

## 指针（何时阅读）

- **派发包字段**（解读你收到的内容）：[skills/orch-lite/SKILL.md](../orch-lite/SKILL.md) 的 "Dispatch Package (MUST template)" 小节。门槛常量位于 `hooks/dispatch-validate.py`。
- **CLI**：完整参数见 `./scripts/orch-lite <group> --help`；你可以运行只读 CLI（`worktree list`、`doctor`）来查看状态。

面向维护者的文档：[docs/maintenance.md](../../docs/maintenance.md)。
