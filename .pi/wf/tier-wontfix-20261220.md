# 威胁档 wontfix 留痕（2026-12-20）

依据：`.pi/wf/review-policy.json`（T3 = 维护者本地脚本，不报加固缺失）+ `wf-checklist.py classify()` 威胁档机制。
备份：`.pi/wf/backups/debt-wontfix-20261220-2359.tar.gz`（TODO-debt.json / todo-state.json / TODO.json）。

- 处置范围：TODO-debt 里 T3 档 + rule/class 含 sysbin/白名单/钉路径/fixed-dir/lookpath/PATH/劫持/加固/syspin/信任根/哈希工具 的条目
- 处置方式：`todo-state.json` 对应 key 置 `status=wontfix`（`verified_by=tier-policy`，`note` 写依据），再重跑 `wf-run.todos()`
- 数量：24 条 wontfix；TODO-debt count 203 → 123（-80）
- 翻案：`python3 ~/.pi/agent/local/wf/wf-todo.py --project packnest reopen <key>`
