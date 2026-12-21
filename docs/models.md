# モデルを自分で用意する / Model setup

[日本語README](../README.md) · [English README](../README.en.md) · [取得先とSHA-256 / Downloads and checksums](#downloads-and-checksums)

## Core ML

v0.3.1のmacOS既定は `kanakanji-encdec-35m` のCore ML INT8。変換時のPythonとllama.cppは不要。 / The macOS v0.3.1 defaults to `kanakanji-encdec-35m` with Core ML INT8. No Python or llama.cpp is required at inference time for this model.

ソースからビルドする場合は、[固定版](https://huggingface.co/yuuki14202028/kanakanji-encdec-35m/tree/91a8f2751d3313e63143edbf1055d47b620fab87) のファイルを `.local/models/kanakanji-encdec-35m-91a8f275/` に取得し、開発用Python 3.13の隔離環境で `torch==2.16.0`、`coremltools==9.0`、`safetensors==0.8.0` を用意する。下記で固定版のSHA-256を照合し、Encoder・Decoder、語彙、ライセンスを生成する。 / For a source build, obtain the pinned model files in the indicated local directory and install those dependencies in an isolated Python 3.13 environment. The following validates SHA-256 digests and creates the encoder, decoder, tokenizer and license notices.

```sh
python tools/build_encdec_coreml.py
sh macos/package.sh
```

以下はCLIおよび従来のGGUFモデル用。 / The remaining instructions apply to the CLI and optional GGUF models.

## Requirements

インストーラ版にはPython、推論ランタイム、従来のGGUFが付属する。CLIや別のGGUFモデルを使う場合は以下の手順で用意する。変換は端末内で実行する。 / The installer includes Python, the runtime, and the legacy GGUF. Follow this guide for the CLI or an additional GGUF model. Conversion runs on your Mac.

| 項目 / Component | 対応環境 / Requirement |
| --- | --- |
| Mac | Apple Silicon（arm64） |
| CLI・GGUFモデル / CLI and GGUF models | Python 3.14推奨 / recommended、`llama-completion` from `llama.cpp` |
| 入力ソースのビルド / Build tools | Icon Composer形式に対応したXcode / Xcode with Icon Composer support |
| 入力ソースのビルド設定 / Input source deployment target | macOS 15.0 |
| 変換を実機で検証した最古のバージョン / Earliest macOS version tested for conversion | macOS 27.2 |

Core ML変換をmacOS 27.3で確認した。macOS 15での実機検証は未実施。 / Core ML conversion was tested on macOS 27.3. Testing on macOS 15 is pending.

## Python runtime

macOS 27.2でPython 3.14.10を使いCLIの変換と入力ソースの自己テストを確認した。入力ソースの既定は `/usr/bin/python3`。この検証機では3.9.6で、Python 3.9の上流サポートは2025年10月31日に終了した。 / CLI conversion and the input source self-test passed on macOS 27.2 with Python 3.14.10. The input source defaults to `/usr/bin/python3`, which was 3.9.6 on the test Mac. Upstream support for Python 3.9 ended on October 31, 2025. [Pythonのサポート状況 / Python version status](https://devguide.python.org/versions/)

入力ソースで別途入れたPython 3.14を使うには、`python3.14` がターミナルで実行できる状態で、次を実行する。 / To use Python 3.14 in the input source, run the following once `python3.14` is available in your terminal.

```sh
settings="$HOME/Library/Application Support/Local-IME/settings.plist"
mkdir -p "$(dirname "$settings")"
if [ ! -f "$settings" ]; then
  /usr/bin/plutil -create xml1 "$settings"
fi
python_path="$(python3.14 -c 'import sys; print(sys.executable)')" &&
  /usr/bin/plutil -replace PythonExecutable -string "$python_path" "$settings"
```

## Downloads and checksums

- `llama-completion` と同じ配布物のライブラリをまとめて `.local/runtime/` に置く。macOS arm64では `llama.cpp` b12974（`72a780e6a`）で変換を確認済み。別の版を使う場合は、対応GGUFの読み込みと下の変換例で動作を確認する。 / Put `llama-completion` and the libraries from the same distribution in `.local/runtime/`. Conversion was tested with `llama.cpp` b12974 (`72a780e6a`) on macOS arm64. If you use a different build, check that it loads your GGUF and runs the sample conversion below. [動作確認済みの配布版 / Tested release](https://github.com/ggml-org/llama.cpp/releases/tag/b12974)
- 表から対応GGUFを1つ取得し、ファイル名を保ったまま `.local/models/` に置く。 / Download one of the GGUF files below and keep its original name in `.local/models/`.
- 下のSHA-256は記載の配布ファイルに対応する。`shasum -a 256 <file>` で照合する。 / The checksums below apply to the listed files. Verify them with `shasum -a 256 <file>`.

| モデルID / Model ID | GGUF | 重みのライセンス / Weight license |
| --- | --- | --- |
| `kanakanji-edge-33m`（既定 / default） | [kanakanji-edge-33m-Q8_0.gguf（約36 MB）](https://huggingface.co/yuuki14202028/kanakanji-edge-33m/blob/da588df2db17e5ab69316986823806ec5f911450/kanakanji-edge-33m-Q8_0.gguf) | Apache-2.0。内蔵語彙・マージ規則の条件は[第三者通知 / third-party notices](../THIRD_PARTY_NOTICES.md#利用者が別途用意する資材)を参照。 |
| `jinen-v2-small` | [jinen-v2-small-Q5_K_M.gguf（約81 MB）](https://huggingface.co/togatogah/jinen-v2-small.gguf/blob/3461d0573ab447985badde3174165b967d06076c/jinen-v2-small-Q5_K_M.gguf) | CC BY-SA 4.0。 [モデルカード / Model card](https://huggingface.co/togatogah/jinen-v2-small.gguf/blob/3461d0573ab447985badde3174165b967d06076c/README.md) |
| `jinen-v2-xsmall` | [jinen-v2-xsmall-Q5_K_M.gguf（約28 MB）](https://huggingface.co/togatogah/jinen-v2-xsmall.gguf/blob/3910fd01bf4ba86eca89617f18db9b0c1c5b2283/jinen-v2-xsmall-Q5_K_M.gguf) | CC BY-SA 4.0。 [モデルカード / Model card](https://huggingface.co/togatogah/jinen-v2-xsmall.gguf/blob/3910fd01bf4ba86eca89617f18db9b0c1c5b2283/README.md) |

```text
b266784179d9528b05762fa2b1721fddd9d928eddca3c4a8e6b10b6ead57dbdc  llama-b12974-bin-macos-arm64.tar.gz
924b1a0e2b95a17208366048071b9fd259364f24fbc6090f0e4fd680f8bdb146  kanakanji-edge-33m-Q8_0.gguf
80482707513d6b67dafc31774371cf95d765542abf8d74eebf5f32f92d788bd3  jinen-v2-small-Q5_K_M.gguf
24ff3af5db712fbbb4aa9254ee28ec4d731207134471ab68b06c1828726284c2  jinen-v2-xsmall-Q5_K_M.gguf
```

## タイプミス判定（0.2.13以降） / Typo decisions (0.2.13 and later)

v0.3.1の試用インストーラには8.6MのCore ML判定モデルと補正候補の生成に必要な拡張辞書を同梱する。ソースビルドでは `python3 tools/build_ja_lexicon.py` で辞書を生成する。重みと辞書データはGit管理外に置く。以下のローカル資材が揃っている場合、`macos/package.sh` がアプリに収録する。 / The v0.3.1 preview installer includes the 8.6M Core ML decision model and the extended dictionary required for candidate generation. For source builds, generate the dictionary with `python3 tools/build_ja_lexicon.py`. Model weights and dictionary data are kept outside Git. The build script embeds these local assets when available.

- `.local/models/typo-decision-student-20261220/` — `student.mlpackage`, `tokenizer.bin`, `LICENSE`, `NOTICE.txt`
- `.local/dictionaries/ja-lexicon/` — `words.sqlite3`, `NOTICE.txt`

公開試用版の判定モデルはコンパイル済みで、モデル重みはソースリポジトリに含まれない。公開pkgを `pkgutil --expand-full` で展開し、ソースからビルドしたアプリの `Contents/Resources/` に配布物の `typo-decision/` ディレクトリをコピーして、アドホック署名をやり直せば、同じ判定資材を利用できる。 / The preview contains a compiled decision model. Model weights are outside the source repository. To reuse the same decision assets in a source build, expand the release package with `pkgutil --expand-full`, copy its entire `typo-decision/` directory into the built app’s `Contents/Resources/`, then reapply the ad hoc code signature.

v0.3.1では通常変換と学習候補の後にタイプミス補正候補を追加し、判定モデルは補正候補内の順位付けに利用する。拡張辞書を用いると、判定モデルがない場合も補正候補の生成を利用できる。辞書のライセンス全文と加工内容は同梱の `ja-lexicon/NOTICE.txt` を参照。`SOREKANA_INCLUDE_DECISION=0` を指定したビルドでは判定モデルを同梱しない。 / Version 0.3.1 appends typo correction candidates after standard and learned candidates. The decision model ranks the correction suggestions. The dictionary supports correction candidate generation even without the decision model. See the bundled `ja-lexicon/NOTICE.txt` for its full license terms and modifications. Set `SOREKANA_INCLUDE_DECISION=0` to omit the model from a source build.

## CLIで試す

リポジトリのルートで実行する。例では `jinen-v2-xsmall` をダウンロードフォルダに保存したものとする。まずSHA-256を確認し、READMEの値と一致したら試す。

```sh
weights="$HOME/Downloads/jinen-v2-xsmall-Q5_K_M.gguf"
shasum -a 256 "$weights"
printf '%s\n' 'へんかんのてすと' |
  python3 ime.py --model jinen-v2-xsmall --weights "$weights"
```

この例は `.local/runtime/` または `PATH` に `llama-completion` がある構成で動作する。別の場所を使うときは `--runner` に実行ファイルのパスを指定し、ランタイムの同梱ライブラリも一緒に置く。`--model` はモデルに合うプロンプトと出力処理を選び、`--weights` は読み込むファイルを指定する。別のモデル系統を追加するには、その形式に対応するモデル設定とランタイムが必要になる。 [ランタイムの配置](#downloads-and-checksums)

## macOSの入力ソースで使う

Sorekanaが登録済みのMacで、同じGGUFを `~/Library/Application Support/Local-IME/models/` に置く。上の `weights` を設定したターミナルで実行する。`cp -n` は同名のモデルファイルがあるときに上書きを避ける。

```sh
assets="$HOME/Library/Application Support/Local-IME"
mkdir -p "$assets/models"
cp -n "$weights" "$assets/models/"
```

1. `runtime/` に `llama-completion` とその同梱ライブラリがあることを確認する。`models/` では表のファイル名を使う。
2. 入力メニューでSorekanaを選び、「Sorekana 設定…」または「それかな 設定…」を開く。
3. モデルを選んで保存し、テキスト欄で `henkan'notesuto` と入力してSpaceで変換する。設定は次の変換から反映される。

「表示言語」はSorekanaの画面表示を切り替える設定で、モデル選択とは独立している。 / Use Display language to change the interface labels. Model selection is a separate setting.

入力ソースを初めて追加する場合は、macOSの導入手順も参照する。 [macOSでの導入](../README.md#自分のmacで使う場合)
