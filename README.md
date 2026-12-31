TESTING
# fullfinder

A Pathfinder-style macOS file manager: Miller column browsing, Finder
tags, an embedded two-pane terminal (real libvterm emulation) in the
same window, drag-and-drop between terminal and columns, and
full-resolution image / autoplaying muted video previews.
C++ core, thin Objective-C++/AppKit UI.

**Formal objective: 100% keyboard operable with Emacs bindings** — the
panes are Emacs windows (`C-x o`), the column view moves with
`C-n/C-p/C-f/C-b`. See `docs/KEYBINDINGS.md`. Architecture in
`docs/ARCHITECTURE.md`.

## Build & run

```sh
brew install libvterm
cmake -S . -B build -DCMAKE_BUILD_TYPE=Debug
cmake --build build
open build/fullfinder.app
```

Requires Xcode command-line tools, CMake ≥ 3.21, libvterm (0.3+).

The build produces a real `.app` bundle. The app icon is one square
PNG — swap `assets/icon.png`, or point the build elsewhere with
`-DFF_ICON=/path/to/icon.png`; it's converted to `.icns`
automatically.

## What works

- **Column view (default & only view)**, tight 17px rows, breadcrumb
  path bar. Sort by name / date created / date modified / size.
  Right-click any column to **Root** it (make it the leftmost column),
  **Climb** (root at its parent), or **Collapse** it to an icons-and-`›`
  strip (names as tooltips; state sticks per directory). Horizontal
  scrolling is pure viewport movement — it never changes columns or
  the cwd; the root column is always a scroll away. Folders show `~`-prefixed **cached size estimates**
  computed in the background (used by size sort too); `–` until known.
  **Select several folders at once** and the next column stacks all
  their contents, split by group-header rows naming each source
  folder; groups follow the current sort order, entries sort normally
  within each group — and it nests (multi-select folders inside a
  stack to stack again, grouped by their upper folder first).
- **Tags**: real Finder tags (xattr-backed, visible in Finder). Color
  dots on rows; tiny color buttons in the single header line (path bar
  · sort · colors) — **click a color to collect** every item carrying
  that tag (Spotlight search of your home folder, hierarchy-
  independent) into a new leftmost column, Finder-style; click again
  to return (`⌃⌥1–7`). **Right-click to hide** a color (slashed
  swatch); `⌃1–7` toggles standard colors on the selection.
- **Selected rows show the full file name** — size and tag dots yield
  their space while a row is highlighted; full names also appear as
  tooltips on hover. A file's first tag wraps the whole name in a
  Finder-style color pill (further tags stay dots).
- **Git built in**: browsing inside a repo outlines changed files in
  gold, untracked in green, staged in blue, and shows git-deleted
  files crossed out (struck-through phantom rows, size "gone").
  **Folders roll up** the strongest state of what they contain
  (gold > green > blue) — bounded by the repo root, so a folder that
  merely holds repositories never lights up.
  Right-click any file to Stage/Unstage. The tiny branch icon in the
  header toggles a VS Code-style source-control panel: Staged Changes
  / Changes sections, right-click to stage/unstage, double-click to
  reveal in the columns, and a commit box. Tiny list/tree icons swap
  the panel between a flat list and a folder tree (stage/unstage a
  whole folder from the tree). Identity is inferred from git itself
  (`git config user.name`, exactly what your terminal would commit as
  — no app login); it's displayed next to the Commit button.
- **The Pocket** (bottom-right shelf): drag files in to *hold
  references* — nothing happens on disk. Navigate anywhere (re-root,
  climb, collapse), then drag them back out to move/copy at the
  destination; a successful drop removes the item from the pocket.
  Right-click an item to remove it, or clear the whole pocket.
- **File operations never block the UI**: moves, copies, pastes,
  duplicates, and renames run on a background queue with a spinner +
  "Moving N items…" cue in the header — a stalled move (e.g. an
  undownloaded iCloud file) shows progress text instead of a beachball.
- **Finder-style right-click menu**: tag color buttons at the top,
  then Tags…, Open, Open With, Move to Trash, Get Info, Rename
  (in-place), Duplicate, Quick Look (also `space`), Copy/Paste,
  Compress, New Folder, Show in Finder. Background right-click gets
  the directory menu (New Folder, Paste, …).
- **Preview as the last column** (it stretches to absorb all leftover
  width — HTML gets the room): images decode at native resolution
  (pan + 0.05–16× zoom); **videos autoplay muted and loop**;
  **text/source files** show in a terminal-matched monospace view —
  mouse-selectable, fully Emacs-navigable (`C-n/C-p/C-f/C-b/C-a/C-e`,
  `C-v/M-v`, `M-</M->`, shifted variants select, `M-w` copies), and
  part of the `C-x o` pane cycle; **HTML and Markdown render as
  documents** (Markdown via the built-in C++ converter), flippable to
  raw source with `C-x v` or the Source/Render button; **SVGs render
  via WebKit** (checkerboard backdrop, scaled to fit, same source
  flip); everything else gets a large Quick Look rendering.
- **Tabbed terminal with cwd-lock**: one shell (libvterm-emulated —
  colors, prompts, TUIs, scrollback) **silently follows** the column
  view via a zsh ZDOTDIR shim (SIGUSR1 trap `cd`s without typing: no
  history pollution, the prompt just redraws; non-zsh shells fall back
  to a visible `cd`). The moment you **run a command**, that tab
  **locks** to its cwd (🔒 in the tab bar) and the next navigation
  spawns a fresh tab that takes over following. Click tabs to switch;
  **drag a tab into the terminal body** (or right-click → Open in
  Split) to pin it as a tmux-style right-hand split; right-click for
  Close Tab / Remove from Split. Right-click any text file → **Open
  Below** runs `emacs -nw` (nano fallback) in a self-closing `✎` tab.
  Terminals receive `C-x` raw (emacs/nano keybindings fully work);
  `⌘O` cycles panes from anywhere, terminals included.
- **Drag & drop both ways**: rows drag as real file URLs (into the
  terminal → shell-quoted path on the command line; into Finder too).
  Select text in a terminal and drag it onto a column to move/copy
  that path (absolute, or resolved against the column's directory).
  Hold ⌥ while dropping to copy instead of move.
- `⌘⌫` trash, `⌘⇧.` hidden files, `⌘C/⌘V` in terminals.

## Known limitations (draft)

- Unbundled/unsigned binary: macOS privacy (TCC) may block ~/Desktop,
  ~/Documents etc. until packaged as an app bundle with permissions.
- Terminal→columns reverse cwd sync (cd in shell moves the panes) not
  wired yet (OSC 7, on the roadmap).
- No FSEvents live refresh yet; columns refresh on navigation/actions.
- Keyboard gaps listed at the bottom of `docs/KEYBINDINGS.md`.
