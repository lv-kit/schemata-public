# DBML Studio

DBML Studio は、DBML を編集して ER 図をプレビューできるデスクトップアプリです。

このリポジトリは、DBML Studio の配布先です。DBML Studio のソースコードは含まず、ビルド済みの成果物を [Releases](https://github.com/stargazy-xyz/schemata-public/releases) で配布します。あわせて、VS Code 拡張機能 [Schemata](#vs-code-拡張機能-schemata) のソースコードを置いています。

## ダウンロード

[最新のリリース](https://github.com/stargazy-xyz/schemata-public/releases/latest)から、お使いの OS 向けのファイルを取得してください。

| OS | ファイル |
|---|---|
| macOS (Apple Silicon / Intel) | `.dmg` |
| Windows | `.exe`（NSIS）または `.msi` |

## 更新

アプリの設定から「更新を確認」を実行すると、最新のリリースを確認できます。更新ファイルは署名を検証してからインストールします。

## VS Code 拡張機能 Schemata

`.dbml` ファイルを開いた状態で、エディタ右上の「プレビューを横に開く」、またはコマンド `Schemata: プレビューを横に開く`（`Cmd/Ctrl+K V`）を実行すると、DBML Studio と同じ見た目の ER 図が横に開きます。

- テキストを編集すると、ER 図がすぐに更新されます。
- フィールドの接続点から別のフィールドへドラッグすると `Ref:` が追加されます。関係線・フィールド・テーブルの削除も、プレビュー上から DBML に反映されます。
- VS Code のライト／ダークテーマと表示言語（日本語・英語・スペイン語）に追従します。

### ビルド

```bash
pnpm install
pnpm run build     # media/ と dist/ を生成
pnpm run package   # .vsix を生成
```

`webview/src/lib/` の ER 図コンポーネントは DBML Studio から取り込んだものです。`@dbml/core` に含まれる SQL インポート用の ANTLR パーサー（約 20MB）は `webview/plugins/slim-dbml-core.mts` でビルド時に取り除いており、Webview は約 1.5MB になります。
