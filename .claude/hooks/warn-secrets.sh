#!/usr/bin/env bash
# .claude/hooks/warn-secrets.sh
# シークレットらしきリテラル代入を検出して警告する（ブロックはしない）。
#
# Claude Code (PreToolUse / Edit|Write) から呼ばれる。誤検知で作業を止めないため
# 常に exit 0 で通し、警告だけを出す。
# Antigravity には配線していない（ファイル編集ツール propose_code の引数キーが
# 公開されておらず、推測で書かないため）。シークレットの方針自体は
# ~/.agent/rules/core-rules.md 経由で Antigravity にも届く。

. "$(dirname "${BASH_SOURCE[0]}")/hook-lib.sh" || exit 0

hook_read_input || exit 0
CONTENT=$(hook_content)
[ -z "$CONTENT" ] && exit 0

FILE_PATH=$(hook_file_path)

# テスト・フィクスチャ・サンプルは対象外（ダミー値が正常に置かれる場所）。
# ディレクトリ名はワークスペース（取れなければ git のルート）からの相対パスで判定する。
# 絶対パス全体に掛けると、リポジトリを ~/work/test/app/ に置いただけで全ファイルが
# 対象外になるため（#282）。ルートが分からないファイルはディレクトリ名では除外しない。
# ファイル名の印（.example 等）はファイル名だけに掛ける（.templates/ のようなディレクトリを除外しない）。
relative_path() {
  local path="$1" root
  case "$path" in /*) ;; *) printf '/%s' "${path#./}"; return ;; esac
  for root in "$(hook_workspace)" "$(git -C "$(dirname "$path")" rev-parse --show-toplevel 2>/dev/null)"; do
    root="${root%/}"
    [ -n "$root" ] || continue
    case "$path" in "$root"/*) printf '%s' "${path#"$root"}"; return ;; esac
  done
}
REL_DIR=$(dirname "$(relative_path "$FILE_PATH")")
BASE_NAME=$(basename "$FILE_PATH")
if printf '%s/' "$REL_DIR" | grep -qEi '/tests?/|/__tests__/|/spec/|/fixtures?/|/mocks?/' \
  || printf '%s' "$BASE_NAME" | grep -qEi '_test\.|\.test\.|\.spec\.|^conftest\.py$|\.(example|sample|template)(\.|$)'; then
  exit 0
fi

KEYS='password|passwd|secret|api[_-]?key|apikey|access[_-]?token|auth[_-]?token|client[_-]?secret|secret[_-]?access[_-]?key|private[_-]?key|access[_-]?key([_-]?id)?|token'

# 1) クォートされた値の代入。キー側もクォートされていてよい（JSON の "api_key": "..."）。
SECRET_RE=$'('"${KEYS}"$')["\']?[[:space:]]*[:=]+[[:space:]]*[\'"][^\'"]{8,}[\'"]'

# 2) .env 形式（API_KEY=sk-live-...）。値がクォートされていないので誤検知しやすく、
# 行頭から始まり、= の前後に空白が無く、変数展開・コマンド置換を含まないものに限る
# （Python の `token = some_variable` のような参照は対象にしない）。
DOTENV_RE='^[[:space:]]*(export[[:space:]]+)?[A-Za-z0-9_]*('"${KEYS}"')=[^[:space:]'"'"'"$`(#]{8,}([[:space:]]|$)'

# 3) キー名に依存しないトークンの形状。
TOKEN_SHAPE_RE='(AKIA[0-9A-Z]{16}|(ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9_]{22,}|(^|[^A-Za-z0-9])sk-[A-Za-z0-9_-]{20,}|xox[baprs]-[A-Za-z0-9-]{10,}|AIza[0-9A-Za-z_-]{35}|[Bb][Ee][Aa][Rr][Ee][Rr][[:space:]]+[A-Za-z0-9._~+/=-]{20,}|-----BEGIN [A-Z ]*PRIVATE KEY-----)'

# 環境変数参照・設定オブジェクト経由・明らかなプレースホルダは除外。
# 行全体ではなく一致した部分（キーと値）にだけ適用する。行全体に掛けると、
# 行末のコメント（`PASSWORD = "..."  # see config.md`）の語で本物のシークレットが
# 除外されてしまうため。
IGNORE_RE=$'os\\.environ|process\\.env|import\\.meta\\.env|Deno\\.env|getenv|ENV\\[|settings\\.|config\\.|conf\\.|\\$\\{|<%|xxx|changeme|change-me|your[_-]|example|dummy|placeholder|redacted|\\*\\*\\*|\\.\\.\\.'

HITS=$(
  {
    printf '%s\n' "$CONTENT" | grep -oEi "$SECRET_RE"
    printf '%s\n' "$CONTENT" | grep -oEi "$DOTENV_RE"
    printf '%s\n' "$CONTENT" | grep -oE "$TOKEN_SHAPE_RE"
  } | grep -viE "$IGNORE_RE" | head -3
)
[ -z "$HITS" ] && exit 0

MSG="⚠️ シークレットのハードコードの可能性: ${FILE_PATH:-(unknown)} — 環境変数やシークレットマネージャ経由に変更できないか確認してください。"

# 警告だけを出す。{"decision":"allow"} は返さない。PreToolUse 以外のホスト（Antigravity 等）では
# 書き込みの権限確認まで自動承認に変えてしまうため（hook-lib.sh の hook_pass 参照。#282）。
jq -n --arg msg "$MSG" '{systemMessage: $msg}'

exit 0
