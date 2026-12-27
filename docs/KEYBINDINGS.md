# Keybindings — Emacs navigation everywhere

## Formal project objective

**fullfinder is 100% keyboard operable, and its keyboard model is
Emacs.** The window is a frame; the file columns, the preview, and the
two terminals are *windows* (panes) in the Emacs sense. The Miller
column view is navigated exactly like Emacs panes/buffers: point moves
with C-n/C-p, columns are crossed with C-f/C-b, and `C-x o` cycles
between panes. Every feature that ships — tagging, filtering, sorting,
trash, terminal use — must be reachable without touching the mouse.
Any new feature that cannot be driven from the keyboard is incomplete
by definition.

`⌃` = Control, `⌥` = Option (Meta), `⌘` = Command.

## Global (pane management)

| Key | Action | Status |
|---|---|---|
| `⌘O` | Cycle panes from **anywhere**, terminals included | ✅ |
| `C-x o` | Cycle focus (outside terminals) | ✅ |
| `C-x v` | Flip HTML/Markdown preview: rendered ↔ raw source | ✅ |
| `C-x C-g` / `C-g` after `C-x` | Cancel prefix | ✅ |
| `⌘Q` | Quit | ✅ |

**Terminals receive `C-x` raw.** The app's `C-x` prefix only applies
outside terminal panes, so emacs (`C-x C-s`, `C-x C-c`…), nano
(`C-x` = exit), and shell `C-x` bindings all work untouched. To leave
a terminal by keyboard, use `⌘O` — Cmd chords never reach the pty, so
nothing can conflict.

## Column view (file browsing)

| Key | Action | Status |
|---|---|---|
| `C-n` / `C-p` (and ↓/↑) | Next / previous file | ✅ |
| `C-f` (and →) | Into selected folder (focus next column) | ✅ |
| `C-b` (and ←) | Back to parent column | ✅ |
| `C-v` / `M-v` | Page down / page up | ✅ |
| `M-<` / `M->` | First / last entry | ✅ |
| `RET` | Open: descend into folder, or open file with its app | ✅ |
| `⌘⌫` | Move selection to Trash | ✅ |
| `⌘⇧.` | Toggle hidden files | ✅ |
| `SPC` | Quick Look panel for selection (toggle) | ✅ |
| `⌘C` / `⌘V` | Copy selected files / paste into column | ✅ |

## Tags

| Key | Action | Status |
|---|---|---|
| `⌃1`…`⌃7` | Toggle standard color tag on selection (Red, Orange, Yellow, Green, Blue, Purple, Gray) | ✅ |
| `⌃⌥1`…`⌃⌥7` | **Collect** that color (same as clicking its top-bar button; again to return) | ✅ |
| Click color button (top bar) | Collect: Spotlight-gather ALL items with that tag, hierarchy-independent, into a new leftmost column (Finder-style) | ✅ (mouse) |
| Right-click color button | Hide that tag — exclude files carrying it (slashed swatch) | ✅ (mouse) |
| Right-click → tag menu | Toggle any tag, including custom ones | ✅ (mouse) |

In a tag collection, selecting a folder opens it as the next column
(normal browsing continues rightward) and selecting a file syncs the
terminal to its real containing folder. Collecting a hidden color
un-hides it. Keyboard hide is a tracked gap (planned `⌃⌥⇧1–7`).

Gap to close: keyboard access to *custom* (non-color) tags — planned
as a `C-x t` minibuffer-style prompt.

## Text preview pane

Text/source files preview in a terminal-matched monospace view that
joins the `C-x o` cycle whenever it's showing. Cocoa's text system
provides the core Emacs set natively; the rest is added by the view:

| Key | Action | Status |
|---|---|---|
| `C-n/C-p/C-f/C-b` | Move point | ✅ (native) |
| `C-a` / `C-e` | Line start / end | ✅ (native) |
| `C-v` / `M-v` | Page down / up | ✅ |
| `M-<` / `M->` | Start / end of document | ✅ |
| `C-S-n/p/f/b/a/e/v`, `M-S-v` | Extend selection while moving | ✅ |
| `M-w` (or `⌘C`) | Copy selection | ✅ |
| Mouse drag | Select (and drag out as text) | ✅ |

HTML and Markdown files render as documents (WKWebView) instead;
scrolling there is arrows/space (keyboard point navigation doesn't
apply to rendered documents). `C-x v` (or the Source/Render button in
the preview's status line) flips a document between rendered and raw
source — the raw view is the terminal-styled text view with full Emacs
navigation. The flip is sticky until flipped back.

## Column operations (context menu)

Every column's right-click menu ends with a column section:

- **Root Here (Make Leftmost)** — this column's directory becomes the
  leftmost column; ancestors are hidden.
- **Climb (Root at Parent)** — the containing folder becomes the
  leftmost column (one step back out; repeat to climb to `/`).
- **Collapse Column / Expand Column** — collapsed columns are one
  "character" wide: just file icons, with `›` marking folders (names
  appear as tooltips). Collapse state sticks to the directory and
  survives re-navigation. Keyboard navigation still works inside a
  collapsed column.

Keyboard bindings for these are a tracked gap (planned `C-x 1` root,
`C-x ^` climb, `C-x -` collapse).

## Terminal panes

Inside a terminal, keys go to the shell raw (so readline/zle's own
Emacs bindings — `C-a`, `C-e`, `C-r`, `M-f`… — work natively). The app
reserves only:

| Key | Action | Status |
|---|---|---|
| `⌘O` | Leave the terminal for the next pane | ✅ |
| `⌘C` / `⌘V` | Copy selection / bracketed paste | ✅ |
| Scroll wheel | Scrollback | ✅ (keyboard scrollback: planned `M-PgUp`) |

**Open Below**: right-click any text-parsable file → "Open Below"
runs `emacs -nw` on it in a new locked tab (`✎ name`); nano if emacs
isn't installed. The tab closes itself when the editor exits. Since
terminals get `C-x` raw, both editors' native keybindings work fully.

## Context menu (mouse today, keyboard planned)

Right-click gives the Finder menu: a row of tiny tag color buttons at
the top (click toggles that tag on the selection), then Tags… (named
tags), Open, Open With, Move to Trash, Get Info, Rename, Duplicate,
Quick Look, Copy, Compress, New Folder, Show in Finder. Right-click on
empty column space: New Folder, Paste, Show in Finder, hidden files.
The same seven color buttons sit in the bar at the top of the window
as filter toggles.

## Known keyboard gaps (tracked, to be closed)

- Context menu itself (planned: `C-x m` opens it for the selection;
  Rename planned as `C-x r`, New Folder as `C-x n`).
- The Pocket is mouse-only (planned: `C-x p` pockets the selection,
  `C-x P` focuses the pocket to place items with RET).
- Terminal tabs are mouse-driven (planned: `C-x b` switch tab,
  `C-x k` close tab, `C-x 2` toggle split).
- Git is mouse-driven (planned: `C-x g` toggle the panel, `C-x s`
  stage/unstage the column selection).
- Preview pane zoom/pan has no key bindings yet (planned: `+`/`-`/`0`
  while preview is the focused pane).
- Sort mode popup is mouse-only (planned: `C-x s` cycle).
- Path bar jump (planned: `C-x j` — type a path, like `find-file`).
- Custom-tag assignment prompt (`C-x t`).
- Terminal keyboard scrollback.
