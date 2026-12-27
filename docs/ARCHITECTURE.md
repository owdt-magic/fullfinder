# fullfinder — Architecture

A Pathfinder-style Finder replacement for macOS: Miller-column
browsing with Finder tags and cached folder sizes, an embedded
two-pane terminal (libvterm) that silently follows navigation, and
high-detail image/video previews. **Formal objective: 100% keyboard
operable, Emacs model** — see `KEYBINDINGS.md`.

## Language strategy: C++ core, Objective-C++ seam

Finder-grade features only exist in Apple frameworks (AppKit
drag-and-drop, Quick Look, NSWorkspace trash/icons, NSURL tag xattrs,
AVKit). So the codebase is split:

- **`src/core/` — pure C++** (no Apple headers): directory model,
  pty/terminal session, folder-size cache, shell quoting. Testable and
  portable; new logic lands here by default. Platform specifics are
  *injected* (e.g. the model's tag reader and folder-size lookup are
  `std::function`s supplied by the UI layer).
- **`src/ui/` — Objective-C++ (`.mm`)**: AppKit views/controllers that
  render the core and translate events into core calls. They hold C++
  objects directly (`std::unique_ptr` ivars) — no C glue layer.

## Components

```
┌────────────────────────────────────────────────────────────────────┐
│ MainWindowController                                               │
│  owns: FolderSizeCache, TerminalSession ×2   (core/C++)            │
│  installs the C-x prefix keymap (NSEvent local monitor)            │
│                                                                    │
│  ┌──────────────────────────────────────────────────────────────┐  │
│  │ FFColumnView — path bar · sort popup · tag filter bar        │  │
│  │ ┌─────────┐┌─────────┐┌─────────┐┌──────────────────┐        │  │
│  │ │FFColumn ││FFColumn ││FFColumn ││ FFPreviewView    │        │  │
│  │ │ (model) ││ (model) ││ (model) ││ img full-res /   │        │  │
│  │ │  "/"    ││"/Users" ││  "~"    ││ video muted loop │        │  │
│  │ └─────────┘└─────────┘└─────────┘└──────────────────┘        │  │
│  └──────────────────────────────────────────────────────────────┘  │
│  ┌──────────────────────────────────────────────────────────────┐  │
│  │ FFTerminalArea — tab bar: [ ~ ][ 🔒 src ][ 🔒 docs ◫ ]        │  │
│  │ ┌──────────────────────────────┬─────────────────────────┐   │  │
│  │ │ selected tab (FFVTermView)   │ pinned split (optional) │   │  │
│  │ └──────────────────────────────┴─────────────────────────┘   │  │
│  └──────────────────────────────────────────────────────────────┘  │
└────────────────────────────────────────────────────────────────────┘
```

### ui/FFTerminalArea
Owns all terminal tabs (each = TerminalSession + FFVTermView + a cwd +
a locked flag). Exactly one *live* tab silently follows column
navigation (SIGUSR1 shim, per-tab control file). When FFVTermView
reports a command was run (typed/pasted input + Return), the tab locks
to its cwd; the next navigation creates a fresh live tab. Tabs are
drag-and-droppable into the terminal body (custom pasteboard type) to
pin one as a right-hand split pane; right-click a tab for Open in
Split / Remove from Split / Close Tab. Closing the last tab respawns
one at the last location.

### core/FileSystemModel
Per-directory snapshot (each column owns one). Raw listing (`all_`) +
a filtered/sorted view (`entries_`). Sort modes: name, created
(st_birthtime), modified, size — folders use the injected size-cache
lookup so size sort improves as estimates arrive. Tag filter is a set
intersection against per-entry tags from the injected tag provider.

### core/FolderSizeCache
One worker thread walking directories with `fts(3)`, summing file
sizes. Cache key = path, invalidated when the folder's own mtime
changes (deliberately shallow — these are *estimates*). Ready events
fire on the worker; the controller marshals to the main thread and the
column view reloads just the affected column (re-sorting if sorting by
size).

