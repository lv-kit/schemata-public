---
trigger: always_on
---
<!-- rule:code-review -->
## コードレビュー

コードレビューはすべて Open Code Review（npm パッケージ `@alibaba-group/open-code-review`、コマンド `ocr`）で行う。他のレビュー手段（`/code-review`、`/review`（ocr 以外の実装）、ocr を使わないレビュー用サブエージェント、別のAIレビュアー、エージェント自身による目視レビュー）では代替しない。実装者と分離したレビューが必要な場面でも、レビュー手順は本ルールに従う。

対象は、PR 作成・更新前の差分レビュー、PR のレビュー、レビュー指摘の修正後の再確認。型チェック・linter・テストはレビューではないので、従来どおり実行する。

セキュリティレビューは本ルールの対象外であり、`workflow-security-reviewer` に従う。L4 は本ルールのレビューに加えて `workflow-security-reviewer` を必須とする。

### モードの順序

1. **API モード（ocr の native mode）を優先する。** `ocr review` が OCR 側の provider 設定で LLM API を呼び、OCR のレビューパイプラインでレビューする。`--provider` と `--model` で、実装中のエージェントと同じ系統のモデルを指定する（下記「レビューに使うモデル」）。
2. **API モードが使えないときはプロバイダーモード（ocr の delegation mode）で行う。** `ocr delegate preview` / `ocr delegate rule` がファイル選定とルール解決を担い、レビュー本体は実装中のエージェント側のモデル（`ocr-delegate-reviewer`。Antigravity は読み取り専用で起動した CLI）が行う。使えないときとは、OCR に該当 provider が設定されていない（クラウド環境を含む）、または認証切れ・モデル未提供・利用枠超過・接続失敗で `ocr review` が失敗したときを指す。

### プロバイダーモードの入口

手順は実行環境にかかわらず同じ（`ocr delegate preview` → `ocr delegate rule` → 差分取得 → ファイルごとのレビュー → 重大度別レポート）。

| 実行環境 | 入口 |
|---|---|
| Claude Code（ローカル / Cloud） | `/open-code-review:delegate-review` コマンド。使えないとき（プラグイン未導入、Cloud など）は `open-code-review-delegate` スキル |
| Codex（ローカル / Cloud） | `open-code-review-delegate` スキル |
| Gemini CLI | `open-code-review-delegate` スキル |
| Antigravity | `open-code-review-delegate` スキル |

- コマンドは Claude Code プラグイン `open-code-review`（マーケットプレイス `alibaba/open-code-review`）が提供する。未導入なら `/plugin marketplace add alibaba/open-code-review` のあと `/plugin install open-code-review@open-code-review` を案内する。
- スキルは本リポジトリの `.claude/skills/open-code-review-delegate` を正本とする。

### レビューに使うモデル

レビューするモデルは実装中のエージェントに合わせる。プロバイダーモードのレビュー本体は専用エージェント `ocr-delegate-reviewer`、ocr の対象外の文書のレビューは専用エージェント `ocr-excluded-reviewer` に、モデルを固定して委譲する。

| 実装中のエージェント | API モード | プロバイダーモード | ocr の対象外の文書 |
|---|---|---|---|
| Claude Code（ローカル / Cloud） | `--provider anthropic --model claude-opus-5-5` | `.claude/agents/ocr-delegate-reviewer.md`（Claude Opus 5.5 / medium） | `.claude/agents/ocr-excluded-reviewer.md`（Claude Sonnet 5.5 / medium） |
| Codex（ローカル / Cloud） | `--model gpt-6.2-sol` で、`--provider chatgpt`（ChatGPT サインイン）を先に試し、認証エラーなら `--provider openai`（API キー） | `.codex/agents/ocr-delegate-reviewer.toml`（gpt-6.2-sol / medium） | `.codex/agents/ocr-excluded-reviewer.toml`（gpt-6.1-terra / medium） |
| Gemini CLI | 使わない（プロバイダーモードだけ） | `.gemini/agents/ocr-delegate-reviewer.md`（Gemini 3.8 Flash / medium） | プロバイダーモードと同じエージェント |
| Antigravity | 使わない（プロバイダーモードだけ） | Antigravity の CLI を読み取り専用で起動し `open-code-review-delegate` スキルの手順を実行する（Gemini 3.8 Flash / medium） | プロバイダーモードと同じ |

