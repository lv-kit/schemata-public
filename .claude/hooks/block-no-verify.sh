#!/usr/bin/env bash
# .claude/hooks/block-no-verify.sh
# pre-commit / pre-push フックのバイパス（--no-verify, git commit -n）をブロックする。
# 自動起動されるのはClaude CodeとAntigravityの2ホストのみ（契約差はhook-lib.sh）。
# Gemini CLI（Antigravityではないもの）には配線していないため対象外。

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

STRIPPED=$(hook_normalized_command "$CMD")
hook_reject_uninspectable "$STRIPPED"

# --no-verify 全体（コマンドを問わない）。git は一意に決まる前方一致（--no-verif 等）も
# 受理するが、省略形は wget --no-ver のように他のコマンドの正当なオプションと衝突する
# ため、下の git commit / git push のセグメント内だけで判定する。
# `--` より後ろは pathspec など位置引数（`git commit -m x -- --no-verify`）で、echo / printf の引数は
# 文字列でしかない（`echo --no-verify`）ので、判定の前に落とす。コマンドの区切り（; & | ` ( )）ごとに見る。
# git commit などの引数は落とさない（`git commit --no-verify` を見逃すため）。
NOVERIFY_TARGET=$(printf '%s' "$STRIPPED" | awk '{
  n = split($0, seg, /[;&|`()]+/); out = ""
  for (i = 1; i <= n; i++) {
    m = split(seg[i], w, /[[:space:]]+/); k = 1
    while (k <= m && w[k] == "") k++
    if (k <= m && (w[k] == "echo" || w[k] == "printf")) continue
    for (j = k; j <= m; j++) { if (w[j] == "--") break; out = out " " w[j] }
    out = out " ;"
  }
  print out
}' || hook_scan_failed)
if printf '%s' "$NOVERIFY_TARGET" | hook_grep -qE '(^|[[:space:]])--no-verify([[:space:]]|$|[;&|)`])'; then
  hook_block "恒常ルール違反: --no-verify は使用しない。pre-commit / pre-push フックをバイパスせず、指摘された内容を実際に修正すること。"
fi

# git の呼び出し（git / パス付き git / sudo 等の前置き付き）と、その後ろに並ぶ
# グローバルオプション。-C <path> / -c <k>=<v> / --git-dir <path> / --work-tree <path>
# のように値を別トークンで取るものがあっても、サブコマンドまで到達できるようにする。
GIT_PREFIX_RE='((^|[;&|([:space:]`])git|(^|[;&|(`][[:space:]]*|(sudo|env|command|exec|nohup|time|xargs)[[:space:]]+)[^[:space:];&|]*/git)'
# -c の値はクォートで空白を含められる（-c 'alias.fp=push origin +main'、
# -c alias.fp='push origin +main'）。クォート除去前の RAW を alias 判定に使うため、
# 値の途中にあるクォートも閉じクォートまでを1つの値として読む。
GIT_OPTS_RE='([[:space:]]+(-[Cc][[:space:]]+([^[:space:]'"'"'"]|'"'"'[^'"'"']*'"'"'|"[^"]*")+|--[A-Za-z-]+[[:space:]]+[^[:space:]-][^[:space:]]*|-[^[:space:]]+))*'
GIT_SUBCOMMAND_RE="${GIT_PREFIX_RE}${GIT_OPTS_RE}"'[[:space:]]+(commit|push|am|merge|rebase)([[:space:]]|$)'

# git commit の短縮形 -n（= --no-verify）と、--no-verify の省略形（--no-v, --no-ve）。
# git push -n は --dry-run なので -n は commit だけが対象。長いオプションは
# commit / push の両方が対象（push にも --no-verify がある）。
if printf '%s' "$STRIPPED" | hook_grep -qE "$GIT_SUBCOMMAND_RE"; then
  # サブコマンド以降・次の区切り(;&|)までだけを判定対象にする。コマンド全体を
  # 対象にすると、サブコマンドより前にある無関係な -n を含む短縮フラグ
  # （find -name, [ -ne ] 等）まで誤検知してしまうため。
  # 短縮フラグはまとめて書ける（-nm 等）ため、クラスタ中のどこに n があっても検知する。
  # 1コマンドに複数の `git commit` 呼び出しが含まれる場合があるため
  # （`git commit -m a && git commit --amend -n --no-edit` 等）、最初の一致だけで
  # なく全ての一致を走査する。
  # 短縮オプションのクラスタは、値を取るオプション（-m/-c/-C/-F/-A/-S/-u等）に
  # 到達した時点でそれ以降が値になる（-nmfix-1 は -n -m fix-1、-mnew は
  # メッセージ"new"を持つ-mだけで-nではない）。クラスタを先頭から1文字ずつ
  # 見て、値を取るオプション文字に到達する前にnがあれば-nと判定する。
  VERDICT=$(printf '%s' "$STRIPPED" | awk -v re="$GIT_SUBCOMMAND_RE" '
    function has_dash_n(tok,    i, c) {
      if (substr(tok, 1, 1) != "-" || substr(tok, 2, 1) == "-") return 0
      for (i = 2; i <= length(tok); i++) {
        c = substr(tok, i, 1)
        if (c == "n") return 1
        if (index("mcCFASu", c) > 0) return 0
      }
      return 0
    }
    {
      s = $0
      while (match(s, re)) {
        is_commit = (substr(s, RSTART, RLENGTH) ~ /(commit|am)[[:space:]]?$/)  # commit と am は短縮形 -n が --no-verify
        rest = substr(s, RSTART + RLENGTH)
        seg = rest
        sub(/[;&|)`].*/, "", seg)
        n = split(seg, tokens, /[[:space:]]+/)
        for (i = 1; i <= n; i++) {
          # git push の -o / --push-option 等の値はサーバー等へ渡すデータで、git 自身のオプション
          # ではない（`git push -o --no-veri origin feature`）ので読み飛ばす。
          if (!is_commit && tokens[i] ~ /^(-o|--push-option|--receive-pack|--exec|--repo)$/) { i++; continue }
          # git commit の -m / -F / -C / -c / -t 等の値も同様にデータ（`-m --no-v` は
          # メッセージ "--no-v"）。クォートされた値は hook_normalized_command が _ に
          # 置き換えて位置を残すので、その次のトークンを値として誤って読み飛ばさない。
          # この一覧は hook-lib.sh の after_value_option と揃える。
          if (is_commit && tokens[i] ~ /^(-[mFCct]|--(message|file|reuse-message|reedit-message|author|date|template|cleanup|trailer|fixup|squash|pathspec-from-file))$/) { i++; continue }
          # `--` より後ろは pathspec など位置引数で、オプションではない
          if (tokens[i] == "--") break
          if (tokens[i] ~ /^--no-v(e(r(i(f(y)?)?)?)?)?$/) { print "LONG"; exit }
          if (is_commit && has_dash_n(tokens[i])) { print "SHORT"; exit }
        }
        s = rest
      }
    }
  ' || hook_scan_failed)
  case "$VERDICT" in
    SHORT)
      hook_block "恒常ルール違反: git commit -n は --no-verify と同じでフックをバイパスする。指摘された内容を実際に修正すること。"
      ;;
    LONG)
      hook_block "恒常ルール違反: --no-verify（またはその省略形）は使用しない。pre-commit / pre-push フックをバイパスせず、指摘された内容を実際に修正すること。"
      ;;
  esac
fi

# git -c core.hooksPath=... / --config core.hooksPath=... / --config-env=core.hooksPath=<envvar>
# によるフック無効化。pre-commit だけでなく pre-push も対象のため、
# commit だけでなく push への到達も判定対象にする。git の設定キーは
# 大文字小文字を区別しないため大文字小文字を無視して判定する。クォートされた値
# （-c 'core.hooksPath=/dev/null'）は hook_normalized_command がクォート内を
# 丸ごと消してしまい検知できなくなるため、クォート除去前の元のCMDも判定対象に
# する。ただし判定範囲はcommit/pushキーワードまでに限定する。そうしないと
# `git commit -m "core.hooksPathの挙動を説明する文書"` のようなコミット
# メッセージ本文（サブコマンド以降のデータ）まで誤検知してしまうため。
truncate_at_subcommand() {
  printf '%s' "$1" | awk -v re="$GIT_SUBCOMMAND_RE" '{
    if (match($0, re)) { print substr($0, 1, RSTART + RLENGTH - 1) } else { print "" }
  }' || hook_scan_failed
}
# 元のCMD側は `"git" -c '...'` のようなクォート難読化を外してから判定する（hook_strip_word_obfuscation）。
HOOKS_PATH_CHECK_TARGET="$(truncate_at_subcommand "$STRIPPED")"
HOOKS_PATH_CHECK_TARGET+=$'\n'"$(truncate_at_subcommand "$(hook_strip_word_obfuscation "$CMD")")"
if printf '%s' "$HOOKS_PATH_CHECK_TARGET" | hook_grep -qiE '(^|[[:space:]])(-c|--config|--config-env)[[:space:]='"'"'"]*(core\.hookspath=|include\.|includeif\.)'; then
  hook_block "恒常ルール違反: core.hooksPath の書き換え・include.path / includeIf の差し込みによる pre-commit / pre-push フックの無効化は行わない。指摘された内容を実際に修正すること。"
fi

# 以降の3つ（git config / 環境変数 / alias）は、クォートされた値（空白を含む値は
# hook_normalized_command が消す）も見る必要があるため、正規化後の STRIPPED に加えて
# ヒアドキュメント本体だけを落とした元のCMD（RAW）も判定する。ただし RAW にはコミット
# メッセージ等の本文も含まれるので、git / 代入が「コマンド位置」にあるものだけを対象にする
# （`echo GIT_CONFIG_KEY_0=core.hooksPath` のような引数データは誤検知しない）。
# RAW は正規化しないため、`\env` / `""env` / `\git` のような難読化が前置きコマンド・git の
# 左境界判定を外す。実行ファイルを変えない難読化だけ先に外す（hook_strip_word_obfuscation）。
RAW=$(hook_strip_word_obfuscation "$(hook_strip_heredoc_body "$CMD")")
# 前置きコマンドの後ろにはオプション（env -i / env -u NAME / sudo -u root）が並びうる。
# 値を取るオプション（前置きコマンドごとの一覧は hook-lib.sh の hook_wrap_prefix_re）の次の語だけを
# 値として読み飛ばす（`sudo -n echo ...` の echo を値と誤認しない）。
WRAP_PREFIX_RE="$(hook_wrap_prefix_re sudo env command exec nohup time xargs)"
# 前置きコマンドはパス付き（/usr/bin/env）でも書けるので、境界に / を含める。
CMDPOS_RE='((^|[;&|(`{][[:space:]]*)|(^|[;&|(`{[:space:]/])'"${WRAP_PREFIX_RE}"')([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*'
GIT_CMDPOS_RE="${CMDPOS_RE}"'(git|[^[:space:];&|]*/git)'"${GIT_OPTS_RE}"

# git config core.hooksPath <値>: 以降の全コミット・pushのフックが無効になる。
# 値を読むだけ・消すだけの形（--get* / --unset* / --list 等。`--get core.hooksPath <pattern>`
# は値パターンであって代入ではない）は対象外。値が無い `git config core.hooksPath` も読み取り。
# 従来形式の git config はキー名より後ろをオプションとして解釈しない（`git config
# core.hooksPath /dev/null --get` は値を書き込む）。`--` 以降も同様に値になる
# （`git config -- core.hooksPath --get`）。読み取り判定はキー名と `--` より前だけを見る。
# git config のキーより前にある `--file <名前>` / `-f <名前>` / `--blob <名前>`（と `--file=<名前>`）を
# 取り除く。キー名（または `--`）より後ろは値なので触らない
# （`git config core.hooksPath --file=/dev/null` は値 `--file=/dev/null` を書き込む）。
# 語は連結せずにその都度出力する。語を1つずつ連結すると、macOS の awk では語の多い行で二乗時間になる（#244）。
strip_config_file_options() {
  awk '{
    n = split($0, t, " "); sep = ""; mode = 0
    for (i = 1; i <= n; i++) {
      tok = t[i]
      if (mode == 0) { printf "%s%s", sep, tok; sep = " "; if (tok == "config") mode = 1; continue }
      # 値にコマンドの区切り（; & | `）やバックスラッシュの継続が含まれるときは、ファイル名の
      # 範囲を確定できない（`--file foo;git config core.hooksPath x`）ので取り除かない
      # （取り除かなければ判定側がブロックする、安全側）。
      if (tok ~ /^(--file|-f|--blob)$/ && i < n && t[i + 1] !~ /[;&|`\\]/) { i++; continue }
      if (tok ~ /^(--file|--blob)=/ && tok !~ /[;&|`\\]/) continue
      printf " %s", tok
      if (tok == "--" || tok !~ /^-/) mode = 0
    }
    printf "\n"
  }' || hook_scan_failed
}
# `--file <名前>` / `-f <名前>` / `--blob <名前>` の値はファイル名で、キー名ではない
# （名前が core.hooksPath を含んでいても読み取りの `--get` を書き込みと誤認しない）。
# 値だけを取り除いて判定する（`--file .git/config core.hooksPath /dev/null` のような書き込みは
# 取り除いた後もキーと値が残るのでブロックのまま）。
for target in "$STRIPPED" "$RAW"; do
  if printf '%s' "$target" \
    | strip_config_file_options \
    | hook_grep -oiE "${GIT_CMDPOS_RE}"'[[:space:]]+config[[:space:]]+[^;&|]*core\.hookspath[[:space:]=]+[^[:space:];&|][^;&|]*' \
    | { awk '{
        i = index(tolower($0), "core.hookspath"); if (i > 0) $0 = substr($0, 1, i - 1)
        if (match($0, /[[:space:]]--([[:space:]]|$)/)) $0 = substr($0, 1, RSTART - 1)
        print
      }' || hook_scan_failed; } \
    | hook_grep -qviE '(^|[[:space:]])(--get[a-z-]*|--unset[a-z-]*|--list|-l|--show[a-z-]*|--name-only)([[:space:]]|$)'; then
    hook_block "恒常ルール違反: git config による core.hooksPath の書き換えでフックを無効化しない。指摘された内容を実際に修正すること。"
  fi
done

# 環境変数による設定注入（GIT_CONFIG_KEY_n=core.hooksPath, GIT_CONFIG_PARAMETERS）。
# -c と同じ効果がコマンド名の前の代入（や export）だけで得られる。GIT_CONFIG_PARAMETERS は
# 複数エントリを空白区切りで1つのクォート値に入れられる（"'a=b' 'core.hooksPath=x'"）。
SQ="'"
# export / declare -x / typeset -x / local -x は、オプション・`--`・他の代入を挟んで複数の
# 代入を並べられる（`export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=... GIT_CONFIG_VALUE_0=...`）。
# export は値なしの名前も並べられる（`export A B=1`）ので、=値 は省略可能にする。
ENV_INJECT_RE="${CMDPOS_RE}"'((export|declare|typeset|local)[[:space:]]+(-[A-Za-z-]*[[:space:]]+)*([A-Za-z_][A-Za-z0-9_]*(=[^[:space:]]*)?[[:space:]]+)*)?(GIT_CONFIG_KEY_[0-9]+=['"${SQ}"'"]?[^[:space:];&|"'"${SQ}"']*(core\.hookspath|alias\.|include\.|includeif\.)|GIT_CONFIG_PARAMETERS=("[^"]*(core\.hookspath|alias\.|include\.|includeif\.)|'"${SQ}"'[^'"${SQ}"']*(core\.hookspath|alias\.|include\.|includeif\.)|[^[:space:]]*(core\.hookspath|alias\.|include\.|includeif\.)))'
# refspec 先頭の + も force push（`alias.fp=push origin +main`）。保護ブランチ宛て
# （+main / +HEAD:main / +refs/heads/main）だけを対象にし、+feature は block-force-push.sh と
# 同じく許可する。
ALIAS_VALUE_RE='(-c[[:space:]]*|--config[[:space:]]+)['"${SQ}"'"]?alias\.[A-Za-z0-9_.-]+=['"${SQ}"'"]?(!|[^;&|]*(commit|push|send-pack|am|merge|rebase|hook)([[:space:]'"${SQ}"'"]|$))'
for target in "$STRIPPED" "$RAW"; do
  if printf '%s' "$target" | hook_grep -qiE "$ENV_INJECT_RE"; then
    hook_block "恒常ルール違反: GIT_CONFIG_KEY_n / GIT_CONFIG_PARAMETERS による core.hooksPath の書き換え・alias・include の注入でフックを無効化・隠蔽しない。指摘された内容を実際に修正すること。"
  fi
done

# git -c alias.<名前>=<値>: alias に commit -n や push -f を隠して呼ぶと、サブコマンドが
# alias 名になって上の判定に掛からない。値が commit / push 等のサブコマンドを含むもの、
# または shell alias（!で始まる）だけを対象にし、-c alias.st=status のような
# 無害な alias（commit / push 等を含まないもの）は許可する。値のフラグは見ない（`-c alias.p=push p -f origin main` のように、フラグは alias を使う側に書ける）。値が環境変数由来の --config-env=alias.* は値を確認できないので拒否。
# refspec 先頭の + による force（push origin +main）も対象。
for target in "$STRIPPED" "$RAW"; do
  # バックスラッシュでエスケープした空白（`-c alias.fp=push\ origin\ +main`）は1つの値なので、
  # 区切りの空白と区別できるよう一度印（\001）に置き換えて切り出し、後で空白に戻す。
  # 行は文字配列へ展開して走査し、結果は連結せずにその都度出力する。substr で1文字ずつ読んだり
  # 1文字ずつ連結したりすると、macOS の awk では長い行で二乗時間になる（#244）。
  ALIAS_RUN=$(printf '%s' "$target" | { awk '{
    n = split($0, ch, "")
    for (i = 1; i <= n; i++) {
      c = ch[i]
      if (c == "\\") { d = (i < n) ? ch[i + 1] : ""; printf "%s", ((d == " " || d == "\t") ? "\001" : c d); i++ }
      else printf "%s", c
    }
    printf "\n"
  }' || hook_scan_failed; } | hook_grep -oiE "${GIT_CMDPOS_RE}" | { tr '\001' ' ' || hook_scan_failed; })
  if printf '%s' "$ALIAS_RUN" | hook_grep -qiE "$ALIAS_VALUE_RE" \
    || printf '%s' "$ALIAS_RUN" | hook_grep -qiE -e '--config-env[[:space:]=]+alias\.'; then
    hook_block "恒常ルール違反: git -c alias.* で alias を定義して commit -n / push -f を隠さない。フックをバイパスせず、指摘された内容を実際に修正すること。"
  fi
done

# 設定ファイルの置き場を差し替える環境変数（GIT_CONFIG_GLOBAL / GIT_CONFIG_SYSTEM / GIT_CONFIG_NOSYSTEM / XDG_CONFIG_HOME / HOME）。
# 別のディレクトリへ置いた設定（core.hooksPath=/dev/null や alias）を読ませて、フックを無効化・隠蔽できる。
# コマンド名の前の代入（`HOME=/x git commit`）と export / env / declare 形を対象にする。
# 設定ファイルの置き場を差し替える環境変数は、git を実行するコマンドでだけ見る。
CFG_REDIRECT_RE="${CMDPOS_RE}"'((export|declare|typeset|local)[[:space:]]+(-[A-Za-z-]*[[:space:]]+)*([A-Za-z_][A-Za-z0-9_]*(=[^[:space:]]*)?[[:space:]]+)*)?(GIT_CONFIG_(GLOBAL|SYSTEM|NOSYSTEM|COUNT)|XDG_CONFIG_HOME|HOME)='
# フック実行を環境変数で止めるフレームワーク（husky / lefthook / pre-commit）。
HOOK_SKIP_RE="${CMDPOS_RE}"'((export|declare|typeset|local)[[:space:]]+(-[A-Za-z-]*[[:space:]]+)*([A-Za-z_][A-Za-z0-9_]*(=[^[:space:]]*)?[[:space:]]+)*)?(HUSKY(_SKIP_HOOKS)?|SKIP|LEFTHOOK(_EXCLUDE)?|PRE_COMMIT_ALLOW_NO_CONFIG|LEFTHOOK_QUIET)=[^[:space:]]'
for target in "$STRIPPED" "$RAW"; do
  if printf '%s' "$target" | hook_grep -qE "$GIT_SUBCOMMAND_RE"; then
    if printf '%s' "$target" | hook_grep -qiE "$CFG_REDIRECT_RE"; then
      hook_block "恒常ルール違反: GIT_CONFIG_GLOBAL / GIT_CONFIG_SYSTEM / XDG_CONFIG_HOME / HOME で git の設定ファイルを差し替えて pre-commit / pre-push フックを無効化・隠蔽しない。"
    fi
    if printf '%s' "$target" | hook_grep -qE "$HOOK_SKIP_RE"; then
      hook_block "恒常ルール違反: HUSKY / SKIP / LEFTHOOK などの環境変数で pre-commit / pre-push フックをスキップしない。指摘された内容を実際に修正すること。"
    fi
  fi
done

# フックを通らずにコミットを作る git commit-tree、フックの実体（.git/hooks/*、.husky/*）の削除・移動・実行権限の剥奪。
# いずれも pre-commit / pre-push を無効にする。
for target in "$STRIPPED" "$RAW"; do
  if printf '%s' "$target" | hook_grep -qE "${GIT_PREFIX_RE}${GIT_OPTS_RE}"'[[:space:]]+commit-tree([[:space:]]|$)'; then
    hook_block "恒常ルール違反: git commit-tree はフックを通らずにコミットを作る。git commit を使うこと。"
  fi
  if printf '%s' "$target" | hook_grep -qE "${CMDPOS_RE}"'(rm|mv|unlink|truncate|chmod[[:space:]]+(-[a-zA-Z]+[[:space:]]+)*([ugoa]*-[rwXst]*x[a-z,=+-]*|0+|[0-7]*[0246]))([[:space:]][^;&|]*)?[[:space:]]['"${SQ}"'"]?[^[:space:];&|]*(\.git/hooks|\.husky)(/|[[:space:];&|'"${SQ}"'"]|$)'; then
    hook_block "恒常ルール違反: フックの実体（.git/hooks/*、.husky/*）の削除・移動・実行権限の剥奪でフックを無効化しない。"
  fi
done

# git config alias.<名前> <値>: `-c alias.` と同じ迂回を、書き込み先を永続の設定に変えて行う。
# 値の中身は見ず、alias の書き込みを全て拒否する（判定は hook-lib.sh の hook_git_config_alias_write）。
# 読み取り・削除（--get* / --unset* / --list 等）は対象外。
for target in "$STRIPPED" "$RAW"; do
  if hook_git_config_alias_write "$target"; then
    hook_block "恒常ルール違反: git config で alias を定義して commit -n / push -f を隠さない。フックをバイパスせず、指摘された内容を実際に修正すること。"
  fi
done

hook_pass
