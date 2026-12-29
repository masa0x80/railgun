# Railgun

Raycast のような macOS 用ランチャーです。Swift（AppKit / SwiftUI）だけで書かれており、外部ライブラリーは使っていません。

- macOS 15.4 以降
- ビルドには Swift 6.2 以降（Xcode）が必要

## 使い方

```sh
make app       # dist/Railgun.app を作る
make install   # 起動中なら終了し、/Applications の Railgun.app を置き換える
make run       # make install に続けて起動する（開発中はこれだけでよい）
make test
```

起動するとメニューバーに虫めがねの形をした R のアイコンが表示されます。`⌥Space` でランチャーを開きます。Raycast など同じキーを使うアプリがあれば、どちらかのキーを変えてください。

| キー | 動作 |
| --- | --- |
| `↑` `↓` / `⌃P` `⌃N` | 選択 |
| `⏎` / `⌘⏎` | 1 番目 / 2 番目の操作 |
| `Tab` | 続きの画面がある項目を開く（引数のあるスクリプトでは、次の入力欄に移る） |
| `⌘K` | 操作の一覧 |
| `Esc` | 戻る・閉じる |

ウインドウは、ドックのあるディスプレイに表示します。入力欄とボタン以外の場所をドラッグして動かせます。位置は次回以降も残り、「ウインドウの位置を元に戻す」で戻せます。

閉じても画面と入力内容は残ります。次に開くと前回の入力が選択された状態になり、そのまま打つと置き換わります。

## 機能

- **アプリの起動**: 日本語名と英語名のどちらでも検索できます。よく使うものほど上に出ます。
- **システム設定**: 「ディスプレイ」「Wi-Fi」「プライバシーとセキュリティ」などの画面を、名前で検索して直接開けます。macOS で優先する言語に入れている、どの言語の名前でも探せます。
- **電卓**: `1200*1.1`、`200+10%`、`2^10`、`sqrt(2)`、`10%3`（剰余）など。全角のままでも計算できます。
- **スクリプト**: シェルスクリプトなどを、引数を入力して実行できます（下記）。
- **スニペット**: ランチャーから貼り付けるか、キーワードを入力して自動展開します。日本語入力がオンの間は展開しません。
- **エイリアスとホットキー**: コマンド・アプリ・スクリプトを選んで `⌘E` を押すと設定できます。ホットキーは他のアプリを使っているときも効きます。
- **クリップボード履歴**: テキスト・画像・ファイルを記録します。画像と、ファイルの中身（画像・PDF・動画など）はプレビューできます。書式付きのテキストは、`⏎` でプレーンテキストとして、`⌘K` のメニュー（または `⌘R`）で書式ごと貼り付けます。検索、ピン留め、スニペットへの保存もできます。

### スクリプトの書き方

`~/.config/railgun/scripts` に置きます。「スクリプトのフォルダーを管理」（または `config.toml` の `scriptDirectories`）で、フォルダーをいくつでも追加できます。例は [examples/scripts](examples/scripts) にあります。

言語は問いません。先頭のほうのコメントに、`[railgun]` に続けて TOML で書きます。コメントの記号は `#` `//` `--` `;` `%` のどれかで、空行かスクリプトの本体が来るまでを読み取ります。

```sh
#!/bin/bash

# [railgun]
# title = "翻訳"
# icon = "🌐"
# arguments = [
#   { placeholder = "テキスト", percentEncoded = true },
#   { placeholder = "言語", optional = true, choices = [{ title = "英語", value = "en" }, { title = "日本語", value = "ja" }] },
# ]

open "https://translate.google.com/?text=$1&tl=${2:-ja}"
```

