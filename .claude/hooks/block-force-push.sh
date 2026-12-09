#!/usr/bin/env bash
# .claude/hooks/block-force-push.sh
# 保護ブランチ（main / master / develop）への force push をブロックする。
# 自動起動されるのはClaude CodeとAntigravityの2ホストのみ（契約差はhook-lib.sh）。
# Gemini CLI（Antigravityではないもの）には配線していないため対象外。

PROTECTED_RE='^(main|master|develop)$'

# 「常にブロック」のガードなので、検査できない環境では fail-closed にする
# （hook-lib.sh の hook_fail_closed 参照）。hook-lib.sh 自体を読み込めない場合も同様。
HOOK_FAIL_CLOSED=1
. "$(dirname "${BASH_SOURCE[0]}")/hook-lib.sh" || {
  IFS= read -r -d '' _in
  case "$_in" in
    *'"toolCall"'*)
      printf '%s\n' '{"decision":"deny","reason":"恒常ルール違反(fail-closed): hook-lib.sh を読み込めないため検査できない。"}'
      exit 0
      ;;
  esac
  echo "恒常ルール違反(fail-closed): hook-lib.sh を読み込めないため検査できない。" >&2
  exit 2
}

hook_read_input || exit 0
hook_load_command
[ -z "$CMD" ] && hook_pass
# 巨大なコマンドは解析の途中でメモリを使い切るので、解析する前に拒否する（hook-lib.sh 参照）。
hook_reject_oversized "$CMD"

# 本体（bash -c / eval / heredoc）は外側の後ろへつながれる。その境目を extract_push_segments が
# 読めるよう、印の行を挟ませる（cd の追跡で、実行順と違う並びを fail closed にするため）。
HOOK_BODY_MARK=$'\037FP_BODY\037'
STRIPPED=$(hook_normalized_command "$CMD")
hook_reject_uninspectable "$STRIPPED"
# `echo +x:main` のバッククォート置換は区切りとして切り落とされ、push の引数として読まれない。
# $(...) と同じ形へそろえ、refspec の中の置換として拒否できるようにする。
STRIPPED=$(printf '%s' "$STRIPPED" | hook_sed -E 's/`([^`]*)`/$(\1)/g')

# git の設定の注入。alias に push を隠す（`git -c alias.p=push p -f origin main`、`-calias.p=...`、
# GIT_CONFIG_COUNT / GIT_CONFIG_KEY_n / GIT_CONFIG_PARAMETERS）と、-f も + も無いのに保護ブランチを
# 書き換える設定（remote.<名前>.mirror / remote.<名前>.push）、設定ファイルを差し込む include.path /
# includeIf は、push のオプションを見るだけでは検知できない。いずれも使わせない。
# クォートされた値（-c 'alias.p=push -f'）は正規化で消えるので、クォートを外しただけの元のコマンドも見る。
# remote.<名前>.mirror は、偽（false / no / off / 0）と明示した上書きだけを許す（値の無い `mirror` は真）。
GIT_CFG_KEY_RE='(alias\.|include\.|includeif\.|remote\.[^=[:space:]]*\.push([=[:space:]]|$)|remote\.[^=[:space:]]*\.mirror(=['"'"'\"]?(true|yes|on|1)([^[:alnum:]]|$)|[[:space:]]|$))'
for _target in "$STRIPPED" "$(hook_strip_word_obfuscation "$(hook_strip_heredoc_body "$CMD")")"; do
  if printf '%s' "$_target" | hook_grep -qiE "(^|[^[:alnum:]_.-])git([[:space:]]+[^;&|]*)?[[:space:]]-c[[:space:]]*['\"]?${GIT_CFG_KEY_RE}" \
    || printf '%s' "$_target" | hook_grep -qiE "(^|[^[:alnum:]_.-])git([[:space:]]+[^;&|]*)?[[:space:]]--config-env[[:space:]=]+['\"]?${GIT_CFG_KEY_RE}" \
    || printf '%s' "$_target" | hook_grep -qE '(^|[;&|(`{[:space:]])GIT_CONFIG_(COUNT|PARAMETERS|KEY_[0-9]+|VALUE_[0-9]+)='; then
    hook_block "恒常ルール違反: git の設定（-c / --config-env / GIT_CONFIG_*）で alias・remote.<名前>.mirror・remote.<名前>.push・include を注入して force push を隠さない。force push の禁止をバイパスせず、push 先のブランチを明示して通常の push を使うこと。"
  fi
done

# git config alias.<名前> <値>: alias に push -f を隠すと、サブコマンドが alias 名になって以降の判定に
# 掛からない。値の中身は見ず、alias の書き込みを全て拒否する（hook_git_config_alias_write。block-no-verify.sh と同じ判定）。
for _target in "$STRIPPED" "$(hook_strip_word_obfuscation "$(hook_strip_heredoc_body "$CMD")")"; do
  if hook_git_config_alias_write "$_target"; then
    hook_block "恒常ルール違反: git config で alias を定義して push -f を隠さない。force push の禁止をバイパスせず、push 先のブランチを明示して通常の push を使うこと。"
  fi
done

