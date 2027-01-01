<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="Quotepad icon">
</p>

<h1 align="center">Quotepad</h1>

<p align="center">
  A Spotlight-style scratchpad for macOS. Press <kbd>⌘</kbd> <kbd>'</kbd> anywhere, jot it down, and get back to work.
</p>

<p align="center">
  <img alt="macOS 13+" src="https://img.shields.io/badge/macOS-13%2B-black?logo=apple">
  <img alt="Swift 5.9" src="https://img.shields.io/badge/Swift-5.9-F05138?logo=swift&logoColor=white">
  <img alt="No dependencies" src="https://img.shields.io/badge/dependencies-none-brightgreen">
  <img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-blue">
</p>

<p align="center">
  <img src="docs/screenshot.png" width="640" alt="Quotepad overlay with tabs and copyable code boxes">
</p>

## Why

Some notes don't deserve a Notes.app document: an email address you're about to paste, a command you'll run three times today, a phone number from a call. Quotepad is a single floating panel that appears over whatever you're doing and disappears when you're done. No windows to manage, no Dock icon, no sync, no accounts.

## Features

- **Global hotkey.** <kbd>⌘</kbd> <kbd>'</kbd> toggles the panel from any app, on any Space, even over full-screen apps.
- **Tabs.** Keep several notes side by side. Tab titles come from each note's first line. Drag a tab to reorder it; when there are more tabs than fit, the strip scrolls sideways. Right-click a tab to pin it: pinned tabs stay at the front and can't be closed by accident.
- **Markdown as you type.** Headings, bold, italic, strikethrough, inline code, lists, quotes, rules and tables render in place. <kbd>Tab</kbd> and <kbd>⇧</kbd> <kbd>Tab</kbd> nest list items, and nested numbers can read 3.1, a. or 1. (Settings). The marks are hidden but stay in the text, so a note pasted from a chatbot or copied out of Quotepad is still plain Markdown.
- **Pictures.** Paste a screenshot or an image, or drag one in. Click a picture and drag its side handles to resize it; it keeps its proportions. A picture pasted in a numbered list goes inside the item, and the numbering carries on after it; <kbd>Tab</kbd> also moves a plain line under the item above. Pictures are saved next to your notes in `images/` and the note keeps a Markdown `![](images/…)` line (`![|320](images/…)` once resized). <kbd>⌘</kbd> <kbd>C</kbd> copies text with each picture as its file's full path, ready for an AI prompt (a coding assistant can open the files); a lone picture is copied as the image itself. <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>C</kbd> copies the pictures themselves along with the text, so they paste into apps like Notion.
- **Copyable boxes.** Type `/p` and press <kbd>Space</kbd> for a one-line box for emails, API keys and shell commands, or `/code` for a multi-line code block that keeps indentation. Code blocks get VS Code-style syntax colors for C, Java, Python, Swift, C++, C#, JavaScript, TypeScript, Kotlin, Go, Rust, SQL, Shell, JSON and YAML. The language is detected as you type (or paste), and you can pick one from the block's header instead. Boxes scroll horizontally and have a one-click copy button. Smart quotes and autocorrect are off inside boxes, so what you copy is exactly what you typed.
- **Command boxes.** Type `/c` and press <kbd>Space</kbd> for a dark one-line box that holds a shell command. Click ▶ (or press <kbd>⌘</kbd> <kbd>Return</kbd> in the box) to run it in a new Terminal window, from your home folder; the shell stays open afterwards. Commands only ever run when you click or press the shortcut, never on their own. The note keeps it as a ```` ```sh ```` block.
- **Link boxes.** Type `/g` and press <kbd>Space</kbd> for a blue one-line box that holds a web address. Press <kbd>Return</kbd> in the box (or click ↗) to open it in Safari; `https://` can be left out, and only https addresses open. The note keeps it as a ```` ```url ```` block.
- **Todos from an MCP server (optional).** Connect a remote [MCP](https://modelcontextprotocol.io) server that offers todo tools and a pinned **🔌** tab (named after the server) lists its open todos as a checklist you edit like a note: click a box to check it, type new `- [ ]` lines (<kbd>Tab</kbd> makes a line a step of the one above), then press <kbd>⌘</kbd><kbd>Return</kbd> to send it all at once. In any note, `/t buy milk` <kbd>Return</kbd> sends that line as a todo. See [Todo servers](#todo-servers-mcp).
- **Survives crashes and power loss.** Notes are saved 1 second after you stop typing (at most 5 seconds during non-stop typing) using `F_FULLFSYNC` and an atomic rename, and are flushed on quit, sleep and shutdown.
- **Make it yours.** Light/dark theme, seven background tints (sticky-note yellow included), background opacity, font size (or pinch the trackpad to resize the text), and system, monospaced or serif fonts.
- **Stays out of the way.** Lives in the menu bar, hides when you click elsewhere (optional), remembers its size and, optionally, its position.
- **Plain text on disk.** Notes live in one JSON file, with pictures in an `images/` folder next to it. Code boxes are stored as Markdown fences, so your notes are readable without the app.
- **Tiny.** One Swift package with AppKit and nothing else.

## Install

Requires macOS 13 or later. Tested on macOS 26.6 (built with the macOS 27 SDK, Swift 6.4).

### Download

1. Download `Quotepad-<version>.dmg` from [Releases](https://github.com/Ohjackson/Quotepad/releases).
2. Open it and drag **Quotepad** onto **Applications**.
3. Quotepad isn't notarized by Apple yet, so the first launch is blocked. Open it once, then go to **System Settings → Privacy & Security** and click **Open Anyway**. You only need to do this once.

Look for the note icon in the menu bar, then press <kbd>⌘</kbd> <kbd>'</kbd>.

### Build from source

You need the Xcode Command Line Tools (`xcode-select --install`). The current tools work: the package targets macOS 13, and Quotepad renders the same whether macOS runs it in its macOS 13 compatibility mode (a `swift build` binary) or with current behavior.

```bash
git clone https://github.com/Ohjackson/Quotepad.git
cd Quotepad
./scripts/build-app.sh --install   # builds and installs to /Applications
./scripts/make-dmg.sh              # or: builds build.noindex/Quotepad-<version>.dmg
```

To start Quotepad at login, open the gear menu in the panel (or the menu bar icon) and turn on **Launch at login**.

To hide the menu bar icon, turn off **Show menu bar icon** in the gear menu (or choose **Hide Menu Bar Icon** from the icon). <kbd>⌘</kbd> <kbd>'</kbd> still opens the panel, and opening Quotepad again from Finder or Spotlight shows it too.

## Usage

| Shortcut | Action |
| --- | --- |
| <kbd>⌘</kbd> <kbd>'</kbd> | Show / hide the panel (works everywhere) |
| <kbd>⌘</kbd> <kbd>T</kbd> | New tab |
| <kbd>⌘</kbd> <kbd>W</kbd> | Close tab (hides the panel on the last tab or a pinned one) |
| <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>P</kbd> | Pin / unpin tab |
| <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>[</kbd> / <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>]</kbd> | Previous / next tab |
| <kbd>⌃</kbd> <kbd>Tab</kbd> / <kbd>⌃</kbd> <kbd>⇧</kbd> <kbd>Tab</kbd> | Next / previous tab |
| <kbd>⌥</kbd> <kbd>←</kbd> / <kbd>⌥</kbd> <kbd>→</kbd> (also with <kbd>⌘</kbd>) | Previous / next tab, stopping at the first and last one |
| <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>C</kbd> | Copy with the pictures themselves (for apps like Notion) |
| <kbd>⌘</kbd> <kbd>,</kbd> | Settings |
| <kbd>Esc</kbd> | Hide the panel |
| `/p` <kbd>Space</kbd> | Insert a one-line copy box (<kbd>Return</kbd> works too) |
| `/c` <kbd>Space</kbd> | Insert a command box; <kbd>⌘</kbd> <kbd>Return</kbd> in it runs the command in Terminal |
| `/code` <kbd>Space</kbd> | Insert a multi-line code block (<kbd>Return</kbd> works too) |
| `/h` | Show commands, Markdown syntax and shortcuts as soon as it's typed (`/help` <kbd>Space</kbd> works too) |
| `/g` <kbd>Space</kbd> | Insert a link box; <kbd>Return</kbd> in it opens the address in Safari (<kbd>Return</kbd> works to insert it too) |
| `/t text` <kbd>Return</kbd> | Send the line to the connected todo server; it's struck through once sent |
| <kbd>⌘</kbd><kbd>Return</kbd> in the todo tab | Complete the checked todos and add the new lines |

Settings → Shortcuts adds your own words for code blocks and one-line boxes (several, comma-separated).

Standard editing shortcuts (<kbd>⌘</kbd> <kbd>C</kbd>/<kbd>X</kbd>/<kbd>V</kbd>/<kbd>A</kbd>/<kbd>Z</kbd>, <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>Z</kbd>) work as usual. Shortcuts are matched by key position, so they keep working with non-Latin input sources such as Korean.

Inside a one-line box, <kbd>Return</kbd> or <kbd>↓</kbd> moves to the line below, <kbd>↑</kbd> moves above, and <kbd>Delete</kbd> in an empty box removes it. In a link box with an address, <kbd>Return</kbd> opens it instead and the caret stays in the box. In a code block, <kbd>Return</kbd> starts a new line with the same indentation, <kbd>Tab</kbd> indents, and <kbd>↑</kbd> on the first line or <kbd>↓</kbd> on the last line leaves the block. Copying a selection that contains boxes puts Markdown fences on the clipboard (```` ``` ```` for one-line boxes, `~~~` plus the language, like `~~~python`, for code blocks), and pasting fenced text creates boxes.

Tabs close for good: there's no trash. Click the **×** on a tab, middle-click it, or press <kbd>⌘</kbd> <kbd>W</kbd>. Pinned tabs have a pin instead of the **×**; click it to unpin.

> [!NOTE]
> The interface follows your Mac's language: English or Korean. To pick one for Quotepad alone, use **System Settings → General → Language & Region → Applications**. Translations into other languages are very welcome (see [CONTRIBUTING](CONTRIBUTING.md)).

## Todo servers (MCP)

Quotepad can connect to one remote MCP server (Streamable HTTP). Open **Settings → Connection**, enter the server's URL (for example `https://example.com/mcp`) and click **Connect**. If the server asks for sign-in, your browser opens its login page; Quotepad follows the [MCP authorization spec](https://modelcontextprotocol.io/specification/2025-06-18/basic/authorization): it reads the server's OAuth metadata, registers itself, and signs in with PKCE, receiving the result on `127.0.0.1`. Tokens are stored in your Keychain, never in the notes file. **Disconnect** forgets them.

The todo tab and `/t` appear when the server offers these three tools (the todo convention):

| Tool | Arguments Quotepad sends | What Quotepad reads from `structuredContent` |
| --- | --- | --- |
| `list_todos` | `{"includeBacklog": false}` | `todos`: `[{"id", "title", "parentId"?}]` (a todo whose `parentId` is in the list is shown indented under it) |
| `add_todo` | `{"items": [{"title": "…", "children": [{"title": "…"}]}, …]}` (up to 10 items per call, 10 children each) | nothing (success unless `isError`; an error that still lists what it `added` counts as added) |
| `complete_todo` | `{"itemId": "…"}` | `status`: `"completed"`, or `"already_done"` / `"not_found"` / `"conflict"` (the list is reloaded) |

Optional arguments are used only when the tool's `inputSchema` lists them:

| Argument | Quotepad uses it for |
| --- | --- |
| `list_todos` `{"focus": true}` | **Settings → Todo list → Today's focus**: the tab lists only today's focus list. The result's `focusDate` (`yyyy-MM-dd`) is the day that list was picked for; a list from another day is shown as not picked yet. |
| `add_todo` item `parentId` | A line typed under an existing todo is added as its step (with the steps typed under it). Without it, such a line is added as a todo of its own. |
| `add_todo` item `focus` (with `now`) | While the tab lists today's focus, a new top-level line is sent with `"focus": true` and `now` (the local time with its UTC offset), so it also goes in today's focus and stays in the tab. Without it, new lines go to the main list only. |
| `list_todos` result `sections` (`[{"id", "title", "tab"?}]`, in list order) and todo `sectionId` | **Settings → Section**: the tab lists only the todos of the chosen section, with their steps (steps carry their parent's `sectionId`). Not used with today's focus. |
| `list_todos` `{"sectionId": "…"}` | Asked when a result says `"truncated": true` while the tab lists one section: only that section's todos, so a long list doesn't cut it short. |
| `add_todo` item `sectionId` | While the tab lists one section, a new top-level line is sent with its `sectionId`, so it stays in the tab (never together with `parentId`). Without it, new lines go to the main list. `/t` lines still go to the main list. |

While the todo tab is on screen, the list is refreshed every 30 seconds. Nothing in it is sent until <kbd>⌘</kbd><kbd>Return</kbd>: a checked box is only a mark (<kbd>⌘</kbd><kbd>Z</kbd> or another click takes it back), and the marks and new lines are kept across restarts until they're sent. Editing an existing todo's title isn't sent (the convention has no edit tool). When the server can't be reached, a `/t` line stays in the note as you typed it: press <kbd>Return</kbd> on it again to resend.

## Where your notes live

```
~/Library/Application Support/Quotepad/tabs.json
```

Settings are stored in `UserDefaults` under `dev.micheal.Quotepad`. **Settings → Open data folder** reveals the file in Finder. If the file is ever unreadable, Quotepad moves it aside as `tabs.corrupt-<timestamp>.json` instead of overwriting it.

## Development

```bash
swift build -c release
QUOTEPAD_DATA_DIR=/tmp/quotepad-dev ./.build/release/Quotepad
```

`swift test` runs the unit tests (slash-command parsing, MCP response parsing).

`QUOTEPAD_DATA_DIR` points a development build at a separate folder so it can run next to your installed copy without touching your real notes. Only one instance can use a given data folder at a time.

| Path | Purpose |
| --- | --- |
| `Sources/Quotepad/AppDelegate.swift` | Panel, tabs, shortcuts, saving, global hotkey |
| `Sources/Quotepad/CodeBlock.swift` | One-line boxes, command boxes and code blocks (TextKit 2 view attachments) and the note ⇄ Markdown codec |
| `Sources/Quotepad/Markdown.swift` | Live Markdown styling (hidden marks, tables, code chips, rules) and list continuation |
| `Sources/Quotepad/SyntaxHighlighter.swift` | Syntax colors and language definitions for code blocks |
| `Sources/Quotepad/TabBarView.swift` | Tab strip UI |
| `Sources/Quotepad/DurableStore.swift` | Crash-safe file writes |
| `Sources/Quotepad/Settings.swift` | Preferences, background tints, login item |
| `Sources/Quotepad/SettingsViewController.swift` | Settings popover |
| `Sources/Quotepad/HelpPopover.swift` | The `/help` card |
| `Sources/Quotepad/ImageAttachment.swift` | Pictures in notes and the `images/` folder |
| `Sources/Quotepad/MCP.swift` | MCP client (JSON-RPC over HTTP), OAuth sign-in, Keychain storage |
| `Sources/Quotepad/TodoService.swift` | The connected server, the todo convention and the `/t` command |
| `Sources/Quotepad/TodoEditorView.swift` | The pinned todo tab: the checklist editor, its unsent marks and ⌘↩ sending |
| `scripts/build-app.sh` | Builds the `.app` bundle; `--install` copies it to `/Applications` |
| `scripts/make-dmg.sh` | Builds a drag-to-install `.dmg` for releases |
| `scripts/make-icon.swift` | Regenerates `Resources/AppIcon.icns` and `docs/icon.png` |

## Contributing

Issues and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for how to build, test safely, and send a change.

## License

[MIT](LICENSE) © Jaehyun Ahn
