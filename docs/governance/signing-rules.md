# 三 Hat 签字规则（单人项目降级版）

来源：kline_trainer_modules_v1.4.md §十五.4

## 规则

单人项目下，原"3 方签字（后端 / iOS / 数据）"降级为：
**同一人在同一份 PR 里，按涉及的 hat 分别签字。**

### 签字格式（固定，不要修改）

```text
SIGNOFF (Backend hat): I reviewed B/M0.1/M0.2 changes and the backend acceptance script passed.
SIGNOFF (iOS hat): I reviewed F/C/E/P/U changes and the iOS acceptance script passed.
SIGNOFF (Data hat): I reviewed fixture/schema/migration changes and the data acceptance script passed.
```

### 何时签哪个 hat

| PR 涉及的文件 | 需要签的 hat |
|---|---|
| `backend/**`、`schema.sql`、`openapi.yaml`、migration SQL | Backend hat |
| `ios/**`、`.swift` 文件、Xcode 工程 | iOS hat |
| `fixtures/**`、`tools/fixtures/**`、训练组 SQLite、CSV、JSON schema | Data hat |
| `.github/**`、`AGENTS.md`、`CLAUDE.md`、`scripts/**` | 全部涉及的 hat |

### 签字前必须完成

1. GitHub PR 页面所有必需 CI 检查绿色
2. 已按全局 `review-routing` v1.7.0 完成 Pre-PR 独立评审并取得 `VERDICT: PASS`，最终结论与被审 SHA（`FINAL_SHA`）已记录在 PR 描述中
3. PR 只包含一个主行为面，无顺手重构
4. 本人确认验收脚本 / CI 结果 PASS
5. 本人在 PR 评论里粘贴签字语句
6. 本人确认 PR head 仍等于已审 `FINAL_SHA` 后执行原子合并（`gh pr merge <PR> --match-head-commit <FINAL_SHA>` 或 GitHub REST merge API 传 `"sha": "<FINAL_SHA>"`；若 head 已变化，须重新完成 Pre-PR 评审与 CI）

### 代理不能代签

任何 AI 代理都不能代替用户签字、不能代替用户合并 PR。
