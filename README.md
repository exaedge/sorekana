# Sorekana（それかな）

[English README](README.en.md)

Sorekana（それかな）は、ExaEdgeが開発するApple Silicon搭載Mac向けの日本語入力システム（IME）です。Mac上で動くAIモデルが文脈を使ってかな漢字変換し、対応モデルを切り替えられます。開発者向けOSSプレビューとして、ソースコード、CLI、ビルド手順を公開しています。

[Macで試す](#インストーラで始める) · [開発者向けのCLIとソースビルド](#開発者向け) · [ロードマップ](ROADMAP.md)

![Sorekana — Macで動くローカルAI日本語入力](docs/assets/sorekana-github-hero.jpg)

## Macで使う人向け

### インストーラで始める

Apple Silicon搭載Mac向けの公開試用版は v0.2.10 です。開発者向けOSSプレビューのこの `.pkg` は未署名・未公証で、Python、推論ランタイム、既定のかな漢字変換モデルを同梱します。拡張候補用の辞書は同梱していません。自己責任でお試しください。

macOS 27.3でパッケージを展開し、同梱モデルによる変換を確認しました。別のMacへの新規インストールは未検証です。入力ソースのビルドターゲットはmacOS 15.0で、macOS 15での実機検証は未実施です。 [動作環境](docs/models.md#requirements)

1. [v0.2.10の試用版とSHA-256](https://github.com/exaedge/sorekana/releases/tag/v0.2.10)のページで `Sorekana-0.2.10-macos-arm64.pkg` をダウンロードし、ダブルクリックしてインストールします。
2. 「システム設定」→「キーボード」→「テキスト入力」の「編集」→「＋」を開き、日本語の「それかな」または「Sorekana」を追加します。一覧に表示されなければ、再ログインして確認します。
3. 入力メニューで「それかな」を選びます。テキストエディットで `henkann` と入力してSpaceを押すと「変換」になります。Returnで確定します。

ダブルクリックして開けなかったら、「システム設定」→「プライバシーとセキュリティ」を開き、画面下部の「セキュリティ」に対象のファイル名が表示されていれば「このまま開く」を押し、確認画面で「開く」を選びます。 [Appleの案内](https://support.apple.com/ja-jp/102445)

### 主な機能と設定

<img src="docs/assets/candidate-panel-expanded.png" width="224" alt="2列に展開した変換候補一覧（合成候補での表示例）">

入力ソースで `nan'nohito` と入力し、Spaceで「なんのひと」を「何の人」に変換し、Returnで確定できる。

- Spaceで第1候補を表示し、もう一度押すと候補一覧が開く。通常は1列・最大9候補で、「さらに表示」から2列の一覧へ展開できる。数字キーでの候補選択やShift＋↑／↓での候補群の移動に対応する。
- 候補の順位付けと表示を改善し、2列表示でも選択中の候補を個別に強調する。設定から選択色と背景色をカスタマイズできる。
- 候補一覧の「文字種（→）」から、ひらがな、カタカナ、半角・全角の英字などを選べる。変換中にShift＋←／→を押すと変換範囲を調整できる。
- 入力メニューの「それかな 設定…」からモデル、数字の幅、句読点、候補一覧の配色などを変更できる。設定は変更時に自動保存される。 [モデル導入ガイド](docs/models.md)
- 候補学習を有効にすると、確定した候補が同じ文脈の変換で優先される。文節ごとの確定や、次の文字の入力による選択済み候補の自動確定も学習対象になる。学習データは端末内に保存され、「学習履歴…」から候補ごとに削除できる。
- 任意の拡張候補用辞書を追加した環境では、同音異義語の候補を拡充し、ローマ字の打ち間違いを補正した候補も提示する。辞書は公開試用版のインストーラには含まれない。 [ビルドと辞書の準備](#ビルドと合成入力での検証)
- 候補不足の報告案内を有効にすると、同じ入力欄・位置・文脈で同じ読みの変換を短時間に2回Escで取り消した後、3回目の変換で候補一覧に報告ボタンが出る。ボタンを押すと読みが端末内に下書きとして保存される。

Sorekana設定の「表示言語」または「Display language」で「日本語」か「English」を選ぶ。初期値は日本語で、設定画面や候補欄のラベルが切り替わる。どちらの表示言語でも日本語の入力・変換に同じモデルを使える。

## 開発者向け

### 起動

[対応環境と導入ガイド](docs/models.md)に従い、推論ランタイムと既定モデル `kanakanji-edge-33m` を用意する。リポジトリ直下で次の例を試せる。

```sh
printf '%s\n' 'へんかんのてすと' | python3 ime.py
printf '%s\n' 'いいてんきです' | python3 ime.py --context '今日は'
```

既定モデルでは「へんかんのてすと」が「変換のテスト」になる。`--list-models` で対応モデルを確認できる。別のモデルを使う場合は、用意したモデルのIDを `--model` で指定する。

### 導入構成

試用ZIPを使う場合の構成です。

[![Sorekanaの導入構成。アプリに同梱されたime.pyをPythonで実行し、llama.cppが利用者の選んだGGUFで端末内推論する。辞書は任意。](docs/assets/sorekana-installation-r5-ja.svg)](docs/assets/sorekana-installation-r5-ja.svg)

Apple Silicon搭載Mac（arm64）のmacOS 27.2で、Python 3.14.10と `llama.cpp` の `llama-completion`（b12974）を使い、CLIとmacOS入力ソースの変換を確認した。入力ソースのビルドターゲットはmacOS 15.0。macOS 15での動作は未検証。 [動作環境と取得先](docs/models.md#requirements)

- 試用ZIPには、macOSの入力ソースと設定画面を提供する `Sorekana.app` が入る。アプリに同梱する `ime.py` がかな漢字変換を受け持ち、同じコードをCLIからも使える。
- CLIやソースビルドのZIPでは、Python 3.14（推奨）、`llama.cpp` の `llama-completion` と同じ配布物のライブラリ、対応するGGUFモデルを別途用意する。Pythonが変換コードを実行し、ランタイムがモデルを読み込んでMac上で推論する。
- 既定モデルは `kanakanji-edge-33m`。対応モデルは同じアプリとランタイムで切り替えられる。拡張候補用の辞書は任意で、試用ZIPをビルドするときに追加できる。 [ビルドと辞書の準備](#ビルドと合成入力での検証)

[手動で入力ソースを追加する](#自分のmacで使う場合)

### 署名・公証済みパッケージの公開後にターミナルで導入する

署名・公証済みの配布用 `.pkg` が公開されたら、ダウンロードしたファイルのパスを指定してインストールできます。続いて[入力ソースを追加](#インストーラで始める)します。

```sh
/usr/sbin/installer -pkg "/path/to/Sorekana-macos-arm64.pkg" -target CurrentUserHomeDirectory
```

ソースから検証用インストーラを作るには `sh macos/package-installer.sh` を実行します。出力は配布用の署名・公証を施す前の試作版です。

### ビルドと合成入力での検証

リポジトリ直下で `sh macos/package.sh` を実行する。スクリプトが表示する場所に、アドホック署名済みの `Sorekana.app` と試用ZIPが生成される。拡張候補用の辞書を同梱するには、先に `python3 tools/build_ja_lexicon.py` を実行する。 [辞書の配布条件](THIRD_PARTY_NOTICES.md#拡張候補用の辞書データ)

ビルド後は `app` を実際のパスに置き換え、署名と変換動作を確認できる。

```sh
app="/path/to/Sorekana.app"
codesign --verify --strict "$app"
LOCAL_IME_ASSETS="$PWD/.local" "$app/Contents/MacOS/Sorekana" --self-test
```

### 自分のMacで使う場合

1. Pythonを用意する。Python 3.14をインストールした場合は、入力ソースで使う実行ファイルを指定する。 [Pythonの指定方法](docs/models.md#python-runtime)
2. [ランタイムとモデルの取得手順](docs/models.md#downloads-and-checksums)に従って、`~/Library/Application Support/Local-IME/runtime/` に `llama-completion` とその同梱ライブラリをまとめて配置し、`~/Library/Application Support/Local-IME/models/` に `kanakanji-edge-33m-Q8_0.gguf` を置く。CLI用のファイルも利用できる。リポジトリ直下の `.local/runtime/` と `.local/models/` にファイルがあり、Mac側の配置先が空なら、次のコマンドでコピーできる。

   ```sh
   assets="$HOME/Library/Application Support/Local-IME"
   mkdir -p "$assets"
   ditto "$PWD/.local/runtime" "$assets/runtime"
   ditto "$PWD/.local/models" "$assets/models"
   ```

3. 署名・公証済みの `Sorekana.app` を `~/Library/Input Methods/` にコピーする。[入力ソースを追加して変換を試す](#インストーラで始める)手順の2〜3を行う。 [Appleの入力ソース設定](https://support.apple.com/ja-jp/guide/mac-help/mchl84525d76/27/mac/27)

### 変換の評価

単体テストとmacOSの入力確定テストを実行できる。`kanakanji-edge-33m` の第1候補とCLIの応答時間は合成300件で計測する。

```sh
python3 -m unittest -q
python3 tests/run_implicit_commit.py
python3 tests/run_ja_conversion_cases.py --model kanakanji-edge-33m --output .local/ja-conversion-results.tsv
```

## Sorekana本体のライセンス

Copyright 2026 ExaEdge. 自作のソースコード、ビルドスクリプト、公開文書、合成テストにはApache License 2.0を適用する。公式のアプリアイコン、入力メニュー用アイコン、ExaEdgeロゴは適用対象外。 [LICENSE](LICENSE) · [適用範囲と第三者資材](THIRD_PARTY_NOTICES.md)

## 既定モデルと実行環境のライセンス

CLIやソースビルドのZIPでは、モデルと実行環境を別途取得する。取得先の固定版、SHA-256、モデルの選び方は導入ガイドを参照。 [モデル導入ガイド](docs/models.md) · [第三者資材とライセンス](THIRD_PARTY_NOTICES.md)

- `kanakanji-edge-33m` の重みとモデル作者が追加した制御トークン3個は Apache-2.0。重みを再配布する場合はライセンス本文を添付し、改変箇所と該当する上流の表示を保持する。 [固定版モデルカード](https://huggingface.co/yuuki14202028/kanakanji-edge-33m/resolve/da588df2db17e5ab69316986823806ec5f911450/README.md) · [固定版LICENSE](https://huggingface.co/yuuki14202028/kanakanji-edge-33m/resolve/da588df2db17e5ab69316986823806ec5f911450/LICENSE) · [Apache-2.0の配布条件（第4条）](https://www.apache.org/licenses/LICENSE-2.0.html)
- GGUFに内蔵される京都大学 `ku-nlp/gpt2-small-japanese-char` 由来の語彙とマージ規則は CC BY-SA 4.0。GGUFを再配布する場合は、重みの表示に加え、ku-nlpへの帰属、ライセンスへのリンク、改変した場合はその表示を含める。語彙やマージ規則の翻案を配布する場合は継承条項も適用される。 [モデルカード](https://huggingface.co/yuuki14202028/kanakanji-edge-33m?library=transformers#ライセンス) · [ku-nlp](https://huggingface.co/ku-nlp/gpt2-small-japanese-char) · [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/legalcode)
- 学習データは `Miwa-Keita/zenz-v2.5-dataset`。データセットの配布元は、Wikipedia由来部分を CC BY-SA 4.0、llm-jp-corpus-v3の該当部分を ODC-BY および Common Crawl の利用規約と表示している。 [データセットカード](https://huggingface.co/datasets/Miwa-Keita/zenz-v2.5-dataset#ライセンス)
- 動作確認に使った `llama.cpp` b12974（`72a780e6a`）の `LICENSE` は MIT で、取得した配布物の `LICENSE` と一致する。実行環境を同梱する場合はこの著作権表示・許諾文を含め、同梱対象の依存ライブラリと通知を配布物ごとに確認する。 [b12974のLICENSE](https://raw.githubusercontent.com/ggml-org/llama.cpp/b12974/LICENSE) · [b12974リリース](https://github.com/ggml-org/llama.cpp/releases/tag/b12974)
