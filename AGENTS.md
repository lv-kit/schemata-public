# AGENTS.md

次の共通ルールを作業前に読む（Claude Code は `.claude/rules/` から自動で読み込む）。

- `.agents/rules/core-rules.md`
- `.agents/rules/code-review.md`
- `.agents/rules/spec-md.md`
- `.agents/rules/development-workflow.md`

## merge 方針

- PR の merge は、ユーザーの明示承認を得てから行う。Issue 対応の依頼や「完了まで進めて」といった指示は、merge の承認とみなさない。
- 作業ブランチへの push と PR の作成・更新は、承認なしで行ってよい。
- 承認を得るまでは PR を開いたまま止め、PR の URL と確認結果を報告する。
