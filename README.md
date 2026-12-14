<p align="center">
  <img src="scripts/SpaceDS-icon.png" alt="SpaceDS icon" width="112">
</p>

<h1 align="center">SpaceDS</h1>

<p align="center">
  A compact, keyboard-first DeepSeek assistant for macOS.
</p>

<p align="center">
  <a href="https://github.com/Bari-Khairullin/spaceds/actions/workflows/build.yml"><img src="https://github.com/Bari-Khairullin/spaceds/actions/workflows/build.yml/badge.svg" alt="Build"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="License: MIT"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-black" alt="macOS 26+">
</p>

<p align="center">
  <img src="https://github.com/Bari-Khairullin/spaceds/releases/download/readme-preview/spaceds-preview.png?v=2653d93dad9de268" alt="SpaceDS with Style selected, light on the left and dark on the right" width="584">
</p>

## When you need it

SpaceDS is built for the small, frequent tasks that should not cost you a context
switch. Open the panel, ask, and get back to what you were doing:

- **Ask a quick question** — get a concise answer without leaving the app you are
  working in.
- **Draft LaTeX quickly** — generate a formula or a ready-to-paste LaTeX block
  while you are editing a document.
- **Ask what is going on in a folder** — link the active Finder folder and ask
  about the files inside it; SpaceDS reads them only when the model needs them.
- **Explain an image** — paste a screenshot or attach a picture and ask what it
  shows.
- **Rewrite text on the spot** — choose Style, Translate, or Explain and
  transform the text in a single step.
- **Check something current** — use Search to get an answer backed by live web
  results and cited sources.
- **Turn an answer into something runnable** — save a generated Python or LaTeX
  block and run it in the workspace.
- **Ask about SpaceDS** — ask who it is or what the panel can do and get an
  answer about this window rather than only the model behind it.

## Overview

