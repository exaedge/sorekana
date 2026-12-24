# Sorekana（それかな）

[日本語 README](README.md)

Sorekana is a Japanese input method (IME) for Apple Silicon Macs, developed by ExaEdge. Its on-device AI uses context for kana-to-kanji conversion and can help correct romaji typing mistakes. Version 0.3.4 defaults to a conversion model optimized for Core ML. The open-source developer preview includes source code, a CLI, and build instructions.

[Try it on your Mac](#install-from-a-package) · [CLI and source builds](#for-developers) · [Personal dictionaries and MCP](#personal-dictionaries-and-mcp) · [Roadmap (Japanese)](ROADMAP.md)

![Sorekana — on-device AI Japanese input for macOS](docs/assets/sorekana-github-hero.jpg)

## Use Sorekana on your Mac

### Install from a package

Version 0.3.4 for Apple Silicon Macs is an unsigned, unnotarized open-source developer preview. Try it at your own risk.

1. Download `Sorekana-0.3.4-macos-arm64.pkg` from the [v0.3.4 preview and SHA-256](https://github.com/exaedge/sorekana/releases/tag/v0.3.4) page and double-click to install.
2. Open System Settings → Keyboard → Text Input → Edit → + and add Sorekana or それかな under Japanese. If it is missing from the list, log out and back in, then check again.

If double-clicking does not open it, go to System Settings → Privacy & Security and scroll down to Security. If the file is listed there, click Open Anyway and confirm by choosing Open. [Apple’s instructions](https://support.apple.com/en-us/102445)

### Features

<img src="docs/assets/candidate-panel-expanded.png" width="224" alt="Expanded two-column candidate list (synthetic example)">

- A 35M-parameter kana-to-kanji conversion model optimized for Core ML performs context-aware conversion on-device.
- Press Space to see the first conversion, then press it again to open the candidate list. The regular view shows up to nine candidates in one column. Use Show More to expand to two columns. Number keys select candidates, and Shift+Up or Shift+Down moves between groups. Individual candidates are highlighted in both views.
- Choose “Character Forms (→)” in the candidate list for alternatives including hiragana, katakana, and half-width or full-width Latin letters. Use Shift+Left or Shift+Right during conversion to adjust the conversion range.
- The bundled dictionary adds homophones and generates correction candidates for romaji typing mistakes. Standard and learned candidates take priority. On-device AI ranks correction suggestions, which are appended to the candidate list.
- Sorekana can use context across line breaks when appropriate. Candidate learning prioritizes matches in the preceding eight characters and can fall back to a unique match in the last three characters of the same line. Learning also covers confirmed segments and selected candidates committed when you start typing the next characters. Learning history stays on your Mac, and you can delete individual entries from “Learning History…”.
- If you enable missing-candidate prompts, cancel the same conversion with Esc twice in quick succession at the same position and in the same context within a field. The third conversion opens the candidate list with a report button. Reports are saved as local drafts that you can edit, export as JSONL, and delete in bulk after export.

### Settings

<img src="docs/assets/sorekana-settings-ja.png" width="320" alt="Sorekana v0.3.0 settings (Japanese interface)">

Open Sorekana Settings from the input menu to switch models and adjust number width, punctuation, candidate highlight and background colors, and other preferences. Changes are saved automatically. [Add supported models](docs/models.md)

Choose Japanese or English under 表示言語 or Display language. The default is Japanese. You can type and convert Japanese with the same model in either interface language.

## For developers

### Conversion architecture

The macOS input source in v0.3.0 uses Core ML directly from Swift. It generates, evaluates and ranks conversion candidates on-device using the reading and preceding context. The default conversion path requires no Python or llama.cpp at runtime.

[![Sorekana 0.3.0 conversion architecture. Swift conversion control connects to the default Core ML kana-to-kanji model, the typo decision model, the dictionary and learning history, and selectable legacy models.](docs/assets/sorekana-coreml-en.svg)](docs/assets/sorekana-coreml-en.svg)

- Kana-to-kanji conversion defaults to yuuki14202028’s `kanakanji-encdec-35m`, optimized for Core ML by ExaEdge (35M, INT8 weights and FP16 computation, CPU). The encoder processes the reading, and the decoder generates conversions using context. The first candidate appears early, followed by additional candidates from beam search with width 10.
- Swift correction rules generate alternative readings and typo correction candidates. When the decision model assets are available, the 8.6M distilled decision model (Core ML FP32, CPU) compares the original conversion with corrections to rank the correction suggestions.
- The bundled extended dictionary adds homophones and other candidates. When candidate learning is enabled, confirmed candidates, readings and keyed context hashes (HMAC) are stored in on-device SQLite and used to adjust ranking.
- Legacy GGUF models remain selectable in Settings. The existing Python and `llama.cpp` path is also available for the CLI. [Models and requirements](docs/models.md)

[Manually add the input source](#add-sorekana-as-an-input-source)

### Install from Terminal or an agent

Once the signed and notarized `.pkg` is available, replace the example path with the downloaded file. Then follow the [steps to add the input source](#install-from-a-package).

```sh
/usr/sbin/installer -pkg "/path/to/Sorekana-macos-arm64.pkg" -target CurrentUserHomeDirectory
```

To build a test installer from source, [prepare the models](docs/models.md#core-ml), generate the dictionary with `python3 tools/build_ja_lexicon.py`, then run `sh macos/package-installer.sh`. The output is a prototype for verification before distribution signing and notarization.

### Build and test with sample input

[Prepare the Core ML conversion model](docs/models.md#core-ml), then run `sh macos/package.sh` from the repository root. The script prints the path to the ad hoc-signed `Sorekana.app` and trial ZIP. To include the optional dictionary, run `python3 tools/build_ja_lexicon.py` before packaging. [Dictionary redistribution terms](THIRD_PARTY_NOTICES.md#拡張候補用の辞書データ)

Replace the example path with the path to the built app, then verify the signature and run the conversion self-test.

```sh
app="/path/to/Sorekana.app"
codesign --verify --strict "$app"
LOCAL_IME_ASSETS="$PWD/.local" "$app/Contents/MacOS/Sorekana" --self-test
```

### Add Sorekana as an input source

Copy a signed and notarized `Sorekana.app` to `~/Library/Input Methods/`. Follow step 2 to [add the input source](#install-from-a-package). [Apple’s input source guide](https://support.apple.com/en-au/guide/mac-help/mchlp1406/mac)

### Personal dictionaries and MCP

You can import personal dictionaries from JSON or connect a local agent via MCP. Review the entries before approving the first import.

Open “Personal Dictionary…” in Settings to import a JSON dictionary created by an agent. The first import and removal of all dictionary entries require confirmation. You can allow subsequent automatic updates per source and manage entries, exclusions and revision restoration in the same window.

To connect an agent, use “Copy MCP Configuration” to register the local stdio server with your MCP host. The agent can call `get_dictionary_spec` for extraction instructions and the format, then use `validate_dictionary`, `get_import_status`, `preview_import` and `import_dictionary` to validate and manage imports.

Use `evaluate_standard_conversion` to check standard candidate ranks and prioritize specialized terms and hard-to-convert spellings. Review case variants with `validate_dictionary` or `preview_import`. Standard conversion evaluation uses the selected model and its ordinary dictionary additions. It excludes learned candidates, personal dictionaries, typo correction and keyboard-form rows. Evaluate up to 20 short readings and target spellings at a time, optionally with preceding context, locally.

[JSON Schema](macos/Resources/AgentDictionarySchema.json) · [Synthetic example](macos/Resources/AgentDictionaryExample.json)

For file-based CLI validation and submission, use the following commands. Approve the first import in Personal Dictionary Settings.

```sh
sorekana="$HOME/Library/Input Methods/Sorekana.app/Contents/MacOS/Sorekana"
"$sorekana" dictionary validate ./dictionary.json
"$sorekana" dictionary import --dry-run ./dictionary.json
"$sorekana" dictionary import ./dictionary.json
```

### Legacy GGUF models and CLI

To use a legacy GGUF model in the app or from the CLI, follow these steps.

1. Set up Python. If you install Python 3.14, [select it for the input source](docs/models.md#python-runtime).
2. Follow the [download instructions](docs/models.md#downloads-and-checksums). Put `llama-completion` and its libraries together in `~/Library/Application Support/Local-IME/runtime/`, and put `kanakanji-edge-33m-Q8_0.gguf` in `~/Library/Application Support/Local-IME/models/`. You can reuse the CLI files. If they are already in `.local/runtime/` and `.local/models/` and the destination folders are empty, copy them from the repository root with these commands.

   ```sh
   assets="$HOME/Library/Application Support/Local-IME"
   mkdir -p "$assets"
   ditto "$PWD/.local/runtime" "$assets/runtime"
   ditto "$PWD/.local/models" "$assets/models"
   ```

Set up the runtime and the default CLI model, `kanakanji-edge-33m`, then run these examples from the repository root. [Model setup](docs/models.md#downloads-and-checksums)

```sh
printf '%s\n' 'へんかんのてすと' | python3 ime.py
printf '%s\n' 'いいてんきです' | python3 ime.py --context '今日は'
```

With the default model, `へんかんのてすと` converts to `変換のテスト`. Run `python3 ime.py --list-models` to see the supported models. Pass the ID of a model you have downloaded with `--model` to use it.

<details>
<summary>Legacy GGUF and CLI architecture</summary>

[![Legacy Sorekana architecture. Python runs ime.py, and llama.cpp performs on-device inference with the selected GGUF model.](docs/assets/sorekana-installation-r5-en.svg)](docs/assets/sorekana-installation-r5-en.svg)

</details>

### Conversion evaluation

Run the unit tests and the macOS input commit regression test. The conversion evaluation measures the first candidate and CLI response time for `kanakanji-edge-33m` on 300 synthetic cases.

```sh
python3 -m unittest -q
python3 tests/run_implicit_commit.py
python3 tests/run_ja_conversion_cases.py --model kanakanji-edge-33m --output .local/ja-conversion-results.tsv
```

## About v0.3.4

You can adjust candidate text size and import personal dictionaries via JSON or MCP. When context is sparse, a candidate you explicitly select gets priority once for the same reading in the same field. Context such as a medical or accounting phrase takes precedence over this temporary choice.

The public preview includes the Core ML conversion and decision models, extended dictionary, legacy GGUF model and its runtime. Existing installations with a legacy model selected can switch to the 35M model in Settings.

Tested on macOS 27.3 on an Apple Silicon Mac. The input source build targets macOS 15.0. Testing on macOS 15 and a fresh installation on another Mac are pending. See the [v0.3.4 release](https://github.com/exaedge/sorekana/releases/tag/v0.3.4) for package details. [Requirements](docs/models.md#requirements)

## Sorekana license

Copyright 2026 ExaEdge. Sorekana's original source code, build scripts, public documentation, and synthetic tests are licensed under the Apache License 2.0. The official app icon, input menu icons, and ExaEdge logo are excluded. [LICENSE](LICENSE) · [License scope and third-party notices](THIRD_PARTY_NOTICES.md)

## Model and runtime licenses

- The default macOS model `kanakanji-encdec-35m` is licensed under Apache-2.0. The development app includes notices for the Core ML conversion and INT8 weight compression. [Pinned model](https://huggingface.co/yuuki14202028/kanakanji-encdec-35m/tree/91a8f2751d3313e63143edbf1055d47b620fab87)

See the [third-party notices](THIRD_PARTY_NOTICES.md) for the teacher model used to train the 8.6M decision model and the notices included in the development app.

Download the model and runtime separately for the CLI and legacy GGUF path. The setup guide lists pinned downloads, SHA-256 checksums, and supported models. [Model setup](docs/models.md) · [Third-party notices (Japanese)](THIRD_PARTY_NOTICES.md)

- The `kanakanji-edge-33m` weights and three control tokens added by the model author are licensed under Apache-2.0. When redistributing the weights, include the license text, identify modifications, and retain applicable upstream notices. [Pinned model card](https://huggingface.co/yuuki14202028/kanakanji-edge-33m/resolve/da588df2db17e5ab69316986823806ec5f911450/README.md) · [Pinned LICENSE](https://huggingface.co/yuuki14202028/kanakanji-edge-33m/resolve/da588df2db17e5ab69316986823806ec5f911450/LICENSE) · [Apache-2.0 redistribution terms](https://www.apache.org/licenses/LICENSE-2.0.html)
- The GGUF includes vocabulary and merge rules derived from Kyoto University’s `ku-nlp/gpt2-small-japanese-char` under CC BY-SA 4.0. When redistributing the GGUF, include ku-nlp attribution and a link to the license alongside the notices for the weights, and indicate any changes. ShareAlike also applies when distributing adaptations of the vocabulary or merge rules. [Model card](https://huggingface.co/yuuki14202028/kanakanji-edge-33m?library=transformers#ライセンス) · [ku-nlp](https://huggingface.co/ku-nlp/gpt2-small-japanese-char) · [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/legalcode)
- The training dataset is `Miwa-Keita/zenz-v2.5-dataset`. Its publisher lists CC BY-SA 4.0 for the Wikipedia-derived portion and ODC-BY and the Common Crawl terms for the relevant portions of llm-jp-corpus-v3. [Dataset card](https://huggingface.co/datasets/Miwa-Keita/zenz-v2.5-dataset#ライセンス)
- The `LICENSE` at the tested `llama.cpp` build b12974 (`72a780e6a`) is MIT and matches the license in the downloaded distribution. If you bundle the runtime, include its copyright and permission notices and check the dependencies and notices in each package. [b12974 LICENSE](https://raw.githubusercontent.com/ggml-org/llama.cpp/b12974/LICENSE) · [b12974 release](https://github.com/ggml-org/llama.cpp/releases/tag/b12974)
