# Susurro

Smart dictation for macOS, in the spirit of Wispr Flow / SuperWhisper, with all the
processing in the cloud via Groq. Native menu bar app, no local compute.

**Flow:** hold ⌥ (right Option) and speak → on release, the audio goes to Groq Whisper
(`whisper-large-v3`) → the raw transcript goes through an LLM
(`qwen/qwen3.8-27b`) that removes filler words, applies self-corrections and fixes
punctuation → the clean text is pasted wherever your cursor is, and your clipboard is
restored.

The app UI is currently Spanish-only.

## Install

Paste this in Terminal — it installs the latest release into /Applications and opens it,
skipping the Gatekeeper dance entirely:

```sh
curl -fsSL https://raw.githubusercontent.com/BraisonCrece/susurro/main/install.sh | bash
```

On first launch Susurro opens a setup window that walks you through the two permissions
(Microphone, Accessibility — with live checkmarks and buttons that jump straight to the
right System Settings pane) and your Groq API key (free at https://console.groq.com/keys).

<details>
<summary>Manual install (no Terminal)</summary>

1. Download the latest `Susurro-x.y.z.zip` from
   [Releases](https://github.com/BraisonCrece/susurro/releases/latest), unzip it and drag
   `Susurro.app` into **Applications**.
2. On first open, macOS will warn that it could not verify the app and only offer
   **Done** / **Move to Trash**. Don't trash it! Click **Done**, then go to
   **System Settings › Privacy & Security**, scroll down to the Susurro message and click
   **Open Anyway**. This only happens once — the app is not notarized, since that requires
   Apple's $99/year developer program.

</details>

Updates arrive on their own: the app notifies you when a new version is out and updates
itself without losing permissions. You can also force a check with **Buscar
actualizaciones…** in the menu.

## Usage

1. Hold **right ⌥**.
2. Speak. Correct yourself naturally ("...tomorrow, no wait, Thursday").
3. Release. In ~1 s the clean text appears wherever your cursor is.

For longer dictations, **tap** right ⌥ instead (under 0.4 s): recording stays on
hands-free until you tap it again. Symbol shortcuts stay safe — a tap that was really
⌥+key (say, typing `@`) never starts a dictation.

Regretted it mid-sentence? Tap **left ⌥** while recording and the dictation is discarded —
the audio never leaves your machine.

Music or a video playing? It pauses while Susurro listens and comes back when the
microphone closes — only what Susurro paused, and only if nothing else started meanwhile.
Turn it off in **Ajustes… › General** (**Pausar la música mientras hablas**).

Want to ask about some text, or change it? Select it in any app, hold **⌥⇧Space** (or tap it
for hands-free), and say what you want:
- **Ask** (*"¿qué significa?"*, *"explícamelo"*, or *"tradúcelo al español"* on a Slack
  message or a web page) and the answer streams into a card that opens out of the pill.
  Select part of it or copy it all with **⌘C** or the copy button (bold and lists survive the
  paste), and close it with **Esc** or **×**. Hold **⌥⇧Space** again with the card open to
  follow up (*"¿y en inglés?"*); right ⌥ closes it and starts a dictation.
- **Ask for a change** in a text field (*"pásalo a alemán"*, *"hazlo más formal"*) and
  Susurro replaces the selection once the rewrite is complete — **⌘Z** undoes it natively,
  and the result is also saved in **⌃⇧V**.

Text you can't edit is only ever answered about, and a failed request never touches your
text. Change or disable the shortcut in **Ajustes… › General**.

Nothing selected? Command Mode types something you saved instead. Add your details under
**Mis datos** in **Ajustes…**:
- name and surnames, date of birth, nationality and ID number;
- emails and phones;
- addresses with your own names ("Mi casa", "Casa de mi madre", "Residencia fiscal");
- any other datum.

Add reusable texts, like your email signature or your calendar link, under **Fragmentos**.

Then, with the cursor in any field and nothing selected, hold **⌥⇧Space** and say *"pon mi
email del trabajo"*, *"la dirección de casa de mi madre"* or *"mi firma"*. *"Pon aquí mis
datos"* pastes a card with your principal data: name, ID, birth date, nationality, email,
phone and address. The first email, phone or address in each list is the principal one,
used when you don't say which.
Addresses come out on one line in single-line fields and on several in text areas.

The language model only sees the names of what you saved ("Email · Trabajo"), never the
values. The values are kept in the macOS Keychain and pasted locally, marked so clipboard
managers don't record them. Unlike dictations, they are not kept for ⌃⇧V.

Want Command Mode to run external actions (like creating or updating tasks in MLog, with or
without selected text)? MCP servers work with **OpenRouter**, **Groq**, and **Claude Code** in
**Ajustes… › Modelos › Modo comando**:
- With **OpenRouter** or **Groq**, Susurro connects directly to your configured MCP servers
  (stdio or Streamable HTTP), runs the tool-calling loop with the selected model (including
  Gemini models on OpenRouter), and keeps voice follow-up working in the answer card. Connect
  MLog in one click from Settings, reuse servers already registered in your dedicated
  `~/.config/susurro/claude/.claude.json`, or declare additional servers under `mcpServers` in
  `~/.config/susurro/config.json`.
- With **Claude Code**, Susurro invokes your local `claude` CLI directly using your subscription
  (no API key needed for Command Mode), with **Por defecto (`~/.claude`)** or a dedicated
  **Carpeta propia (`~/.config/susurro/claude`)** to isolate your personal account and MCPs.
- In both modes, completed actions show a brief green confirmation pill (e.g.
  `✓ #148 creada en whitebox`), while queries and ambiguous requests open the answer card with
  voice follow-up.

Lost a dictation because no text field had focus? Click into one and press **⌃⇧V**:
Susurro pastes your last dictation there and leaves it on your clipboard, so you can paste
it again anywhere. Before your first dictation the pill tells you there is nothing to
paste yet, and while a dictation is recording or processing the shortcut is ignored, so
nothing lands in the middle of it. Change or turn off the shortcut in **Ajustes… › General**
(it is kept in the app's preferences, not in `config.json`); the menu offers the same
action as **Pegar último dictado**, next to **Copiar último dictado**.

## Smart dictation

- **Continues your text.** Susurro reads the ~200 characters before the caret (through
  Accessibility — never password fields) so burst dictations get the leading space and
  capitalization right. Toggleable in settings (`useCursorContext`); when off, nothing but
  the audio leaves your machine.
- **Spoken lists.** "para la compra: uno manzanas, dos plátanos…" comes out as a numbered
  list, keeping your intro line.
- **Paragraphs in long dictations.** A dictation of 50 words or more comes out in complete
  sentences, with a blank line wherever the idea changes — same words, easier to read. Never
  in single-line fields. Toggle it in settings (**Párrafos en dictados largos**,
  `paragraphsInLongDictations`).
- **Dictated punctuation.** "coma", "punto", "question mark"… become the marks themselves.
- **Identifier casing.** "user id en camel case" → `userId`, "max retries en snake case en
  mayúsculas" → `MAX_RETRIES`.
- **Your languages, only yours.** Configure the languages you dictate in, ordered by
  preference (e.g. Spanish, Galician, English). Output only ever comes out in those:
  close-language misdetections — Galician rendered with Portuguese spellings is the
  classic — are normalized automatically, while mixing your languages in one dictation
  is preserved.
- **Personal dictionary.** Your jargon ("Whitebox, Sorbet, Temporal…") biases the
  transcription model itself and the refiner enforces the exact spelling. Edit it in
  settings.
- **Technical mode.** When the frontmost app is a terminal or code editor (`technicalApps`
  in the config, sensible defaults included), dictated commands come out verbatim: "git
  commit guión guión amend" → `git commit --amend`.
- **Silence never types.** Too-short, too-quiet or speech-free recordings are discarded
  before reaching the API, and the silence around your words is trimmed off the rest.
  When Whisper still invents a line, the segments it marks as silent are dropped, and so
  are YouTube sign-offs and subtitle credits ("Gracias por ver el vídeo", "Subtítulos
  realizados por la comunidad de Amara.org") that stand alone at the start or end of a
  dictation. Closing lines people really say, like "Thanks for watching", are kept.

## Configuration

Open **Ajustes…** from the menu bar icon (or ⌘,). Its panes are **General** (languages,
cursor context, paragraphs, pausing music and shortcuts), **Diccionario**, **Mis datos**,
**Fragmentos** and **Modelos** (API keys and models). Changes apply as you make them; there
is no Save button, and an emptied Groq key or an OpenRouter model without its key waits
until it is complete instead of breaking dictation. Everything except **Mis datos** and
**Fragmentos** lives in `~/.config/susurro/config.json` (created on first launch), which you
can also edit by hand — restart the app to pick up changes. Those two are personal, so they
are kept in a single Keychain item, «Susurro · Mis datos», and edited only from the settings
window:

```json
{
  "groqApiKey": "gsk_...",
  "transcriptionModel": "whisper-large-v3",
  "cleanupModel": "qwen/qwen3.8-27b",
  "languages": ["es", "gl", "en"]
}
```

Optional keys: `systemPrompt` to customize the cleanup rules (JSON only), `cleanupReasoningEffort`
(`minimal`, `low`, `medium`, `high` — omitted by default; set to `minimal` by the Gemini 3.8 Flash
preset in **Ajustes › Modelos**), `languages` (ISO
codes in order of preference; empty = pure auto-detection; the legacy `language` key is
still read), `dictionary` (array of terms for the personal dictionary), `corrections`
(object mapping habitual mishearings to their exact spelling, e.g. `{"clod": "Claude"}` —
applied deterministically on whole words, before and independently of the refiner),
`useCursorContext` (default `true`), `paragraphsInLongDictations` (default `true`),
`pauseMediaWhileListening` (default `true`),
`maxCommandSelectionCharacters` (optional character cap for Command Mode; omitted =
unlimited), and `technicalApps` (array of bundle IDs that trigger
technical mode). The `GROQ_API_KEY` environment variable is also honored.

## Permissions

- **Microphone** — to record.
- **Accessibility** — to monitor the global key and synthesize ⌘V.

If it still doesn't work after granting them, remove and re-add Susurro in the
Accessibility list (TCC sometimes caches the grant of a previous version).

## Development

Requirements: macOS 26+ and Xcode 26. `./build-app.sh` refuses to package with only the
Command Line Tools: Xcode's build system is the one that finds the package resources (the
shortcut recorder's strings) inside `Susurro.app/Contents/Resources`.

```sh
./build-app.sh                    # builds, bundles and signs Susurro.app
./build-app.sh --install          # additionally copies it to /Applications
open Susurro.app
```

For quick iteration you can build without bundling using `swift build`, but the
**microphone only works from the `.app`** (macOS requires the bundle's
`NSMicrophoneUsageDescription`) and Sparkle only starts inside the bundle.

`swift test` runs the unit suite, but needs Xcode (the bare Command Line Tools don't ship
XCTest); CI runs it on every push either way.

The script signs with the self-signed **"Susurro"** keychain identity when present
(stable → TCC grants survive rebuilds); otherwise it falls back to ad-hoc signing.

### Customizing the trigger key

The trigger lives in `Sources/Susurro/HotkeyManager.swift` (`triggerKeyCode = 61`, right
Option). Other useful keycodes: right Command `54`, right Control `62`, right Shift `60`.
Use a **modifier** key so the trigger never types characters into the focused app.

### Publishing a release

```sh
git tag v1.0.1 && git push origin v1.0.1
```

GitHub Actions ([release.yml](.github/workflows/release.yml)) builds a universal binary,
signs it with the "Susurro" certificate, generates Sparkle's `appcast.xml` and publishes
the release with the zip. Required repo secrets: `SIGNING_CERT_P12_BASE64`,
`SIGNING_CERT_PASSWORD`, `KEYCHAIN_PASSWORD` and `SPARKLE_PRIVATE_KEY`.
