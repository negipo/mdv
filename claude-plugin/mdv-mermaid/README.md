# mdv-mermaid

A Claude Code plugin that draws mermaid code blocks in Claude's replies as images, rendered by `mdv --render-mermaid`.

## Requirements

- mdv with the `mdv --render-mermaid` command, installed with `brew install --cask negipo/tap/mdv`. Older versions of mdv show ``mermaid: open: unrecognized option `--render-mermaid'`` under the diagram source.
- A terminal that Claude Code draws images in (kitty, Ghostty, iTerm2 3.5 or later). In other terminals, add `"env": { "CLAUDE_CODE_FORCE_TERMINAL_IMAGES": "1" }` to `~/.claude/settings.json`; otherwise the diagram source is shown in place of the image.

## Install

At the prompt of a Claude Code session:

```
/plugin install mdv-mermaid --marketplace negipo/mdv
```

From a shell:

```bash
claude plugin marketplace add negipo/mdv
claude plugin install mdv-mermaid@mdv
```

Images appear when Claude Code runs in fullscreen mode (`"tui": "fullscreen"` in settings).

## How it works

- While a mermaid block streams, its source is shown as usual. Once the block closes, a dim `Rendering mermaid…` line stands in for it until the image is ready.
- The image is saved to `~/Library/Caches/mdv/mermaid/<SHA-256 of the source>.png`, so the same diagram is rendered only once. macOS may clear this folder, for example when disk space runs low.
- If rendering fails, the source is shown with one dim line under it giving the reason, such as `mermaid: Parse error ...`.
- mdv is looked up in `MDV_BIN`, `/opt/homebrew/bin/mdv` and `/usr/local/bin/mdv`, in that order.
