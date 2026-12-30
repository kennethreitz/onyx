<p align="center"><img src="docs/logo.png" alt="Onyx" width="128"></p>

<h1 align="center">Onyx</h1>

<p align="center"><b>Notes, typeset.</b><br>A native Mac app for your Obsidian vault, with everything you need to read and write.</p>

<p align="center">
  <a href="https://github.com/kennethreitz/onyx/releases/latest"><b>Download for Mac</b></a> · <a href="#why-not-obsidian">Why not Obsidian?</a> · <a href="#build-from-source">Build from source</a><br>
  <sub>Free and open source · macOS 14+ · Apple silicon and Intel</sub>
</p>

<p align="center"><img src="docs/hero.png" alt="Onyx: a typeset typography note beside its focus graph" width="100%"></p>

## Why not Obsidian?

[Obsidian](https://obsidian.md) got the important thing right: your notes are a folder of plain Markdown files. Onyx builds on that idea, for people who want a native Mac app that reads like a well-made book.

- **A real Mac app.** Written in Swift with AppKit and SwiftUI, not Electron. It starts quickly, stays light, and gets out of your way.
- **Ready out of the box.** A typeset reader, backlinks, outline, bookmarks, git history, CriticMarkup review, on-device semantic search, and a web clipper are all included. No collection of plugins to find, configure, and keep working.
- **Your vault, as it is.** Open your Obsidian vault in place: Markdown, wikilinks, properties, tags, and bookmarks all carry over. Built-in [Obsidian Sync](docs/sync.md#obsidian-sync-optional) lets you keep using both apps.

| | **Onyx** | **Obsidian** |
| --- | --- | --- |
| App | Native macOS (Swift, AppKit, SwiftUI) | Electron; macOS, Windows, and Linux |
| Reading | Book typography, small caps, and sidenotes built in | Markdown reader, customizable with themes and CSS |
| Git history | Built in, with rendered diffs and restore | Community plugins; local file recovery built in |
| CriticMarkup review | Built in | Community plugins |
| Semantic search | Built in, on device | Community plugins |
| Web clipping | Safari extension, Share menu, and bookmarklet included | Separate official Web Clipper extension |
| Dataview | Built-in subset of Dataview and DataviewJS | Community plugin |
| Obsidian Sync | Built in, optional (unofficial) | Built in, official |
| Extensibility | A fixed set of features; no plugin host | Large community plugin ecosystem |
| License | Open source, AGPL-3.0 | Proprietary |

If you depend on a particular Obsidian plugin, or need Windows or Linux, stick with Obsidian. You can always **Open in Obsidian** from the command palette. See [compatibility and privacy](docs/compatibility.md).

## Features

### Read and write

- **[Typeset reading](docs/reading.md)** — sidenotes, hyphenation, math, Mermaid, callouts, and Read Aloud.
- **[CriticMarkup](docs/criticmarkup.md)** — accept or reject proposed edits, including suggestions from agents (<kbd>⇧⌘C</kbd>).
- **[Editor](docs/commands.md)** — live Markdown styling, [folding](docs/folding.md), a [linter](docs/linter.md), and up to four split panes.
- **[PDF and print](docs/reading.md)** — export a note, or a whole folder as a book with a table of contents.

### Find and organize

- **[Links and graphs](docs/graph.md)** — backlinks, unlinked mentions, `partOf::` hierarchies, a focus graph, and a vault-wide atlas.
- **[Search by meaning](docs/semantic-search.md)** — full-text search, on-device semantic search, and related notes.
- **[Tags](docs/tags.md)** — nested tags you can rename or move across the whole vault.
- **[Canvas and Kanban](docs/boards.md)** — open and edit your Obsidian boards.
- **[Bases](docs/bases.md) and [Dataview](docs/dataview.md)** — query your notes and view the results as tables, lists, or cards.

### Capture and keep

- **[Web clipper](docs/web-clipper.md)** — save an article or a selection as Markdown (<kbd>⇧⌘K</kbd>).
- **[Attachments](docs/attachments.md)** — drag, drop, or paste files; view images, PDFs, audio, and video in place.
- **[Voice memos](docs/reading.md)** — record audio into a note, with an on-device transcript.
- **[Git and Sync](docs/sync.md)** — automatic git history and optional end-to-end encrypted Obsidian Sync.
- **[Shared settings](docs/obsidian-settings.md)** — read and write your vault's existing `.obsidian` settings.

No account required, and no telemetry. Onyx is still young: back up your vault, or try it on a copy first.

## Install

Download the latest zip from [GitHub Releases](https://github.com/kennethreitz/onyx/releases/latest), unzip it, and drag `Onyx.app` to `/Applications`. Open your vault with <kbd>⇧⌘O</kbd>.

The build isn't notarized. On first launch, go to System Settings ▸ Privacy & Security and click **Open Anyway**.

Onyx updates itself automatically. Requires macOS 14 (Sonoma) or later.

An iPhone and iPad app is in progress on the [`ios`](https://github.com/kennethreitz/onyx/tree/ios) branch: the same repo and `OnyxCore` package, with a SwiftUI shell that opens a vault folder and reads notes in the typeset reader. See [docs/IOS.md](docs/IOS.md). It is not a release yet.

## Build from source

Requires Swift 5.10 or later (Xcode 15.3+).

```sh
git clone https://github.com/kennethreitz/onyx && cd onyx
make install-native   # build for this Mac and install to /Applications/Onyx.app
```

Use `make install` for a universal build. See [Developing Onyx](docs/DEVELOP.md) for other build options and tests.

## Documentation

[Getting around](docs/navigation.md) · [Keyboard shortcuts](docs/shortcuts.md) · [Commands](docs/commands.md) · [Onyx URLs](docs/uri.md) · [Compatibility and privacy](docs/compatibility.md) · [Performance](docs/performance.md) · [Changelog](CHANGELOG.md)

## License

Onyx is licensed under the [GNU Affero General Public License v3.0](LICENSE).

<details>
<summary>Credits and third-party licenses</summary>

**Code:** [Readability.js](Resources/web/clipper/LICENSE-Readability.md) by Mozilla (Apache 2.0) · [KaTeX](Resources/web/katex/LICENSE) (MIT)

**Fonts:** [Latin Modern](Resources/fonts/licenses/GUST-FONT-LICENSE.txt) (GUST) · [ET Book](Resources/fonts/licenses/ET-Book-MIT.txt) (MIT) · [IBM Plex Mono](Resources/fonts/licenses/IBM-Plex-OFL.txt) (OFL 1.1) · [OpenDyslexic](Resources/fonts/licenses/OpenDyslexic-OFL.txt) by Abbie Gonzalez (OFL 1.1)

</details>
