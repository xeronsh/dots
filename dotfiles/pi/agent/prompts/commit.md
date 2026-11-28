---
description: 生成 Conventional Commits 提交信息
argument-hint: "[scope]"
---
看 `git diff --cached`（暂存为空就看 `git diff`），生成一条提交信息：

`<type>(${1:-scope}): <祈使句 ≤72 字符>`

type 只取 feat/fix/refactor/perf/docs/chore/style。正文仅当有"为什么"需要解释时加，≤3 行。不提交、不推。
