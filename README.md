# Sorekana（それかな）

[English README](README.en.md)

Sorekana（それかな）は、ExaEdgeが開発するApple Silicon搭載Mac向けの日本語入力システム（IME）です。端末内AIが文脈を使ってかな漢字変換し、ローマ字入力の打ち間違いにも対応します。Core ML向けに最適化した変換モデルを既定とします。開発者向けOSSプレビューとしてソースコード、CLI、ビルド手順を公開しています。

[Macで試す](#インストーラで始める) · [開発者向けのCLIとソースビルド](#開発者向け) · [個人辞書とMCP](#個人辞書とmcp) · [ロードマップ](ROADMAP.md)

![Sorekana — Macで動くローカルAI日本語入力](docs/assets/sorekana-github-hero.jpg)

## Macで使う人向け

### インストーラで始める

Apple Silicon搭載Mac向けのv0.3.8は、未署名・未公証の開発者向けOSSプレビューです。自己責任でお試しください。

1. [v0.3.8の試用版とSHA-256](https://github.com/exaedge/sorekana/releases/tag/v0.3.8)のページで `Sorekana-0.3.8-macos-arm64.pkg` をダウンロードし、ダブルクリックしてインストールします。
2. 「システム設定」→「キーボード」→「テキスト入力」の「編集」→「＋」を開き、日本語の「それかな」または「Sorekana」を追加します。一覧に表示されなければ、再ログインして確認します。

ダブルクリックして開けなかったら、「システム設定」→「プライバシーとセキュリティ」を開き、画面下部の「セキュリティ」に対象のファイル名が表示されていれば「このまま開く」を押し、確認画面で「開く」を選びます。 [Appleの案内](https://support.apple.com/ja-jp/102445)

### 主な機能

<img src="docs/assets/candidate-panel-expanded.png" width="608" alt="提案候補の横にカタカナ・英字、変換、補完・補正を展開した例（合成入力）">

- Core ML向けに最適化した35Mパラメータのかな漢字変換モデルが、読みと文脈から端末内で変換します。
- Spaceで変換し、もう一度押すと「提案候補」が最大9件並びます。「さらに表示」を選ぶと、最初の一覧を残したまま「カタカナ・英字」「変換」「補完・補正」の3列が横に開きます。
- 拡張すると、候補のある最初の列の先頭が選ばれます。列の最後でSpaceを押すと、次の列の先頭に移ります。数字キーは選択中の列に対応します。Shift＋↑／↓で候補群を移動できます。
- 「文字種（→）」でひらがな、カタカナ、半角・全角の英字などを選べます。Shift＋←／→で変換範囲を調整できます。
- 同梱の拡張辞書で同音異義語やローマ字の打ち間違いの補正候補を生成します。通常変換と学習候補を優先し、端末内AIで順位付けした補正候補を候補一覧の後方に追加します。
- 改行をまたぐ文脈を条件に応じて利用します。候補学習を有効にすると、直前8文字の一致を優先し、該当がなければ同一行の直前3文字で候補が一意になる場合に学習結果を利用します。文節ごとの確定や、次の文字の入力による選択済み候補の自動確定も学習対象になります。学習データは端末内に保存され、「学習履歴…」から候補ごとに削除できます。
- 候補不足の報告案内を有効にすると、同じ入力欄・位置・文脈で同じ読みの変換を短時間に2回Escで取り消した後、3回目の変換で候補一覧に報告ボタンが表示されます。報告は端末内で下書きとして保存し、編集・JSONL書き出し・書き出し済み報告の一括削除ができます。

### 設定

<img src="docs/assets/sorekana-settings-ja.png" width="320" alt="Sorekana v0.3.0の日本語設定画面">

入力メニューの「それかな 設定…」から、モデル、数字の幅、句読点、候補一覧の選択色・背景色などを変更できます。設定は変更時に自動保存されます。 [モデル導入ガイド](docs/models.md)

「表示言語」または「Display language」で日本語と英語を選べます。初期値は日本語で、どちらの表示言語でも日本語の入力・変換に同じモデルを使えます。

## 開発者向け

### 変換アーキテクチャ

v0.3.0のmacOS入力ソースは、SwiftからCore MLを直接実行する構成へ移行しました。読みと直前の文脈を利用し、端末内で候補の生成・判定・順位付けを行います。既定のモデルで変換する際に、Pythonやllama.cppは不要です。

[![Sorekana 0.3.0の変換構成図です。Swiftの変換制御から、既定のCore MLかな漢字変換モデル、タイプミス判定モデル、辞書・学習履歴、選択可能な従来モデルにつながります。](docs/assets/sorekana-coreml-ja.svg)](docs/assets/sorekana-coreml-ja.svg)

- かな漢字変換は、yuuki14202028の `kanakanji-encdec-35m` をExaEdgeがCore ML向けに最適化したモデル（35M、INT8重み・FP16演算、CPU）を既定とします。Encoderが読みを処理し、Decoderが文脈に応じた変換を生成します。第1候補を先行表示し、続いて幅10のbeam探索で候補を追加します。
- Swiftの補正ロジックがタイプミスの代替読みと候補を生成します。判定資材がある場合、8.6Mの蒸留判定モデル（Core ML FP32、CPU）が元の変換と補正候補を比較し、補正候補内の順位付けに利用します。
- 同梱の拡張辞書から同音異義語などを追加し、候補学習が有効なら確定候補・読み・文脈の照合値（HMAC）などを端末内のSQLiteに記録して順位付けに反映します。
- 従来のGGUFモデルも設定で選択できます。Pythonと `llama.cpp` を用いる既存経路はCLIでも利用できます。 [モデルと動作環境](docs/models.md)

[手動で入力ソースを追加する](#自分のmacで使う場合)

### ターミナルやエージェントからインストールする

署名・公証済みの配布用 `.pkg` が公開されたら、ダウンロードしたファイルのパスを指定してインストールできます。続いて[入力ソースを追加](#インストーラで始める)します。

```sh
/usr/sbin/installer -pkg "/path/to/Sorekana-macos-arm64.pkg" -target CurrentUserHomeDirectory
```

ソースから検証用インストーラを作るには、[モデルの準備](docs/models.md#core-ml)と `python3 tools/build_ja_lexicon.py` による辞書生成を行い、`sh macos/package-installer.sh` を実行します。出力は配布用の署名・公証を施す前の試作版です。

### ビルドと合成入力での検証

[Core ML変換モデルの準備](docs/models.md#core-ml)を行い、リポジトリ直下で `sh macos/package.sh` を実行します。スクリプトが表示する場所に、アドホック署名済みの `Sorekana.app` と試用ZIPが生成されます。拡張候補用の辞書を同梱するには、先に `python3 tools/build_ja_lexicon.py` を実行します。 [辞書の配布条件](THIRD_PARTY_NOTICES.md#拡張候補用の辞書データ)

ビルド後は `app` を実際のパスに置き換え、署名と変換動作を確認できます。

```sh
app="/path/to/Sorekana.app"
codesign --verify --strict "$app"
LOCAL_IME_ASSETS="$PWD/.local" "$app/Contents/MacOS/Sorekana" --self-test
```

### 自分のMacで使う場合

署名・公証済みの `Sorekana.app` を `~/Library/Input Methods/` にコピーします。[入力ソースの追加](#インストーラで始める)手順2に従って「それかな」を追加します。 [Appleの入力ソース設定](https://support.apple.com/ja-jp/guide/mac-help/mchl84525d76/27/mac/27)

### 個人辞書とMCP

個人辞書はJSONファイルから取り込めます。MCPで端末内のエージェントと連携する場合も、初回は登録内容を確認して承認します。

設定の「個人辞書…」から、エージェントが作成した個人辞書をJSONで取り込めます。初回と辞書の全件削除は確認が必要です。以降の自動更新は出所ごとに許可できます。登録した候補、除外、版の復旧は同じ画面から管理できます。

MCPを使う場合は「MCP設定をコピー」で得たローカルstdioの起動構成を、利用中のMCPホストに登録します。エージェントは `get_dictionary_spec` で抽出指示・辞書の仕様を取得し、`validate_dictionary`、`get_import_status`、`preview_import`、`import_dictionary` で検証・取り込みを管理します。

`evaluate_standard_conversion` で標準変換の候補順位を確認でき、専門用語や変換しにくい表記を優先して抽出できます。`validate_dictionary`、`preview_import` で大文字・小文字の表記揺れも確認できます。標準変換の評価は選択中のモデルと通常の辞書候補を使用します。学習履歴・個人辞書・タイプミス補正・文字種の候補行は評価対象外です。最大20項目ずつ、短い読みと目的の表記、任意の直前文脈をローカルで評価します。

[JSON Schema](macos/Resources/AgentDictionarySchema.json) · [合成サンプル](macos/Resources/AgentDictionaryExample.json)

ファイルをCLIで検証・提出する例です。初回は設定の個人辞書画面で承認します。

```sh
sorekana="$HOME/Library/Input Methods/Sorekana.app/Contents/MacOS/Sorekana"
"$sorekana" dictionary validate ./dictionary.json
"$sorekana" dictionary import --dry-run ./dictionary.json
"$sorekana" dictionary import ./dictionary.json
```

### 従来GGUFモデルとCLI

従来のGGUFモデルをアプリやCLIで使う場合は、次の手順で追加します。

1. Pythonを用意します。Python 3.14をインストールした場合は、入力ソースで使う実行ファイルを指定します。 [Pythonの指定方法](docs/models.md#python-runtime)
2. [ランタイムとモデルの取得手順](docs/models.md#downloads-and-checksums)に従って、`~/Library/Application Support/Local-IME/runtime/` に `llama-completion` とその同梱ライブラリをまとめて配置し、`~/Library/Application Support/Local-IME/models/` に `kanakanji-edge-33m-Q8_0.gguf` を置きます。CLI用のファイルも利用できます。リポジトリ直下の `.local/runtime/` と `.local/models/` にファイルがあり、Mac側の配置先が空なら、次のコマンドでコピーできます。

   ```sh
   assets="$HOME/Library/Application Support/Local-IME"
   mkdir -p "$assets"
   ditto "$PWD/.local/runtime" "$assets/runtime"
   ditto "$PWD/.local/models" "$assets/models"
   ```

[対応環境と導入ガイド](docs/models.md)に従い、推論ランタイムとCLIの既定モデル `kanakanji-edge-33m` を用意します。リポジトリ直下で次の例を試せます。

```sh
printf '%s\n' 'へんかんのてすと' | python3 ime.py
printf '%s\n' 'いいてんきです' | python3 ime.py --context '今日は'
```

既定モデルでは「へんかんのてすと」が「変換のテスト」になります。`--list-models` で対応モデルを確認できます。別のモデルを使う場合は、用意したモデルのIDを `--model` で指定します。

<details>
<summary>従来のGGUF・CLI構成図</summary>

[![Sorekanaの従来構成です。Pythonがime.pyを実行し、llama.cppが選択したGGUFを使って端末内で推論します。](docs/assets/sorekana-installation-r5-ja.svg)](docs/assets/sorekana-installation-r5-ja.svg)

</details>

### 変換の評価

単体テストとmacOSの入力確定テストを実行できます。`kanakanji-edge-33m` の第1候補とCLIの応答時間は合成300件で計測します。

```sh
python3 -m unittest -q
python3 tests/run_implicit_commit.py
python3 tests/run_ja_conversion_cases.py --model kanakanji-edge-33m --output .local/ja-conversion-results.tsv
```

## v0.3.8について

提案候補を見ながら、表記や変換の種類ごとに別の候補を探せるようになりました。

公開試用版にはCore MLの変換・判定モデル、拡張辞書、従来GGUFモデルと実行環境を同梱します。既存の設定で従来モデルを指定している場合は設定画面から35Mモデルに切り替えられます。

動作確認はApple Silicon搭載MacのmacOS 27.3で実施しました。ビルドターゲットはmacOS 15.0です。macOS 15での実機検証と、別のMacへの新規インストールは未実施です。配布物の詳細は[v0.3.8のRelease](https://github.com/exaedge/sorekana/releases/tag/v0.3.8)をご覧ください。 [動作環境](docs/models.md#requirements)

## Sorekana本体のライセンス

Copyright 2026 ExaEdge. 自作のソースコード、ビルドスクリプト、公開文書、合成テストにはApache License 2.0を適用します。公式のアプリアイコン、入力メニュー用アイコン、ExaEdgeロゴは適用対象外です。 [LICENSE](LICENSE) · [適用範囲と第三者資材](THIRD_PARTY_NOTICES.md)

## モデルと実行環境のライセンス

- macOS版の既定 `kanakanji-encdec-35m` は Apache-2.0 です。Core MLへの変換・INT8重み圧縮の通知を開発版アプリに同梱します。 [固定版](https://huggingface.co/yuuki14202028/kanakanji-encdec-35m/tree/91a8f2751d3313e63143edbf1055d47b620fab87)

8.6Mの判定モデルの教師モデルと開発版アプリに同梱する通知については[第三者資材とライセンス](THIRD_PARTY_NOTICES.md)をご覧ください。

CLIやGGUFモデルを使う場合は、モデルと実行環境を別途取得します。取得先の固定版、SHA-256、モデルの選び方は導入ガイドをご覧ください。 [モデル導入ガイド](docs/models.md) · [第三者資材とライセンス](THIRD_PARTY_NOTICES.md)

- `kanakanji-edge-33m` の重みとモデル作者が追加した制御トークン3個は Apache-2.0 です。重みを再配布する場合はライセンス本文を添付し、改変箇所と該当する上流の表示を保持します。 [固定版モデルカード](https://huggingface.co/yuuki14202028/kanakanji-edge-33m/resolve/da588df2db17e5ab69316986823806ec5f911450/README.md) · [固定版LICENSE](https://huggingface.co/yuuki14202028/kanakanji-edge-33m/resolve/da588df2db17e5ab69316986823806ec5f911450/LICENSE) · [Apache-2.0の配布条件（第4条）](https://www.apache.org/licenses/LICENSE-2.0.html)
- GGUFに内蔵される京都大学 `ku-nlp/gpt2-small-japanese-char` 由来の語彙とマージ規則は CC BY-SA 4.0 です。GGUFを再配布する場合は、重みの表示に加え、ku-nlpへの帰属、ライセンスへのリンク、改変した場合はその表示を含めます。語彙やマージ規則の翻案を配布する場合は継承条項も適用されます。 [モデルカード](https://huggingface.co/yuuki14202028/kanakanji-edge-33m?library=transformers#ライセンス) · [ku-nlp](https://huggingface.co/ku-nlp/gpt2-small-japanese-char) · [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/legalcode)
- 学習データは `Miwa-Keita/zenz-v2.5-dataset`です。データセットの配布元は、Wikipedia由来部分を CC BY-SA 4.0、llm-jp-corpus-v3の該当部分を ODC-BY および Common Crawl の利用規約と表示しています。 [データセットカード](https://huggingface.co/datasets/Miwa-Keita/zenz-v2.5-dataset#ライセンス)
- 動作確認に使った `llama.cpp` b12974（`72a780e6a`）の `LICENSE` は MIT で、取得した配布物の `LICENSE` と一致します。実行環境を同梱する場合はこの著作権表示・許諾文を含め、同梱対象の依存ライブラリと通知を配布物ごとに確認します。 [b12974のLICENSE](https://raw.githubusercontent.com/ggml-org/llama.cpp/b12974/LICENSE) · [b12974リリース](https://github.com/ggml-org/llama.cpp/releases/tag/b12974)
