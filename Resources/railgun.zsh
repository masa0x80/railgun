# Railgun のスニペットを、キーワードに続けて Enter や Space を押すだけで展開する
#   Enter:               行に残っているものも展開して実行（引数待ちのものは展開だけ）
#   Space:               展開だけ（続けて引数を入力できるよう、空白も入れる）
#   Ctrl-Enter / Ctrl-m: 展開だけ（キーワードでなければ、そのまま実行）
#   Ctrl-j:              展開せずに実行
#   Shift-Space:         展開せずに空白を入力（Rex 以外では Ctrl-x Space）
# NOTE: Ctrl-Enter と Ctrl-m は、先に Railgun 本体が展開することもある（結果は同じ）
# .zshrc の最後のほうで読み込む
zmodload zsh/mapfile
autoload -Uz add-zsh-hook

# 一覧は「キーワード・種類・カーソルの左側・右側」の繰り返しで、NUL で区切られている
# 種類は、すぐ実行するなら 1、値の入力が必要なら ?、それ以外は空
typeset -g RAILGUN_KEYWORDS="${RAILGUN_KEYWORDS:-$HOME/Library/Application Support/Railgun/shell-keywords}"
# 値の入力フォームを開くためのコマンド。このファイルと同じアプリに入っている
typeset -g RAILGUN_COMMAND="${RAILGUN_COMMAND:-${${(%):-%x}:A:h:h}/MacOS/Railgun}"

# 入力中の行で、もう展開しない単語（展開した結果に含まれるものと、展開せずに空白を入力したもの）
typeset -ga _railgun_done
_railgun_reset() { _railgun_done=() }
add-zsh-hook precmd _railgun_reset

# 前の単語が $1 のとき、次の単語がコマンドになるか
_railgun_is_command_position() {
  [[ -z $1 || $1 == ('|'|'||'|'|&'|'&'|'&&'|';'|'('|'{'|'!'|'$('|then|do|else) ]]
}

# カーソルの直前の単語を展開したら 0 を返す。すぐ実行してよいかを REPLY に入れる
# カーソルの右に文字があるときは、$1 が split（そこで単語を区切ってよい）の場合だけ展開する
_railgun_expand() {
  emulate -L zsh
  setopt extended_glob
  REPLY=
  [[ $CONTEXT == start && ( -z $RBUFFER || $1 == split ) && $LBUFFER == *[^[:space:]] ]] || return 1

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
  if _railgun_is_command_position "$previous"; then
    # コマンドの位置。パイプやリダイレクトから始まるものは、前にコマンドがなければ使えない
    [[ $left == ([|\<\>\&]|[0-9]##[\<\>])* ]] && return 1
  else
    # 引数の位置では、パイプ・リダイレクト・コマンド置換だけを展開する
    [[ $left == ([|\<\>\&]|[0-9]##[\<\>]|'$(')* ]] || return 1
  fi

  _railgun_done+=(${(Z:c:)left} ${(Z:c:)fields[i+3]})

  # 空白を足さずに終わるものは、右にある文字とつながらないよう、ここで区切る
  if [[ $RBUFFER == [^[:space:]]* && $fields[i+1] != 1 && ( $fields[i+1] == '?' || -n $fields[i+3] || $left != *[[:space:]] ) ]]; then
    RBUFFER=" $RBUFFER"
  elif [[ -z $fields[i+1] && -z $fields[i+3] && $left == *[[:space:]] ]]; then
    RBUFFER=${RBUFFER##[[:space:]]##}
  fi

  if [[ $fields[i+1] == '?' ]]; then
    # フォームで確定すると、Railgun がキーワードを消して貼り付ける。開けなければ、入力する位置にカーソルを置く
    [[ -x $RAILGUN_COMMAND ]] && "$RAILGUN_COMMAND" --request-input "$word" &>/dev/null && return 0
  else
    REPLY=$fields[i+1]
  fi
  LBUFFER="${LBUFFER[1,-$#word-1]}$left"
  RBUFFER=$fields[i+3]$RBUFFER
  return 0
}

# カーソルの位置によらず、コマンドの位置に残っているキーワードをすべて展開する。1 つでも展開したら 0 を返す
# 続きの入力が必要なものがあれば、そこにカーソルを置いて止める
_railgun_expand_line() {
  emulate -L zsh
  setopt extended_glob
  local -i expanded=0
  _railgun_expand && expanded=1
  ((expanded)) && [[ -z $REPLY ]] && return 0

  local -a fields=("${(@0)mapfile[$RAILGUN_KEYWORDS]}") keywords
  local keyword kind left right
  for keyword kind left right in "${(@)fields}"; do keywords+=("$keyword"); done

  local line word previous rest before after
  local -i found=1
  while ((found)); do
    found=0 previous= line=$LBUFFER$RBUFFER
    rest=$line
    for word in ${(Z:c:)line}; do
      rest=${rest##[[:space:]]#}
      # 複数行など、元の文字列と対応が取れないものは調べない
      [[ $rest == "$word"* ]] || break
      rest=${rest[$#word+1,-1]}
      if ((${keywords[(Ie)$word]} && ! ${_railgun_done[(Ie)$word]})) && [[ $rest != [[:space:]]#'('* ]] && _railgun_is_command_position "$previous"; then
        # 履歴から呼び出した行では、実在するコマンドは前回のとおりに実行する
        if ! whence -- "$word" >/dev/null || [[ -z ${history[(re)$line]} ]]; then
          before=$LBUFFER after=$RBUFFER
          LBUFFER=${line[1,$#line-$#rest]} RBUFFER=$rest
          if _railgun_expand split; then
            expanded=1
            [[ -z $REPLY ]] && return 0
            found=1 line=$LBUFFER$RBUFFER
            # カーソルを元の文字の位置に戻す
            if (($#after <= $#rest)); then
              LBUFFER=${line[1,$#line-$#after]} RBUFFER=$after
            elif (($#before <= $#line)); then
              LBUFFER=${line[1,$#before]} RBUFFER=${line[$#before+1,-1]}
            fi
            break
          fi
          LBUFFER=$before RBUFFER=$after
        fi
      fi
      previous=$word
    done
  done
  ((expanded)) || return 1
  REPLY=1
}

railgun-accept-line() {
  local REPLY
  if _railgun_expand_line && [[ -z $REPLY ]]; then
    zle redisplay
  else
    zle accept-line
  fi
}
zle -N railgun-accept-line

railgun-expand() {
  local REPLY
  if _railgun_expand_line; then
    zle redisplay
  else
    zle accept-line
  fi
}
zle -N railgun-expand

railgun-space() {
  local REPLY
  # 引数待ちのものは、カーソルの位置が決まっているので空白を足さない
  if _railgun_expand split && [[ -z $REPLY ]]; then
    zle redisplay
  else
    zle self-insert
  fi
}
zle -N railgun-space

# NOTE: self-insert は、複数の文字で送られてくるキーでは空白を入力できない
railgun-literal-space() {
  local -a words=(${(Z:c:)LBUFFER})
  _railgun_done+=($words[-1])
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
