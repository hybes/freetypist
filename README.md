# FreeTypist

![FreeTypist app icon](website/public/icon.png)

FreeTypist suggests the next few words as you type in Mac apps. If you notice a typo a few words later, press **Tab** to fix it and keep typing where you left off. Suggestions run on your Mac by default.

**[Download for Mac](https://freetypist.com/download)** · [Try the examples](https://freetypist.com/#playground) · Apple silicon, macOS 14 or later

Try the **Playground** without granting Accessibility access. For other apps, FreeTypist needs a readable text field and Accessibility permission. Use **App Rules** to exclude an app, keep it local or leave Tab to the app.

| Key | Action |
| --- | --- |
| Tab | Accept the suggestion or correction |
| Option–Tab or backtick | Accept the next word |
| Escape | Dismiss the suggestion |
| Control–Shift–Space | Request a suggestion immediately |
| Control–Option–S | Check the current paragraph for spelling mistakes |

## Models and privacy

**Models → Source** offers four choices.

- **On this Mac** uses the bundled Metal engine. Setup recommends Qwen 3.5 4B on Macs with at least 24 GB of memory, 2B with at least 16 GB, or 0.8B otherwise. Choose 0.8B for speed. New downloads use pinned revisions and are checked against the expected size and SHA-256 before installation.
- **Built-in predictor** works without a download. It also takes over when a model is unavailable.
- **Ollama on this Mac** lists models installed on the loopback server at `127.0.0.1:11434`.
- **Tailscale** looks for Ollama on online devices only when you open the device chooser. Discovery queries model lists and sends no writing. The selected device is remembered by its Tailscale ID and checked again before each request. FreeTypist skips models marked as cloud-hosted.

**Privacy** controls recording, context and local activity counts. Saving accepted suggestions with nearby text, recording other writing, using window context and reading clipboard text are off by default. Older versions saved recording as enabled automatically, so recording requires a fresh opt-in on upgrade. Existing samples remain available in **Writing History** for search and deletion. History is stored as plain text under `~/Library/Application Support/FreeTypist`. **Writing Style** controls how saved history and separate spelling feedback are used. Playground drafts are excluded from writing history. Spelling feedback can still remember individual decisions in the Playground.

FreeTypist skips secure and unreadable fields, recognised private windows and excluded apps. Secret and private-window detection can miss sensitive text. Use **App Rules → Exclude app** for sensitive apps. **General → Playground only** switches off the global keyboard hook.

### Optional Tailscale setup

1. Connect both machines to Tailscale. On a trusted host with an installed Ollama model, bind Ollama to that host’s Tailscale address. Restrict access to port 11434 to your intended devices. On a Mac or Linux host with the Tailscale CLI, start Ollama with cloud features disabled with the following command.

   ```sh
   ip=$(tailscale ip -4) && test -n "$ip" && OLLAMA_NO_CLOUD=1 OLLAMA_HOST="$ip:11434" ollama serve
   ```

2. In FreeTypist, choose **Models → Source → Tailscale**, select the device and model, then choose **Use This Device**. The host can read and retain up to 320 characters from the current line before the cursor per request. Clipboard context, saved samples, window details and custom instructions stay on this Mac. Only use a host whose operator and configuration you trust.
3. Use **App Rules → Keep suggestions on this Mac** for individual apps. They use the built-in predictor while Tailscale is selected. Choose **Use This Mac Only** in the menu bar to switch back everywhere.

## Quick Start

Requires an Apple silicon Mac with macOS 14 or later and Swift 6 to build. App packaging downloads the official llama.cpp `b11669` engine, verifies its SHA-256 and bundles its libraries. The portable engine targets macOS 13.3 and avoids accidentally requiring the build machine's OS through Homebrew libraries. Set `LLAMA_SERVER_PATH` to override it with a compatible local build.

Without the engine or a downloaded model, the built-in predictor, spelling corrections and snippets still work. The bundled engine runs downloaded models locally. The new Qwen 3.5 GGUFs are from [Unsloth](https://huggingface.co/unsloth/Qwen3.5-0.8B-GGUF), based on [Qwen's models](https://huggingface.co/Qwen/Qwen3.5-0.8B).

```bash
# 1. Build the macOS application bundle
make app

# 2. Launch FreeTypist
make run

# (Optional) Install to /Applications
make install
```

For suggestions outside the Playground, enable **FreeTypist** under **System Settings → Privacy & Security → Accessibility**.

Under **Trouble enabling access?**, drag the app icon into the Accessibility app list, then enable FreeTypist. The icon refers to the running app, so it adds the right copy. **Show in Finder** and the list's plus button are available if drag and drop is not accepted. If access still fails, remove the old entry and add this copy again, then reopen FreeTypist. Keep one installed copy at a stable path such as `/Applications/FreeTypist.app`.

Local builds use ad-hoc signing by default. Each rebuilt executable has a different permission identity, so macOS may require you to add it again. To preserve the signing identity across builds, supply your existing Apple Development or Developer ID certificate:

```bash
SIGNING_IDENTITY="Apple Development: Your Name (TEAMID)" make app
```

Use **Suggestions** to adjust the typing delay, appearance and emoji settings. **Shortcuts** includes abbreviations, slash commands and keyboard behaviour. In the Playground, select a word for synonyms. **Activity** shows local counts. **General** includes Open at login and can import Cotypist preferences, app rules, statistics and writing history when Cotypist is installed. Encrypted imports require the Cotypist framework and its database key in Keychain.

First launch opens Setup. It resumes after quitting and checks a downloaded model with a real completion. Choose **Use Built-in Predictor** to skip the model download. Reopen setup from the menu bar or **General**.

To hide the icon while suggestions keep running, turn off **General → Show in menu bar** or Command-drag the icon off the menu bar. Open FreeTypist from Applications or Spotlight to return to General and restore it. macOS remembers the choice across launches.

FreeTypist detects Cotypist while it is running and offers **Quit Cotypist** in Setup and General. It requests a normal quit and reports a refusal or a pending dialog. To stop Cotypist reopening at login, disable its own **Launch automatically at login** option or use **Login Items** in System Settings.

**Control–Option–S** checks spelling throughout the current paragraph when the cursor is at its end. It is also available as **Check Paragraph Spelling** in the menu bar. Disable the key combination in **Shortcuts**. Enter and keypad Enter always retain the app's normal behaviour, including when an older installation had Enter-to-correct enabled. The check uses the local British English spellchecker, preserves spacing and punctuation, and avoids URLs, code and ambiguous valid words.

With inline spelling fixes enabled, FreeTypist checks the last eight finished words in the current paragraph as you type. **Tab** fixes the most recent mistake and keeps your cursor where you were typing. For example, typing `Please check the speelling before we send this over` and pressing Tab changes only `speelling` to `spelling`. **Escape** skips that occurrence so you can carry on with predictions. Finishing a sentence or completing another misspelt word still checks the whole paragraph. **Fix N spelling mistakes · Tab** accepts those corrections together.

Inline, clicked-word and paragraph spelling checks share the same rules. Dictionary queries include nearby sentence text, valid British and American spellings retain their meaning, and common development terms such as `navbar` are preserved. In technical prose, unfamiliar terms require stronger typo evidence than a general dictionary guess. Missing-apostrophe repairs wait for a word boundary, so `im` can still become `important`. This is conservative local spelling correction, not a model-based grammar rewrite.

Click inside a misspelt word, move back to it with the arrow keys, or select the whole word to check it again, even after skipping it with Escape. Your spelling preferences still apply. **Tab** replaces that word, including the part after the cursor, and leaves the surrounding sentence unchanged. This also works when mid-line AI predictions are disabled. Valid words, partial selections, URLs and code are left alone.

**Escape** firmly dismisses the current suggestion while you continue typing. It also lowers confidence in that particular single-word correction without permanently accepting the spelling. Repeated dismissals have more weight, confirmed acceptance moves confidence the other way, and feedback fades with a three-day half-life. Clear spelling repairs need more negative feedback than a weak dictionary guess before being held back. Feedback is local, bounded to 512 correction pairs, and separate from recorded writing. Switch it off or reset it in **Writing Style → Spelling**. For a permanent personal exception, manually add a word to **Words to Always Keep**; the macOS dictionary is unchanged. Dismissing a paragraph with several mistakes suppresses those occurrences while you continue typing, without training on all its words. Ordinary typing, cursor movement, cancelled requests, emoji and snippet dismissals do not teach spelling preferences. A second Escape passes to the app when no suggestion is showing; Enter retains its normal behaviour.

Paragraph checking requires a readable text field with a verified selection. It skips selected text, mid-line cursors, secure/excluded fields, recognised search/address controls and paragraphs longer than 2,000 UTF-16 units. Automatic suggestions also skip recognised search/address controls. Inline replacements and paragraph corrections verify the exact field, original text, selection and result; if these change, the edit stops. Chromium/Electron controls bypass the unimplemented selected-text setter and use verified Unicode input. Fields without an Accessibility text setter use individual word replacements for paragraph checking, verified from right to left. Other long replacements require an atomic Accessibility write. Unsupported fields show a notice below the cursor if an attempted replacement cannot be confirmed. Diagnostic logs record the failed operation, without draft text. No clipboard contents are replaced. Apps determine their own undo and rich-text behaviour; Playground supports undo as one edit.

Install the website test dependencies once with `(cd website && npm ci)`, then run `make test` for the Swift and Node regression suites. The tests use isolated settings and files. `FreeTypist --test-local-engine` waits for the selected model to load and checks ten writing examples, including partial words and sentences without a trailing space. It reports first-visible and final generation times, uses a separate loopback port, and exits with an error for failed or invalid completions. Set `FREETYPIST_QA_MODEL` to test a particular GGUF. Use isolated `FREETYPIST_DATA_DIRECTORY` and `FREETYPIST_DEFAULTS_SUITE` values when comparing models.

Set `FREETYPIST_QA_MODEL=/absolute/path/to/model.gguf` when running `make test` to also exercise repeated Tab acceptance with the real local model on a separate loopback port. This checks generated text through the completion engine and editor range logic. Physical global keyboard-hook testing still needs a person typing in the target app.

Local model requests use examples of completed drafts and continue an assistant prefill through the bundled [llama.cpp server](https://github.com/ggml-org/llama.cpp/blob/b11669/tools/server/README.md). When there is no trailing space, the final word is regenerated under an exact prefix constraint, then the already-typed prefix is removed from the output. This lets the tokenizer finish `perform` as `performance` without corrupting the word or guessing whether to insert a space. The editor only appends the new suffix. Abbreviations are exact shortcuts. The Playground excludes saved writing and external context from prompts. Spelling and emoji checks run before model debounce. Window context is collected in a bounded background task, and accepting a global completion requests the next suggestion.

The embedded model streams completed words as they arrive, so Tab can accept them before the full suggestion finishes. Typing the next suggested letters keeps the stream running. Other edits, moving the cursor, dismissal and acceptance cancel the old stream. Late results cannot overwrite the new context. A trailing space is not required, including after a finished sentence. Enter still adds a newline or sends the message immediately. Predictions cannot append a contraction to a completed pronoun (`I` → `I'm`).

The default prediction delay is 80 ms, with the same configured delay before and after a space. Startup runs one synthetic prediction to prepare the inference kernels before the model is marked ready. FreeTypist can finish a distinctive word already in the current draft without a model request. The embedded model stops before a low-confidence word, even if the start of the suggestion is useful. It is more conservative after a sentence or dash. The built-in predictor skips tied matches. Press **Control–Shift–Space** to request a suggestion regardless of that confidence check.

FreeTypist uses the font and character bounds beside the cursor when the editor supplies them. Suggestions that would overlap existing text or run past the field appear below the cursor, or above it near the bottom of the screen. If the editor supplies only the bounds of a small field, the suggestion appears beside the field. Clicks, scrolling and app switches clear the position.

## Downloads and updates

[freetypist.com](https://freetypist.com) serves the download page through Cloudflare Workers. Installed apps still use [the original update feed](https://type.cnnct.uk/appcast.xml). Installers and Sparkle's signed update feed live in the existing MinIO store under `brth/connect-dorset/freetypist/releases`, separate from CNNCT Image. The app offers **Check for Updates…** in its menus and General settings. Sparkle asks about automatic checks; users can change the setting in General.

One-time setup on the signing Mac: run Sparkle's `generate_keys --account com.freetypist.app` and copy its **public** key into `SUPublicEDKey` in `Scripts/Info.plist`. Keep the private key in Keychain. Development builds without a public key leave the updater disabled.

For each release:

1. Increase both version values in `Scripts/Info.plist`, run `make test` and `make app`.
2. On the Mac with the Developer ID certificate, run `SIGNING_IDENTITY="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=your-existing-profile bash Scripts/release_app.sh`. `SPARKLE_TOOLS` can point to Sparkle's `bin` folder on that Mac. This signs, notarises and staples the app and DMG, creates a signed appcast and writes release checksums.
3. Run `node Scripts/publish_release.mjs dist/releases` with the existing authenticated MinIO `mc` alias `brth`. It reads every uploaded installer back to verify the checksum before activating the feed. Published versions cannot be overwritten with different contents.

The signing key and notarisation credentials stay on the signing Mac. Run signing tools in its normal login session (for example Terminal on that Mac); an SSH security session may report a locked keychain even after it was unlocked in the GUI. The publisher needs Node 24+, `mc` and access to the existing bucket. Website changes use `cd website && npm ci && npm test && npm run deploy` with the existing Cloudflare login. To preview, use `npm run dev` in `website`. Only `npm run deploy` (or `wrangler versions upload`) builds code that reports to GlitchTip; local runs stay off unless `SENTRY_FORCE=1` is set (see `website/README.md`).

## Historical Cotypist feature comparison

This snapshot compares the supplied Cotypist 2026.5 screenshots with FreeTypist on 20 October 2026. It predates the current settings, privacy controls and Tailscale support. A saved preference alone does not count as a working feature. System-wide physical keyboard testing remains outstanding.

| Area | FreeTypist status |
| --- | --- |
| Setup | Resumable wizard, real model test and live Accessibility/keyboard-hook checks. Cotypist conflict detection and normal quit request. macOS's built-in text-suggestion setting is not part of the wizard. |
| Core typing | Inline suggestions, spelling fixes, typo suppression, mid-line completion and completion length are implemented and exposed. Control–Option–S checks paragraph spelling; Enter keeps its native behaviour. Recognised search/address fields are excluded. |
| Model selection | Qwen 3.5 and older Qwen/Llama options. Hardware-based recommendation and verified downloads. Gemma E4B was compared during 1.4.7 testing but is not offered. |
| Startup and appearance | Menu-bar app and word count. Launch-at-login is only a saved preference; hiding the menu icon and a separate floating accessory button are missing. |
| Context | Clipboard and accessible window text are implemented, with a combined toggle. Separate controls, screenshot/OCR context and screenshot-based appearance matching are missing. |
| Writing personalisation | Accepted-text learning, global writing instructions, app-specific instructions and searchable/deletable history. Background recording and personalisation strength are wired internally but lack controls. History is local JSON, **not app-encrypted**. |
| Emoji | Shortcodes, emoticons and skin-tone control. Neutral variants are supported internally but lack a control; gender preference is stored without an implementation. The shortcode list is limited. |
| Keyboard shortcuts | Fixed Tab/full, Option–Tab or backtick/word and Escape behaviour. Word spacing/punctuation and Escape policies exist internally. Shortcut recording, configurable bindings and system-wide force-completion/global-toggle shortcuts are missing. |
| Battery | Shorter output and on-demand gating exist internally, but lack settings controls. Automatic smaller-model switching is not implemented. Manual engine sleep and idle sleep are implemented. |
| Per-app settings | Exclusions, tone and custom instructions have controls. Per-app autocorrect, Tab, recording and mid-line restrictions are respected internally/imported but have no controls. Cotypist's per-option inherit/on/off selectors and compatibility mode are missing. |
| Alternatives and synonyms | Basic local alternatives and dictionary synonyms; interactive choices in Playground. Synonym labels exist in the overlay view, but selecting text does not open a usable system-wide picker. System-wide numbered selection and model-based contextual synonyms are missing. |
| Sync | No iCloud writing-history sync or end-to-end encrypted multi-Mac sync. |
| Statistics | Local accepted-word/activity history, app breakdowns and date-range charts. No subscriptions, daily word cap or usage-reporting service. |

Cotypist's [model guidance](https://cotypist.app/pricing) recommends a model the Mac can run smoothly, and its [press kit](https://cotypist.app/press) names Gemma 4 as its default. Google's [Gemma 4 overview](https://ai.google.dev/gemma/docs/core) describes E4B as an efficient on-device model with 4.5B effective parameters (8B total with embeddings). For 1.4.7, we compared Qwen 3.5 2B and 4B Q4_K_M with Google's Gemma 4 E4B QAT Q4_0 on the same 18 writing prefixes, including partial words. Qwen 4B with completion examples and constrained word regeneration produced more consistent short continuations than the previous 2B setup; Gemma sometimes added explanations. These are development examples, not a general model benchmark. The 4B configuration was also timed on an M1 Max with 32 GB RAM. Models still guess the writer's intent; a continuation is a suggestion, not a factual answer.
