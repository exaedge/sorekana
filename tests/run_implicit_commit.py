"""Run the macOS IME controller regression suite with synthetic input only.

Run from the repository with python3 tests/run_implicit_commit.py. Requires
the macOS SDK and Swift compiler. Uses a fixed model response and a mock
text field. A test probe captures the choices sent to candidate history,
and settings are read from an empty temporary directory.
"""

import os
from pathlib import Path
import subprocess
import tempfile


def replace_once(source, original, replacement):
    if source.count(original) != 1:
        raise ValueError(f"Expected one occurrence of {original!r}")
    return source.replace(original, replacement, 1)


def controller_for_test(source):
    source, marker, _ = source.partition("\nprivate func runReportPromptSelfTest()")
    if not marker:
        raise ValueError("Could not find the controller end")
    source = replace_once(source, "private var composition = Composition()",
                          "var probe: Probe?\n    private var composition = Composition()")
    source = replace_once(source, "private func refreshCandidateWindow(in client: IMKTextInput) {",
                          "private func refreshCandidateWindow(in client: IMKTextInput) {\n        if probe != nil { return }")
    source = replace_once(source, "CandidateHistory.record(choices)", "probe?.learned.append(contentsOf: choices)")
    # Local and model-backed requests both use asynchronous production workers.
    # This suite supplies synthetic primary results instead of running either worker.
    start = source.index("    private func startQueuedConversion() {")
    end = source.index("    private func primaryFinished(", start)
    source = source[:start] + "    private func startQueuedConversion() {}\n\n" + source[end:]
    source = replace_once(source, "let client = client() else { clear(); return }",
                          "let client = probe ?? client() else { clear(); return }")
    source = replace_once(source, "candidate: LocalConversion.PrimaryResult?", "candidate: String?")
    source = replace_once(source,
                          "let alternatives = (try? LocalConversion.groupedAlternatives(for: request.modelReading, context: request.context, after: candidate)) ?? (words: [], dictionary: Set<String>())",
                          "let alternatives = (words: [candidate], dictionary: Set<String>())")
    source = replace_once(source, "let alternateCandidates = (try? LocalConversion.alternateAlternatives(after: candidate)) ?? []",
                          "let alternateCandidates: [String] = []")
    return source


def main():
    tests = Path(__file__).resolve().parent
    macos = tests.parent / "macos"
    with tempfile.TemporaryDirectory(prefix="sorekana-implicit-commit-") as directory:
        build = Path(directory)
        main_swift = build / "main.swift"
        program = build / "ImplicitCommitProbe"
        assets = build / "assets"
        assets.mkdir()
        main_swift.write_text(controller_for_test((macos / "main.swift").read_text())
                              + "\n" + (tests / "implicit_commit.swift").read_text())
        sources = sorted(path for path in macos.glob("*.swift") if path.name != "main.swift")
        subprocess.run(["xcrun", "swiftc", "-warnings-as-errors", "-module-cache-path", build / "module-cache",
                        *sources, main_swift, "-o", program], check=True)
        result = subprocess.run([program], env={**os.environ, "LOCAL_IME_ASSETS": str(assets)})
        return result.returncode


if __name__ == "__main__":
    raise SystemExit(main())
