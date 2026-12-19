# Sorekana（それかな）

[日本語 README](README.md)

Sorekana is a Japanese input method (IME) for Apple Silicon Macs, developed by ExaEdge. Its on-device AI uses context to convert kana to kanji, and you can switch between supported models. The open-source developer preview includes source code, a command-line tool, and build instructions.

[Try it on your Mac](#install-from-a-package) · [CLI and source builds](#for-developers) · [Roadmap (Japanese)](ROADMAP.md)

![Sorekana — on-device AI Japanese input for macOS](docs/assets/sorekana-github-hero.jpg)

## Use Sorekana on your Mac

### Install from a package

The public preview for Apple Silicon Macs is v0.2.10. The unsigned, unnotarized `.pkg` is an open-source developer preview and includes Python, the inference runtime, and the default kana-to-kanji model. The optional dictionary is not bundled. Try it at your own risk.

Conversion with the bundled model was tested on macOS 27.3 after extracting the package. A fresh installation on another Mac has yet to be tested. The input source build targets macOS 15.0. Testing on macOS 15 is pending. [Requirements](docs/models.md#requirements)

1. Download `Sorekana-0.2.10-macos-arm64.pkg` from the [v0.2.10 preview and SHA-256](https://github.com/exaedge/sorekana/releases/tag/v0.2.10) page and double-click to install.
2. Open System Settings → Keyboard → Text Input → Edit → + and add Sorekana or それかな under Japanese. If it is missing from the list, log out and back in, then check again.
3. Select Sorekana from the input menu. In TextEdit, type `henkann` and press Space to convert it to `変換`. Press Return to confirm.

If double-clicking does not open it, go to System Settings → Privacy & Security and scroll down to Security. If the file is listed there, click Open Anyway and confirm by choosing Open. [Apple’s instructions](https://support.apple.com/en-us/102445)

### Features and settings

<img src="docs/assets/candidate-panel-expanded.png" width="224" alt="Expanded two-column candidate list (synthetic example)">

Try typing `nan'nohito` in the input source. Press Space to convert `なんのひと` to `何の人`, then press Return to confirm.

- Press Space to see the first conversion, then press it again to open the candidate list. The regular view shows up to nine candidates in one column. Use Show More to expand to two columns. Number keys select candidates, and Shift+Up or Shift+Down moves between groups.
- Candidate ranking and display have been refined, with individual candidate highlighting in the two-column view. Customize the highlight and background colors in Settings.
- Choose “Character Forms (→)” in the candidate list for alternatives including hiragana, katakana, and half-width or full-width Latin letters. Use Shift+Left or Shift+Right during conversion to adjust the conversion range.
- Switch models and adjust number width, punctuation, candidate list colors, and other preferences in Sorekana Settings. Changes are saved automatically. [Add supported models](docs/models.md)
- Enable candidate learning to prioritize confirmed choices in the same context. Learning also covers confirmed segments and explicitly selected candidates that are committed when you start typing the next characters. Learning history stays on your Mac, and you can delete individual entries from “Learning History…”.
- With the optional dictionary installed, Sorekana offers more homophone candidates and suggestions that correct romaji typing mistakes. The dictionary is not included in the public preview installer. [Build and dictionary setup](#build-and-test-with-sample-input)
- If you enable missing-candidate prompts, cancel the same conversion with Esc twice in quick succession at the same position and in the same context within a field. The third conversion opens the candidate list with a report button. Click it to save the reading as a draft on your Mac.

To change the interface language, choose 日本語 or English under 表示言語 or Display language in Sorekana Settings. The default is Japanese. The setting changes labels such as those in the settings and candidate windows. You can keep typing and converting Japanese with the same model in either interface language.

## For developers

### Try it from the command line

Set up the runtime and the default model, `kanakanji-edge-33m`, then run these examples from the repository root. [Model setup](docs/models.md#downloads-and-checksums)

```sh
printf '%s\n' 'へんかんのてすと' | python3 ime.py
printf '%s\n' 'いいてんきです' | python3 ime.py --context '今日は'
```

With the default model, `へんかんのてすと` converts to `変換のテスト`. Run `python3 ime.py --list-models` to see the supported models. Pass the ID of a model you have downloaded with `--model` to use it.

### Installation architecture

This diagram shows the trial ZIP setup.

[![Sorekana installation architecture. Python runs the app’s bundled ime.py, which calls llama.cpp for on-device inference with the selected GGUF model. The dictionary is optional.](docs/assets/sorekana-installation-r5-en.svg)](docs/assets/sorekana-installation-r5-en.svg)

CLI and macOS input source conversion were tested on macOS 27.2 on an Apple Silicon Mac (arm64), using Python 3.14.10 and `llama-completion` from `llama.cpp` b12974. The input source build targets macOS 15.0. Testing on macOS 15 is pending. [Requirements and downloads](docs/models.md#requirements)

- The trial ZIP includes `Sorekana.app`, which provides the macOS input source and settings. The bundled `ime.py` handles kana-to-kanji conversion and also runs as a command-line tool.
- For the CLI or a ZIP built from source, provide Python 3.14 (recommended), `llama-completion` from `llama.cpp` with the libraries from the same distribution, and a supported GGUF model. Python runs the conversion code, and the runtime runs inference on your Mac.
- The default model is `kanakanji-edge-33m`. You can switch among supported models with the same app and runtime. You can include an optional dictionary for additional candidates when you build the trial ZIP. [Build and dictionary setup](#build-and-test-with-sample-input)

[Manually add the input source](#add-sorekana-as-an-input-source)

### Install from Terminal when a signed and notarized package is available

Once the signed and notarized `.pkg` is available, replace the example path with the downloaded file. Then follow the [steps to add the input source](#install-from-a-package).

```sh
/usr/sbin/installer -pkg "/path/to/Sorekana-macos-arm64.pkg" -target CurrentUserHomeDirectory
```

Run `sh macos/package-installer.sh` to build a test installer from source. The output is a prototype for verification before distribution signing and notarization.

### Build and test with sample input

Run `sh macos/package.sh` from the repository root. The script prints the path to the ad hoc-signed `Sorekana.app` and trial ZIP. To include the optional dictionary, run `python3 tools/build_ja_lexicon.py` before packaging. [Dictionary redistribution terms](THIRD_PARTY_NOTICES.md#拡張候補用の辞書データ)

Replace the example path with the path to the built app, then verify the signature and run the conversion self-test.

```sh
app="/path/to/Sorekana.app"
codesign --verify --strict "$app"
LOCAL_IME_ASSETS="$PWD/.local" "$app/Contents/MacOS/Sorekana" --self-test
```

### Add Sorekana as an input source

1. Set up Python. If you install Python 3.14, [select it for the input source](docs/models.md#python-runtime).
2. Follow the [download instructions](docs/models.md#downloads-and-checksums). Put `llama-completion` and its libraries together in `~/Library/Application Support/Local-IME/runtime/`, and put `kanakanji-edge-33m-Q8_0.gguf` in `~/Library/Application Support/Local-IME/models/`. You can reuse the CLI files. If they are already in `.local/runtime/` and `.local/models/` and the destination folders are empty, copy them from the repository root with these commands.

   ```sh
   assets="$HOME/Library/Application Support/Local-IME"
   mkdir -p "$assets"
   ditto "$PWD/.local/runtime" "$assets/runtime"
   ditto "$PWD/.local/models" "$assets/models"
   ```

3. Copy a signed and notarized `Sorekana.app` to `~/Library/Input Methods/`. Follow steps 2 and 3 to [add the input source and try a conversion](#install-from-a-package). [Apple’s input source guide](https://support.apple.com/en-au/guide/mac-help/mchlp1406/mac)

### Conversion evaluation

Run the unit tests and the macOS input commit regression test. The conversion evaluation measures the first candidate and CLI response time for `kanakanji-edge-33m` on 300 synthetic cases.

```sh
python3 -m unittest -q
python3 tests/run_implicit_commit.py
python3 tests/run_ja_conversion_cases.py --model kanakanji-edge-33m --output .local/ja-conversion-results.tsv
```

## Sorekana license

Copyright 2026 ExaEdge. Sorekana's original source code, build scripts, public documentation, and synthetic tests are licensed under the Apache License 2.0. The official app icon, input menu icons, and ExaEdge logo are excluded. [LICENSE](LICENSE) · [License scope and third-party notices](THIRD_PARTY_NOTICES.md)

## Default model and runtime licenses

Download the model and runtime separately for the CLI and for a ZIP built from source. The setup guide lists pinned downloads, SHA-256 checksums, and supported models. [Model setup](docs/models.md) · [Third-party notices (Japanese)](THIRD_PARTY_NOTICES.md)

- The `kanakanji-edge-33m` weights and three control tokens added by the model author are licensed under Apache-2.0. When redistributing the weights, include the license text, identify modifications, and retain applicable upstream notices. [Pinned model card](https://huggingface.co/yuuki14202028/kanakanji-edge-33m/resolve/da588df2db17e5ab69316986823806ec5f911450/README.md) · [Pinned LICENSE](https://huggingface.co/yuuki14202028/kanakanji-edge-33m/resolve/da588df2db17e5ab69316986823806ec5f911450/LICENSE) · [Apache-2.0 redistribution terms](https://www.apache.org/licenses/LICENSE-2.0.html)
- The GGUF includes vocabulary and merge rules derived from Kyoto University’s `ku-nlp/gpt2-small-japanese-char` under CC BY-SA 4.0. When redistributing the GGUF, include ku-nlp attribution and a link to the license alongside the notices for the weights, and indicate any changes. ShareAlike also applies when distributing adaptations of the vocabulary or merge rules. [Model card](https://huggingface.co/yuuki14202028/kanakanji-edge-33m?library=transformers#ライセンス) · [ku-nlp](https://huggingface.co/ku-nlp/gpt2-small-japanese-char) · [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/legalcode)
- The training dataset is `Miwa-Keita/zenz-v2.5-dataset`. Its publisher lists CC BY-SA 4.0 for the Wikipedia-derived portion and ODC-BY and the Common Crawl terms for the relevant portions of llm-jp-corpus-v3. [Dataset card](https://huggingface.co/datasets/Miwa-Keita/zenz-v2.5-dataset#ライセンス)
- The `LICENSE` at the tested `llama.cpp` build b12974 (`72a780e6a`) is MIT and matches the license in the downloaded distribution. If you bundle the runtime, include its copyright and permission notices and check the dependencies and notices in each package. [b12974 LICENSE](https://raw.githubusercontent.com/ggml-org/llama.cpp/b12974/LICENSE) · [b12974 release](https://github.com/ggml-org/llama.cpp/releases/tag/b12974)
