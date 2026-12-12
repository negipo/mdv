# mdv - Markdown Viewer for Coding Agents

![image](docs/screenshot.png)

A native macOS Markdown viewer launchable from the CLI, with Mermaid diagram rendering support.
Useful as a preview tool for coding agents — add `mdv` to your AGENTS.md to let agents preview Markdown files.

## Features

### Rendering
- Mermaid diagrams (click to zoom, pan and zoom controls)
- Math formulas (KaTeX)
- Syntax highlighting with copy button
- YAML frontmatter (GitHub-style)

### Navigation
- Native macOS tab UI with cross-window tab dragging
- Table of Contents sidebar
- Wide content mode (titlebar button, `w`, or Cmd+Shift+W)
- In-document search (Cmd+F)
- Context menu and keyboard shortcuts for copying paths, line references, and file content

### Integration
- CLI tool (`mdv file.md`)
- Live reload on file changes
- Share on local network — `mdv --share file.md` prints a URL readable from other devices on the same network
- Render a mermaid diagram to PNG — `mdv --render-mermaid diagram.mmd -o diagram.png`
- Claude Code plugin that draws mermaid code blocks in replies as images
- Dark mode support
- Send to App — paste path/content to any configured app (Cmd+S)

## Installation and Usage

```bash
brew install --cask negipo/tap/mdv
```

Open a Markdown file from the terminal:

```bash
mdv README.md
```

Share a rendered document with other devices on the same local network:

```bash
mdv --share README.md    # opens the file and prints a URL
mdv --unshare README.md  # ends sharing
```

- Sharing also ends when the tab is closed, when File > Share on Local Network is unchecked, and when mdv quits.
- The page updates by itself when the file changes.
- Anyone on the same network who has the URL can read the document, and the connection is not encrypted.
- Images referenced by local file paths are not shown on the shared page.
- If the .local name does not resolve on your network, replace the host in the URL with the Mac's IP address.

Render a mermaid diagram to a PNG image (reads standard input when no file is given):

```bash
mdv --render-mermaid diagram.mmd -o diagram.png
```

- mdv starts in the background if it is not running, without opening a window.
- Syntax errors are reported on stderr with exit code 1.
- `MDV_RENDER_TIMEOUT` (seconds, default 15) limits the wait for mdv and the rendering.

To draw mermaid code blocks in Claude Code replies as images, install the mdv-mermaid plugin at the prompt of a Claude Code session:

```
/plugin install mdv-mermaid --marketplace negipo/mdv
```

Or from a shell:

```bash
claude plugin marketplace add negipo/mdv
claude plugin install mdv-mermaid@mdv
```

- Images appear when Claude Code runs in fullscreen mode (`"tui": "fullscreen"` in settings).
- Claude Code draws images in kitty, Ghostty and iTerm2 3.5 or later. In other terminals, add `"env": { "CLAUDE_CODE_FORCE_TERMINAL_IMAGES": "1" }` to `~/.claude/settings.json`.
- See [claude-plugin/mdv-mermaid](claude-plugin/mdv-mermaid/README.md) for details.

To let coding agents preview Markdown, add the following to your AGENTS.md:

```
When you write a Markdown file, run `mdv <file>` to preview it.
```

To let agents hand a document to a user on another device, add:

```
When the user is on another device, run `mdv --share <file>` and give them the printed URL.
```

## Development

Requires Xcode (including Command Line Tools) and Node.js.

```bash
git clone https://github.com/negipo/mdv.git
cd mdv
npm install
npm run install:local  # Build and install locally
```

```bash
npm run build:js  # Build JS bundle
npm test          # Run tests
npm run lint      # Type check
npm run build     # JS bundle + Xcode build
npm run clean     # Remove build artifacts and temporary files
```

## License

MIT
