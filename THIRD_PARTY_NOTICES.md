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

v0.3.0の公開試用版に収録する判定モデルは、SB Intuitionsの30M誤字検出モデルとトークナイザーを基にExaEdgeが知識蒸留した8.6Mモデル。教師・トークナイザーの著作権表示、MITライセンス全文、固定版と加工内容の通知を `Contents/Resources/typo-decision/` に同梱する。 [教師の固定版](https://huggingface.co/sbintuitions/ja-typo-detector-modernbert-ja-base-30m/tree/8d640720bddeb64c89dc1fa7780c3ea29fa523e8)

## 利用者が別途用意する資材

| 資材 | 利用方法と上流の条件 |
| --- | --- |
| `llama.cpp` | `llama-completion` を別プロセスで実行する。動作確認に使った b12974 の上流ライセンスは MIT。 [b12974のLICENSE](https://raw.githubusercontent.com/ggml-org/llama.cpp/b12974/LICENSE) · [動作確認済みの配布版](https://github.com/ggml-org/llama.cpp/releases/tag/b12974) |
| Python 3 | インストール済みのPythonと標準ライブラリを利用する。上流のライセンスはPSF License Agreementと同梱する構成要素ごとの条件。 [Pythonのライセンス](https://docs.python.org/3/license.html) |
| macOSのシステムライブラリ・フレームワーク | OSのInputMethodKit、AppKit、Carbon、Foundation、CryptoKit、Core ML、UniformTypeIdentifiers、Darwin、SQLite3を使う。SQLite本体は上流でパブリックドメイン。 [InputMethodKit](https://developer.apple.com/documentation/inputmethodkit) · [SQLiteの著作権方針](https://www.sqlite.org/copyright.html) |
| `kanakanji-encdec-35m` | 0.2.14以降のmacOS既定モデル。yuuki14202028のApache-2.0モデルと上流LLM-JPのApache-2.0トークナイザーをCore MLのEncoder・Decoderに変換し、INT8で重み圧縮する。アプリにLICENSEと変換内容を記したNOTICEを収録。 [固定版](https://huggingface.co/yuuki14202028/kanakanji-encdec-35m/tree/91a8f2751d3313e63143edbf1055d47b620fab87) |
| `kanakanji-edge-33m` | CLIの既定・macOSの従来モデル。重みとモデル作者が追加した制御トークンは Apache-2.0。GGUF内の語彙・マージ規則は京都大学 黒橋研究室の `ku-nlp/gpt2-small-japanese-char` 由来で CC BY-SA 4.0。 [固定版モデルカード](https://huggingface.co/yuuki14202028/kanakanji-edge-33m/blob/da588df2db17e5ab69316986823806ec5f911450/README.md) · [トークナイザの上流](https://huggingface.co/ku-nlp/gpt2-small-japanese-char) |

ソースや現行の試用ZIPからSorekanaを使う場合、モデル・推論ランタイム・Pythonを別途用意する。jinenシリーズの一部も試せる。 [配置と確認手順](docs/models.md)

## モデル・ランタイムを配布物に入れる場合

macOSのインストーラで同梱する版は `macos/package-installer.sh` に固定している。Sorekanaの通知、Core ML変換・判定モデル、従来GGUF経路のPython・推論ランタイム・モデルのライセンスはアプリの `Contents/Resources` に収録する。拡張辞書と上流の通知も `Contents/Resources/ja-lexicon/` に収録する。

- Astral の Python Build Standalone が提供する CPython 3.14.11（20261211）から、変換の実行に使うファイルを収録する。未使用のXML関連モジュールやテスト・デバッグ用ネイティブモジュールを省き、配布元の `python/licenses/` とPython標準ライブラリ等のライセンスファイルを保持する。 [固定版の配布元](https://github.com/astral-sh/python-build-standalone/releases/tag/20261211)
- インストーラに同梱する `kanakanji-edge-33m-Q8_0.gguf` は yuuki14202028 の固定版をバイト単位で保持する。語彙・マージ規則の上流は京都大学 黒橋研究室（ku-nlp）で、モデル作者が制御トークン3個を追加している。 [固定版モデルカード](https://huggingface.co/yuuki14202028/kanakanji-edge-33m/resolve/da588df2db17e5ab69316986823806ec5f911450/README.md) · [語彙・マージ規則の上流](https://huggingface.co/ku-nlp/gpt2-small-japanese-char) · [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/)

- `kanakanji-edge-33m` のGGUFには、重みの配布元とApache-2.0本文、同梱の語彙・マージ規則にはku-nlpへの帰属とCC BY-SA 4.0の表示を添付する。改変版を配布するときは変更を明示し、該当する上流の通知を保持する。語彙・マージ規則の翻案を配布する場合は継承条件も確認する。 [固定版LICENSE](https://huggingface.co/yuuki14202028/kanakanji-edge-33m/blob/da588df2db17e5ab69316986823806ec5f911450/LICENSE) · [Apache-2.0 第4条](https://www.apache.org/licenses/LICENSE-2.0#redistribution) · [CC BY-SA 4.0 第3条](https://creativecommons.org/licenses/by-sa/4.0/legalcode#s3)
- CC BY-SA 4.0の対象物を配布する際は、提供された著作権・帰属・免責・原典の表示と、既存の変更表示を保持する。変更した場合はその内容も明示する。翻案を公開する場合の継承条件と、配布先の規約・技術的保護手段が受領者の権利行使を制限しないかも確認する。 [CC BY-SA 4.0 第2・3条](https://creativecommons.org/licenses/by-sa/4.0/legalcode#s3)
- `llama-completion` と同梱ライブラリを再配布する場合は、配布する版のライセンス本文と著作権表示を保持する。配布するバイナリ・ライブラリに静的に組み込まれたコードや、ヘッダ由来のコードも通知の確認対象に含める。 [b12974のLICENSE](https://raw.githubusercontent.com/ggml-org/llama.cpp/b12974/LICENSE) · [b12974のビルド定義](https://raw.githubusercontent.com/ggml-org/llama.cpp/b12974/common/CMakeLists.txt)

インストーラには、`llama.cpp` b12974 が使用する次のライブラリのMITライセンス全文と著作権表示を `Contents/Resources/SorekanaRuntime/runtime/` に収録する。

- cpp-httplib 0.69.0（`cpp-httplib-LICENSE.txt`）。ヘッダの表示は Copyright (c) 2026 Yuji Hirose. All rights reserved. [同梱版のライセンス](https://github.com/ggml-org/llama.cpp/blob/72a780e6a6b5e64aee96379f67765760003d7948/vendor/cpp-httplib/LICENSE) · [ヘッダ](https://github.com/ggml-org/llama.cpp/blob/72a780e6a6b5e64aee96379f67765760003d7948/vendor/cpp-httplib/httplib.h)
- nlohmann/json 3.12.0（`nlohmann-json-LICENSE.txt`）。単一ヘッダ内の追加の著作権表示は 2016–2021 Evan Nemerson、2018 The Abseil Authors、2008–2009 Björn Hoehrmann、2009 Florian Loitsch。 [上流のライセンス](https://github.com/nlohmann/json/blob/55f93686c01528224f448c19128836e7df245f72/LICENSE.MIT) · [同梱版のヘッダ](https://github.com/ggml-org/llama.cpp/blob/72a780e6a6b5e64aee96379f67765760003d7948/vendor/nlohmann/json.hpp)