SpaceDS puts a compact chat panel one keyboard shortcut away. It talks to the
[DeepSeek Responses API](https://api-docs.deepseek.com/guides/responses_api/),
streams answers into a native macOS panel, renders Markdown and LaTeX, and keeps
your conversation history on your Mac.

Look for the whale and star in the menu bar. SpaceDS has no Dock icon.
You can open, use, and dismiss the panel without leaving the current app.

## Features

- **Global panel** — press `⌥ Space` to show or hide SpaceDS from any app. The
  floating panel is up to 520 × 520 points and focuses the composer on open.
- **Liquid Glass** — the panel follows the system appearance. Choose
  System, Light, or Dark in the settings menu. The composer uses
  your macOS accent color. The window edge lights up briefly for a fresh chat,
  moves while an answer is generated, and settles when idle. Draft text moves
  from the composer into the conversation on send. The panel respects Reduce
  Motion, Reduce Transparency, and Increase Contrast.
- **Works over full-screen apps** — the panel appears above apps in full-screen
  mode and follows you to the active Space, so you can use it without leaving
  what you are doing.
- **Streaming answers** — replies ease into view after the outgoing message
  lands. The transcript scrolls
  smoothly until your latest message reaches the top of the panel. Scrolling
  yourself pauses automatic following for the current response. If you hide
  the panel, the answer continues to arrive. Rendering resumes when you reopen it.
- **Model and reasoning control** — pick a model from `/models` and choose one of
  the reasoning effort levels that model supports. Press `⌥ ↑` or `⌥ ↓` to step
  through the levels without opening the menu.
- **Markdown and LaTeX** — rendered locally in `WKWebView` with KaTeX. Inline and
  display math, code blocks with language labels, quotes, clickable sources,
  and pipe tables with column alignment and horizontal scrolling.
- **Copy** — the overlapping squares just outside the lower-right corner of each
  completed reply copy its original Markdown,
  including table markup, code and formulas.
- **Web search and page reading** — DeepSeek's server-side `deepseek_web_search`
  and `deepseek_read_url` tools supply current facts and cited sources.
- **Prompt modes** — Style, Translate, Explain, and Search. Press `⌘1`–`⌘4` to
  toggle a mode from the keyboard; press the same shortcut again to turn it off.
  A Liquid Glass highlight follows the selected mode.
- **Files and images** — attach files, folders, or paste images. A linked folder
  can be read by DeepSeek when it asks for files and is used as the chat's
  OpenCode project folder.
- **Local history** — chats, drafts, and project folders are stored locally.
- **Usage and cost** — token usage and an estimated model cost are shown under
  each answer.
- **Scripts** — save generated Python or LaTeX blocks and run them in a restricted
  workspace. Python runs with the system interpreter; LaTeX requires XeLaTeX.
- **OpenCode handoff** — the terminal button opens a small OpenCode menu that can
  open the current chat in the linked or default workspace, or open the SpaceDS
  source itself to edit the app. Imported sessions are marked `[SpaceDS]`, and a
  handoff prompt carries the conversation under a `[SpaceDS → OpenCode]` marker.
- **Finder integration** — start a chat linked to the active Finder folder with
  `⇧⌥ Space`.

## Requirements

- macOS 26 or later
- Apple Command Line Tools (Swift 5.9 or later)
- A [DeepSeek API key](https://platform.deepseek.com/api_keys)
- Optional: LibreOffice for DOC, XLS, and PPT attachments
- Optional: a working XeLaTeX installation for LaTeX scripts
- Optional: OpenCode for the OpenCode handoff feature

## Build and run

```sh
git clone https://github.com/Bari-Khairullin/spaceds.git
cd spaceds
sh scripts/build.sh
open dist/SpaceDS.app
```

`scripts/build.sh` builds a release binary with SwiftPM, assembles
`dist/SpaceDS.app`, applies an ad-hoc signature, and creates `dist/SpaceDS.zip`.
To use a real signing identity, set `SPACEDS_SIGNING_IDENTITY`:

```sh
SPACEDS_SIGNING_IDENTITY="Developer ID Application: Your Name (TEAMID)" sh scripts/build.sh
```

The GitHub Actions workflow builds the same app and uploads `SpaceDS.zip` as a
workflow artifact. Pushing a version tag such as `v0.3.0` stamps that version into
the app and publishes the ZIP as a stable GitHub release.

Run `sh scripts/readme-screenshot.sh` in a macOS desktop session to generate
`dist/spaceds-preview.png`. The preview shows one panel with Style selected,
using light appearance on the left and dark appearance on the right.

### Gatekeeper

Release builds are ad-hoc signed and not notarized. If macOS blocks an app you
downloaded or built yourself, right-click the app and choose **Open**, or remove
the quarantine attribute:

```sh
xattr -dr com.apple.quarantine dist/SpaceDS.app
```

## First launch

On first launch, SpaceDS asks for a DeepSeek API key, validates it against the
models endpoint, and stores it locally. After that you can choose the model and
reasoning effort in the panel header.

The key is stored in plain text:

- `api-key.txt` next to `Package.swift` when the app is run from a checkout
- `~/Library/Application Support/SpaceDS/api-key.txt` for an installed build

Never commit this file. It is already listed in `.gitignore`.

## Usage

Press `⌥ Space` to toggle the panel. If more than five minutes have passed since
the panel was last used, SpaceDS starts a fresh chat; otherwise it returns to the
selected conversation.

| Shortcut | Action |
| --- | --- |
| `⌥ Space` | Show or hide the panel |
| `⌥ ←` / `⌥ →` | Previous / next chat; from the last chat, `⌥ →` opens an empty chat |
| `⌥ ↑` / `⌥ ↓` | Raise / lower the reasoning effort |
| `⌘ N` | Start a new chat |
| `⇧⌥ Space` | Start a chat linked to the active Finder folder |
| `⌘ V` | Paste text or attach an image from the clipboard |
| `Esc` | Hide the panel |
| `Return` / `⇧ Return` | Send / insert a line break |
| `⌘ R` | Generate another answer for the last turn |
| `⌘1`–`⌘4` | Toggle Style, Translate, Explain, or Search |

The menu bar item contains the model picker, settings, the workspace folder, and
commands for restarting or quitting the app. **Keyboard Shortcuts…** opens the
full shortcut list inside the panel; the show/hide panel shortcut is the only
one that can be changed there.

Choose **Check for Updates…** in the panel’s three-dot menu to install the latest
stable GitHub release when it is newer than your copy. SpaceDS verifies the
download, waits for current answers to finish, saves drafts, and restarts.

Press the paperclip to attach files or to link a folder. A linked folder is
available to DeepSeek's local file tools and becomes the chat's OpenCode project
folder. The terminal button opens a menu with **Open in Default Workspace** (or
the linked folder name) and **Edit SpaceDS**; it works even before the chat has
any messages.

## Modes

Choose a mode above the composer or press `⌘1`–`⌘4`, then send text. Press the
same shortcut again to turn the mode off. Transform modes treat the input as
quoted source material. They use the current message and its attachments without
access to earlier turns or the linked folder. Style and Translate preserve table
structure, code, math and link destinations.

Search requires a text query. SpaceDS waits for the full answer and checks each
quoted passage against the corresponding page text, snippet or summary from the
current search. Only those results can appear as links above the answer. Empty
results, missing evidence or a failed check produce a message without links.
Matching a passage confirms its origin. The model still judges its relevance.

| Mode | What it does |
| --- | --- |
| **Style** (`⌘1`) | Edits for clarity while preserving voice, technical precision and uncertainty. Leaves natural wording intact. |
| **Translate** (`⌘2`) | Translates Russian into English and other languages into Russian. Mixed text follows the dominant language. Shows obvious spelling corrections for short inputs. |
| **Explain** (`⌘3`) | Explains the core idea in the source’s language, flags ambiguity and walks through key steps in code or formulas. |
| **Search** (`⌘4`) | Uses live evidence, checks dates and scope, and flags conflicting or incomplete information. |

Web search through DeepSeek is billed separately: a successful search with
results costs **$0.00075** in addition to tokens. See
[DeepSeek Search & Fetch](https://api-docs.deepseek.com/guides/search/).

## Privacy and data

SpaceDS has no telemetry and no analytics. It does not run a background service
other than the menu bar app itself.

Data that stays on your Mac:

- Chat history: `~/Library/Application Support/SpaceDS/history.json`
- Saved drafts, project folders, and workspace files under
  `~/Library/Application Support/SpaceDS/`
- Your DeepSeek API key, in the locations described above

Data sent to DeepSeek:

- Messages in the chat you send, including earlier turns used as context
- Attached files and pasted images
- Files that DeepSeek requests through the local file tools, when you have linked
  a folder or attached files
- Search queries when you use the Search mode or the web tools

Office documents are converted locally with LibreOffice, and LaTeX is compiled
locally with XeLaTeX. Images are sent to DeepSeek as vision input.

## Project layout

```text
Sources/SpaceDS/          Swift sources (AppKit + SwiftUI)
Sources/SpaceDS/Web/      Markdown and KaTeX transcript renderer
scripts/build.sh          Builds dist/SpaceDS.app and dist/SpaceDS.zip
scripts/readme-screenshot.sh  Captures and publishes the README preview
scripts/Info.plist        App bundle metadata
.github/workflows/        CI build and release publishing
```

## Limitations

- SpaceDS is under active development.
- Release builds are ad-hoc signed, not notarized, and not distributed through
  the Mac App Store.
- DeepSeek API usage and web search are billed by DeepSeek. SpaceDS only estimates
  costs.
- The OpenCode handoff was tested with OpenCode 2.4.3.

## Disclaimer

SpaceDS is an independent project. It is not affiliated with, endorsed by, or
sponsored by DeepSeek. DeepSeek and the DeepSeek logo are trademarks of their
respective owner.

## License

[MIT](LICENSE) © 2026 Bari Khairullin.

## Acknowledgments

- [KaTeX](https://katex.org/) 0.16.21 and its fonts are bundled for math
  rendering. See [KaTeX-NOTICE.txt](Sources/SpaceDS/Web/KaTeX-NOTICE.txt).
- The DeepSeek logo is used to identify the connected model:
  [official DeepSeek icon](https://github.com/deepseek-ai/awesome-deepseek-integration/blob/main/docs/_logo%20svg/ICON.svg).
