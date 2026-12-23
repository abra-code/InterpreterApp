# Interpreter
![Interpreter Icon](Icon/Interpreter-macOS-256x256@1x.png)


On-device translation and rewriting of text and documents for macOS. Interpreter is a shell applet built with [Command Workshop](https://github.com/abra-code/OMC) (formerly OMC) and [ActionUI](https://github.com/abra-code/ActionUI) that drives bundled local inference engines - [`mlx-agent`](https://github.com/abra-code/mlx-agent) (MLX) for TranslateGemma and MiLMMT-46 models, and `llama.cpp` for GGUF models such as Hy-MT3 and Gemma 4 - behind a RAM-aware model chooser. All of it happens locally.

The notarized app and its release notes are at https://github.com/abra-code/InterpreterApp/releases/latest

**[See how Interpreter works - an interactive presentation](https://abracode.com/Projects/Interpreter/)**

<a href="https://abracode.com/Projects/Interpreter/">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://abracode.com/Projects/Interpreter/images/poster-dark.png">
    <img src="https://abracode.com/Projects/Interpreter/images/poster-light.png" alt="Interpreter at a glance">
  </picture>
</a>

## Translation

Two modes:

- Text window: type or paste text, pick From/To languages, translate. The pickers offer the languages the selected model supports: 100 for Hy-MT3 (Georgian, Armenian, Amharic and Tibetan among them), 46 for MiLMMT-46 and 48 for TranslateGemma, counting Portuguese once.
- Document window: pick/drop a document; Interpreter converts it to plain text, translates it, and writes a `<name>-<language>.txt` next to the original (`report.txt` translated into Polish becomes `report-pl.txt`), so several target languages leave several files.

The From picker starts with "Detect language" (the default on a first launch): Interpreter names the source language from the text itself, on-device, and the status line says what it found ("Translating from Polish"). Text it cannot place with confidence - a single word such as "Hello" - or text already in the To language is not translated; the status line says why, and choosing the From language yourself always works.

## Text Transform

File > New Text Transform opens a window that rewrites text in the same language. File > Open for Text Transform does the same for a whole document and saves the result next to the original (`report.txt` made concise becomes `report-concise.txt`). The "Rewrite with Interpreter" service does both from other apps and from Finder.

| Transform | Model |
| --- | --- |
| Humanize - make text read as written by a person | Humanizer (English and Chinese), or Gemma 4 or Muse Glimmer (any language) |
| Fix grammar, Make formal, Make casual, Make concise, Simplify | Gemma 4 |
| Summarize - up to about 200 words, in the language of the text; a long document is summarized part by part | Gemma 4 or Muse Glimmer |

After each run a check line names what to proofread: numbers that went missing or were added, a switch to another language, or a result far shorter than its source. Each transform checks what makes sense for it.

Each transform is a JSON file in `Contents/Resources/Transformers` that names a model family, a prompt, and the sampling and `llama-server` settings. Two files with the same `id` are variants of one transform for different models.

## Models and jobs

Models load on demand: opening a window or choosing a model loads nothing, and the model loads when you click Translate or run a transform. Interpreter runs one job at a time across all its windows (two local models generating at once are each slower, and two large ones can exhaust memory), so Translate in one window while another is busy asks whether to queue the job; a queued job starts when the others are done, and Stop withdraws it. Before a model loads, other windows' idle models are unloaded, least recently used first, until it fits in 75% of memory; such a window says so and loads its model again on its next Translate. Models of other apps (such as Cadabra) cannot be unloaded from here: when they leave no room, Interpreter asks before loading.

Estimate Time, in every window, says how long a job will take without starting it, from the speeds measured on this Mac. A model never measured here is loaded once for the answer.

## On-device by design

Everything the app does to your text and documents runs on this Mac:

- Translation and Text Transform: the models are downloaded once (from Hugging Face, via the model chooser, which asks before it first contacts Hugging Face) and run locally on MLX or the bundled `llama.cpp`. No text ever leaves the machine.
- Document conversion: `textutil` and the bundled `pdfutil` are local tools.
- OCR of scanned PDFs: Apple's Vision framework, which recognizes text entirely on-device - verifiable by running the extraction under a network-denying sandbox (`sandbox-exec -p '(version 1)(allow default)(deny network*)' ...`), where it works unchanged.

One disclaimer on OCR: Vision's per-language recognizer models are macOS assets. Common languages ship with the OS, but the first use of a less common recognition language on a fresh system may trigger a one-time asset download from Apple - a model coming down, never your document going up. Offline with missing assets, that page's hinted recognition fails and Interpreter retries the page with the recognizers already on the machine (auto-detect).

OCR also covers fewer languages than translation. Vision recognizes 33 language variants - English and the major Western European languages, Turkish, Czech, Polish, Romanian, Danish, Norwegian, Swedish and Finnish, Russian and Ukrainian, Chinese, Japanese, Korean, Arabic, Thai, Vietnamese, Hindi and Marathi - so a scanned page in a script it lacks (Georgian, Armenian, Greek, Hebrew and others) yields no text. Documents with a real text layer - typed text, Word files, most PDFs - translate in every language the selected model supports.

## Supported document types

Document translation converts the input to plain UTF-8 text (see `convert_to_plain_text` in `Contents/Resources/Scripts/lib.interp.sh`) and translates that text. Most formats go through `textutil`; PDF goes through the bundled `pdfutil` (PDFKit), because `textutil` cannot read PDF.

| Format | Typical extensions | UTI | Via |
| --- | --- | --- | --- |
| Plain text | `.txt`, and other `public.text` (source code, `.csv`, `.xml`) | `public.text` | textutil |
| PDF | `.pdf` | `com.adobe.pdf` | pdfutil (PDFKit; Vision OCR for scanned pages) |
| Rich Text | `.rtf` | `public.rtf` | textutil |
| Rich Text with attachments | `.rtfd` | `com.apple.rtfd` | textutil |
| HTML | `.html`, `.htm` | `public.html` | textutil |
| Web archive | `.webarchive` | `com.apple.webarchive` | textutil |
| Microsoft Word 97-2004 | `.doc` | `com.microsoft.word.doc` | textutil |
| Microsoft Word (OOXML) | `.docx` | `org.openxmlformats.wordprocessingml.document` | textutil |
| Word XML | `.xml` (WordML) | `com.microsoft.word.wordml` | textutil |
| OpenDocument Text | `.odt` | `org.oasis-open.opendocument.text` | textutil |

Notes:

- Encoding: output is always UTF-8. UTF-8 plain text passes through unchanged; UTF-16 (with BOM, common from Windows) is transcoded correctly. A legacy single-byte plain-text file with no BOM (e.g. ISO-8859-1 / Windows-1252) may be mis-decoded - this is a `textutil` limitation (its input-encoding guess), not something the app can reliably detect. Save such files as UTF-8 first.
- How files reach the document window:
  - File > Open filters the panel to the UTIs above (`CHOOSE_FILE_DIALOG.ALLOWED_CONTENT_TYPES` in `Command.json`).
  - Drag-and-drop onto the app, "Open With", and the "Translate with Interpreter" Finder service (`NSSendFileTypes` in `Info.plist`) accept these types and let the converter decide. A file it cannot read raises a "Can't read this document" alert; a readable-but-empty file raises "Nothing to translate".

### PDF specifics and limitations

PDF text is extracted page by page with the bundled `pdfutil` (github.com/abra-code/pdfutil): one `text` pass reads the text layer, and any page with no text is recognized individually with Vision OCR (`pdfutil ocr`), hinted with the selected From language (with "Detect language", Vision detects the language itself; the document language is then detected from the extracted text). The pages are stitched back in document order, so:

- Scanned / image-only PDFs translate via OCR (on-device - see above). OCR is slower than text extraction (Vision rasterizes and reads each page); the status line counts pages and Stop cancels at any point, losing at most one page of work.
- Mixed documents - digital text with scanned inserts (a signed page, a scanned appendix) - lose nothing: text pages are extracted verbatim, scanned pages are OCR'd.
- A PDF whose entire text layer is unusable (fonts without a ToUnicode map extract as placeholder-glyph garbage; the `pdf_text_is_usable` gate catches this) is OCR'd wholesale instead of translating junk.
- Not handled: text trapped inside images on pages that ALSO have a text layer. Such pages contribute their text layer only - region-aware merging would need support in `pdfutil` itself.
- Right-to-left scripts (Arabic, Hebrew) are extracted in visual, not logical, order - translating from an RTL-language PDF may be garbled. This is a PDFKit limitation.
- Line breaks fall at each visual line, not per paragraph, so paragraphs arrive hard-wrapped. Translatable as-is; a reflow pass is a possible future improvement.

## Source-language identification (`langid`)

`Tools/langid` is a small first-party helper that names the language of a document. It is what the From picker's "Detect language" runs (`detect_source_language` in `lib.interp.sh`, with `--keep-script --min-confidence 0.5`). It is built into `Contents/Support/langid` by `update_interpreter.sh` and is usable from any script:

```sh
lang=$("$SUPPORT_DIR/langid" --file "$plain_text" --min-confidence 0.5) || lang=""
```

It prints the BCP-47 primary subtag alone (`pl`), or nothing with exit 1 when it will not commit to an answer. `--keep-script` keeps the script where the recognizer reports one, so Simplified and Traditional Chinese come back as `zh-Hans` and `zh-Hant`; NaturalLanguage tells them apart reliably even on a few characters. `--json` gives every candidate with its probability.

It uses NaturalLanguage's `NLLanguageRecognizer`, not a language model. That was measured rather than assumed: Apple's on-device Foundation Models system model answers the same question with a constrained schema and agreed on every language tried, but took 260-630 ms against 3-4 ms here, requires macOS 26 with Apple Intelligence enabled, and returns a bare label instead of a probability distribution. Where a purpose-built framework already answers the question, it beats the LLM on speed, calibration and availability.

Two behaviors worth knowing before relying on it:

- **The recognizer is dominated by the start of its input.** Measured: 200 characters of English followed by 19,600 characters of Spanish was reported as English, and supplying more text changed nothing. `langid` therefore analyzes several windows spread across the document and averages them, so a foreign-language title, byline or quotation cannot decide the answer alone. `--max-chars` bounds reading (so a huge file is not pulled into memory), not analysis.
- **Markup and code degrade it.** Before the windowing above, this project's own English README was identified as Dutch, because its opening is mostly markdown, paths and URLs. Translation already converts to plain text before this runs, which removes most of that, but a document that is largely code or tables is still a poor input.

## Not supported: Apple Pages

`textutil` cannot read a `.pages` file (it reports "The file isn't in the correct format."), and dropping one raises "Can't read this document".  
User needs to export Pages document into one of the supported formats.

## Building

The binaries are excluded from git. `Command.framework` and the app's executable come from AppletBuilder.app in [Command Workshop](https://github.com/abra-code/OMC/releases), version 6 or later. The engines and tools under `Contents/Support` are assembled by `update_interpreter.sh`:

- `mlx-agent` (+ its MLX resource bundles) - built from the separate `mlx-agent` repo (github.com/abra-code/mlx-agent, Apache 2.0) via `xcodebuild` (Metal shaders), deployed to `Contents/Support/MLX/` with its LICENSE beside it, alongside a `mlx-agent.THIRD-PARTY-NOTICES.txt` generated by that repo's `tools/generate_third_party_notices.sh` (the binary statically links its Swift packages, and three of them ship the resource bundles that travel with it).
- `pdfutil` - built from the separate `pdfutil` repo (github.com/abra-code/pdfutil, Apache 2.0) via its own `build.sh` (plain `swiftc`, system frameworks only), deployed to `Contents/Support/pdfutil` with its LICENSE beside it.
- `langid` - built from `Tools/langid` in THIS repo (see above) via its own `build.sh`, deployed to `Contents/Support/langid`. First-party, so it ships no third-party notice.
- `llama.cpp` (for GGUF models) - downloaded from upstream, the newest official release unless `--llama-version` names another, and deployed to `Contents/Support/Llama.cpp/` with its LICENSE. `--skip-llama` leaves it untouched.

Before signing, the script checks that every bundled third-party payload has its license notice beside it and refuses to continue otherwise - `mlx-agent` and the MLX resource bundles, `pdfutil`, and `Contents/Support/Llama.cpp` each have to carry one.

The app is Apple Silicon only: the script thins every universal Mach-O in the bundle (the app's executable and `Command.framework` arrive universal from AppletBuilder) to the target arch before ad-hoc codesigning and re-sealing the app. Run `./update_interpreter.sh` (`--help` lists its options). It archives mlx-agent Release by default (`xcodebuild archive`, like Cadabra's update script: no `get-task-allow` debugger entitlement, which notarization refuses, and a stripped binary).

mlx-agent is built against its committed `Package.resolved`, so what ships is what was tested. The script checks for newer package versions that mlx-agent's `project.yml` allows and lists them in its output, without using them. `--update-agent-packages` moves to them and builds; the changed `Package.resolved` is left in the mlx-agent repo to test, review and commit. `--skip-agent-package-check` skips the check, for working offline.

## Layout

- `Interpreter.app/Contents/Resources/Scripts/` - the command handlers and shared libraries (`lib.interp.sh`, `lib.interp.load.sh`, `lib.interp.models.sh`, `lib.interp.transform.sh`). POSIX `/bin/sh` (macOS bash 3.2); validate with `sh -n`.
- `Interpreter.app/Contents/Resources/Command.json` - command definitions (windows, dialogs, services).
- `Interpreter.app/Contents/Resources/models.catalog.tsv` - the translation models the RAM-aware chooser picks from, best first; `models.transform.catalog.tsv` lists the Text Transform models, best first within each family.
- `Interpreter.app/Contents/Resources/languages.*.tsv` - the languages each model family supports.
- `Interpreter.app/Contents/Resources/Transformers/` - the transforms, one JSON file each.
- `Interpreter.app/Contents/Support/MLX/mlx-agent` - the bundled MLX engine (map broker + model loader; also fronts llama-server for GGUF models).
- `Interpreter.app/Contents/Support/Llama.cpp/` - the bundled llama.cpp engine (GGUF models).
- `Interpreter.app/Contents/Support/pdfutil` - the bundled PDF toolbox (text extraction + OCR).
- `Interpreter.app/Contents/Support/langid` - source-language identification (see `Tools/langid`).
- Application support at runtime: `~/Library/Application Support/Interpreter/` (`Models/`, `Transformers/` for the Text Transform models, `Sessions/`, `Cache/`, `Downloads/`, `Speeds.tsv`).

## Requirements

- An Apple Silicon Mac (the app and its engines are arm64-only) running macOS 14.6 or later.
- A downloaded translation model. On first run the app offers a chooser picked for the Mac's memory: the most accurate model that runs well on it, a fast one, and the other models that fit, from the Hy-MT3, TranslateGemma and MiLMMT-46 families. An 8 GB Mac gets the small models (MiLMMT-46 4B is its best pick, Hy-MT3 1.8B its fast one); 16 GB runs Hy-MT3 7B, 24 GB a 2-bit Hy-MT3 30B, 32 GB the 4-bit 30B, and 64 GB or more the 8-bit 30B.
- For Text Transform, a Mac with more than 8 GB of memory and one of its models (12 billion parameters each, except Muse Glimmer, which has 30 billion and needs more memory), from Models > Download text transform models.
