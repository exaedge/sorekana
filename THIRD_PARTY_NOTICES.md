# Sorekanaの構成と第三者資材

## Sorekana本体のライセンス

Copyright 2026 ExaEdge. 自作のCLI・macOS実装、ビルドスクリプト、公開文書、合成テストは [Apache License 2.0](LICENSE) の適用対象とする。モデル、辞書、実行環境などの第三者資材には、それぞれの配布元が定めた条件が適用される。

このリポジトリに含まれるプレビュー用アイコンには Apache-2.0 を適用する。公式のアプリアイコンと入力メニュー用アイコンの原本は別管理とし、Apache-2.0 の適用対象外とする。掲載用バナー `docs/assets/sorekana-github-hero.jpg` に描かれた公式アイコンの意匠にも同じ除外を適用する。 設定画面のExaEdge公式ロゴ `macos/Resources/ExaEdgeLogo.svg` も適用対象外とする。

## Sorekanaの実装

| ファイル | 内容 |
| --- | --- |
| `ime.py` | コマンドライン、変換セッション、モデルごとの入出力、外部ランタイムの呼び出し、辞書候補の検索。 |
| `macos/*.swift` | 入力ソース、ローマ字と記号の処理、変換範囲・候補・設定のUI、端末内の候補学習と報告下書き。 |
| `macos/package.sh`、`macos/package-installer.sh`、`macos/Info.plist`、`macos/Resources/` | ビルド手順、アプリのメタデータ・翻訳、プレビュー用のアプリ・入力メニューアイコン。 |
| `tools/build_ja_lexicon.py` | Sorekana用の辞書生成スクリプト。データの出典と条件は次節を参照。 |
| `test_ime.py`、`tests/` | 単体テストと合成の変換評価データ。 |

## 拡張候補用の辞書データ

公開用pkgに同梱する拡張辞書は、Mozcの公開辞書を読みの正規化・重複除去・候補の索引化によって加工したSQLiteデータ。上流のBSD-3-Clause、IPAdic（NAIST・ICOT）および沖縄辞書の著作権・配布条件・免責を、`ja-lexicon/NOTICE.txt` に全文収録する。`words.sqlite3` と `NOTICE.txt` は一緒に配布する。 [辞書の固定版と条件](https://github.com/google/mozc/blob/2b9916deb8204f121a91e6ddad7bf88f0567d706/src/data/dictionary_oss/README.txt) · [上流LICENSE](https://github.com/google/mozc/blob/2b9916deb8204f121a91e6ddad7bf88f0567d706/LICENSE)

## タイプミス判定モデル

v0.4.0の公開試用版に収録する判定モデルは、SB Intuitionsの30M誤字検出モデルとトークナイザーを基にExaEdgeが知識蒸留した8.6Mモデル。教師・トークナイザーの著作権表示、MITライセンス全文、固定版と加工内容の通知を `Contents/Resources/typo-decision/` に同梱する。 [教師の固定版](https://huggingface.co/sbintuitions/ja-typo-detector-modernbert-ja-base-30m/tree/8d640720bddeb64c89dc1fa7780c3ea29fa523e8)

## 利用者が別途用意する資材

| 資材 | 利用方法と上流の条件 |
| --- | --- |
| `llama.cpp` | `llama-completion` を別プロセスで実行する。動作確認に使った b12974 の上流ライセンスは MIT。 [b12974のLICENSE](https://raw.githubusercontent.com/ggml-org/llama.cpp/b12974/LICENSE) · [動作確認済みの配布版](https://github.com/ggml-org/llama.cpp/releases/tag/b12974) |
| Python 3 | インストール済みのPythonと標準ライブラリを利用する。上流のライセンスはPSF License Agreementと同梱する構成要素ごとの条件。 [Pythonのライセンス](https://docs.python.org/3/license.html) |
| macOSのシステムライブラリ・フレームワーク | OSのInputMethodKit、AppKit、Carbon、Foundation、CryptoKit、Core ML、UniformTypeIdentifiers、Darwin、SQLite3を使う。SQLite本体は上流でパブリックドメイン。 [InputMethodKit](https://developer.apple.com/documentation/inputmethodkit) · [SQLiteの著作権方針](https://www.sqlite.org/copyright.html) |
| `kanakanji-encdec-35m` | 0.2.14以降のmacOS既定モデル。yuuki14202028のApache-2.0モデルと上流LLM-JPのApache-2.0トークナイザーをCore MLのEncoder・Decoderに変換し、INT8で重み圧縮する。アプリにLICENSEと変換内容を記したNOTICEを収録。 [固定版](https://huggingface.co/yuuki14202028/kanakanji-encdec-35m/tree/91a8f2751d3313e63143edbf1055d47b620fab87) |
| `kanakanji-edge-33m` | CLIの既定・macOSの従来モデル。重みとモデル作者が追加した制御トークンは Apache-2.0。GGUF内の語彙・マージ規則は京都大学 黒橋研究室の `ku-nlp/gpt2-small-japanese-char` 由来で CC BY-SA 4.0。 [固定版モデルカード](https://huggingface.co/yuuki14202028/kanakanji-edge-33m/blob/da588df2db17e5ab69316986823806ec5f911450/README.md) · [トークナイザの上流](https://huggingface.co/ku-nlp/gpt2-small-japanese-char) |

CLIでGGUFを使う場合、モデル・推論ランタイム・Pythonを別途用意する。jinenシリーズの一部も試せる。 [配置と確認手順](docs/models.md)

## モデル・ランタイムを配布物に入れる場合

v0.4.0のmacOSインストーラには、Core ML変換・判定モデルとそのライセンス、Sorekanaの通知をアプリの `Contents/Resources` に収録する。拡張辞書と上流の通知は `Contents/Resources/ja-lexicon/` に収録する。Python、llama.cpp、GGUFは同梱しない。