### core/TerminalSession
`forkpty()` + the user's shell (`-i -l`), reader thread → callback.
**Silent cwd sync**: the tree-following shell is launched with
`ZDOTDIR` pointing at a generated shim that sources the user's real
zsh config and installs `TRAPUSR1`, which reads a control file and
`builtin cd`s, then `zle reset-prompt`. `syncDirectory()` writes the
control file (tmp+rename) and sends SIGUSR1 — nothing typed, no
history entries, no scrollback noise. Non-zsh shells fall back to a
visible `cd` line.

### ui/FFColumnView + FFColumn
Miller columns: each column is a compact (17px row) single-column
NSTableView over its own model; selecting a folder truncates deeper
columns and appends a new one; selecting a file appends the preview as
the last column. Emacs keys live in the table subclass
(`C-n/C-p/C-f/C-b/C-v/M-v/M-</M->`, RET, `⌃1–7` tags, `⌃⌥1–7`
filters). Rows show icon, name, up-to-3 tag dots, and size/estimate.
Drag source: file URLs. Drop target: file URLs (move; ⌥ = copy) or
plain text from the terminal, resolved absolute or against the
column's directory. Tag writes go through NSURL resource values, so
they're real Finder tags.

### ui/FFVTermView
libvterm wrapper: pty bytes → `vterm_input_write`; the screen is drawn
by a custom flipped NSView (attribute-batched runs, RGB-converted
colors, bold/underline/reverse, cursor). Keyboard → `vterm_keyboard_*`
(so TUIs get proper CSI sequences); output callback → pty. Scrollback:
`sb_pushline` into a capped deque, scroll wheel offsets the viewport.
Mouse selection with drag-out as plain text (terminal → columns);
file-URL drops become shell-quoted paths via bracketed paste.

### ui/FFPreviewView
Mode-dispatched by type. Images: ImageIO full-resolution decode,
`NSImageScaleNone` in a magnifiable scroll view (0.05–16×). Videos:
AVQueuePlayer + AVPlayerLooper, **muted autoplay, looping**. Text and
source files (UTType check, then a NUL-byte sniff for unknown
extensions; 4MB cap): a read-only NSTextView styled identically to the
terminal panes, mouse-selectable and Emacs-navigable (native Cocoa
bindings plus a subclass adding `M-v/M-</M->`, shift-extended
selection, `M-w`); it joins the `C-x o` pane cycle via
`keyboardFocusView`. HTML: WKWebView `loadFileURL`. Markdown:
`core/MarkdownToHtml` (pure C++, regex-inline/line-block converter) →
styled HTML (auto light/dark via `color-scheme`) → temp file →
WKWebView with a `<base href>` so sibling images resolve. Everything
else: best Quick Look representation at 1200pt@2×. A generation
counter discards stale async results.

### Keymap
`C-x` is intercepted app-wide by an NSEvent local monitor in
MainWindowController (prefix state → `o` cycles panes). Terminals
otherwise receive keys raw so zle/readline Emacs bindings work
natively inside the shell.

## Threading
- Main thread: all AppKit and all libvterm calls.
- Pty reader threads (×2): raw reads → `dispatch_async(main)`.
- FolderSizeCache worker: fts walks → callback → main.
- Quick Look thumbnails: system queue → main.

## Roadmap
1. Reverse cwd sync (OSC 7 from the shell → columns follow `cd`).
2. FSEvents live refresh of visible columns.
3. Keyboard gaps in `KEYBINDINGS.md` (C-x j path jump, C-x t tag
   prompt, C-x s sort cycle, preview zoom keys, terminal scrollback).
4. Rename-in-place, New Folder, duplicate, undoable file ops
   (NSUndoManager), Get Info.
5. Quick Look panel (space), Spotlight search (NSMetadataQuery).
6. App bundle + signing + Full Disk Access onboarding (TCC).
7. Persist folder-size cache across launches.
