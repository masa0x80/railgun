# Railgun のスニペットを、キーワードに続けて Enter や Space を押すだけで展開する
#   Enter:               展開して実行（引数待ちのものは展開だけ）
#   Space:               展開だけ（続けて引数を入力できるよう、空白も入れる）
#   Ctrl-Enter / Ctrl-m: 展開だけ（キーワードでなければ、そのまま実行）
#   Ctrl-j:              展開せずに実行
#   Shift-Space:         展開せずに空白を入力（Rex 以外では Ctrl-x Space）
# NOTE: Ctrl-Enter と Ctrl-m は、先に Railgun 本体が展開することもある（結果は同じ）
# .zshrc の最後のほうで読み込む
zmodload zsh/mapfile

# 一覧は「キーワード・種類・カーソルの左側・右側」の繰り返しで、NUL で区切られている
# 種類は、すぐ実行するなら 1、値の入力が必要なら ?、それ以外は空
typeset -g RAILGUN_KEYWORDS="${RAILGUN_KEYWORDS:-$HOME/Library/Application Support/Railgun/shell-keywords}"
# 値の入力フォームを開くためのコマンド。このファイルと同じアプリに入っている
typeset -g RAILGUN_COMMAND="${RAILGUN_COMMAND:-${${(%):-%x}:A:h:h}/MacOS/Railgun}"

# 展開したら 0 を返す。すぐ実行してよいかを REPLY に入れる
_railgun_expand() {
  emulate -L zsh
  setopt extended_glob
  REPLY=
  [[ $CONTEXT == start && -z $RBUFFER && $LBUFFER == *[^[:space:]] ]] || return 1

  # シェルの文法で区切るので、引用符やコメントの中の単語は対象にならない
  local -a words=(${(Z:c:)LBUFFER})
  local word=$words[-1] previous=$words[-2]
  [[ -n $word && $LBUFFER == *$word ]] || return 1

  local -a fields=("${(@0)mapfile[$RAILGUN_KEYWORDS]}")
  local -i i
  for ((i = 1; i + 3 <= $#fields; i += 4)); do
    [[ $fields[i] == "$word" ]] && break
  done
  ((i + 3 <= $#fields)) || return 1

  local left=$fields[i+2]
  if [[ -z $previous || $previous == ('|'|'||'|'|&'|'&'|'&&'|';'|'('|'{'|'!'|'$('|then|do|else) ]]; then
    # コマンドの位置。パイプやリダイレクトから始まるものは、前にコマンドがなければ使えない
    [[ $left == ([|\<\>\&]|[0-9]##[\<\>])* ]] && return 1
  else
    # 引数の位置では、パイプ・リダイレクト・コマンド置換だけを展開する
    [[ $left == ([|\<\>\&]|[0-9]##[\<\>]|'$(')* ]] || return 1
  fi

  if [[ $fields[i+1] == '?' ]]; then
    # フォームで確定すると、Railgun がキーワードを消して貼り付ける。開けなければ、入力する位置にカーソルを置く
    [[ -x $RAILGUN_COMMAND ]] && "$RAILGUN_COMMAND" --request-input "$word" &>/dev/null && return 0
  else
    REPLY=$fields[i+1]
  fi
  LBUFFER="${LBUFFER[1,-$#word-1]}$left"
  RBUFFER=$fields[i+3]
  return 0
}

railgun-accept-line() {
  local REPLY
  if _railgun_expand && [[ -z $REPLY ]]; then
    zle redisplay
  else
    zle accept-line
  fi
}
zle -N railgun-accept-line

railgun-expand() {
  local REPLY
  if _railgun_expand; then
    zle redisplay
  else
    zle accept-line
  fi
}
zle -N railgun-expand

railgun-space() {
  local REPLY
  # 引数待ちのものは、カーソルの位置が決まっているので空白を足さない
  if _railgun_expand && [[ -z $REPLY ]]; then
    zle redisplay
  else
    zle self-insert
  fi
}
zle -N railgun-space

# NOTE: self-insert は、複数の文字で送られてくるキーでは空白を入力できない
railgun-literal-space() {
  LBUFFER+=' '
}
zle -N railgun-literal-space

bindkey '^M' railgun-accept-line
bindkey ' ' railgun-space
bindkey '^X ' railgun-literal-space
bindkey '^[[27;5;13~' railgun-expand # Ctrl-Enter
# Rex が、zsh で入力を待っているときだけ、この形で送る（railgun.lua）
bindkey '^[[109;5u' railgun-expand       # Ctrl-m
bindkey '^[[32;2u' railgun-literal-space # Shift-Space