エージェントが使えない環境では、実行中のモデルのまま手順を実行してよい。その場合は、レポートに使ったモデルを明記する。

### 実行方法

レビュー対象リポジトリのルートで実行する。前提は Git 2.41 以上と `ocr` の導入（両モード共通）。

- クラウド環境（Claude Code Cloud / Codex Cloud など、`ocr` が導入済みとは限らない環境）では、レビューの前に必ず `npm i -g @alibaba-group/open-code-review` を実行し、`ocr --version` で導入を確認する。ローカルでは `ocr` が無いときだけ導入する。導入・実行に失敗したときは下記「守ること」に従う。
- 対象の指定は両モードで共通。作業ツリーの変更（staged / unstaged / untracked）は引数なし、PR の範囲（base との分岐点からの差分）は `--from <base ブランチ> --to <head ブランチ>`、単一コミットは `--commit <hash>`。`ocr review`、`ocr delegate preview` / `ocr delegate rule` に同じ指定を渡す。
- 要件の背景があるときは `-b <text>` または `-B <file>` で渡す（`-B` は1ファイルだけを受け付ける）。
- API モード: `ocr review --provider <provider> --model <model> --audience agent <対象の指定>` を実行する。既定の制限時間は15分×effort の周回数（medium は30分）と長いため、バックグラウンドで実行し、シェルのタイムアウトを「API モードが使えない」と扱わない。結果は、実行中のエージェントが該当ファイル・行を読んで妥当性を確認し、ブロッキング / 非ブロッキングに分類し直してから扱う。2周目以降も1周目と同じ対象指定で再実行する。
- API モードでは、`ocr review --preview` で除外されたファイルの一覧を `ocr-excluded-reviewer`（Gemini CLI・Antigravity は `ocr-delegate-reviewer`）に渡し、対象外の文書だけをレビューさせる。
- プロバイダーモード: `preview` の出力のレビュー対象ファイルを `ocr delegate rule`（`preview` と同じ範囲・コミット指定）に渡してルールを取り、各ファイルの差分を `git --no-pager` で取得してレビューする。詳細は `open-code-review-delegate` スキルに従う。
- ocr のプレビュー（`ocr review --preview` / `ocr delegate preview`）で除外されたファイル（Markdown などの文書、未対応拡張子）は `ocr` ではレビューできない。除外された文書は、どちらのモードでも `ocr-excluded-reviewer`（Gemini CLI・Antigravity は `ocr-delegate-reviewer`）が差分を直接読んでレビューする（記述の誤り、既存仕様・実装・他の文書との矛盾、古い記述の残り、リンク切れ、手順の再現性）。除外ファイルを未レビューのまま完了扱いにしない。レポートでは「ocr の対象」と「モデルが直接レビューした文書」を分けて示す。
- すべてのレビュー対象ファイルを `reviewed` か理由付き `skipped` にし、`total_files`・`reviewed_files`・`skipped_files`・`coverage_rate` をレポートに含める。

### 守ること

- provider の設定はユーザーが行う。エージェントは `ocr config`・`ocr auth login` / `logout` / `select`・API キーの入力で provider を設定・変更せず、ユーザーに API キーや LLM 設定を求めない。状態の確認（`ocr auth status`、`ocr llm providers`）は使ってよい。`ocr scan` は使わない。
- `ocr` を導入・実行できなかった場合は、レビューを完了扱いにせず、実行できなかった事実と理由を報告する。API モードからプロバイダーモードへの切り替え以外の、他のレビュー手段へは切り替えない。
- 指摘は、対応する実ファイルと行を読んで妥当性を確認してから修正する。確認せずに鵜呑みにしない。
- 修正は依頼されたスコープ内に限る。指摘を理由に無関係なコードをリファクタしない。
<!-- /rule:code-review -->