# GitHub API / curl による保護ブランチの ref の削除（`gh api .../git/refs/heads/main -X DELETE`）。
# git push --delete と同じく、リモートの保護ブランチを消す。コマンドの区切り（; & |）ごとに、
# gh api / curl の呼び出しで、DELETE メソッドと保護ブランチの ref パスの両方を含むものを探す。
API_DELETE=$(printf '%s' "$STRIPPED" | awk '
  {
    n = split($0, seg, /[;&|]/)
    for (i = 1; i <= n; i++) {
      s = tolower(seg[i])
      gsub(/%2f/, "/", s)  # URL エンコードされた / （heads%2Fmain）
      if (s ~ /(^|[[:space:]\/({`])(gh[[:space:]]+api|curl)[[:space:]]/ \
          && s ~ /(-[a-z]*x|--method|--request)[[:space:]=]*["\047]?delete([^[:alnum:]_-]|$)/ \
          && s ~ /git\/refs\/heads\/(main|master|develop)([^[:alnum:]_.\/-]|$)/) { print "HIT"; exit }
    }
  }
' || hook_scan_failed)
if [ "$API_DELETE" = HIT ]; then
  hook_block "恒常ルール違反: GitHub API（gh api / curl）で保護ブランチ（main / master / develop）の ref を削除しない。"
fi
# GitHub API / curl による保護ブランチの履歴の書き換え（`PATCH .../git/refs/heads/main` + force=true）、
# ブランチ保護の削除・変更（`DELETE|PUT .../branches/main/protection`）、GraphQL の ref 削除・更新と
# ブランチ保護ルールの削除・更新（deleteRef / updateRef / deleteBranchProtectionRule / updateBranchProtectionRule。
# 変数経由の ref は保護ブランチと照合できないので、mutation の名前だけで拒否する）。
# クォートの中の GraphQL 本文を見るため、クォートを外しただけの元のコマンドも調べる。
for _target in "$STRIPPED" "$(hook_strip_word_obfuscation "$(hook_strip_heredoc_body "$CMD")")"; do
  API_REWRITE=$(printf '%s' "$_target" | awk '
    {
      n = split($0, seg, /[;&|]/)
      for (i = 1; i <= n; i++) {
        s = tolower(seg[i])
        gsub(/%2f/, "/", s)
        if (s !~ /(^|[[:space:]\/({`])(gh[[:space:]]+api|curl)[[:space:]]/) continue
        if (s ~ /(deleteref|updateref|deletebranchprotectionrule|updatebranchprotectionrule)/) { print "HIT"; exit }
        if (s ~ /(-[a-z]*x|--method|--request)[[:space:]=]*["\047]?(patch|put|delete)([^[:alnum:]_-]|$)/ \
            && s ~ /branches\/(main|master|develop)\/protection/) { print "HIT"; exit }
        if (s ~ /(-[a-z]*x|--method|--request)[[:space:]=]*["\047]?(patch|put)([^[:alnum:]_-]|$)/ \
            && s ~ /git\/refs\/heads\/(main|master|develop)([^[:alnum:]_.\/-]|$)/) { print "HIT"; exit }
      }
    }
  ' || hook_scan_failed)
  if [ "$API_REWRITE" = HIT ]; then
    hook_block "恒常ルール違反: GitHub API（gh api / curl）で保護ブランチ（main / master / develop）の ref の更新（force）やブランチ保護の削除・変更をしない。"
  fi
done
# `gh repo sync --force` は、リモートの既定ブランチ（保護ブランチ）を上流へ強制的に合わせる（履歴の書き換え）。
if printf '%s' "$STRIPPED" | hook_grep -qE '(^|[^[:alnum:]_./-])gh[[:space:]]+repo[[:space:]]+sync([[:space:]][^;&|]*)?[[:space:]]--force([[:space:]=;&|)]|$)'; then
  hook_block "恒常ルール違反: gh repo sync --force は保護ブランチの履歴を書き換える。使わない。"
fi
# クォートされた文字列は hook_normalized_command が扱う。空白を含まないもの
# （`git push origin "+main"` の "+main" 等）は記号だけ剥がして中身を残し、
# 空白を含むもの（コミットメッセージ 'document git push -f origin main' 等）は
# 中身ごと消す。後者を残すとコマンド構文と見分けが付かず誤ブロックするため。
# `bash -c "..."` や `bash <<EOF` の本体も同じ関数が正規化して続けて返す。

# git の呼び出しかどうか。-C <path> / -c <k>=<v> / --git-dir <path> /
# --work-tree <path> のように値を別トークンで取るグローバルオプションが
# あっても push まで到達できるよう、単発の -x フラグと値付きの
# -C/-c/長いオプションの両方を許容する。
GIT_INVOCATION_RE='((^|[;&|([:space:]`])(git|hub)|(^|[;&|(`][[:space:]]*|(sudo|env|command|exec|nohup|time|xargs)[[:space:]]+)[^[:space:];&|]*/(git|hub))([[:space:]]+(-[Cc][[:space:]]+[^[:space:]]+|--[A-Za-z-]+[[:space:]]+[^[:space:]-][^[:space:]]*|-[^[:space:]]+))*[[:space:]]+(push|send-pack)([[:space:]]|$)'
printf '%s' "$STRIPPED" | hook_grep -qE "$GIT_INVOCATION_RE" || hook_pass

# push 以降の引数だけを取り出す。`${STRIPPED#*push}` のような単純な部分文字列
# 切り出しは、`-c push.default=...` や `-C ~/pushbot` のようにコマンドの他の
# 場所に "push" という文字列が含まれるだけで誤った位置から切り出してしまうため、
# 上で検証した GIT_INVOCATION_RE の一致終端位置を awk で特定してから取り出す。
# 1コマンドに複数の `git push` 呼び出しが含まれる場合があるため
# （`git push origin feature && git push -f origin main` 等）、最初の一致だけで
# なく全ての一致を1行ずつ出力し、それぞれを個別に判定する。
# 短縮オプションのクラスタ（-fu, -4f 等）に force の f が含まれるか。
# 先頭から1文字ずつ見て、値を取る o に到達したらそれ以降は値なので f ではない。
is_force_cluster() {
  local t="${1#-}" i c
  for ((i = 0; i < ${#t}; i++)); do
    c="${t:i:1}"
    case "$c" in
      f) return 0 ;;
      o) return 1 ;;
    esac
  done
  return 1
}

# 短縮オプションのクラスタ（-d, -fd 等）に delete の d が含まれるか。値を取る o に到達したらそれ以降は値。
is_delete_cluster() {
  local t="${1#-}" i c
  for ((i = 0; i < ${#t}; i++)); do
    c="${t:i:1}"
    case "$c" in
      d) return 0 ;;
      o) return 1 ;;
    esac
  done
  return 1
}

# refspec の宛先が保護ブランチなら拒否する。$1 は --delete / -d の有無、$2 は --repo の有無、
# $3 以降は位置引数（remote を含む）。--delete のときは位置引数がそのまま消す ref の名前、
# それ以外は `:main` / `+:main` のように src が空の refspec（= 宛先の削除）だけを見る。
# `tag <名前>` は refs/tags/<名前> を指すので見ない。
check_protected_delete() {
  local has_delete="$1" has_repo="$2" first_pos=true at_first skip_tag=false refspec name
  shift 2
  local remote_index=1
  [ "$has_repo" = true ] && remote_index=0
  [ "$#" -gt "$remote_index" ] || return 0
  shift "$remote_index"
  for refspec in "$@"; do
    at_first=$first_pos
    first_pos=false
    if $skip_tag; then
      skip_tag=false
      continue
    fi
    if [ "$refspec" = tag ] && ! { [ "$has_repo" = true ] && $at_first; }; then
      skip_tag=true
      continue
    fi
    refspec="${refspec#+}"
    if [ "$has_delete" = true ]; then
      name="${refspec##*:}"
    else
      case "$refspec" in :?*) name="${refspec#:}" ;; *) continue ;; esac
    fi
    name="${name#refs/heads/}"
    name="${name#heads/}"
    # 削除対象に $ * ? [ があると保護ブランチと静的に照合できない（`--delete "$B"` / `:m*`）ので拒否する。
    case "$name" in
      *'$'*|*'*'*|*'?'*|*'['*|*'{'*|*'}'*)
        hook_block "恒常ルール違反: 削除する ref '$name' に変数・glob（\$ * ? [）が含まれ、保護ブランチと照合できない。削除するブランチ名を明示すること。"
        ;;
    esac
    if printf '%s' "$name" | hook_grep -qE "$PROTECTED_RE"; then
      hook_block "恒常ルール違反: 保護ブランチ '$name' の削除（git push --delete / :$name）は行わない。"
    fi
  done
}

# git を実行するときの共通の前置き（-C <作業ディレクトリ>、選んだリポジトリ・設定の指定）を
# GIT_BASE_OPTS に組み立てる。Antigravity は hooks.json の置き場が cwd になるため、ワークスペースを明示する。
# 先行する cd を追跡できたときは、その移動先を作業ディレクトリにする（CWD_STATE。#305）。
# コマンドが `git -C <path>` / `--git-dir` で別のリポジトリを選んでいるときは、そのリポジトリを見る
# （GIT_REPO_OPTS。-C は複数並べると順に積み重なるので、そのまま git へ渡す）。
# `git -c k=v` は GIT_CFG_OPTS に集め、push.default 等の解決へ反映する（#304）。
GIT_REPO_OPTS=()
GIT_CFG_OPTS=()
GIT_CFG_UNKNOWN=false
CWD_STATE=none
CWD_RESOLVED=""
GIT_BASE_OPTS=()
build_git_opts() {
  local ws
  GIT_BASE_OPTS=()
  if [ "$CWD_STATE" = tracked ]; then
    GIT_BASE_OPTS+=(-C "$CWD_RESOLVED")
  else
    ws=$(hook_workspace)
    [ -n "$ws" ] && GIT_BASE_OPTS+=(-C "$ws")
  fi
  GIT_BASE_OPTS+=(${GIT_REPO_OPTS[@]+"${GIT_REPO_OPTS[@]}"} ${GIT_CFG_OPTS[@]+"${GIT_CFG_OPTS[@]}"})
}

# 現在のブランチ名を出力する。
# 選んだリポジトリや cd の移動先を調べられないとき（クォートされた空白入りのパスは _ に置き換わっている、
# cd の移動先を追跡できない等）は、現在のブランチが分からないので失敗（1）を返し、呼び出し側が拒否する
# （コマンド置換の中で呼ばれるため、ここで hook_block しても hook は止まらない）。
current_branch() {
  local branch
  [ "$CWD_STATE" = unknown ] && return 1
  $GIT_CFG_UNKNOWN && return 1
  build_git_opts
  branch=$(git ${GIT_BASE_OPTS[@]+"${GIT_BASE_OPTS[@]}"} rev-parse --abbrev-ref HEAD 2>/dev/null)
  if [ -z "$branch" ] && { [ "${#GIT_REPO_OPTS[@]}" -gt 0 ] || [ "$CWD_STATE" = tracked ]; }; then
    return 1
  fi
  printf '%s' "$branch"
}

# git config の値（複数あれば改行区切り）を出力する。未設定は空で成功、git のエラーは失敗（1）。
git_config_values() {
  local rc=0
  git ${GIT_BASE_OPTS[@]+"${GIT_BASE_OPTS[@]}"} config --get-all "$1" 2>/dev/null || rc=$?
  [ "$rc" -le 1 ]
}

# refspec を省略した push（`git push -f` / `git push -f origin`）の push 先ブランチ名を出力する。
# 現在のブランチ名とは限らず、push.default と branch.<名前>.merge、remote.<名前>.push で決まる（#304）。
# 決められない・曖昧なとき（HEAD が分離している、remote.<名前>.push が設定されている、push.default が
# matching / nothing など複数や0個のブランチを指しうる値、upstream なのに追跡先が無い、設定が読めない、
# remote.<名前>.mirror が真、cd の移動先を追跡できない、git -c の値を読めない）は失敗（1）を返し、呼び出し側が拒否する。
# $1 は remote（省略時は空）。
resolve_default_push_target() {
  local remote="$1" branch mode merge pushes mirror
  [ "$CWD_STATE" = unknown ] && return 1
  $GIT_CFG_UNKNOWN && return 1
  build_git_opts
  branch=$(git ${GIT_BASE_OPTS[@]+"${GIT_BASE_OPTS[@]}"} symbolic-ref -q --short HEAD 2>/dev/null) || return 1
  [ -n "$branch" ] || return 1
  if [ -z "$remote" ]; then
    remote=$(git_config_values "branch.${branch}.pushRemote") || return 1
    [ -n "$remote" ] || { remote=$(git_config_values remote.pushDefault) || return 1; }
    [ -n "$remote" ] || { remote=$(git_config_values "branch.${branch}.remote") || return 1; }
    remote="${remote##*$'\n'}"
    [ -n "$remote" ] || remote=origin
  fi
  pushes=$(git_config_values "remote.${remote}.push") || return 1
  [ -z "$pushes" ] || return 1
  # remote.<名前>.mirror が真（値無しの `mirror` も真）のとき、refspec 省略の push は --mirror と同じく
  # 全ての ref を強制更新・削除する。偽（false / no / off / 0）と確認できたときだけ通し、読めなければ拒否する。
  mirror=$(git ${GIT_BASE_OPTS[@]+"${GIT_BASE_OPTS[@]}"} config --type=bool --get-all "remote.${remote}.mirror" 2>/dev/null)
  case $? in 0|1) ;; *) return 1 ;; esac
  mirror="${mirror##*$'\n'}"
  [ -z "$mirror" ] || [ "$mirror" = false ] || return 1
  mode=$(git_config_values push.default) || return 1
  mode="${mode##*$'\n'}"
  mode=$(printf '%s' "$mode" | tr '[:upper:]' '[:lower:]')
  case "${mode:-simple}" in
    simple|current) printf '%s' "$branch" ;;
    upstream|tracking)
      merge=$(git_config_values "branch.${branch}.merge") || return 1
      [ -n "$merge" ] || return 1
      # 複数の値があるときは、どれかが保護ブランチならそれを push 先とする（安全側）。
      local line
      while IFS= read -r line; do
        line="${line#refs/heads/}"
        if [ -n "$line" ] && printf '%s' "$line" | hook_grep -qE "$PROTECTED_RE"; then
          printf '%s' "$line"
          return 0
        fi
      done <<<"$merge"
      merge="${merge##*$'\n'}"
      printf '%s' "${merge#refs/heads/}"
      ;;
    *) return 1 ;;
  esac
}
# 宛先（:dst）の無い refspec（`git push -f origin feature`）の push 先を出力する。push 先は src と同名とは限らず、
# remote.<名前>.push のマッピング（`refs/heads/feature:refs/heads/main`）や、push.default=upstream / tracking の
# 追跡先（branch.<src>.merge）で変わる（git は src だけの refspec にも適用する）。
# cd の移動先を追跡できない、設定が汚染されている・読めない、remote.<名前>.push が設定されているときは
# 失敗（1）を返し、呼び出し側が拒否する。
# remote.<名前>.mirror は、refspec を伴うと git 自身が拒否する（--mirror can't be combined with refspecs）ので見ない。
# $1 は remote（--repo の値または1個目の位置引数）、$2 は src（先頭の + を除いたもの）。
resolve_dstless_refspec_target() {
  local remote="$1" src="$2" pushes mode merge line
  [ "$CWD_STATE" = unknown ] && return 1
  $GIT_CFG_UNKNOWN && return 1
  $CFG_TAINT && return 1
  build_git_opts
  pushes=$(git_config_values "remote.${remote}.push") || return 1
  [ -z "$pushes" ] || return 1
  src="${src#refs/heads/}"
  src="${src#heads/}"
  mode=$(git_config_values push.default) || return 1
  mode="${mode##*$'\n'}"
  mode=$(printf '%s' "$mode" | tr '[:upper:]' '[:lower:]')
  case "$mode" in
    upstream|tracking)
      # 追跡先（branch.<src>.merge）が push 先になりうる。git がどの値を使うか（remote の一致、複数値の扱い）を
      # 再現せず、追跡先のどれかが保護ブランチならそれを push 先として返す（安全側）。
      merge=$(git_config_values "branch.${src}.merge") || return 1
      while IFS= read -r line; do
        line="${line#refs/heads/}"
        line="${line#heads/}"
        if [ -n "$line" ] && printf '%s' "$line" | hook_grep -qE "$PROTECTED_RE"; then
          printf '%s' "$line"
          return 0
        fi
      done <<<"$merge"
      ;;
  esac
  printf '%s' "$src"
}
block_unresolved_branch() {
  hook_block "恒常ルール違反: force push の push 先（現在のブランチ、refspec 省略時の push.default / 追跡ブランチ、cd や -C / --git-dir で選んだリポジトリ）を判定できない。push 先のブランチ名を明示すること。"
}

