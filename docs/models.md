# モデルを自分で用意する / Model setup

[日本語README](../README.md) · [English README](../README.en.md) · [取得先とSHA-256 / Downloads and checksums](#downloads-and-checksums)

## Requirements

インストーラ版にはPython、推論ランタイム、既定のGGUFが付属する。CLIやソースビルドのZIPを使う場合や、別のモデルを使う場合は以下の手順で用意する。変換は端末内で実行する。 / The installer includes Python, the runtime, and the default GGUF. Follow this guide for the CLI, the ZIP built from source, or an additional model. Conversion runs on your Mac.

| 項目 / Component | 対応環境 / Requirement |
| --- | --- |
| Mac | Apple Silicon（arm64） |
| CLI・入力ソース / CLI and input source | Python 3.14推奨 / recommended、`llama-completion` from `llama.cpp` |
| 入力ソースのビルド / Build tools | Icon Composer形式に対応したXcode / Xcode with Icon Composer support |
| 入力ソースのビルド設定 / Input source deployment target | macOS 15.0 |
| 変換を実機で検証した最古のバージョン / Earliest macOS version tested for conversion | macOS 27.2 |

macOS 15での実機検証は未実施。 / Testing on macOS 15 is pending.

## Python runtime

公開試用版 v0.2.10 はmacOS 27.3で展開し、同梱のPython 3.14.11と既定モデルの変換を確認した。 / The v0.2.10 preview was extracted on macOS 27.3 and conversion was verified with the bundled Python 3.14.11 and default model.

macOS 27.2でPython 3.14.10を使いCLIの変換と入力ソースの自己テストを確認した。インストーラ版の入力ソースは既定で同梱Pythonを使う。ソースビルド版は明示設定がなければ `/usr/bin/python3` を使う。この検証機の `/usr/bin/python3` は3.9.6で、Python 3.9の上流サポートは2025年10月31日に終了した。 / CLI conversion and the input source self-test passed on macOS 27.2 with Python 3.14.10. The installer’s input source uses bundled Python by default. A build from source uses `/usr/bin/python3` unless configured otherwise. On the test Mac, `/usr/bin/python3` was version 3.9.6. Upstream support for Python 3.9 ended on October 31, 2025. [Pythonのサポート状況 / Python version status](https://devguide.python.org/versions/)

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

- CLIやソースビルドのZIPを使う場合は、`llama-completion` と同じ配布物のライブラリをまとめて `.local/runtime/` に置く。macOS arm64では `llama.cpp` b12974（`72a780e6a`）で変換を確認済み。別の版を使う場合は、対応GGUFの読み込みと下の変換例で動作を確認する。 / For the CLI or a ZIP built from source, put `llama-completion` and the libraries from the same distribution in `.local/runtime/`. Conversion was tested with `llama.cpp` b12974 (`72a780e6a`) on macOS arm64. If you use a different build, check that it loads your GGUF and runs the sample conversion below. [動作確認済みの配布版 / Tested release](https://github.com/ggml-org/llama.cpp/releases/tag/b12974)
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

1. `models/` では表のファイル名を使う。インストーラ版は同梱の `llama-completion` を使える。ソースビルドのZIPでは、`runtime/` に `llama-completion` とその同梱ライブラリを配置する。
2. 入力メニューでSorekanaを選び、「Sorekana 設定…」または「それかな 設定…」を開く。
3. モデルを選ぶと設定が自動保存される。テキスト欄で `henkan'notesuto` と入力してSpaceで変換する。設定は次の変換から反映される。

「表示言語」はSorekanaの画面表示を切り替える設定で、モデル選択とは独立している。 / Use Display language to change the interface labels. Model selection is a separate setting.

入力ソースを初めて追加する場合は、macOSの導入手順も参照する。 [macOSでの導入](../README.md#自分のmacで使う場合)