| 項目 | 内容 |
| --- | --- |
| `title` | 名前（必須） |
| `mode` | `silent`（既定。閉じて最後の行を知らせる）、`compact`（実行中も知らせる）、`fullOutput`（出力を画面に表示）、`inline`（一覧に最初の行を表示。`refreshTime` が必要） |
| `packageName` / `description` | 名前の横に出す分類や説明 |
| `icon` | 絵文字か、スクリプトから見た画像のパス |
| `arguments` | 引数（3 つまで） |
| `needsConfirmation` | `true` なら実行前に確認する |
| `refreshTime` | `inline` を更新する間隔（`"10s"` `"5m"` `"1h"` `"1d"`） |
| `currentDirectoryPath` | 実行するフォルダー（既定はスクリプトのある場所） |

引数には `placeholder` のほか、`optional`（省略できる）、`percentEncoded`（URL 用に変換する）、`choices`（選択肢。名前と値が同じなら `"en"` とだけ書ける）、`type = "password"`（入力を隠す）を指定できます。

引数のあるスクリプトを選ぶと、検索欄の右に入力欄が出ます。`Tab` で移動し、`⏎` で実行します。選択肢は `↑` `↓` で切り替えます。出力の色は取り除いて表示します。

### スニペットで使える記法

`{clipboard}` `{date}` `{time}` `{datetime}` `{day}` `{uuid}` `{cursor}`

日時には書式とずらす量を指定できます。例: `{date format="yyyy-MM-dd" offset="+1d"}`（単位は `m` `h` `d` `M` `y`）

画面から編集できるほか、`~/.config/railgun/snippets.toml` に直接書くこともできます。1 件を `名前 = 本文` と書き、キーワードで展開したいものだけ `{ keyword, text }` の形にします。

```toml
"完了の連絡" = "対応が完了しました。"
"署名" = { keyword = ";sig", text = """
よろしくお願いします。
{date}""" }
```

## 権限

| 権限 | 用途 |
| --- | --- |
| アクセシビリティ | 他のアプリへの貼り付けと、キーワードの自動展開。なければコピーだけを行います |
| 他のアプリからのペースト | クリップボードの記録。確認が出たら、システム設定で「常に許可」にしてください |

既定のアドホック署名では、ビルドし直すとアクセシビリティなどの権限を許可し直す必要があります。証明書があれば、名前を環境変数 `LOCAL_CODESIGN_IDENTITY` に設定しておくと、その証明書で署名するので避けられます。一度その証明書でインストールすれば、次からは環境変数のないシェルで実行しても同じ証明書を使います。1 回だけ変えるときは `make install CODESIGN_IDENTITY="Apple Development: ..."` とします。

## 設定

`~/.config/railgun/config.toml`（初回起動時に作成）。編集後は「設定とスクリプトを再読み込み」を実行します。

```toml
scriptDirectories = ["~/.config/railgun/scripts", "~/dotfiles/scripts"]
snippetExpansion = true

[hotkeys]
launcher = "option+space"  # "" にすると割り当てない

[shortcuts]
"command:clipboard" = { alias = "cb", hotkey = "cmd+shift+v" }
"app:/Applications/Safari.app" = { hotkey = "option+s" }

[clipboard]
enabled = true
maxItems = 500
maxDays = 30
excludedBundleIDs = ["com.1password.1password"]
```

Railgun の画面から設定を変えたときは、変わった値だけを書き換えるので、コメントや並びは残ります（`snippets.toml` も同じです）。日時の値には対応していません。

## データの扱い

- クリップボード履歴は `~/Library/Application Support/Railgun` に**暗号化せず**保存します（本人だけが読める権限）。パスワード管理ソフトが「記録しない」と印を付けた内容と、`excludedBundleIDs` のアプリからのコピーは記録しません。
- キーワード検出のための入力は、直近 100 文字をメモリに置くだけで保存しません。
- Railgun 自体は通信しません。

## 開発

- `Sources/RailgunCore`: 電卓・検索・スクリプト・スニペット・履歴などのロジック
- `Sources/Railgun`: 画面と OS との連携

`RAILGUN_HOME=/path/to/dir` を指定すると、設定とデータの保存先を切り替えて起動できます。`RAILGUN_SNAPSHOT_DIR=/path/to/dir make test` で各画面の PNG を書き出します。

## ライセンス

[MIT License](LICENSE)