# 同じコマンドの中で push より前に実行される cd を追跡し、push の作業ディレクトリを CWD_RESOLVED に入れる（#305）。
# $1 は push より前の部分（改行は ; に直してある）。CWD_STATE は none（cd なし）/ tracked（追跡できた）/
# unknown（追跡できない）。追跡するのは、`;` `&&` だけで区切った、移動先が固定の文字列の `cd` の並びだけで、
# サブシェル・グループ・パイプ・`||`・バックグラウンド・コマンド置換・変数・`pushd` / `popd` / `cd -`・
# 展開を伴う移動先が絡む形は追跡できないとして unknown にする（呼び出し側が拒否する）。
# cd の語が無いコマンドは何も変えない。
resolve_push_cwd() {
  local prefix="$1" cur stmt stmts=() words=() arg ws
  CWD_STATE=none
  CWD_RESOLVED=""
  printf '%s' "$prefix" | hook_grep -qE '(^|[^[:alnum:]_./-])(cd|pushd|popd)([^[:alnum:]_./-]|$)' || return 0
  # `&&` だけは区切りとして許し、それ以外の & | ( ) { } ` $ が残るコマンドは追跡しない
  prefix="${prefix//&&/;}"
  case "$prefix" in
    *'&'*|*'|'*|*'('*|*')'*|*'{'*|*'}'*|*'`'*|*'$'*) CWD_STATE=unknown; return 0 ;;
  esac
  ws=$(hook_workspace)
  cur="${ws:-.}"
  IFS=';' read -r -a stmts <<<"$prefix"
  for stmt in ${stmts[@]+"${stmts[@]}"}; do
    printf '%s' "$stmt" | hook_grep -qE '(^|[^[:alnum:]_./-])(cd|pushd|popd)([^[:alnum:]_./-]|$)' || continue
    set -f
    # shellcheck disable=SC2206
    words=($stmt)
    set +f
    if [ "${words[0]:-}" != cd ]; then CWD_STATE=unknown; return 0; fi
    words=("${words[@]:1}")
    while [ "${#words[@]}" -gt 0 ]; do
      case "${words[0]}" in
        -L|-P|--) words=("${words[@]:1}") ;;
        *) break ;;
      esac
    done
    case "${#words[@]}" in
      0) arg="${HOME:-}" ;;
      1) arg="${words[0]}" ;;
      *) CWD_STATE=unknown; return 0 ;;
    esac
    case "$arg" in
      '~') arg="${HOME:-}" ;;
      '~/'*) arg="${HOME:-}/${arg#'~/'}" ;;
    esac
    case "$arg" in
      ''|-|_|*'*'*|*'?'*|*'['*|*'~'*|*'\'*) CWD_STATE=unknown; return 0 ;;
      /*) cur="$arg" ;;
      *) cur="${cur}/${arg}" ;;
    esac
    CWD_STATE=tracked
    CWD_RESOLVED="$cur"
  done
}

# git から push までの語（グローバルオプション）から、リポジトリや設定を選ぶものを
# GIT_REPO_OPTS / GIT_CFG_OPTS に集める。
collect_git_repo_opts() {
  local words=() i=0 w
  GIT_REPO_OPTS=()
  GIT_CFG_OPTS=()
  GIT_CFG_UNKNOWN=false
  set -f
  # shellcheck disable=SC2206
  words=($1)
  set +f
  while [ "$i" -lt "${#words[@]}" ]; do
    w="${words[$i]}"
    case "$w" in
      # --work-tree は作業ツリーだけを変え、push するリポジトリ（ref）は変えないので集めない
      -C|--git-dir)
        if [ $((i + 1)) -lt "${#words[@]}" ]; then
          case "$w" in
            -C) GIT_REPO_OPTS+=(-C "${words[$((i + 1))]}") ;;
            *) GIT_REPO_OPTS+=("--git-dir=${words[$((i + 1))]}") ;;
          esac
        fi
        i=$((i + 2))
        ;;
      --git-dir=*)
        GIT_REPO_OPTS+=("$w")
        i=$((i + 1))
        ;;
      # 設定の上書き。push.default などの解決に反映する。クォートされた値は _ に置き換わっていて読めない
      -c)
        case "${words[$((i + 1))]:-}" in
          *.*) GIT_CFG_OPTS+=(-c "${words[$((i + 1))]}") ;;
          *) GIT_CFG_UNKNOWN=true ;;
        esac
        i=$((i + 2))
        ;;
      --config-env)
        GIT_CFG_OPTS+=("--config-env=${words[$((i + 1))]:-}")
        i=$((i + 2))
        ;;
      --config-env=*)
        GIT_CFG_OPTS+=("$w")
        i=$((i + 1))
        ;;
      *) i=$((i + 1)) ;;
    esac
  done
}

check_push_segment() {
  local push_args="$1"

  # 位置引数: 1個目が remote、2個目が refspec。
  # -o/--push-option 等は値を別トークンで取るため、そのままフラグとして
  # スキップすると値のトークン（例: ci.skip）が誤って remote と解釈され、
  # 本来のremote/refspecの位置がずれてしまう。値を持つオプションは
  # 値ごとスキップする。
  # force 判定も同じトークン走査で行う。値を取るオプションの値（-o "-f" 等）を
  # フラグと誤認しないため。
  local repo_val="" target positional=() raw_tokens=() tokens=() has_repo=false is_force=false has_all=false has_plus=false has_mirror=false
  # --[no-]force / --[no-]force-with-lease / --[no-]force-if-includes は別のオプションの組で、
  # 否定形は同じ組の肯定形だけを打ち消すので、組ごとに持つ。force_other は前方一致の省略形
  # （--forc 等。どの組か決められないので打ち消さない）。
  local force_plain=false force_lease=false force_includes=false force_other=false end_opts=false
  local has_delete=false
  # リダイレクト（`main>log`、`>log origin main`、`origin 2>&1 main`）は push の引数ではない。
  # 語に続けて書いたもの（main>log）は bash と同じく語と演算子に分け、演算子と対象の語を取り除く
  # （hook-lib.sh の hook_drop_data_only_args と同じ扱い。#246）。演算子の前に付くのは fd の数字だけ。
  local redir_re='^([0-9]*)(&>>|&>|>>|<>|>&|<&|>\||[<>])(.*)$' word_re='^([^<>]+)([<>].*)$' tok skip_target=false
  # `main&>log` の & は語ではなくリダイレクトの一部なので、語と分けておく
  push_args="${push_args//&>/ &>}"
  # 引数に * が混じってもファイル名展開されないよう glob を無効にしてから分割する
  set -f
  # shellcheck disable=SC2206
  raw_tokens=($push_args)
  set +f
  for tok in "${raw_tokens[@]}"; do
    if $skip_target; then
      skip_target=false
      continue
    fi
    # 語頭がリダイレクト（>log、2>&1、&>log）なら、語と演算子には分けない
    if ! [[ "$tok" =~ $redir_re ]] && [[ "$tok" =~ $word_re ]]; then
      local head="${BASH_REMATCH[1]}" rest="${BASH_REMATCH[2]}"
      case "$head" in
        *[!0-9]*)
          tokens+=("$head")
          tok="$rest"
          ;;
      esac
    fi
    if [[ "$tok" =~ $redir_re ]]; then
      [ -z "${BASH_REMATCH[3]}" ] && skip_target=true
      continue
    fi
    tokens+=("$tok")
  done
  local i=0
  while [ "$i" -lt "${#tokens[@]}" ]; do
    tok="${tokens[$i]}"
    # `--` より後ろは全てオプションではなく位置引数（`-- --no-force` は refspec の名前）。
    if $end_opts; then
      case "$tok" in +?*) has_plus=true ;; esac
      positional+=("$tok")
      i=$((i + 1))
      continue
    fi
    case "$tok" in
      --)
        end_opts=true
        i=$((i + 1))
        continue
        ;;
      # git は長いオプションを一意に決まる前方一致で受理する（--mirr, --al 等）。
      # push の長いオプションで --m で始まるのは --mirror だけなので --m も --mirror になる。
      --m|--mi|--mir|--mirr|--mirro|--mirror)
        has_all=true
        has_mirror=true
        i=$((i + 1))
        continue
        ;;
      --al|--all)
        has_all=true
        i=$((i + 1))
        continue
        ;;
      # git は長いオプションを一意に決まる前方一致で受理する（--force-w, --forc 等）。
      # push の長いオプションで --for で始まるのは --force 系だけ。
      --force)
        force_plain=true
        i=$((i + 1))
        continue
        ;;
      --force-with-lease|--force-with-lease=*)
        force_lease=true
        i=$((i + 1))
        continue
        ;;
      --force-if-includes)
        force_includes=true
        i=$((i + 1))
        continue
        ;;
      # push の長いオプションで --de で始まるのは --delete だけ（--d は --dry-run と曖昧で git が拒否する）。
      --de|--del|--dele|--delet|--delete)
        has_delete=true
        i=$((i + 1))
        continue
        ;;
      --for*)
        force_other=true
        i=$((i + 1))
        continue
        ;;
      # 後ろに書いた否定形は、手前の同じ組の肯定形だけを打ち消す
      # （--no-force は -f / --force、--no-force-with-lease は --force-with-lease[=<ref>]）
      --no-force)
        force_plain=false
        i=$((i + 1))
        continue
        ;;
      --no-force-with-lease)
        force_lease=false
        i=$((i + 1))
        continue
        ;;
      --no-force-if-includes)
        force_includes=false
        i=$((i + 1))
        continue
        ;;
      --repo)
        has_repo=true
        repo_val="${tokens[$((i + 1))]:-}"
        i=$((i + 2))
        continue
        ;;
      --repo=*)
        has_repo=true
        repo_val="${tok#--repo=}"
        i=$((i + 1))
        continue
        ;;
      -o|--push-option|--receive-pack|--exec|--recurse-submodules)
        i=$((i + 2))
        continue
        ;;
      --push-option=*|--receive-pack=*|--exec=*|--recurse-submodules=*)
        i=$((i + 1))
        continue
        ;;
      -*)
        # 短縮フラグはまとめて書ける（-fu, -4f 等）ため、クラスタ中のどこに f が
        # あっても検知する。ただし -o は後ろが値になる（-ofoo はオプション値 foo）。
        # `--` で始まる長いオプション（--follow-tags / --verify / --dry-run / --signed 等）は
        # 短縮フラグのクラスタではない。force / delete の長いオプションは上で個別に扱っているので、
        # ここへ来る長いオプションは force でも delete でもない。
        case "$tok" in
          --*) ;;
          *)
            if is_force_cluster "$tok"; then
              force_plain=true
            fi
            if is_delete_cluster "$tok"; then
              has_delete=true
            fi
            ;;
        esac
        # クラスタの末尾が最初の o（-fo / -4o 等）なら次の語が --push-option の値
        # （hook_normalized_command はクォート値を _ に置き換えて位置を残す）。
        # -ofoo / -oo のように最初の o より後ろがある形は値が同じ語で完結する。
        t="${tok#-}"
        case "$tok" in
          --*) i=$((i + 1)) ;;
          *o) if [ "${t%%o*}o" = "$t" ]; then i=$((i + 2)); else i=$((i + 1)); fi ;;
          *) i=$((i + 1)) ;;
        esac
        continue
        ;;
      *)
        # refspec 先頭の + も force push と同じ意味を持つ（git push origin +main）。
        # + はその refspec だけを force にする。フラグの force は全ての refspec に効く。
        case "$tok" in +?*) has_plus=true ;; esac
        positional+=("$tok")
        i=$((i + 1))
        ;;
    esac
  done

  # --mirror はリモートの全ての ref をローカルに合わせて強制更新・削除する。-f が無くても
  # 保護ブランチの履歴を書き換えうるので、force の有無に関わらずブロックする（#254）。
  # --all は既存の ref を強制更新しないので、force を伴うときだけ下でブロックする。
  if [ "$has_mirror" = true ]; then
    hook_block "恒常ルール違反: git push --mirror は使わない（-f が無くてもリモートの ref を強制更新・削除し、保護ブランチの履歴を書き換えうる）。"
  fi

  # 保護ブランチの削除（--delete / -d、先頭が空の refspec `:main`）は force の有無に関わらず拒否する。
  check_protected_delete "$has_delete" "$has_repo" ${positional[@]+"${positional[@]}"}

  if $force_plain || $force_lease || $force_includes || $force_other; then is_force=true; fi
  [ "$is_force" = true ] || [ "$has_plus" = true ] || return 0

  # --all / --mirror は保護ブランチを含みうるので無条件にブロックする
  if [ "$has_all" = true ]; then
    hook_block "恒常ルール違反: force push を --all / --mirror と併用しない（保護ブランチを巻き込む）。"
  fi

  # --repo で repository が別途指定されている場合、残る位置引数は
  # remote を含まずrefspecだけになる（1個目からrefspec）。
  local remote_index=1 refspec targets=() skip_tag=false first_pos=true at_first=false remote_name=""
  $has_repo && remote_index=0

  if [ "${#positional[@]}" -gt "$remote_index" ]; then
    # git は並べた refspec を全て push するので、2個目以降も判定する（#253）。
    # フラグの force が無いときは、+ を付けた refspec だけが force になる。
    for refspec in "${positional[@]:$remote_index}"; do
      # `tag <名前>` は refs/tags/<名前> を指す2語の refspec で、ブランチではない。
      # ただし --repo があるときは、位置引数の1個目が repository として優先される
      # （`--repo=origin tag main` は main を remote `tag` へ push する）ので、その1個目だけは
      # 省略形として読まない。2個目以降（`--repo=origin actual tag v1`）は省略形のまま読む。
      at_first=$first_pos
      first_pos=false
      if $skip_tag; then
        skip_tag=false
        continue
      fi
      if [ "$refspec" = tag ] && ! { $has_repo && $at_first; }; then
        skip_tag=true
        continue
      fi
      if [ "$is_force" != true ]; then
        case "$refspec" in +?*) ;; *) continue ;; esac
      fi
      # `:` / `+:` は、リモートに同名のブランチがある全てのローカルブランチを push する
      case "${refspec#+}" in
        :) hook_block "恒常ルール違反: force push を refspec `:`（同名ブランチを全て push）と併用しない（保護ブランチを巻き込む）。" ;;
      esac
      # refspec に $ * ? [ があると、シェルの展開や git の glob で保護ブランチに当たりうるのに、
      # ここでは静的に照合できない（`"$B"` / `refs/heads/m*` / `refs/heads/[m]ain`）。解決できないので拒否する。
      # 宛先が空の refspec（`HEAD:`）も push 先を決められない。
      case "$refspec" in
        *'$'*|*'*'*|*'?'*|*'['*|*'{'*|*'}'*|*'`'*)
          hook_block "恒常ルール違反: force push の refspec '$refspec' に変数・glob・brace 展開（\$ * ? [ { }）が含まれ、保護ブランチと照合できない。push 先のブランチ名を明示すること。"
          ;;
        ?*:)
          hook_block "恒常ルール違反: force push の refspec '$refspec' は宛先が空で、push 先を決められない。push 先のブランチ名を明示すること。"
          ;;
      esac
      # 宛先の無い refspec は remote.<名前>.push や push.default=upstream で push 先が変わるので、
      # 設定から解決し、決められなければ拒否する
      case "${refspec#+}" in
        *:*|HEAD|@) target="${refspec##*:}" ;;  # HEAD / @ は remote.<名前>.push の対象にならず、現在のブランチ名へ push される（下で解決する）
        *) target=$(resolve_dstless_refspec_target \
             "$($has_repo && printf '%s' "$repo_val" || printf '%s' "${positional[0]:-}")" "${refspec#+}") \
             || block_unresolved_branch ;;
      esac
      target="${target#+}"     # +main → main
      target="${target#refs/heads/}"  # refs/heads/main → main
      target="${target#heads/}"       # heads/main → main（git は refs/ を省略した形も受理する）
      # 宛先を省いた HEAD / @ は現在のブランチへ push される
      case "$target" in HEAD|@) target=$(current_branch) || block_unresolved_branch ;; esac
      targets+=("$target")
    done
  elif [ "$is_force" = true ]; then
    # refspec 省略時の push 先は、現在のブランチ名とは限らない（push.default=upstream では追跡先の
    # ブランチ。remote.<名前>.push の設定でも変わる）。解決できなければ拒否する（#304）。
    if $has_repo; then
      remote_name="$repo_val"
    elif [ "${#positional[@]}" -gt 0 ]; then
      remote_name="${positional[0]}"
    fi
    target=$(resolve_default_push_target "$remote_name") || block_unresolved_branch
    targets+=("$target")
  fi

  for target in ${targets[@]+"${targets[@]}"}; do
    [ -z "$target" ] && continue
    if printf '%s' "$target" | hook_grep -qE "$PROTECTED_RE"; then
      hook_block "恒常ルール違反: 保護ブランチ '$target' への force push は行わない。履歴を書き換えず、通常の push か新しいブランチを使うこと。"
    fi
  done
}

# 区切り（; & | ) `）の手前までを返す。リダイレクトの一部の & と |（2>&1、&>log、>|log）は
# 区切りではない（`git push --force origin 2>&1 main` の main を切り落とさない。#246）。
extract_push_segments() {
  printf '%s' "$1" | awk -v re="$GIT_INVOCATION_RE" -v mark="$HOOK_BODY_MARK" -v bodycd="$BODY_CD" '
    function cut(seg,   out, c, prev, nxt) {
      out = ""
      while (match(seg, /[;&|)`]/)) {
        c = substr(seg, RSTART, 1)
        prev = (RSTART > 1) ? substr(seg, RSTART - 1, 1) : substr(out, length(out), 1)
        nxt = substr(seg, RSTART + 1, 1)
        if ((c == "&" && (prev ~ /[<>]/ || nxt == ">")) || (c == "|" && prev == ">")) {
          out = out substr(seg, 1, RSTART)
          seg = substr(seg, RSTART + 1)
          continue
        }
        return out substr(seg, 1, RSTART - 1)
      }
      return out seg
    }
    BEGIN { if (bodycd == 1) { tainted = 1; acc = "cd $UNKNOWN;" } }
    {
      # 別のシェルへ渡される本体の始まり。本体は外側の最後より後ろにつながれているが、実際には外側の
      # 途中で動く。本体より前（外側の全体・並んだ別の本体）に cd / pushd / popd があると、どの時点の
      # 作業ディレクトリで push するか決められないので、cd の追跡を unknown にする（\$ を含む cd を足す）。
      # cd が無ければ、本体の中だけで cd を追跡する。
      if ($0 == mark) {
        if (acc ~ /(^|[^[:alnum:]_.\/-])(cd|pushd|popd)([^[:alnum:]_.\/-]|$)/) tainted = 1
        acc = tainted ? "cd $UNKNOWN;" : ""
        next
      }
      s = $0
      while (match(s, re)) {
        # cut() の中の match() が RSTART / RLENGTH を書き換えるので、先に退避する
        ms = RSTART
        ml = RLENGTH
        rest = substr(s, ms + ml)
        # git から push までの語（グローバルオプション）と、push より前の部分（先行する cd の
        # 追跡用。改行は文の区切りなので ; にする）も渡す。区切りは \001
        head = substr(s, ms, ml)
        pre = acc substr(s, 1, ms - 1)
        print head "\001" cut(rest) "\001" pre
        acc = acc substr(s, 1, ms + ml - 1)
        s = rest
      }
      acc = acc s ";"
    }
  ' || hook_scan_failed
}

# 本体（印より後ろ）のどこかに cd / pushd / popd があるか。`eval 'cd x'; git push -f` や `source x.sh` の本体は
# 現在のシェルの cwd を変えうるのに、正規化では外側の後ろにつながれる。単純さを優先し（bash -c の本体の cd は
# 外側に影響しないが同じ扱い）、あれば全ての push の cwd 追跡を unknown にする。
BODY_CD=0
case "$STRIPPED" in
  *"$HOOK_BODY_MARK"*)
    printf '%s' "${STRIPPED#*"$HOOK_BODY_MARK"}" | hook_grep -qE '(^|[^[:alnum:]_./-])(cd|pushd|popd)([^[:alnum:]_./-]|$)' && BODY_CD=1
    ;;
esac

# 同じコマンドの中で push より前に git の設定を変える形（git config / git remote、.git/config や
# gitconfig への書き込み、GIT_CONFIG_* / GIT_DIR の代入）は、push 時の設定（remote.<名前>.mirror、
# push.default、remote.<名前>.push）を読み取れない。あれば設定を決められないものとして扱う
# （refspec 省略や HEAD の push 先の解決で拒否する。push 先を明示した refspec は拒否しない）。
CFG_FILE_RE='(^|[^[:alnum:]_-])config(\.worktree)?([^[:alnum:]_.-]|$)|\.gitconfig'
CFG_MUTATE_RE='(^|[^[:alnum:]_.-])git([[:space:]]+[^;&|]*)?[[:space:]](config|remote)([[:space:];&|)]|$)|(^|[;&|(])[[:space:]]*((export|env|declare|typeset|readonly|local)[[:space:]]+(-[^[:space:]]*[[:space:]]+)*)?([A-Za-z_][A-Za-z0-9_]*=[^[:space:];&|]*[[:space:]]+)*[A-Za-z_][A-Za-z0-9_]*=|'"$CFG_FILE_RE"
# 上の正規表現の内訳。列挙で追いかけず fail closed に寄せる:
#   - git config / git remote
#   - 単純コマンドの先頭にある環境変数の代入（`NAME=value git ...`、`export NAME=`、`env NAME=`。GIT_CONFIG_* / GIT_DIR /
#     HOME / XDG_CONFIG_HOME 等を含む。`echo X=1` のような引数は代入ではないので数えない）
#   - `config` / `config.worktree` / `.gitconfig` というファイル名（.git/config、.git/worktrees/*/config、cp / mv / tee / sed -i /
#     リダイレクトによる書き込みを含む。書き込みかどうかは区別せず、名前があれば汚染扱いにする）
# 実行順で push より前にあるものだけを数える（push の後ろの `; X=1` は push 時の設定に影響しない）。
# bash -c / eval / ヒアドキュメントの本体は正規化で後ろにつながれ実行順が分からないので、本体があるときは
# コマンド全体を対象にする。クォートの中は STRIPPED では読めないので、設定ファイルのパスだけは元のコマンド全体でも探す。
CFG_TAINT_GLOBAL=false
CFG_TAINT=false
case "$STRIPPED" in
  *"$HOOK_BODY_MARK"*)
    printf '%s' "$STRIPPED" | hook_grep -qE "$CFG_MUTATE_RE" && CFG_TAINT_GLOBAL=true
    ;;
esac
# 元のコマンド全体では、パスとして書かれた設定ファイル（.git/config など）と config.worktree / .gitconfig だけを探す
# （素の `git config` の語を、push の後ろにあっても汚染扱いにしないため）。
printf '%s' "$CMD" | hook_grep -qE '/config([^[:alnum:]_.-]|$)|config\.worktree|\.gitconfig' && CFG_TAINT_GLOBAL=true

while IFS= read -r push_segment; do
  push_head="${push_segment%%$'\001'*}"
  push_rest="${push_segment#*$'\001'}"
  collect_git_repo_opts "$push_head"
  CFG_TAINT=$CFG_TAINT_GLOBAL
  if ! $CFG_TAINT && printf '%s' "${push_rest#*$'\001'}" | hook_grep -qE "$CFG_MUTATE_RE"; then
    CFG_TAINT=true
  fi
  $CFG_TAINT && GIT_CFG_UNKNOWN=true
  resolve_push_cwd "${push_rest#*$'\001'}"
  check_push_segment "${push_rest%%$'\001'*}"
done < <(extract_push_segments "$STRIPPED")

hook_pass
